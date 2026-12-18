import SwiftUI
import LumiKit

#if canImport(AppKit)
import AppKit
#endif

/// What an editable table grid needs from the surface that shows it
/// (Live Preview editor, or the reader when the note is writable): the
/// current source, a way to apply `TableRequest`s, and where focus goes
/// back to. It also owns the cell being edited, so the field survives the
/// widget being re-rendered or remounted by a local or remote edit
/// (SPEC-KEYMAP §4.2 "the grid").
@MainActor
@Observable
final class TableGridHost {
    struct Active: Equatable {
        var anchor: TableAnchor
        var cell: TablePosition
        /// One per cell visit: the undo group of the typing in it.
        var session: Int
        /// Caret to restore in the field (UTF-16), nil = end of text.
        var caret: Int?
    }

    var active: Active?
    @ObservationIgnored var text: () -> String = { "" }
    @ObservationIgnored var canEdit: () -> Bool = { false }
    /// Apply a request; returns the plan (its cursor) or nil.
    @ObservationIgnored var perform: (TableRequest, _ undoGroup: String?) -> TablePlan? = { _, _ in nil }
    /// Esc / leaving the grid: give focus back to the surface.
    @ObservationIgnored var onExit: () -> Void = {}
    /// Live Preview: open the table's source (cursor into it).
    @ObservationIgnored var revealSource: ((TableAnchor) -> Void)?
    @ObservationIgnored private var sessions = 0
    /// Where the caret was last seen in the active field: a remounted
    /// field puts it back there.
    @ObservationIgnored var liveCaret: Int?

    init() {}

    /// The source table for a rendered one, when it can be edited: the
    /// surface is writable, the table is top level and has the shape the
    /// renderer drew (otherwise the grid stays read-only).
    func editableModel(_ anchor: TableAnchor, matching table: MarkdownTable) -> TableModel? {
        guard canEdit(), let m = TableOps.table(in: text(), anchor: anchor),
              m.columnCount == table.header.count, m.rowCount == table.rows.count + 1 else { return nil }
        return m
    }

    func begin(_ anchor: TableAnchor, _ cell: TablePosition, caret: Int? = nil) {
        sessions += 1
        liveCaret = nil
        active = Active(anchor: anchor, cell: cell, session: sessions, caret: caret)
    }

    func end() { active = nil }

    /// The surface moved the table (text above it changed).
    func remap(_ old: TableAnchor, to new: TableAnchor) {
        guard old != new, active?.anchor == old else { return }
        active?.anchor = new
    }

    @discardableResult
    func run(_ op: TableOp, anchor: TableAnchor, header: [String], group: String? = nil) -> TablePlan? {
        perform(TableRequest(anchor: anchor, expectedHeader: header, op: op), group)
    }
}

#if canImport(AppKit)
/// The editable grid: the reader's table look, plus a click-to-edit
/// field per cell, Tab / Shift-Tab / Enter / arrows between cells, and
/// the row / column / alignment / sort menu (hover button + context
/// menu). Falls back to `MarkdownTableView` when the table can't be
/// edited.
struct MarkdownTableGridView: View {
    let table: MarkdownTable
    let anchor: TableAnchor
    let host: TableGridHost

    @Environment(\.theme) private var theme
    @Environment(\.markdownScale) private var scale
    @Environment(\.markdownFontFamily) private var family
    @Environment(\.markdownAttachmentWidth) private var width
    @Environment(\.openURL) private var openURL
    @State private var hovered: TablePosition?
    @State private var hovering = false

    private var em: CGFloat { MarkdownRenderStyle(theme: theme, scale: scale, fontFamily: family).em }

    var body: some View {
        if let model = host.editableModel(anchor, matching: table) {
            grid(model)
        } else {
            MarkdownTableView(table: table)
        }
    }

