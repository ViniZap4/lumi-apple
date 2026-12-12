#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The panel body reads first (SPEC-QUADRO-VIVO §11 "Reading first",
/// PANELREAD), offscreen and in pt-BR: the issue panel opens rendered by
/// the reader (no editor mounted, no raw markdown, the title H1 not
/// repeated); `e` mounts the editor, which still shows the H1; `Esc` in
/// its idle Normal reads again. PNGs: panelread-reading-*, panelread-edit-*.
@Suite("Panel body: Reading first (offscreen)", .serialized)
@MainActor
struct PanelReadingRenderTests {
    static let title = "O painel da issue é a própria nota"

    /// The fixture issue with a first `# H1` equal to its title.
    static var texts: [String: String] {
        var t = P2PanelRenderFixture.texts
        let key = "Issues/LUMI-271.md"
        let note = t[key] ?? ""
        let fm = P2BodyEdit.window(note).lowerBound
        let ns = note as NSString
        t[key] = ns.substring(to: fm) + "# " + title + "\n\n" + ns.substring(from: fm)
        return t
    }

    /// The app's note editor as the host builds it: bound for the panel's
    /// life, the editor mounted only while the request says `editing`.
    struct NoteEditor: View {
        let hooks: PanelEditorHooks
        let config: PanelEditorConfig
        let editing: Bool
        @State var text: String
        var body: some View {
            ZStack {
                if editing { PanelBodyEditorView(text: $text, config: config, hooks: hooks) }
            }
        }
    }

    static func host(_ vm: P2ViewModel, theme: LumiTheme, size: NSSize) -> NSHostingView<some View> {
        let note = texts["Issues/LUMI-271.md"] ?? ""
        let root = P2ProjectView(model: vm)
            .environment(\.panelNoteEditor, PanelNoteEditorFactory { req in
                AnyView(NoteEditor(hooks: req.hooks, config: req.config, editing: req.editing, text: P2BodyEdit.shown(note)))
            })
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        h.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = h
        P2FlowRenderTests.windows.append(win)
        return h
    }

    static func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        var out: [T] = []
        var stack = [root]
        while let v = stack.popLast() {
            if let t = v as? T { out.append(t) }
            stack += v.subviews
        }
        return out
    }

    @Test("the issue panel opens in Reading; e mounts the editor (H1 kept); Esc reads again", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func panel(theme: LumiTheme) async throws {
        try await L10n.$override.withValue(.ptBR) { @MainActor in
            let cfg = P2Config.parseYAML(P2PanelRenderFixture.yaml)
            let mem = MemoryProjectBackend(texts: Self.texts, today: "2026-12-08")
            mem.p2 = cfg
            let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
            vm.commentAuthor = "vinizap"
            await vm.reload()
            vm.setView(.board)
            vm.click("Issues/LUMI-271.md")
            let tag = theme.tokens.isDark ? "dark" : "light"
            let h = Self.host(vm, theme: theme, size: NSSize(width: 1280, height: 900))
            P2ProjectRenderTests.settle(h)
            vm.handleKey("<Tab>")
            for _ in 0..<100 where vm.panelInfo.tasks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            @MainActor func shot(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(250))
                P2ProjectRenderTests.settle(h)
                P2ProjectRenderTests.settle(h)
                try P2ProjectRenderTests.png(h, name + "-\(tag)")
            }
            #expect(vm.panelLiveBody && vm.panelBodyMode == .reading)
            vm.handleKey("J")
            #expect(vm.panelCurrentRow == .body)
            try await shot("panelread-reading")
            // Reading: the reader renders the body, no editor is mounted,
            // the title H1 is left out and no markdown shows
            let readers = Self.views(MarkdownDocumentNSTextView.self, in: h)
            let reader = try #require(readers.first { ($0.textStorage?.string ?? "").contains("O dono testou") })
            let shown = reader.textStorage?.string ?? ""
            #expect(!shown.contains(Self.title))
            #expect(!shown.contains("**") && !shown.contains("- [") && !shown.contains("[["))
            #expect(Self.views(VimAppKitTextView.self, in: h).isEmpty)
            #expect(L("nav.panel.empty") != "nav.panel.empty")

            // `e`: the editor mounts with the note's text, the H1 included
            vm.handleKey("e")
            #expect(vm.panelBodyMode == .editing)
            try await shot("panelread-edit")
            let editor = try #require(Self.views(VimAppKitTextView.self, in: h).first)
            #expect(editor.string.hasPrefix("# " + Self.title))

            // Esc in the editor's idle Normal: Reading again, the body row
            vm.leaveBodyEditor()
            try await Task.sleep(for: .milliseconds(150))
            P2ProjectRenderTests.settle(h)
            #expect(vm.panelBodyMode == .reading && vm.panelCurrentRow == .body)
            #expect(Self.views(VimAppKitTextView.self, in: h).isEmpty)
        }
    }
}
#endif
