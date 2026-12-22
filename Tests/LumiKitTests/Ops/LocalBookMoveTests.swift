import Foundation
import Testing
@testable import LumiKit

/// Renames and moves in a local book, on disk and with notes open.
@Suite("Moves in a local book")
@MainActor
struct LocalBookMoveTests {
    let fm = FileManager.default
    let root: URL
    let docs = Open()

    /// The open notes, as the windows give them.
    @MainActor final class Open {
        var all: [EditorState] = []
        var reloaded: [String] = []
    }

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("lumi-move-\(UUID().uuidString)")
        for (p, t) in ["Início.md": "[p](Notas/Plano.md)\n", "Notas/Plano.md": Self.plano, "Notas/Ata.md": "[p](Plano.md)\n", "Outra.md": "nada\n"] { try put(p, t) }
    }

    static let plano = "---\nid: plano\ntitle: Plano\nx: 1\n---\n[i](../Início.md)\n"

    func url(_ p: String) -> URL { root.appendingPathComponent(p) }
    func put(_ p: String, _ t: String) throws {
        try fm.createDirectory(at: url(p).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(t.utf8).write(to: url(p))
    }
    func text(_ p: String) -> String? { (try? Data(contentsOf: url(p))).map { String(decoding: $0, as: UTF8.self) } }
    func names(_ p: String = "") throws -> [String] { try fm.contentsOfDirectory(atPath: url(p).path).sorted() }
    /// Everything in the book, by path.
    func snapshot() -> [String: String] {
        var out: [String: String] = [:]
        for case let p as String in fm.enumerator(atPath: root.path)! { out[p] = text(p) ?? "/" }
        return out
    }

    var mover: LocalBookMove {
        LocalBookMove(root: root, docs: { [docs] in docs.all }, willReload: { [docs] d, t in docs.reloaded.append(t) })
    }

    func open(_ p: String) -> EditorState {
        let d = EditorState()
        d.load(noteID: p, at: url(p), vaultRoot: root)
        docs.all += [d, d] // two windows give the same one
        return d
    }

    /// Another program writes the note after it was opened.
    func outside(_ p: String, _ t: String) throws {
        try put(p, t)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url(p).path)
    }

    @Test("M3: a folder rename with a note open that has frontmatter: its links follow, its buffer and its file agree, one undo")
    func folderOpenNote() async throws {
        defer { try? fm.removeItem(at: root) }
        let before = snapshot(), d = open("Notas/Plano.md")
        let m = try await mover.moveFolder("Notas", to: "Arquivo/2026/Notas")
        #expect(m.missed.isEmpty && m.links == 2 && text("Início.md") == "[p](Arquivo/2026/Notas/Plano.md)\n")
        #expect(text("Arquivo/2026/Notas/Plano.md") == Self.plano.replacingOccurrences(of: "../", with: "../../../"))
        #expect(d.currentText == "[i](../../../Início.md)\n" && !d.isDirty && docs.reloaded == [d.currentText])
        // what is typed next goes to the file where it is now
        d.currentText += "mais\n"
        d.save()
        #expect(text("Arquivo/2026/Notas/Plano.md")?.hasSuffix("Início.md)\nmais\n") == true && !fm.fileExists(atPath: url("Notas").path))
        #expect(try undo(m) == ["Notas/Plano.md"], "a text written since is left, and named")
        #expect(text("Início.md") == before["Início.md"] && text("Notas/Plano.md")?.hasSuffix("mais\n") == true)
        #expect(!fm.fileExists(atPath: url("Arquivo").path), "the folders made for it go")
    }

    @Test("M3: a rename sets the title in the open note's own frontmatter; the next save keeps it; undo gives every byte back")
    func titleOpenNote() throws {
        defer { try? fm.removeItem(at: root) }
        let before = snapshot(), d = open("Notas/Plano.md")
        let m = try mover.moveNote("Notas/Plano.md", to: "Notas/novo.md", title: #"Novo: "a" \b"#)
        #expect(text("Notas/novo.md")?.contains("title: \"Novo: \\\"a\\\" \\\\b\"\nx: 1\n") == true)
        #expect(d.frontmatter.title == #"Novo: "a" \b"# && !d.isDirty)
#expect(m.links == 2, "the title is not a link, nor is an accent the disk spells in two")
        #expect(Data(text("Notas/novo.md")!.utf8).suffix(20) == Data(Self.plano.utf8).suffix(20))
        _ = try undo(m)
        #expect(snapshot() == before && d.frontmatter.title == "Plano")
        d.currentText += "x"
        d.save()
        #expect(text("Notas/Plano.md")?.contains("title: Plano\n") == true)
        // the same file name: only the title changes
        let t = try mover.moveNote("Notas/Plano.md", to: "Notas/Plano.md", title: "true")
        #expect(d.frontmatter.title == "true" && text("Notas/Plano.md")?.contains("title: \"true\"") == true)
        d.currentText += "y"
        d.save()
        #expect(text("Notas/Plano.md")?.contains("title: \"true\"") == true && t.notes.count == 1)
    }

    @Test("S: a note inside that cannot be saved stops the move, and is named; nothing changes")
    func busy() async throws {
        defer { try? fm.removeItem(at: root) }
        let d = open("Notas/Plano.md")
        d.currentText = "meu texto"
        try outside("Notas/Plano.md", "de fora\n")
        let before = snapshot()
        await #expect(throws: LocalBookMove.Failure.busy(["Notas/Plano.md"])) { try await mover.moveFolder("Notas", to: "N") }
        #expect(throws: LocalBookMove.Failure.busy(["Notas/Plano.md"])) { try mover.moveNote("Notas/Plano.md", to: "N.md") }
        #expect(snapshot() == before && d.currentText == "meu texto" && d.status == .conflict)
        // in conflict with nothing typed is the same
        d.currentText = d.originalText
        await #expect(throws: LocalBookMove.Failure.busy(["Notas/Plano.md"])) { try await mover.moveFolder("Notas", to: "N") }
        #expect(LocalBookMove.Failure.busy(["Notas/Plano.md"]).localizedDescription.contains("Plano"))
    }

    @Test("S: unsaved text that can be saved is, before the plan; one outside in conflict keeps its text and is named")
    func savedFirst() async throws {
        defer { try? fm.removeItem(at: root) }
        let inside = open("Notas/Ata.md"), out = open("Início.md")
        inside.currentText = "[p](Plano.md) [o](../Outra.md)\n"
        out.currentText = "meu"
        try outside("Início.md", "[p](Notas/Plano.md) x\n")
        let m = try await mover.moveFolder("Notas", to: "A/N")
        #expect(text("A/N/Ata.md")?.hasSuffix("[p](Plano.md) [o](../../Outra.md)\n") == true)
        #expect(m.missed == ["Início.md"] && out.currentText == "meu" && text("Início.md") == "[p](Notas/Plano.md) x\n")
    }

    @Test("S: text typed while the plan is made is saved and planned again")
    func typedMeanwhile() async throws {
        defer { try? fm.removeItem(at: root) }
        let d = open("Notas/Ata.md")
        var asked = 0
        _ = try await mover.moveFolder("Notas", to: "A/N") {
            asked += 1
            if asked == 1 { d.currentText = "[o](../Outra.md)\n" }
            return true
        }
        #expect(asked == 2 && d.currentText == "[o](../../Outra.md)\n" && text("A/N/Ata.md")?.hasSuffix(d.currentText) == true)
        await #expect(throws: LocalBookMove.Failure.left) { try await mover.moveFolder("A/N", to: "B") { false } }
        #expect(text("A/N/Ata.md") != nil)
    }

    @Test("L2, L3: a place that is taken is found before anything is written: hidden and empty folders, files, a link to nowhere")
    func taken() async throws {
        defer { try? fm.removeItem(at: root) }
        for d in ["Vazia", "SóOculto/.git"] { try fm.createDirectory(at: url(d), withIntermediateDirectories: true) }
        try fm.createSymbolicLink(atPath: url("Link").path, withDestinationPath: "nada")
        let before = snapshot()
        for to in ["Vazia", "SóOculto", "Outra.md", "Link"] {
            await #expect(throws: LocalBookMove.Failure.exists(to)) { try await mover.moveFolder("Notas", to: to) }
        }
        #expect(throws: LocalBookMove.Failure.exists("Outra.md")) { try mover.moveNote("Notas/Plano.md", to: "Outra.md") }
        #expect(throws: LocalBookMove.Failure.missing) { try mover.moveNote("Nada.md", to: "N.md") }
        for to in ["Notas/x", "Notas/x/y"] { await #expect(throws: LocalBookMove.Failure.intoItself) { try await mover.moveFolder("Notas", to: to) } }
        #expect(snapshot() == before)
    }

    @Test("L4: nothing hidden and nothing outside the book, on either side, through a link too", arguments: [
        ".lumi", ".git/x", "a/.b", "../fora", "a/../b", "", "a//b", "Fora/x", "Escondida/x", "Outra.md/x", "~x", "Nenhum/x",
    ])
    func contained(_ to: String) async throws {
        defer { try? fm.removeItem(at: root) }
        let away = fm.temporaryDirectory.appendingPathComponent("lumi-away-\(UUID().uuidString)")
        try fm.createDirectory(at: away.appendingPathComponent("n"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: away) }
        try fm.createDirectory(at: url(".lumi"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url("Fora"), withDestinationURL: away)
        try fm.createSymbolicLink(at: url("Escondida"), withDestinationURL: url(".lumi"))
        try fm.createSymbolicLink(atPath: url("Nenhum").path, withDestinationPath: "nada")
        let before = snapshot()
        await #expect(throws: LocalBookMove.Failure.invalidPath) { try await mover.moveFolder("Notas", to: to) }
        for from in [".lumi", "Fora/n", "../x"] { await #expect(throws: LocalBookMove.Failure.invalidPath) { try await mover.moveFolder(from, to: "Z") } }
        #expect(snapshot() == before)
    }

    @Test("L3: only the case of a name changes: folder and note, and back")
    func caseOnly() async throws {
        defer { try? fm.removeItem(at: root) }
        let before = snapshot(), d = open("Notas/Plano.md")
        let m = try await mover.moveFolder("Notas", to: "notas")
        #expect(try names() == ["Início.md", "Outra.md", "notas"] && m.missed.isEmpty)
        let n = try mover.moveNote("notas/Plano.md", to: "notas/plano.md", title: "plano")
        #expect(try names("notas") == ["Ata.md", "plano.md"])
        d.currentText += "x"
        d.save()
        #expect(try names("notas") == ["Ata.md", "plano.md"] && text("notas/plano.md")?.hasSuffix("x") == true)
        d.currentText.removeLast()
        try put("notas/plano.md", n.notes.first { $0.path == "notas/plano.md" }!.after)
        d.adoptDisk(vaultRoot: root)
        #expect(try undo(n) == [])
        #expect(try undo(m) == [])
        #expect(snapshot() == before)
    }

    @Test("L1: a note that changed since the plan is not counted and is named; the move itself is made")
    func counted() async throws {
        defer { try? fm.removeItem(at: root) }
        try fm.setAttributes([.immutable: true], ofItemAtPath: url("Início.md").path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: url("Início.md").path) }
        let m = try mover.moveNote("Notas/Plano.md", to: "Plano.md")
        #expect(m.missed == ["Início.md"] && m.links == 2 && text("Plano.md")?.hasSuffix("[i](Início.md)\n") == true)
    }

    @Test("L6: a rename with no links can be undone; a note too large to read is counted, and the one renamed is always read")
    func large() async throws {
        defer { try? fm.removeItem(at: root) }
        let big = "---\ntitle: G\n---\n[o](Outra.md)\n" + String(repeating: "a", count: 4 << 20)
        try put("Grande.md", big)
        let before = snapshot()
        let m = try mover.moveNote("Outra.md", to: "Nova.md")
        #expect(m.links == 0 && m.notes.isEmpty && m.unread == ["Grande.md"])
        #expect(try undo(m) == [])
        #expect(snapshot() == before)
        let g = try mover.moveNote("Grande.md", to: "S/grande.md", title: "Maior")
        #expect(g.unread.isEmpty && text("S/grande.md")?.hasPrefix("---\ntitle: Maior\n---\n[o](../Outra.md)\n") == true)
        let f = try await mover.moveFolder("S", to: "T")
        #expect(f.unread == ["T/grande.md"])
    }

    @Test("names in a message: three, then how many more")
    func names3() {
        #expect(LocalBookMove.list(["a/A.md", "B.md"]) == "A, B")
        #expect(LocalBookMove.list(["A.md", "B.md", "C.md", "D.md", "E.md"]).hasPrefix("A, B, C"))
    }

    func undo(_ m: LocalBookMove.Moved) throws -> [String] { try mover.undo(m, open: root, named: "Livro").left }

    @Test("M2: undo with another book open, or none, says which book it needs and touches neither, even with the same paths in both")
    func undoBook() async throws {
        defer { try? fm.removeItem(at: root) }
        let other = try LocalBookMoveTests()
        defer { try? fm.removeItem(at: other.root) }
        let m = try mover.moveNote("Notas/Plano.md", to: "Plano.md"), f = try await mover.moveFolder("Notas", to: "N")
        _ = try other.mover.moveNote("Notas/Plano.md", to: "Plano.md")
        let here = snapshot(), there = other.snapshot()
        for open in [other.root, nil] {
            for x in [m, f] { #expect(throws: LocalBookMove.Failure.otherBook("Livro")) { try mover.undo(x, open: open, named: "Livro") } }
            #expect(throws: LocalBookMove.Failure.otherBook("Livro")) { try LocalBookMove.requireOpen(root, named: "Livro", open: open) }
        }
        #expect(snapshot() == here && other.snapshot() == there)
        #expect(try undo(f) == []); #expect(try undo(m) == [])
        #expect(LocalBookMove.Failure.otherBook("Livro").localizedDescription.contains("Livro"))
    }

    @Test("1294827 item 1: only the case changes in one rename; a disk that refuses gets two, and a crash between them is put right")
    func oneRename() async throws {
        defer { try? fm.removeItem(at: root) }
        var calls: [String] = []
        var one = mover
        one.renameItem = { a, b in
            calls.append("\((a as NSString).lastPathComponent) \((b as NSString).lastPathComponent)")
            return rename(a, b) == 0
        }
        _ = try await one.moveFolder("Notas", to: "notas")
        #expect(calls == ["Notas notas"]); #expect(try names().contains("notas"))
        for refuses in [false, true] {
            var two = mover
            two.renameItem = { _, _ in !refuses } // refuses, or says yes and does nothing
            let (a, b) = refuses ? ("NOTAS", "Notas") : ("notas", "NOTAS")
            _ = try await two.moveFolder(a, to: b)
            #expect(try names() == [b, "Início.md", "Outra.md"].sorted())
        }
        // no mark on this disk: refused in words a person can act on
        chmod(url("Outra.md").path, 0o444)
        var stuck = mover
        stuck.renameItem = { _, _ in false }
        #expect(throws: LocalBookMove.Failure.caseOnly("OUTRA.md")) { try stuck.moveNote("Outra.md", to: "OUTRA.md") }
        chmod(url("Outra.md").path, 0o644)
        #expect(try names().contains("Outra.md"))
        // the crash
        #expect(LocalBookMove.setMark(url("Notas"), true))
        try fm.moveItem(at: url("Notas"), to: url(".lumi-moving-Notas"))
        #expect(LocalBookMove.isHalfway(url(".lumi-moving-Notas")))
        #expect(mover.recover(".lumi-moving-Notas") == "Notas" && !LocalBookMove.isHalfway(url("Notas")))
        #expect(text("Notas/Plano.md") != nil && !fm.fileExists(atPath: url(".lumi-moving-Notas").path))
        // the name is taken by now
        try put("X/Sub/a.md", "a")
        #expect(LocalBookMove.setMark(url("X/Sub"), true))
        try fm.moveItem(at: url("X/Sub"), to: url("X/.lumi-moving-Sub"))
        try fm.createDirectory(at: url("X/Sub"), withIntermediateDirectories: true)
        #expect(mover.recover("X/.lumi-moving-Sub") == "Sub-2" && text("X/Sub-2/a.md") == "a")
        for p in [".git", "Notas", ".lumi-moving-", "../.lumi-moving-x"] { #expect(mover.recover(p) == nil) }
        // somebody's own, by that name, or a marked one given another
        try put(".lumi-moving-Meu/a.md", "a")
        try put("Y/a.md", "a")
        #expect(LocalBookMove.setMark(url("Y"), true))
        try fm.moveItem(at: url("Y"), to: url(".lumi-moving-Z"))
        for p in [".lumi-moving-Meu", ".lumi-moving-Z"] { #expect(!LocalBookMove.isHalfway(url(p)) && mover.recover(p) == nil && text(p + "/a.md") == "a") }
    }

    @Test("1294827 item 8: after a move, a note opened at the old path is that note, not the one that left; what is held saves where it is")
    func oldPath() throws {
        defer { try? fm.removeItem(at: root) }
        let pool = SessionPool<String, EditorState>()
        func acquire(_ p: String) -> EditorState {
            pool.acquire(p) {
                let e = EditorState()
                e.load(noteID: p, at: url(p), vaultRoot: root)
                return e
            }
        }
        let m = LocalBookMove(root: root, docs: { pool.keys.compactMap { pool.peek($0) } }, didMove: { [root] d in
            for k in pool.keys where pool.peek(k) === d { pool.rename(k, to: CrossBookKey.placed(k, at: d.noteURL!, in: root)) }
        })
        let closed = acquire("Notas/Plano.md")
        pool.release("Notas/Plano.md", session: closed, defer: true) // closed, still in its grace
        let held = acquire("Notas/Ata.md")
        _ = try m.moveNote("Notas/Plano.md", to: "Longe.md")
        _ = try m.moveNote("Notas/Ata.md", to: "Ata.md")
        try put("Notas/Plano.md", "outra\n")
        let d = acquire("Notas/Plano.md")
        #expect(d !== closed && d.currentText == "outra\n")
        d.currentText = "outra, editada\n"
        d.save()
        // One buffer for one file: who opens it where it is gets the same.
        #expect(pool.peek("Notas/Ata.md") == nil && acquire("Ata.md") === held && held.noteID == "Ata.md")
        held.currentText += "mais\n"
        pool.release("Notas/Ata.md", session: held, defer: true)
        #expect(pool.refCount("Ata.md") == 1 && held.isDirty)
        pool.release("Ata.md", session: held)
        #expect(pool.peek("Ata.md") == nil)
        #expect(text("Notas/Plano.md")?.hasSuffix("outra, editada\n") == true && text("Longe.md")?.contains("title: Plano") == true)
        #expect(text("Ata.md")?.hasSuffix("mais\n") == true && !fm.fileExists(atPath: url("Notas/Ata.md").path))
    }

    @Test("the panes showing a note that moved go on showing it, in the open book and beside another one")
    func panesFollow() {
        var t = PaneTree()
        let first = t.focused
        t.setContent(.note(path: "A/x.md", view: .reading), for: first)
        let same = t.split(.vertical, content: .note(path: "AB/x.md", view: .reading))
        let other = t.split(.vertical, content: .note(path: "A/x.md", view: .reading), book: "b")
        t.notesMoved { p, b in b == nil && p.hasPrefix("A/") ? "C/D/" + p.dropFirst(2) : nil }
        #expect([first, same, other].map { t.notePath($0) } == ["C/D/x.md", "AB/x.md", "A/x.md"])
        t.notesMoved { p, b in b == "b" && p == "A/x.md" ? "y.md" : nil }
        #expect(t.notePath(other) == "y.md" && t.notePath(first) == "C/D/x.md")
    }

    @Test("1294827 items 4 and 6: undo of a title moves no file; a title counts as changed only when it was")
    func onlyTitle() throws {
        defer { try? fm.removeItem(at: root) }
        let before = snapshot()
        var one = mover
        one.renameItem = { _, _ in Issue.record("moved"); return true }
        let m = try one.moveNote("Notas/Plano.md", to: "Notas/Plano.md", title: "Outro")
        #expect(m.retitled)
        #expect(try one.undo(m, open: root, named: "").left == [])
        #expect(snapshot() == before)
        for (p, t) in [("Notas/Plano.md", "Plano"), ("Outra.md", "Outra coisa")] {
            let same = try mover.moveNote(p, to: p, title: t)
            #expect(!same.retitled && same.notes.isEmpty)
        }
        #expect(snapshot() == before)
        // a header with an error: the name changes, the title does not, and that is said
        let broken = "---\ntitle: \"Velho\nid: a\n---\ncorpo\n"
        try put("Torta.md", broken)
        for to in ["Torta.md", "Reta.md"] {
            let kept = try mover.moveNote("Torta.md", to: to, title: "Reta")
            #expect(kept.titleKept && !kept.retitled && text(to) == broken)
        }
        #expect(!m.titleKept)
        try fm.removeItem(at: url("Reta.md"))
        // the file cannot be written: not changed, and named
        try fm.setAttributes([.immutable: true], ofItemAtPath: url("Notas/Plano.md").path)
        let no = try mover.moveNote("Notas/Plano.md", to: "Notas/Plano.md", title: "Outro")
        try fm.setAttributes([.immutable: false], ofItemAtPath: url("Notas/Plano.md").path)
        #expect(!no.retitled && no.missed == ["Notas/Plano.md"])
    }

    @Test("the app: every local rename goes through here, and an unchanged name is not one")
    func app() throws {
        #expect(try LeavingTests.function("localMover(", in: "Shell/AppState+LinkMove.swift").contains("AppWindows.shared.all"), "every window's notes")
        #expect(try LeavingTests.function("renameOpenNote(", in: "Shell/AppState+Parity.swift").contains("moveNoteRewritingLinks("))
        #expect(try LeavingTests.function("commitPrompt(", in: "Shell/AppState+FileOps.swift").contains("text != renamePrefill(entry)"))
        #expect(try BookSettingsFileTests.appSource("Shell/ExplorerModel.swift").contains("mover.recover("))
        #expect(try LeavingTests.appSources().allSatisfy { !$0.value.contains("FileOperations.rename(") })
    }

    @Test("d25acbd: a move is followed by every book the file is in, and in any letter case: never a second buffer on one file")
    func everyBook() throws {
        defer { try? fm.removeItem(at: root) }
        let inner = url("Notas"), outer = root.deletingLastPathComponent(), name = root.lastPathComponent
        try put("Notas/Sub/a.md", "a\n")
        let m = try #require(try mover.moveNote("Notas/Sub/a.md", to: "Notas/b.md").place)
        #expect(m.path("Notas/Sub/a.md", in: root) == "Notas/b.md")
        #expect(m.path("Sub/a.md", in: inner) == "b.md")
        #expect(m.path(name + "/Notas/Sub/a.md", in: outer) == name + "/Notas/b.md")
        #expect(m.path("notas/SUB/A.md", in: root) == "Notas/b.md")
        for other in ["Notas/Plano.md", "Notas/Sub", "a.md"] { #expect(m.path(other, in: root) == nil) }
        #expect(m.path("Sub/a.md", in: root) == nil)
        // out of the inner book: it has no name there
        let out = try #require(try mover.moveNote("Notas/b.md", to: "b.md").place)
        #expect(out.path("b.md", in: inner) == nil && FileMove.path(of: out.to, in: inner) == nil)
        #expect(CrossBookKey.placed("b.md", at: url("b.md"), in: inner) == nil)
        // a folder, asked for in another case
        let f = try #require(try mover.moveNote("Notas/Ata.md", to: "Notas/ATA.md").place)
        #expect(f.path("notas/ata.md", in: root) == "Notas/ATA.md" && f.path("Notas/Plano.md", in: root) == nil)
        #expect(CrossBookKey.placed(CrossBookKey.make(book: "n", path: "ata.md"), at: url("notas/ata.md"), in: inner) == CrossBookKey.make(book: "n", path: "ATA.md"))
    }
}