    private func grid(_ model: TableModel) -> some View {
        let palette = MarkdownPalette.shared(theme)
        let header = model.grid[0]
        let widths = TableLayout.columnWidths(for: table, available: width, em: em)
        return ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { col, cell in
                        cellView(cell, at: TablePosition(row: 0, col: col), model: model, header: header, palette: palette, widths: widths)
                    }
                }
                .background(Color(palette.tableHeader))
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    TableRule(color: Color(palette.rule))
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            cellView(cell, at: TablePosition(row: index + 1, col: col), model: model, header: header,
                                     palette: palette, widths: widths)
                        }
                    }
                    .background(index % 2 == 1 ? Color(palette.tableZebra) : Color.clear)
                }
            }
            .frame(width: widths.reduce(0, +), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .scrollIndicators(.automatic)
        #if canImport(AppKit)
        .background(TableWheelRouter())
        #endif
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(palette.rule), lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if hovering || host.active?.anchor == anchor {
                Menu {
                    menu(at: hovered ?? host.active?.cell ?? TablePosition(row: 0, col: 0), model: model, header: header)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 0.7 * em, weight: .semibold))
                        .foregroundStyle(theme.textDim)
                        .frame(width: 1.4 * em, height: 1.1 * em)
                        .background(Capsule().fill(Color(palette.tableHeader)))
                        .overlay(Capsule().strokeBorder(Color(palette.rule), lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.top, 3)
                .padding(.trailing, 3)
                .help(L("table.menu.help"))
                .accessibilityLabel(L("table.menu.a11y"))
            }
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("table.editable_a11y"))
    }

    private func alignment(_ col: Int) -> (Alignment, TextAlignment, NSTextAlignment) {
        switch col < table.alignments.count ? table.alignments[col] : .none {
        case .right: return (.trailing, .trailing, .right)
        case .center: return (.center, .center, .center)
        default: return (.leading, .leading, .left)
        }
    }

    @ViewBuilder
    private func cellView(_ cell: [InlineNode], at pos: TablePosition, model: TableModel, header: [String],
                          palette: MarkdownPalette, widths: [CGFloat]) -> some View {
        let (frameAlign, textAlign, nsAlign) = alignment(pos.col)
        let size = 0.92 * em
        let isHeader = pos.row == 0
        let active = host.active
        let editing = active?.anchor == anchor && active?.cell == pos
        let color = isHeader ? Color(palette.heading(1)) : theme.text
        ZStack(alignment: frameAlign) {
            TableCellText(cell: cell, theme: theme) { url in
                // In Live Preview a plain click edits; ⌘-click follows a link.
                let follow = host.revealSource == nil || (NSApp.currentEvent?.modifierFlags.contains(.command) ?? false)
                if let url, follow { openURL(url) } else if !editing { host.begin(anchor, pos) }
            }
                .font(.system(size: size, weight: isHeader ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(color)
                .multilineTextAlignment(textAlign)
                .lineSpacing(size * 0.25)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(editing ? 0 : 1)
            if editing, let active {
                TableCellField(
                    text: model.cell(pos)?.text ?? "",
                    font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: isHeader ? .semibold : .regular),
                    color: NSColor(color),
                    alignment: nsAlign,
                    caret: host.liveCaret ?? active.caret,
                    session: active.session,
                    onChange: { value, caret in
                        host.liveCaret = caret
                        host.run(.setCell(pos, value), anchor: anchor, header: header, group: "table-cell-\(active.session)")
                    },
                    onCommand: { command, caret, length in self.command(command, at: pos, caret: caret, length: length, model: model, header: header) }
                )
            }
        }
        .padding(.horizontal, TableLayout.cellPadding(size).h)
        .padding(.vertical, TableLayout.cellPadding(size).v)
        // Fill the row so borders / zebra line up with wrapped neighbours (#13).
        .frame(width: pos.col < widths.count ? widths[pos.col] : nil, alignment: Alignment(horizontal: frameAlign.horizontal, vertical: .top))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(editing ? Color(palette.rule).opacity(0.35) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if !editing { host.begin(anchor, pos) }
        }
        .onHover { inside in
            if inside { hovered = pos } else if hovered == pos { hovered = nil }
        }
        .contextMenu { menu(at: pos, model: model, header: header) }
    }

    // MARK: Keys

    /// A key the cell field handed over. True → consumed.
    private func command(_ c: TableCellField.Command, at pos: TablePosition, caret: Int, length: Int,
                         model: TableModel, header: [String]) -> Bool {
        let last = TablePosition(row: model.rowCount - 1, col: model.columnCount - 1)
        func go(_ move: TableOp.Move, caretAtEnd: Bool = true) {
            guard let plan = host.run(.navigate(from: pos, move), anchor: anchor, header: header) else { return }
            host.begin(anchor, plan.cursor, caret: caretAtEnd ? nil : 0)
        }
        switch c {
        case .exit:
            host.end()
            host.onExit()
        case .next: go(.next)
        case .previous: go(.previous)
        case .down: go(.down)
        case .up:
            guard pos.row > 0 else { return true }
            go(.up)
        case .downInside:
            guard pos.row < model.rowCount - 1 else { return true }
            go(.down)
        case .left:
            guard caret == 0, pos != TablePosition(row: 0, col: 0) else { return false }
            go(.previous)
        case .right:
            guard caret >= length, pos != last else { return false }
            go(.next, caretAtEnd: false)
        }
        return true
    }

    // MARK: Menu

    @ViewBuilder
    private func menu(at pos: TablePosition, model: TableModel, header: [String]) -> some View {
        let body = pos.row > 0
        Section(L("table.section.row")) {
            item(L("table.item.row_above"), "Space | O", .addRow(at: pos.row, .above), pos)
            item(L("table.item.row_below"), "Space | o", .addRow(at: pos.row, .below), pos)
            item(L("table.item.row_duplicate"), "Space | y", .duplicateRow(pos.row), pos).disabled(!body)
            item(L("table.item.row_up"), "Space | k", .moveRow(pos.row, .up), pos).disabled(pos.row < 2)
            item(L("table.item.row_down"), "Space | j", .moveRow(pos.row, .down), pos).disabled(!body || pos.row >= model.rowCount - 1)
            item(L("table.item.row_delete"), "Space | d", .deleteRow(pos.row), pos).disabled(!body)
        }
        Section(L("table.section.column")) {
            item(L("table.item.col_left"), "Space | i", .addColumn(at: pos.col, .left), pos)
            item(L("table.item.col_right"), "Space | a", .addColumn(at: pos.col, .right), pos)
            item(L("table.item.col_move_left"), "Space | h", .moveColumn(pos.col, .left), pos).disabled(pos.col == 0)
            item(L("table.item.col_move_right"), "Space | l", .moveColumn(pos.col, .right), pos).disabled(pos.col >= model.columnCount - 1)
            item(L("table.item.col_delete"), "Space | D", .deleteColumn(pos.col), pos).disabled(model.columnCount < 2)
        }
        Section(L("table.section.align")) {
            item(L("table.item.align_left"), "Space | <", .align(column: pos.col, .left), pos)
            item(L("table.item.align_center"), "Space | =", .align(column: pos.col, .center), pos)
            item(L("table.item.align_right"), "Space | >", .align(column: pos.col, .right), pos)
        }
        Section(L("table.section.sort")) {
            item(L("table.item.sort_asc"), "Space | s", .sort(column: pos.col, descending: false), pos).disabled(model.body.count < 2)
            item(L("table.item.sort_desc"), "Space | S", .sort(column: pos.col, descending: true), pos).disabled(model.body.count < 2)
        }
        item(L("table.item.format"), "Space | f", .format(pos), pos)
        if let reveal = host.revealSource {
            Button(L("table.edit_source")) {
                host.end()
                reveal(anchor)
            }
        }
    }

    private func item(_ title: String, _ keys: String, _ op: TableOp, _ pos: TablePosition) -> some View {
        Button {
            guard let header = host.editableModel(anchor, matching: table)?.grid.first,
                  let plan = host.run(op, anchor: anchor, header: header) else { return }
            if host.active?.anchor == anchor { host.begin(anchor, plan.cursor) }
        } label: {
            Text("\(title)    \(Text(keys).foregroundStyle(.secondary))")
        }
    }
}

