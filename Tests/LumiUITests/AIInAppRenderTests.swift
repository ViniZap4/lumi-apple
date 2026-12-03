#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The Mac's in-app AI surfaces, offscreen, with a deterministic
/// provider: the `ga` menu, a proposal's inline diff, the conversation
/// panel with tool calls and a pending approval, Preferences → IA. PNGs
/// (`mac-ai-*.png`) land in `LUMI_RENDER_DIR` when set.
@Suite("In-app AI renders (offscreen)", .serialized)
@MainActor
struct AIInAppRenderTests {
    @MainActor
    final class Book: AILocalBookHost {
        var notes: [String: String] = ["sprint.md": "# Sprint 12\n\n- [ ] revisar PR\n- [ ] apagar rascunho antigo\n"]
        func readNote(_ ref: String) -> (path: String, text: String)? {
            let p = ref.hasSuffix(".md") ? ref : ref + ".md"
            return notes[p].map { (p, $0) }
        }
        func applyEdits(path: String, _ edits: [TextEdit]) throws { notes[path] = TextEdit.apply(edits, to: notes[path] ?? "") }
        func createNote(path: String, text: String) throws -> String { path }
        func notePaths() -> [String] { Array(notes.keys) }
        func search(_ query: String, limit: Int) -> [(path: String, title: String, snippet: String)] { [] }
    }


    func mode(_ t: LumiTheme) -> String { t.tokens.isDark ? "dark" : "light" }

    func ink(_ v: NSView) -> Double {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return 0 }
        v.cacheDisplay(in: v.bounds, to: rep)
        let bg = rep.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB)
        var ink = 0, total = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                total += 1
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let bg else { continue }
                if abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent) > 0.2 { ink += 1 }
            }
        }
        return Double(ink) / Double(max(total, 1))
    }

    func shot<V: View>(_ view: V, _ theme: LumiTheme, _ size: NSSize, _ name: String) throws {
        let h = StructuredRenderTests.host(view.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.tokens.background), theme: theme, size: size)
        StructuredRenderTests.settle(h, 0.15)
        try StructuredRenderTests.png(h, name)
        #expect(ink(h) > 0.02)
    }

    @Test("ga menu", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func menu(theme: LumiTheme) throws {
        try shot(AIActionMenu(providerLabel: "Apple Intelligence (neste Mac)", selectionChars: 214) { _ in },
                 theme, NSSize(width: 380, height: 420), "mac-ai-ga-menu-\(mode(theme))")
    }

    @Test("suggestion: inline diff with a focused and a rejected hunk", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func suggestion(theme: LumiTheme) async throws {
        let original = "O lumi guarda as notas em markdown, e cada livro pode ser local ou ligado a um servidor proprio."
        let p = ScriptedAIProvider { _, _ in
            [.text("O lumi guarda as notas em Markdown; cada livro pode ser local ou ligado a um servidor próprio.")]
        }
        let s = AISuggestion(action: .corrigir, range: NSRange(location: 0, length: (original as NSString).length),
                             original: original, provider: p)
        s.start()
        await s.wait()
        #expect(s.hunks.count >= 2)
        s.rejectFocused()
        try shot(AISuggestionCard(suggestion: s, providerLabel: "Apple · neste Mac", onAccept: {}, onReject: {}),
                 theme, NSSize(width: 580, height: 300), "mac-ai-suggestion-diff-\(mode(theme))")
        // And a streaming summary.
        let slow = ScriptedAIProvider { _, _ in [.text("Resumo: o lumi guarda notas em markdown ")] }
        let r = AISuggestion(action: .resumir, range: NSRange(location: 0, length: 10), original: original, provider: slow)
        r.start()
        await r.wait()
        try shot(AISuggestionCard(suggestion: r, providerLabel: "Apple · neste Mac", onAccept: {}, onReject: {}),
                 theme, NSSize(width: 580, height: 220), "mac-ai-suggestion-summary-\(mode(theme))")
    }

    @Test("panel: tool calls and a pending approval", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func panel(theme: LumiTheme) async throws {
        let book = Book()
        let approval = AIInlineApproval(armDelay: 0)
        let exec = LocalPlannerExecutor(host: book) { wait in await approval.ask(wait) }
        let text = book.notes["sprint.md"]!
        let addr = OpsLive.taskAddress(text, markerOffset: (text as NSString).range(of: "- [ ] apagar").location + 2)
        let del = #"{"note":"sprint","task":"# + JSONText.stringify(addr ?? .emptyObj(), indent: "").str + "}"
        let p = ScriptedAIProvider(kind: .anthropic, contextTokens: 200_000) { _, n in
            switch n {
            case 0: return [.text("Vou ler o sprint."), .toolUse(AIToolUse(id: "a", name: "lumi_read_note", input: #"{"note":"sprint"}"#)), .end(.toolUse)]
            case 1: return [.text("A tarefa “apagar rascunho antigo” já não faz sentido; vou removê-la."),
                            .toolUse(AIToolUse(id: "b", name: "lumi_task_delete", input: del)), .end(.toolUse)]
            default: return [.text("Feito.")]
            }
        }
        let c = AIConversation(provider: p, executor: exec, book: AIBookContext(id: "b", kind: .local), bookName: "Trabalho",
                               access: .write, scope: .note(path: "sprint.md", title: "Sprint 12"))
        c.send("limpe as tarefas que não fazem mais sentido")
        for _ in 0..<300 where approval.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(approval.pending != nil)
        var draft = ""
        try shot(AIConversationPanel(conversation: c, approval: approval, providerLabel: "Chave própria (Anthropic)",
                                     draft: Binding(get: { draft }, set: { draft = $0 }), onSend: {}, onClose: {}),
                 theme, NSSize(width: 440, height: 640), "mac-ai-panel-\(mode(theme))")
        approval.deny()
        await c.wait()
    }

    @Test("Preferences → IA", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func settings(theme: LumiTheme) throws {
        var s = AIInAppSettings()
        s.enabled = true
        s.helperTitleTags = true
        let view = AIInAppSettingsView(settings: Binding(get: { s }, set: { s = $0 }),
                                       availability: [.apple: .available, .ollama: .unavailable("O Ollama não respondeu em http://127.0.0.1:11434/. Abra o Ollama e tente de novo.")],
                                       appleOffered: true, anthropicKeyMasked: nil, onSaveKey: { _ in nil }, onClearKey: {}, onRefresh: {})
        try shot(ScrollView { view }, theme, NSSize(width: 640, height: 760), "mac-ai-settings-\(mode(theme))")
        try shot(AIConsentPrompt(provider: .apple, bookName: "Trabalho") { _ in }, theme, NSSize(width: 480, height: 260),
                 "mac-ai-consent-\(mode(theme))")
    }
}
#endif
