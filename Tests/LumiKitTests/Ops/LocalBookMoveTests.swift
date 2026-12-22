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
        #expect(try mover.undo(m) == ["Notas/Plano.md"], "a text written since is left, and named")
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
        _ = try mover.undo(m)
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
        await #expect(throws: LocalBookMove.Failure.changing) { try await mover.moveFolder("A/N", to: "B") { false } }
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
        #expect(try mover.undo(n) == [])
        #expect(try mover.undo(m) == [])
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
        #expect(try mover.undo(m) == [])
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

    @Test("M2: undo asks for the book it was made in, and the folder's styles follow in that book")
    func undoBook() throws {
        let f = try LeavingTests.function("localMoved(", in: "Shell/AppState+LinkMove.swift")
        #expect(f.contains("guard explorer.source == .local(root: root) else") && f.contains("links.move.undo_other_book"))
        #expect(try LeavingTests.function("localFilesMoved(", in: "Shell/AppState+LinkMove.swift").contains("followFolderMove(root: root"))
        #expect(try LeavingTests.function("undoLocalLinkEdits(", in: "Shell/AppState+LinkConvert.swift").contains("guard explorer.source == .local(root: root) else"))
        #expect(try LeavingTests.function("localMover(", in: "Shell/AppState+LinkMove.swift").contains("AppWindows.shared.all"), "every window's notes")
    }
}
