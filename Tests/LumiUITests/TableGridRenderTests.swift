#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The editable table grid, offscreen (no window, nothing takes focus):
/// Live Preview mounts it over the table, a cell edit is one minimal
/// ranged op through the controller, the field survives the re-render,
/// and the reader grid routes requests to its host. PNGs land in
/// `LUMI_RENDER_DIR` when set.
@Suite("Table grid (offscreen)", .serialized)
@MainActor
struct TableGridRenderTests {
    static let note = """
    # Estoque

    | Item | Qtd | Preço |
    |:-----|:---:|------:|
    | maçã | 10 | 1,50 |
    | 日本茶 | 2 | 12,00 |
    | banana \\| prata | 7 | 0,80 |

    fim
    """

    static func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        var out: [T] = []
        var stack = [root]
        while let v = stack.popLast() {
            if let t = v as? T { out.append(t) }
            stack += v.subviews
        }
        return out
    }

    static func png(_ v: NSView, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    @Test("Live: the table is an editable grid; typing in a cell is one ranged op and keeps the field", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func liveGrid(theme: LumiTheme) throws {
        let (view, c, scroll) = LivePreviewEditorTests.editor(Self.note, theme: theme, size: NSSize(width: 760, height: 520))
        let widget = try #require(Self.views(LiveWidgetHostView.self, in: view).first)
        #expect(widget.interactive)
        let host = view.tableGridHost
        let anchor = TableAnchor.offset(widget.sourceLocation)
        try Self.png(scroll, "table-grid-live-\(theme.tokens.isDark ? "dark" : "light")")

        host.begin(anchor, TablePosition(row: 1, col: 1))
        LivePreviewEditorTests.settle(view)
        widget.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(CellTextField.self, in: widget).first)
        #expect(field.stringValue == "10")
        try Self.png(scroll, "table-grid-editing-\(theme.tokens.isDark ? "dark" : "light")")

        // Type "0" at the end: the delegate hands the value up.
        let before = c.buffer.text
        field.stringValue = "100"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(c.buffer.text == before.replacingOccurrences(of: "| maçã | 10 |", with: "| maçã | 100 |"))
        LivePreviewEditorTests.settle(view)
        widget.layoutSubtreeIfNeeded()
        // Same widget, same field: not remounted by its own edit.
        #expect(Self.views(LiveWidgetHostView.self, in: view).first === widget)
        #expect(Self.views(CellTextField.self, in: widget).first === field)

        // Tab: next cell, table re-aligned in one transaction.
        let consumed = (field.delegate as? NSControlTextEditingDelegate)?.control?(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:)))
        #expect(consumed == true)
        #expect(host.active?.cell == TablePosition(row: 1, col: 2))
        #expect(c.buffer.text.contains("| 100 | 1,50  |"))
        let formatted = try #require(TableOps.tables(in: c.buffer.text).first)
        #expect(TableOps.plan(.format(.init(row: 0, col: 0)), table: formatted, in: c.buffer.text) == nil)
        LivePreviewEditorTests.settle(view)
        widget.layoutSubtreeIfNeeded()
        let next = try #require(Self.views(CellTextField.self, in: view).first)
        #expect(next.stringValue == "1,50")

        // Esc leaves the grid; the edit is already in the document.
        _ = (next.delegate as? NSControlTextEditingDelegate)?.control?(next, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(host.active == nil)
    }

    @Test("Live, read-only: the table stays a static widget (a click opens the source)")
    func liveReadOnly() throws {
        let (view, _, _) = LivePreviewEditorTests.editor(Self.note, theme: .tokyoNight, size: NSSize(width: 760, height: 520))
        let host = view.tableGridHost
        host.canEdit = { false }
        view.liveOverlays?.layout()
        let widget = try #require(Self.views(LiveWidgetHostView.self, in: view).first)
        #expect(!widget.interactive)
        #expect(Self.views(CellTextField.self, in: view).isEmpty)
    }

    @Test("Reader grid routes cell edits and menu ops to its host")
    func readerGrid() throws {
        var source = Self.note
        let host = TableGridHost()
        host.text = { source }
        host.canEdit = { true }
        var requests: [TableRequest] = []
        host.perform = { req, _ in
            requests.append(req)
            guard let plan = TableOps.plan(req, in: source) else { return nil }
            source = TextEdit.apply(plan.edits, to: source)
            return plan
        }
        guard case let .table(table)? = MarkdownParser.parse(Self.note).blocks.first(where: { if case .table = $0 { return true }; return false }) else {
            Issue.record("no table")
            return
        }
        let env = MarkdownHostedEnvironment(style: MarkdownRenderStyle(theme: LumiTheme.tokyoDay.tokens), linkAction: .systemDefault,
                                            vaultRoot: nil, embedDepth: 0, tableHost: host)
        let content = MarkdownAttachmentContent(payload: .table(table), width: 640, environment: env, tableAnchor: .ordinal(0)) { _ in }
        let h = NSHostingView(rootView: content)
        h.frame = NSRect(x: 0, y: 0, width: 640, height: 220)
        h.layoutSubtreeIfNeeded()
        host.begin(.ordinal(0), TablePosition(row: 3, col: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        h.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(CellTextField.self, in: h).first)
        // Escapes are shown as written.
        #expect(field.stringValue == "banana \\| prata")
        try Self.png(h, "table-grid-reader-editing")
        field.stringValue = "banana | nanica"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(source.contains("| banana \\| nanica | 7 | 0,80 |"))
        #expect(requests.last?.expectedHeader == ["Item", "Qtd", "Preço"])
        // Enter on the last row appends one.
        _ = (field.delegate as? NSControlTextEditingDelegate)?.control?(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(host.active?.cell == TablePosition(row: 4, col: 0))
        #expect(TableOps.tables(in: source).first?.rowCount == 5)
    }
}
#endif
