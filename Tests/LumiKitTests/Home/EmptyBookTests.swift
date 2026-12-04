import Foundation
import Testing
@testable import LumiKit

/// "No dead ends" (SPEC-PARTE2 §2, HOME2): every path that used to leave
/// an open book blank — an empty dark pane, only "Exemplos · - explorador ·
/// Esc início · ␣ comandos" — now ends with the floating explorer up.
/// Each test replays the shell snapshots one path goes through.
@Suite("Empty book: never blank")
struct EmptyBookTests {
    typealias S = EmptyBookSnapshot

    /// Replays `steps` and returns the actions.
    static func run(_ steps: [S], guard g: inout EmptyBookGuard) -> [EmptyBookGuard.Action] {
        steps.map { g.step($0) }
    }

    static func run(_ steps: [S]) -> [EmptyBookGuard.Action] {
        var g = EmptyBookGuard()
        return run(steps, guard: &g)
    }

    static let note = S(bookID: "ex", noteOpen: true)
    static let blank = S(bookID: "ex")
    static let explorer = S(bookID: "ex", explorerShown: true)

    @Test("empty means an open, reachable book with nothing in view")
    func emptiness() {
        #expect(Self.blank.isEmpty)
        #expect(!S(bookID: nil).isEmpty)
        #expect(!S(bookID: "ex", inicio: true).isEmpty)
        #expect(!Self.note.isEmpty)
        #expect(!S(bookID: "ex", surface: true).isEmpty)
        #expect(!S(bookID: "ex", available: false).isEmpty) // "livro indisponível" is not blank
        #expect(Self.explorer.isEmpty)
    }

    @Test("closing the last note or pane (q, ⌃w q, :q) brings the explorer up on it")
    func closeLastNote() {
        #expect(Self.run([Self.note, Self.blank]) == [.none, .explore(.closed)])
        // The explorer then shows: nothing more to do.
        var g = EmptyBookGuard()
        _ = Self.run([Self.note, Self.blank], guard: &g)
        #expect(g.step(Self.explorer) == .none)
        #expect(!g.isPending)
    }

    @Test("Esc on the explorer leaves the quiet backdrop: it never bounces back open")
    func escClosesExplorerOnPurpose() {
        var g = EmptyBookGuard()
        let acts = Self.run([Self.note, Self.blank, Self.explorer, Self.blank, Self.blank], guard: &g)
        #expect(acts == [.none, .explore(.closed), .none, .none, .none])
    }

    @Test("opening a book on nothing (saved layout / last note gone) explores; its own opening wins when it opened the explorer")
    func openBookOnNothing() {
        // Launch or book switch straight into an empty book.
        #expect(Self.run([S(bookID: nil), Self.blank]) == [.none, .explore(.entered)])
        // Relaunch after a kill: the very first snapshot is already blank.
        #expect(Self.run([Self.blank]) == [.explore(.entered)])
        // showLastNoteOrHome already opened it in the same pass.
        #expect(Self.run([S(bookID: nil), Self.explorer]) == [.none, .none])
        // Switching books from a note in another book.
        #expect(Self.run([S(bookID: "a", noteOpen: true), S(bookID: "b")]) == [.none, .explore(.entered)])
    }

    @Test("deep link / Início item / cross-book hand-off whose note is gone: explores the book")
    func explicitTargetGone() {
        // Início (Hoje / Recentes) → the book opens with explore: false,
        // then the note is not found.
        #expect(Self.run([S(bookID: "ex", inicio: true), Self.blank]) == [.none, .explore(.entered)])
        // lumi://open?book=ex (no note) from another book.
        #expect(Self.run([S(bookID: "other", noteOpen: true), Self.blank]) == [.none, .explore(.entered)])
        // ⌃w o on a cross-book pane / the primary closing with only
        // cross-book panes left: their book opens on a note that is gone.
        #expect(Self.run([S(bookID: "home", noteOpen: true), S(bookID: "theirs")]) == [.none, .explore(.entered)])
    }

    @Test("a server book whose list is still loading waits, then explores once it is in")
    func serverBookLoading() {
        var g = EmptyBookGuard()
        let loading = S(bookID: "srv", loading: true)
        #expect(g.step(S(bookID: nil)) == .none)
        #expect(g.step(loading) == .none)
        #expect(g.isPending)
        #expect(g.step(loading) == .none)
        #expect(g.step(S(bookID: "srv")) == .explore(.entered))
        // Loaded into its last note instead: nothing to do.
        var h = EmptyBookGuard()
        _ = h.step(loading)
        #expect(h.step(S(bookID: "srv", noteOpen: true)) == .none)
        #expect(!h.isPending)
    }