/// The inline field over a cell: the cell's raw inline markdown (escapes
/// shown as written). Every change is handed up as the full value (the
/// planner turns it into one minimal ranged edit); a remote change to the
/// cell replaces the text with the caret mapped through it.
struct TableCellField: NSViewRepresentable {
    enum Command { case next, previous, down, up, downInside, left, right, exit }

    let text: String
    let font: NSFont
    let color: NSColor
    let alignment: NSTextAlignment
    let caret: Int?
    let session: Int
    /// (value, caret).
    let onChange: (String, Int) -> Void
    /// (command, caret, text length) → consumed.
    let onCommand: (Command, Int, Int) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CellTextField {
        let f = CellTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.isEditable = true
        f.isSelectable = true
        f.usesSingleLineMode = true
        f.lineBreakMode = .byClipping
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apply(to: f)
        f.stringValue = text
        f.pendingCaret = caret ?? (text as NSString).length
        f.session = session
        return f
    }

    func updateNSView(_ f: CellTextField, context: Context) {
        context.coordinator.parent = self
        apply(to: f)
        if f.session != session {
            // A new cell visit reusing the view: take the new text + caret.
            f.session = session
            f.stringValue = text
            f.pendingCaret = caret ?? (text as NSString).length
            f.focusIfNeeded()
            return
        }
        let editor = f.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true, TableOps.escapeCell(f.stringValue) != text else { return }
        // Remote (or planner-normalised) change of this cell.
        let old = f.stringValue
        let sel = editor?.selectedRange() ?? NSRange(location: (old as NSString).length, length: 0)
        f.stringValue = text
        let mapped = TextDiff.edit(from: old, to: text).map { PositionMapper.map(sel, through: [$0]) } ?? sel
        let len = (text as NSString).length
        (f.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: min(mapped.location, len), length: 0))
    }

    private func apply(to f: NSTextField) {
        if f.font != font { f.font = font }
        if f.textColor != color { f.textColor = color }
        if f.alignment != alignment { f.alignment = alignment }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TableCellField
        init(_ parent: TableCellField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            // An IME / dead-key composition is not text yet.
            if (f.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
            let caret = (f.currentEditor() as? NSTextView)?.selectedRange().location ?? 0
            parent.onChange(f.stringValue, caret)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let sel = textView.selectedRange()
            let len = (textView.string as NSString).length
            let command: Command
            switch NSStringFromSelector(selector) {
            case "insertTab:": command = .next
            case "insertBacktab:": command = .previous
            case "insertNewline:", "insertLineBreak:": command = .down
            case "cancelOperation:": command = .exit
            case "moveUp:": command = .up
            case "moveDown:": command = .downInside
            case "moveLeft:":
                guard sel.length == 0 else { return false }
                command = .left
            case "moveRight:":
                guard sel.length == 0 else { return false }
                command = .right
            default: return false
            }
            return parent.onCommand(command, sel.location, len)
        }
    }
}

/// Takes focus when it lands in a window (a click, or a remount after an
/// edit re-rendered the table) and puts the caret where the grid asked.
final class CellTextField: NSTextField {
    var pendingCaret: Int?
    var session = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfNeeded()
    }

    func focusIfNeeded() {
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if self.currentEditor() == nil { window.makeFirstResponder(self) }
            if let caret = self.pendingCaret, let editor = self.currentEditor() {
                editor.selectedRange = NSRange(location: min(caret, (self.stringValue as NSString).length), length: 0)
                self.pendingCaret = nil
            }
        }
    }
}
#endif
