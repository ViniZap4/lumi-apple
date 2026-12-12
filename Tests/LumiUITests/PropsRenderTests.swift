#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Typed properties offscreen (SPEC-PROPRIEDADES §7): the rail and the top
/// line of an issue with every type, the date picker, the tag combobox and
/// the note picker, dark and light. PNGs land in `LUMI_RENDER_DIR` (props-*).
@Suite("Typed properties (offscreen)", .serialized)
@MainActor
struct PropsRenderTests {
    static let meta = """
    ---
    lumi: issue
    title: Propriedades tipadas
    status: doing
    type: feature
    priority: p1
    assignee: vinizap
    projects: ["Projetos/mac.md"]
    parent: "Issues/LUMI-137 Explorador.md"
    est: 3
    due: 2026-12-09
    labels: [mac, ux]
    cliente: Acme
    revisado: true
    reuniao: 2026-12-14T14:30
    revisor: "@ana"
    contexto:
      fonte: web
    ---
    """

    static var sources: PropSources {
        let cfg = P2Config.parseYAML(P2FlowRenderTests.yaml)
        return PropSources(
            today: "2026-12-11",
            notes: [PropNoteItem(path: "Projetos/mac.md", title: "mac", kind: "project"),
                    PropNoteItem(path: "Issues/LUMI-137 Explorador.md", title: "LUMI-137 Explorador", kind: "issue"),
                    PropNoteItem(path: "Notas/Reunião de planejamento.md", title: "Reunião de planejamento"),
                    PropNoteItem(path: "Notas/Ideias.md")],
            members: ["vinizap", "ana", "bruno"],
            tags: ["mac": 12, "ux": 7, "sync": 5, "perf": 3, "docs": 2],
            bookKeys: ["cliente": 4, "revisor": 2],
            registry: cfg.registry)
    }

    static var rows: [PropRow] {
        let fm = Ops.readFrontmatter(GS(meta))
        return PropRows.rows(fm, ctx: PropCtx(issue: true, notes: sources.notePaths))
    }

    static func host(_ v: some View, theme: LumiTheme, size: NSSize) -> NSHostingView<some View> {
        let root = v
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.tokens.background)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        h.frame = NSRect(origin: .zero, size: size)
        return h
    }

    static func shot(_ v: some View, _ name: String, theme: LumiTheme, size: NSSize) throws {
        let h = host(v, theme: theme, size: size)
        P2ProjectRenderTests.settle(h)
        P2ProjectRenderTests.settle(h)
        #expect(h.fittingSize.height > 20)
        try P2ProjectRenderTests.png(h, name)
    }

    @Test("the grid (set rows) and the line", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func grid(theme: LumiTheme) throws {
        let tag = theme.tokens.isDark ? "dark" : "light"
        let rows = Self.rows
        #expect(rows.map(\.key).contains("cliente"))
        #expect(rows.first { $0.key == "contexto" }?.desc.type == .raw)
        #expect(rows.first { $0.key == "reuniao" }?.desc.type == .datetime)
        #expect(rows.first { $0.key == "revisor" }?.desc.type == .person)
        let grid = PropRowsView(rows: rows, sources: Self.sources, cursor: 3, showEmpty: true,
                                tap: { _ in }, commit: { _, _ in }, addKey: { _ in }, cancel: {}, add: {})
            .padding(14).frame(width: 300)
        try Self.shot(grid, "props-grid-\(tag)", theme: theme, size: NSSize(width: 300, height: 640))
        let line = NoteLine.compose(NoteLine.Input(today: Self.sources.today, props: rows.map { NoteLine.Prop($0.key, $0.value) },
                                                   tasks: NoteLine.Tasks(total: 4, done: 1, late: 1)))
        #expect(!line.items.isEmpty)
        let view = PropLineView(line: line, today: Self.sources.today, status: { ($0, "info") }) { _ in }
            .padding(14)
        try Self.shot(view, "props-line-\(tag)", theme: theme, size: NSSize(width: 860, height: 60))
    }

    @Test("editors: date picker, tags combobox, note picker, key box", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func editors(theme: LumiTheme) throws {
        let tag = theme.tokens.isDark ? "dark" : "light"
        let rows = Self.rows
        let s = Self.sources
        let due = try #require(rows.first { $0.key == "due" })
        try Self.shot(PropDateEditor(row: due, today: s.today, commit: { _ in }, cancel: {}, startInGrid: true).padding(10).frame(width: 320),
                      "props-date-\(tag)", theme: theme, size: NSSize(width: 320, height: 340))
        let labels = try #require(rows.first { $0.key == "labels" })
        try Self.shot(PropEditorView(row: labels, sources: s, commit: { _ in }, cancel: {}),
                      "props-tags-\(tag)", theme: theme, size: NSSize(width: 320, height: 260))
        let parent = try #require(rows.first { $0.key == "parent" })
        try Self.shot(PropEditorView(row: parent, sources: s, commit: { _ in }, cancel: {}),
                      "props-note-\(tag)", theme: theme, size: NSSize(width: 320, height: 200))
        let status = try #require(rows.first { $0.key == "status" })
        try Self.shot(PropEditorView(row: status, sources: s, commit: { _ in }, cancel: {}),
                      "props-status-\(tag)", theme: theme, size: NSSize(width: 320, height: 220))
        try Self.shot(PropAddKeyEditor(present: Set(rows.map(\.key)), sources: s, accept: { _ in }, cancel: {}),
                      "props-add-\(tag)", theme: theme, size: NSSize(width: 320, height: 160))
    }

    @Test("note picker narrows parent to issues; tags drop chosen ones")
    func options() {
        let rows = Self.rows
        let s = Self.sources
        let parent = rows.first { $0.key == "parent" }!
        #expect(PropOptions.all(parent, s).map(\.value) == ["Issues/LUMI-137 Explorador.md"])
        let labels = rows.first { $0.key == "labels" }!
        #expect(!PropOptions.filtered(labels, s, query: "", chosen: ["mac"]).contains { $0.value == "mac" })
        #expect(PropOptions.filtered(labels, s, query: "sy").first?.value == "sync")
        let status = rows.first { $0.key == "status" }!
        #expect(!PropOptions.acceptsFree(status))
    }
}
#endif
