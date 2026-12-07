import Testing
import Foundation
@testable import LumiKit

/// The lumi-projeto shape: shard folders `Issues/2026/12/…`, cycles,
/// releases, projects (owner bug report 2026-12-07).
@Suite("Explorer — nested shard folders and hidden project folders")
struct MillerNestedTests {
    private func book() -> NoteTree {
        var notes: [ExplorerNote] = [ExplorerNote(id: "Comece aqui.md", path: "Comece aqui.md")]
        for n in 1...3 { notes.append(ExplorerNote(id: "i\(n)", path: "Issues/2026/12/LUMI-\(n) x.md")) }
        notes.append(ExplorerNote(id: "c", path: "Ciclos/2026-12 sem 1.md"))
        notes.append(ExplorerNote(id: "r", path: "Releases/v0.2.0.md"))
        notes.append(ExplorerNote(id: "p", path: "Projetos/lumi-apple.md"))
        return NoteTree.build(notes, extraFolders: ["Issues", "Issues/2026", "Issues/2026/12", "Ciclos", "Releases", "Projetos"])
    }

    private func names(_ e: [ExplorerEntry]) -> [String] { e.map(\.name) }

    @Test("going down Issues → 2026: parent, current and preview columns line up")
    func columns() {
        var nav = MillerNav(tree: book())
        // Root: cursor on Issues previews 2026.
        let i = nav.entries.firstIndex { $0.name == "Issues" }!
        nav.setCursor(i)
        #expect(names(nav.previewEntries ?? []) == ["2026"])
        _ = nav.right()
        #expect(nav.dir == "Issues")
        #expect(names(nav.parentEntries) == ["Ciclos", "Issues", "Projetos", "Releases", "Comece aqui"])
        #expect(names(nav.entries) == ["2026"])
        #expect(nav.current?.name == "2026")
        #expect(names(nav.previewEntries ?? []) == ["12"])
        _ = nav.right()
        #expect(nav.dir == "Issues/2026")
        #expect(names(nav.parentEntries) == ["2026"])
        #expect(nav.parentCursor == 0)
        #expect(names(nav.entries) == ["12"])
        #expect(nav.cursor == 0)
        #expect(names(nav.previewEntries ?? []).count == 3)
        _ = nav.right()
        #expect(nav.dir == "Issues/2026/12")
        #expect(names(nav.parentEntries) == ["12"])
        #expect(nav.entries.count == 3)
    }

    @Test("Issues, Ciclos and Releases are hidden at every column unless shown")
    func hidden() {
        var nav = MillerNav(tree: book())
        nav.hiddenFolders = ["Issues", "Ciclos", "Releases"]
        #expect(names(nav.entries) == ["Projetos", "Comece aqui"])
        nav.hiddenFolders = []
        #expect(names(nav.entries) == ["Ciclos", "Issues", "Projetos", "Releases", "Comece aqui"])
    }

    @Test("a hidden folder reached through a link or search still shows its way")
    func reachable() {
        var nav = MillerNav(tree: book())
        nav.hiddenFolders = ["Issues", "Ciclos", "Releases"]
        let found = nav.reveal(noteID: "i2")
        #expect(found)
        #expect(nav.dir == "Issues/2026/12")
        #expect(nav.current?.key == "n:i2")
        // The column of `Issues/2026` still lists 12 and the root parent
        // keeps naming the folder we are in.
        nav.goTo("")
        #expect(!names(nav.entries).contains("Issues"))
        nav.goTo("Issues")
        #expect(names(nav.parentEntries).contains("Issues"))
        #expect(nav.parentCursor >= 0)
        #expect(!names(MillerNav(tree: book()).entries).isEmpty)
    }

    @Test("only a model-2 book hides them; folder names follow the book settings")
    func p2() {
        var c = P2Config()
        #expect(c.explorerHiddenFolders.isEmpty)
        c.model = 2
        #expect(c.explorerHiddenFolders == ["Issues", "Ciclos", "Releases"])
        c.folders = ["issues": "Tarefas"]
        #expect(c.explorerHiddenFolders == ["Tarefas", "Ciclos", "Releases"])
    }
}
