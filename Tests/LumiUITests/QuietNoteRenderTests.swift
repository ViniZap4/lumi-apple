#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The quiet note as a whole note (SPEC-QUADRO-VIVO §10.5, §11.1): the
/// properties line under the title, the body without its comments, the
/// conversation line at the column's foot and the sheet over it. The
/// pieces the app's pane composes, offscreen; PNGs in `LUMI_RENDER_DIR`.
@Suite("The quiet note: whole note (offscreen)", .serialized)
@MainActor
struct QuietNoteRenderTests {
    static let text = PanelTimelineRenderTests.issueText

    static func note(_ c: NoteConversation) -> some View {
        let meta = Ops.readFrontmatter(GS(text)) ?? JV(kind: .null)
        let props = ["status", "priority", "assignee", "projects", "type"].map { NoteLine.Prop($0, meta[GS($0)]) }
        let line = NoteLine.compose(NoteLine.Input(today: "2026-12-08", props: props, tasks: NoteLine.Tasks(total: 2, done: 1)))
        return VStack(alignment: .leading, spacing: 0) {
            PropLineView(line: line, today: "2026-12-08", status: { ($0 == "doing" ? "Fazendo" : $0, "warning") }) { _ in }
                .padding(.horizontal, 28).padding(.top, 10)
                .frame(maxWidth: 816, alignment: .leading).frame(maxWidth: .infinity)
            MarkdownReader(title: "Teste do painel da issue", text: NoteLine.reading(ProjectText.stripFrontmatter(text)).text)
        }
        .modifier(ConversationColumn(conversation: c, measure: 760, tapLine: {}))
    }

    @Test("the whole note: line, body, conversation line; the sheet open", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func whole(theme: LumiTheme) async throws {
        // pt-BR copy, whatever other suites bind meanwhile (L10n is task-local)
        try await L10n.$override.withValue(.ptBR) { @MainActor in
            let tag = theme.tokens.isDark ? "dark" : "light"
            let c = NoteConversation(store: nil)
            c.bind(path: "Issues/LUMI-222.md", key: nil)
            c.update(text: Self.text)
            c.canComment = true
            c.me = "vinizap"
            c.unverified = ["c3"]   // comment.list: verified false (§10.5)
            #expect(c.conv.open == 1 && c.conv.resolved == 1)
            let h = StructuredRenderTests.host(Self.note(c).background(theme.tokens.background), theme: theme, size: NSSize(width: 1100, height: 820))
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: h.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = h
            defer { win.contentView = nil }
            @MainActor func shot(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(300))
                StructuredRenderTests.settle(h)
                StructuredRenderTests.settle(h)
                try StructuredRenderTests.png(h, name + "-\(tag)")
            }
            try await shot("quiet-note")
            c.open()
            try await shot("quiet-note-sheet")
            c.handle("<CR>")
            try await shot("quiet-note-thread")
            c.close()
            // a narrow column: the sheet takes all of it
            let n = StructuredRenderTests.host(Self.note(c).background(theme.tokens.background), theme: theme, size: NSSize(width: 340, height: 700))
            win.contentView = n
            c.open()
            try await Task.sleep(for: .milliseconds(300))
            StructuredRenderTests.settle(n)
            StructuredRenderTests.settle(n)
            try StructuredRenderTests.png(n, "quiet-note-narrow-sheet-\(tag)")
        }
    }
}
#endif