    @Test("a book that becomes reachable (unavailable → listed) counts as entering it")
    func becomesAvailable() {
        #expect(Self.run([S(bookID: "srv", available: false), S(bookID: "srv")]) == [.none, .explore(.entered)])
    }

    @Test("closing the agenda / calendar in the primary pane with no note explores")
    func surfaceClosed() {
        #expect(Self.run([S(bookID: "ex", surface: true), Self.blank]) == [.none, .explore(.closed)])
    }

    @Test("a note deleted or renamed (here or outside) that was open: explores")
    func noteRemoved() {
        #expect(Self.run([Self.note, Self.blank]) == [.none, .explore(.closed)])
        #expect(ExternalFileChange.openNoteGone(open: "a/n.md", changed: ["a/n.md"], existsOnDisk: false, dirty: false))
        // Unsaved changes stay on screen (saving writes them back).
        #expect(!ExternalFileChange.openNoteGone(open: "a/n.md", changed: ["a/n.md"], existsOnDisk: false, dirty: true))
        // An atomic save (temp file renamed over it): still there.
        #expect(!ExternalFileChange.openNoteGone(open: "a/n.md", changed: ["a/n.md"], existsOnDisk: true, dirty: false))
        // Another note changed.
        #expect(!ExternalFileChange.openNoteGone(open: "a/n.md", changed: ["b.md"], existsOnDisk: false, dirty: false))
        #expect(!ExternalFileChange.openNoteGone(open: nil, changed: ["b.md"], existsOnDisk: false, dirty: false))
    }

    @Test("a modal (palette, help, a sheet) defers the explorer until it closes")
    func modalDefers() {
        var g = EmptyBookGuard()
        _ = g.step(Self.note)
        // `:q` from the palette: the note closes while it still shows.
        #expect(g.step(S(bookID: "ex", modal: true)) == .none)
        #expect(g.isPending)
        #expect(g.step(Self.blank) == .explore(.closed))
    }

    @Test("Início and no book are never blank: nothing to do")
    func inicioAndNoBook() {
        #expect(Self.run([S(bookID: "ex", inicio: true), S(bookID: nil), S(bookID: "ex", inicio: true)]) == [.none, .none, .none])
        // Leaving a pending arrival for Início drops it.
        var g = EmptyBookGuard()
        _ = g.step(S(bookID: "srv", loading: true))
        _ = g.step(S(bookID: "srv", inicio: true))
        #expect(!g.isPending)
    }

    @Test("pasta da última nota: a gone note or folder falls back to the root; a note that could not open does too")
    func lastFolderFallbacks() {
        let last = "Projetos/2026/plano.md"
        let gone: (String) -> Bool = { _ in false }
        let here: (String) -> Bool = { _ in true }
        #expect(BookOpenPlan.resolve(.lastFolder, lastNote: last, exists: gone) == .explore(dir: "", select: nil))
        #expect(BookOpenPlan.resolve(.lastFolder, lastNote: last, exists: here).exploring
            == .explore(dir: "Projetos/2026", select: last))
        // last_note whose note did not open (deep link, list loading):
        // root navigation, never nothing.
        #expect(BookOpenPlan.resolve(.lastNote, lastNote: last, exists: here).exploring == .explore(dir: "", select: nil))
        // The explorer itself climbs to the nearest folder that exists.
        let tree = NoteTree.build([ExplorerNote(id: "a", path: "Projetos/a.md")])
        var nav = MillerNav(tree: tree)
        nav.goTo("Projetos/2026")
        #expect(nav.dir == "Projetos")
        nav.goTo("Sumiu/de/vez")
        #expect(nav.dir == NoteTree.root)
    }

    @Test("a saved layout with no pane of this book restores as a fresh single pane")
    func layoutOfAnotherBook() {
        var only = PaneTree(.note(path: "a.md", view: .reading))
        let f = only.split(.vertical, content: .note(path: "x.md", view: .reading), book: "other")
        only.focus(f)
        _ = only.close(only.leaves[0])
        #expect(only.restored(home: "home", canOpen: { _ in true }) == nil)
    }
}
