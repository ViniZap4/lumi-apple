import Foundation
import Testing
@testable import LumiKit

/// The quiet note's conversation model (SPEC-QUADRO-VIVO §10.5) and its
/// device state (decision D4): rows, keys, the composer, the draft and
/// read marker per device, wiped with the replicas.
@MainActor
@Suite("The quiet note: conversation sheet and device state")
struct NoteConversationTests {
    static let text = """
    ---
    lumi: issue
    ---
    Corpo.

    ## Comentários

    > [!comment] @ana · 2026-12-07 21:02 ^c1
    > Primeira conversa.

    > [!comment] @vinizap · 2026-12-08 10:10 ^c2
    > Segunda, mais recente.

    > [!comment] @ana · 2026-12-08 10:30 · re ^c2 ^c3
    > Resposta.

    > [!comment]- @bia · 2026-12-01 09:00 ^c4
    > Antiga e resolvida.
    """

    static func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lumi-notestate-\(UUID().uuidString)", isDirectory: true)
    }

    static func model(_ root: URL, key: NoteStateKey? = nil) -> NoteConversation {
        let c = NoteConversation(store: NoteStateStore(root: root))
        c.bind(path: "Issues/LUMI-1.md", key: key)
        c.update(text: text)
        c.canComment = true
        c.me = "vinizap"
        return c
    }

    @Test("rows: open threads by newest activity, then the resolved row; l shows them")
    func rows() throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        let resolved = c.threads.filter(\.resolved).count
        let open = c.threads.count - resolved
        #expect(open == 2)
        #expect(c.rows.first == .thread("c2"))
        #expect(c.rows.last == .resolved(resolved))
        #expect(c.conv.show && c.conv.open == 2)
        c.open()
        c.handle("G")
        c.handle("l")
        #expect(c.showResolved && c.rows.count == 3 + resolved)
    }

    @Test("keys: j / Enter open a thread, h comes back, Esc closes; unknown keys pass")
    func keys() {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        var closed = 0
        c.onClose = { closed += 1 }
        #expect(!c.handle("j"))   // closed: nothing is the sheet's
        c.open()
        #expect(c.handle("j") && c.cursor == 1)
        #expect(c.handle("k") && c.cursor == 0)
        #expect(c.handle("<CR>") && c.level == .thread("c2"))
        #expect(c.handle("j") && c.level == .thread("c1"))
        #expect(c.handle("h") && c.level == .list)
        #expect(!c.handle("z"))
        // f / ? without a shell hook fall through to the shell's own
        #expect(!c.handle("f"))
        var shell: [String] = []
        c.onShell = { shell.append($0) }
        #expect(c.handle("?") && shell == ["help.open"])
        #expect(c.handle("<Esc>") && !c.isOpen && closed == 1)
    }

    @Test("C opens the composer; an empty send shakes; a send runs comment.reply / comment.add")
    func send() async throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        var ops: [(String, [String])] = []
        c.run = { _, op, args in ops.append((op, args.map(\.0))); return "tok" }
        c.open()
        c.handle("<CR>")
        c.handle("r")
        #expect(c.composing && c.replyTo == "c2")
        // the composer's keys are text but send and Esc
        var keys = ConvKeys()
        #expect(keys.feed("x", composer: true) == nil)
        let shake = c.shake
        c.send()
        #expect(c.shake == shake + 1 && ops.isEmpty)
        c.draft = "Tudo certo."
        c.handle("<D-CR>")
        for _ in 0..<100 where ops.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(ops.first?.0 == "comment.reply" && ops.first?.1 == ["body", "re"])
        #expect(c.draft.isEmpty && !c.composing && c.level == .thread("c2"))
        c.beginCompose(reply: nil)
        c.draft = "Nova."
        c.send()
        for _ in 0..<100 where ops.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(ops.last?.0 == "comment.add" && c.fresh == "c5")
    }

    @Test("read only: C flashes instead of opening the composer")
    func readOnly() {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        c.canComment = false
        var flashes = 0
        c.onFlash = { _, warn in if warn { flashes += 1 } }
        c.open(compose: true)
        #expect(!c.composing && flashes == 1)
    }

    @Test("the draft and the read marker stay per device and note; the replicas' purge wipes them (D4)")
    func deviceState() throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let account = AccountKey(serverURL: "https://lumi.example", username: "vinizap")
        let vault = UUID()
        let key = NoteStateKey(account: account, vault: vault, note: "Issues/LUMI-1.md")
        let c = Self.model(root, key: key)
        #expect(!c.conv.unread)   // never opened here: no marker, no dot
        c.open(compose: true)
        c.draft = "Rascunho"
        c.leaveComposer()
        #expect(!c.conv.unread)
        #expect(c.conv.draft)
        // another model on the same device reads it back
        let again = Self.model(root, key: key)
        #expect(again.draft == "Rascunho" && again.seen != nil)
        // a local book keeps its own file
        let local = NoteStateKey(account: nil, book: "/tmp/livro", note: "a.md")
        NoteStateStore(root: root).save(local, NoteDeviceState(draft: "x"))
        #expect(NoteStateStore(root: root).load(local).draft == "x")
        // the LGPD wipe of the book's replicas takes the note state with it
        ReplicaStore(root: root).purge(account: account, vaultID: vault, reason: .accessRevoked) { _ in nil }
        #expect(NoteStateStore(root: root).load(key) == NoteDeviceState())
        // an empty state leaves no file
        NoteStateStore(root: root).save(local, NoteDeviceState())
        #expect(!FileManager.default.fileExists(atPath: NoteStateStore(root: root).url(local).path))
    }

    @Test("@ lists the members by the typed prefix; Tab accepts")
    func mentions() {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        c.members = ["ana", "bia", "vinizap"]
        c.open(compose: true)
        c.draft = "Oi @"
        #expect(c.mentions == ["ana", "bia", "vinizap"])
        c.draft = "Oi @bi"
        #expect(c.mentions.first == "bia")
        c.acceptMention()
        #expect(c.draft == "Oi @bia ")
        #expect(c.mentions.isEmpty)
    }

    @Test("Reading hides the section wherever it sits; task and table indices map back to the note")
    func reading() {
        let r = NoteLine.reading(Self.text)
        #expect(!r.text.contains("[!comment]") && r.text.contains("Corpo.") && r.hides)
        let middle = "- [ ] a\n## Comentários\n- [ ] dentro\n\n| x |\n|---|\n| 1 |\n\n# Depois\n- [ ] b\n\n| y |\n|---|\n| 2 |"
        let m = NoteLine.reading(middle)
        #expect(m.text == "- [ ] a\n# Depois\n- [ ] b\n\n| y |\n|---|\n| 2 |")
        // the section's task is skipped, and a twin in it is counted
        let drawn = MarkdownParser.parse(m.text).tasks
        #expect(drawn.compactMap { m.task($0) } == [DrawnTask(line: "- [ ] a"), DrawnTask(line: "- [ ] b")])
        let twin = NoteLine.reading("## Comentários\n- [ ] b\n\n# Depois\n- [ ] b\n")
        #expect(MarkdownParser.parse(twin.text).tasks.map { twin.task($0) } == [DrawnTask(line: "- [ ] b", nth: 1, copies: 2)])
        #expect(twin.task(DrawnTask(line: "- [ ] c")) == nil)
        #expect(m.table(TableRequest(anchor: .ordinal(0), op: .align(column: 0, .left))).anchor == .ordinal(1))
        let shownOffset = (m.text as NSString).range(of: "| y |").location
        let noteOffset = (middle as NSString).range(of: "| y |").location
        #expect(m.table(TableRequest(anchor: .offset(shownOffset), op: .align(column: 0, .left))).anchor == .offset(noteOffset))
        // fences never open a section; the book's own heading does
        #expect(NoteLine.commentSection("```\n## Comentários\n```\nfim".components(separatedBy: "\n")) == nil)
        #expect(NoteLine.commentSection(["# Notas", "## Discussão", "x"], heading: "Discussão") == 1..<3)
        #expect(NoteLine.commentSection(["## Discussão"]) == nil)
        #expect(P2BodyEdit.editable("Corpo\n\n## Discussão\n", comments: [], heading: "Discussão") == "Corpo")
    }

    @Test("the wipe forgets memory first: a later flush writes nothing back (B1)")
    func wipeThenFlush() throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let account = AccountKey(serverURL: "https://lumi.example", username: "vinizap")
        let vault = UUID()
        let key = NoteStateKey(account: account, vault: vault, note: "Issues/LUMI-1.md")
        let store = NoteStateStore(root: root)
        let c = Self.model(root, key: key)
        c.open(compose: true)
        c.draft = "Rascunho"
        c.flush()
        #expect(FileManager.default.fileExists(atPath: store.url(key).path))
        c.forget()
        store.wipe(account: account, vault: vault)
        c.draft = "depois"
        c.flush()
        c.open()
        #expect(!FileManager.default.fileExists(atPath: store.url(key).path))
        #expect(c.key == nil)   // memory may mark read; nothing reaches the disk
    }

    @Test("note state has its own root; sign-out (account), a book and a local folder wipe theirs (B2)")
    func ownRoot() throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        #expect(NoteStateStore.shared.root.lastPathComponent == "notestate")
        #expect(NoteStateStore.shared.root.deletingLastPathComponent() == ReplicaStore.defaultRoot().deletingLastPathComponent())
        let store = NoteStateStore(root: root)
        let a = AccountKey(serverURL: "https://lumi.example", username: "vinizap")
        let v1 = UUID(), v2 = UUID()
        let k1 = NoteStateKey(account: a, vault: v1, note: "a.md"), k2 = NoteStateKey(account: a, vault: v2, note: "b.md")
        let local = NoteStateKey(account: nil, book: "/tmp/livro", note: "c.md")
        for k in [k1, k2, local] { store.save(k, NoteDeviceState(draft: "x")) }
        store.wipe(account: a, vault: v1)   // vault.revoked
        #expect(store.load(k1) == NoteDeviceState() && store.load(k2).draft == "x")
        store.wipe(account: a)              // sign-out / session.ended / removal
        #expect(store.load(k2) == NoteDeviceState())
        store.wipe(localBook: "/tmp/livro") // a local book unregistered
        #expect(store.load(local) == NoteDeviceState())
    }

    @Test("with the sheet open the shell's strokes become its tokens; the composer keeps them (B3)")
    func keyRouting() {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        #expect(!c.wantsKeys)
        c.open()
        #expect(c.wantsKeys)
        #expect(ConvKeys.token(KeyStroke("j")) == "j")
        #expect(ConvKeys.token(.key(.enter)) == "<CR>")
        #expect(ConvKeys.token(KeyStroke(nil, special: .enter, command: true)) == "<D-CR>")
        #expect(ConvKeys.token(.key(.escape)) == "<Esc>")
        #expect(ConvKeys.token(KeyStroke(" ")) == "<Space>")
        #expect(ConvKeys.token(KeyStroke("c", command: true)) == nil)
        #expect(c.handle(ConvKeys.token(KeyStroke("j"))!) && c.cursor == 1)
        c.beginCompose(reply: nil)
        #expect(!c.wantsKeys)   // typing goes to the composer's field
    }

    @Test("a failed send keeps the draft; a broken chord is replayed")
    func failureAndReplay() async throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let c = Self.model(root)
        var flashes: [Bool] = []
        c.onFlash = { _, warn in flashes.append(warn) }
        c.run = { _, _, _ in throw ProjectError("offline") }
        c.open(compose: true)
        c.draft = "Não perca isto"
        c.send()
        for _ in 0..<100 where flashes.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(flashes == [true] && c.draft == "Não perca isto")
        c.leaveComposer()
        var replayed: [[String]] = []
        c.onReplay = { replayed.append($0) }
        #expect(c.handle("<Space>") && c.handle("v"))
        #expect(c.handle("p"))
        #expect(replayed == [["<Space>", "v", "p"]] && c.isOpen)
    }

    @Test("the first visit sets the read baseline; a later comment by someone else lights the dot")
    func baseline() throws {
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeAll(root) }
        let key = NoteStateKey(account: nil, book: "/tmp/b", note: "n.md")
        let c = Self.model(root, key: key)
        let seen = try #require(c.seen)
        #expect(NoteStateStore(root: root).load(key).seen == seen && !c.conv.unread)
        c.update(text: Self.text + "\n\n> [!comment] @ana · 2999-01-01 10:00 ^c9\n> Nova.")
        #expect(c.conv.unread)
    }

    @Test("comment.list's verified: false marks the comment")
    func ledger() {
        let r = JV.obj(pairs: [(GS("threads"), .arr([JV.obj(pairs: [(GS("root"), .str("c1")), (GS("comments"), .arr([
            JV.obj(pairs: [(GS("id"), .str("c1")), (GS("verified"), JV.bool(true))]),
            JV.obj(pairs: [(GS("id"), .str("c2")), (GS("verified"), JV.bool(false))]),
            JV.obj(pairs: [(GS("id"), .str("c3"))]),
        ]))])]))])
        #expect(NoteConversation.unverifiedIDs(r) == ["c2"])
    }
}

private extension FileManager {
    func removeAll(_ url: URL) throws { if fileExists(atPath: url.path) { try removeItem(at: url) } }
}
