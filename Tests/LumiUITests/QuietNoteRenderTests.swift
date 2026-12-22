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

    static func unsent(_ root: URL, _ me: AccountKey, _ vault: UUID, _ rows: [(UnsentOp.Kind, String, String, String?)]) throws -> UnsentCenter {
        let center = UnsentCenter(store: UnsentStore(root: root))
        for (kind, text, note, refused) in rows {
            var op = UnsentOp(kind: kind, account: me, vaultID: vault, note: note, path: note, op: "x", args: .obj([:]), text: text)
            op.refused = refused
            try center.add(op)
        }
        return center
    }

    @Test("the list of unsent texts: refused first, a copy to export, an offline note, another account's count", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func unsentList(theme: LumiTheme) throws {
        try L10n.$override.withValue(.ptBR) {
            let me = AccountKey(serverURL: "https://notes.example", username: "vinizap"), other = AccountKey(serverURL: "https://notes.example", username: "bia"), vault = UUID()
            let book = Book(id: "b", name: "Projeto", kind: .bound, serverURL: me.serverURL, account: "vinizap", vaultID: vault.uuidString.lowercased(), path: nil, sort: 1, addedAt: Date(), lastOpenedAt: nil)
            func op(_ kind: UnsentOp.Kind, _ who: AccountKey, _ text: String, _ path: String?) -> UnsentOp {
                UnsentOp(kind: kind, account: who, vaultID: vault, note: "n", path: path, op: "x", args: .emptyObj(), text: text)
            }
            var bad = op(.issue, me, "Nova tela >LUMI-0", nil), slow = op(.comment, me, "Escrito sem conexão, vai quando o servidor voltar.", "Issues/LUMI-222.md")
            bad.refused = "A issue LUMI-0 não existe."
            slow.trouble = UnsentOp.Trouble(since: Date(), reason: "O servidor teve um problema.")
            let copy = RecoveredNote(key: ReplicaKey(account: me, vaultID: vault, noteID: "a"), title: "Ata de reunião", path: "Ata.md", text: "Decidimos adiar a entrega para quinta.", reason: .noteDeleted, uploadable: false)
            let note = ReplicaSummary(key: ReplicaKey(account: me, vaultID: vault, noteID: "r"), meta: ReplicaMeta(key: ReplicaKey(account: me, vaultID: vault, noteID: "r"), title: "Rascunho do roteiro", dirty: true), byteSize: 1)
            let m = UnsentListModel(actions: .init(retry: { _ in }, discard: { _ in }, export: { _ in }, open: { _ in }, erase: { _ in }, exportAll: { _ in }, close: {}))
            // written by a newer lumi
            let store = ReplicaStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("lumi-unread-render-\(UUID().uuidString)"))
            defer { try? FileManager.default.removeItem(at: store.root) }
            var newer = ReplicaMeta(key: ReplicaKey(account: me, vaultID: vault, noteID: "novo"), dirty: true)
            newer.version = 9
            try store.save(newer, state: Data([1]))
            m.show(UnsentList(ops: [slow, bad, op(.comment, other, "não mostrar", nil)], copies: [copy], notes: [note], draftsOnDisk: 1, unread: store.strangers(account: me), signedIn: [me], books: [book]))
            #expect(m.ids.count == 6)
            for (name, width, confirm) in [("wide", 1000.0, false), ("narrow", 380.0, true)] {
                if confirm { m.askDiscard(m.ids[0]) }
                let h = StructuredRenderTests.host(UnsentListView(model: m), theme: theme, size: NSSize(width: width, height: 560))
                StructuredRenderTests.settle(h)
                try StructuredRenderTests.png(h, "unsent-list-\(name)-\(theme.tokens.isDark ? "dark" : "light")")
                if confirm {
                    for (ask, tag) in [(m.askExport, "export"), (m.askDiscard, "erase")] {
                        ask(m.ids.last)
                        let h = StructuredRenderTests.host(UnsentListView(model: m), theme: theme, size: NSSize(width: width, height: 560))
                        StructuredRenderTests.settle(h)
                        try StructuredRenderTests.png(h, "unsent-list-\(tag)-\(theme.tokens.isDark ? "dark" : "light")")
                    }
                }
            }
        }
    }

    @Test("texts not sent yet: waiting, refused with its reason, refused on another note; captured issues", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func unsentTexts(theme: LumiTheme) async throws {
        try await L10n.$override.withValue(.ptBR) { @MainActor in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-unsent-render-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let me = AccountKey(serverURL: "https://notes.example", username: "vinizap"), vault = UUID(), path = "Issues/LUMI-222.md"
            let tag = theme.tokens.isDark ? "dark" : "light"
            let center = try Self.unsent(root, me, vault, [
                (.comment, "Escrito sem conexão, vai quando o servidor voltar.", path, nil),
                (.comment, "Um comentário que o servidor não aceitou.", path, "Você não tem permissão para comentar nesta nota."),
                (.comment, "Outro, da nota vizinha.", "Issues/LUMI-9 Exportar.md", "Esta nota não existe mais."),
                (.issue, "Exportar o relatório em CSV !alta", "", nil),
                (.issue, "Nova tela >LUMI-0", "", "A issue LUMI-0 não existe."),
            ])
            let c = NoteConversation(store: nil)
            c.unsent = center
            c.bind(path: path, key: NoteStateKey(account: me, vault: vault, note: path))
            c.update(text: Self.text)
            c.canComment = true
            c.me = "vinizap"
            #expect(c.conv.pending == 1 && c.conv.refused == 1)
            for (name, width) in [("wide", 1100.0), ("narrow", 340.0)] {
                for open in [false, true] {
                    if open { c.open() } else { c.close() }
                    let h = StructuredRenderTests.host(Self.note(c).background(theme.tokens.background), theme: theme, size: NSSize(width: width, height: 760))
                    let win = NSWindow(contentRect: NSRect(origin: .zero, size: h.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
                    win.isReleasedWhenClosed = false
                    win.contentView = h
                    defer { win.contentView = nil }
                    try await Task.sleep(for: .milliseconds(300))
                    StructuredRenderTests.settle(h)
                    StructuredRenderTests.settle(h)
                    try StructuredRenderTests.png(h, "unsent-\(name)-\(open ? "sheet" : "line")-\(tag)")
                }
            }
            let vm = try await P2ProjectRenderTests.model(scope: "Projetos/Visão geral.md")
            vm.unsent = center
            vm.unsentScope = (me, vault)
            let p = P2ProjectRenderTests.host(vm, theme: theme)
            P2ProjectRenderTests.settle(p)
            try P2ProjectRenderTests.png(p, "unsent-project-\(tag)")
        }
    }
}
#endif
