#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// SPEC-NAVEGACAO §5.6 on the Mac beyond the reader: the Live editor,
/// board cards and panel prose drag note links (same payload, same drop
/// zones), and SPEC-QUADRO-VIVO §11: links in an issue's body and comments
/// inside a board's / project's panel resolve from the issue note.
@Suite("Link drag sources and panel link scope", .serialized)
@MainActor
struct LinkDragSourcesTests {
    static func textViews(_ v: NSView) -> [VimAppKitTextView] {
        ((v as? VimAppKitTextView).map { [$0] } ?? []) + v.subviews.flatMap(textViews)
    }

    static func host<V: View>(_ view: V, size: NSSize) -> (NSHostingView<V>, NSWindow) {
        let h = NSHostingView(rootView: view)
        h.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = h
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return (h, win)
    }

    @Test("the Live editor gets the host's drag hook and finds the rendered note link under the pointer")
    func liveEditor() throws {
        var asked: [String] = []
        let drag = MarkdownLinkDrag(path: { _ in nil }, href: { href in asked.append(href); return "Notas/\(href).md" }, detached: { _ in })
        let hooks = PanelEditorHooks(focused: {}, blurred: {}, leave: {}, paneCommand: { _ in false }, text: { _ in }, focusToken: 0)
        let root = PanelBodyEditorView(text: .constant("Topo\n\nVeja [[Quadro vivo]] aqui."), config: PanelEditorConfig(), hooks: hooks)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.markdownLinkDrag, drag)
            .frame(width: 480, height: 220)
        let (h, win) = Self.host(root, size: NSSize(width: 480, height: 220))
        defer { win.close() }
        let tv = try #require(Self.textViews(h).first)
        #expect(tv.liveLinkDrag?.href?("Quadro vivo") == "Notas/Quadro vivo.md")
        // somewhere on the third line the rendered link is under the pointer
        var hit: (href: String, range: NSRange)?
        outer: for y in stride(from: 0.0, through: Double(tv.bounds.height), by: 3) {
            for x in stride(from: 0.0, through: Double(tv.bounds.width), by: 6) {
                if let l = tv.liveNoteLink(at: CGPoint(x: x, y: y)) { hit = l; break outer }
            }
        }
        let found = try #require(hit)
        #expect(found.href.contains("Quadro vivo"), "href: \(found.href)")
        // plain text is not a link drag
        #expect(tv.liveNoteLink(at: CGPoint(x: 1, y: 1)) == nil)
    }

    @Test("a board card's hovered link is what a press drags; nothing hovered keeps the card drag")
    func boardCardLink() {
        let links = StructuredLinks()
        links.drag = MarkdownLinkDrag(path: { url in url.absoluteString == "Spec.md" ? "Docs/Spec.md" : nil }, detached: { _ in })
        #expect(links.dragPath() == nil)
        _ = links.tracker.handle(URL(string: "Spec.md"), .zero)
        #expect(links.dragPath() == "Docs/Spec.md")
        _ = links.tracker.handle(URL(string: "https://example.com"), .zero)
        #expect(links.dragPath() == nil)   // external: the card drag goes on
        _ = links.tracker.handle(nil, .zero)
        #expect(links.dragPath() == nil)
    }

    /// Reads the link hooks a subtree sees.
    struct Probe: View {
        let seen: (MarkdownLinkHover?, (@MainActor (URL) -> Bool)?, MarkdownLinkDrag?) -> Void
        @Environment(\.markdownTrackedLinkHover) private var hover
        @Environment(\.markdownTrackedLinkOpen) private var open
        @Environment(\.markdownLinkDrag) private var drag
        var body: some View { Color.clear.frame(width: 10, height: 10).onAppear { seen(hover, open, drag) } }
    }

    @Test("markdownLinks(from:) scopes hover, click and drag to the issue note, not the board")
    func scope() throws {
        var calls: [String] = []
        let scope = MarkdownLinkScope(
            hover: { path, _ in MarkdownLinkHover { _, _ in calls.append("hover:" + path); return true } },
            open: { path, text, _ in calls.append("open:" + path + "|" + text); return true },
            drag: { path, _ in MarkdownLinkDrag(path: { _ in calls.append("drag:" + path); return path }, detached: { _ in }) })
        var got: (MarkdownLinkHover?, (@MainActor (URL) -> Bool)?, MarkdownLinkDrag?)?
        var plain: (MarkdownLinkHover?, (@MainActor (URL) -> Bool)?, MarkdownLinkDrag?)?
        let root = VStack {
            Probe { got = ($0, $1, $2) }.markdownLinks(from: "Issues/LUMI-1.md", text: "corpo")
            Probe { plain = ($0, $1, $2) }.markdownLinks(from: nil)
        }
        .environment(\.markdownLinkScope, scope)
        .frame(width: 40, height: 40)
        let (_, win) = Self.host(root, size: NSSize(width: 40, height: 40))
        defer { win.close() }
        let g = try #require(got)
        let u = try #require(URL(string: "Spec.md"))
        _ = g.0?.handle(u, .zero)
        _ = g.1?(u)
        _ = g.2?.path(u)
        #expect(calls == ["hover:Issues/LUMI-1.md", "open:Issues/LUMI-1.md|corpo", "drag:Issues/LUMI-1.md"])
        // no note: the pane's hooks stay (nothing installed here)
        let p = try #require(plain)
        #expect(p.0 == nil && p.1 == nil && p.2 == nil)
    }

    // MARK: offscreen renders (LUMI_RENDER_DIR)

    @Test("Ajustes: Propriedades da nota (Linha / Lateral), pt-BR and English", arguments: [ResolvedLanguage.ptBR, .en])
    func settingsRow(lang: ResolvedLanguage) throws {
        for theme in [LumiTheme.tokyoNight, .tokyoDay] {
            try L10n.$override.withValue(lang) {
                let root = VStack(spacing: 8) {
                    IssuePropsSettingsRow(selection: .constant(.line))
                    IssuePropsSettingsRow(selection: .constant(.lateral))
                }
                .padding(16)
                .frame(width: 640)
                .background(theme.tokens.background)
                .environment(\.theme, theme.tokens)
                .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
                let (h, win) = Self.host(root, size: NSSize(width: 640, height: 200))
                defer { win.close() }
                h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
                P2ProjectRenderTests.settle(h)
                #expect(h.fittingSize.height > 40)
                try P2ProjectRenderTests.png(h, "issue-props-setting-\(lang.rawValue)-\(theme.tokens.isDark ? "dark" : "light")")
            }
        }
    }

    @Test("Quadro drag inside a stage: the insertion line shows in the gap", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func insertionMark(theme: LumiTheme) async throws {
        let vm = try await P2FlowRenderTests.model()
        let col = try #require(vm.columns.first { $0.rows.count >= 2 })
        let r = col.rows[0]
        #expect(P2ReorderSlot.anchor(order: col.rows.map(\.path), moving: r.path, slot: 2) != nil)
        var seed = P2CardDrag(path: r.path, row: r, from: col.id, origin: .zero, verdicts: [col.id: .same])
        seed.over = col.id
        seed.slot = 2
        seed.translation = CGSize(width: 18, height: 64)
        let root = P2FlowBoard(model: vm, seedDrag: seed)
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .environment(\.lumiMotionPolicy, .reduced)
            .background(theme.tokens.background)
            .frame(width: 1280, height: 620)
        let (h, win) = Self.host(root, size: NSSize(width: 1280, height: 620))
        defer { win.close() }
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        P2ProjectRenderTests.settle(h)
        try await Task.sleep(for: .milliseconds(300))
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "qv-drag-reorder-\(theme.tokens.isDark ? "dark" : "light")")
    }
}
#endif
