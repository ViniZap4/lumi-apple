import Foundation
import Testing
@testable import LumiKit

@Suite("Cross-book panes (SPEC-PARTE2 §3.1)")
struct CrossBookPaneTests {
    private let a = PaneContent.note(path: "a.md", view: .reading)
    private let x = PaneContent.note(path: "x.md", view: .reading)

    /// The open book's `a.md` with `x.md` of book "other" beside it.
    private func withForeign() -> (PaneTree, PaneLeafID, PaneLeafID) {
        var t = PaneTree(a)
        let one = t.focused
        let two = t.split(.vertical, content: x, book: "other")
        return (t, one, two)
    }

    // MARK: Tree

    @Test("a split with a book makes a cross-book leaf; ⌃w v from it repeats its book")
    func splitCarriesBook() {
        var (t, one, two) = withForeign()
        #expect(t.book(one) == nil)
        #expect(t.book(two) == "other" && t.isForeign(two))
        #expect(t.foreignBooks == ["other"])
        let three = t.split(.horizontal, target: two)
        #expect(t.book(three) == "other")
        // A split from the open book's pane with a note stays in the open book.
        let four = t.split(.vertical, content: a, target: one)
        #expect(t.book(four) == nil)
        #expect(t.ownNotePanes == [one, four])
    }

    @Test("following a link inside keeps the book; opening one of the open book there drops it")
    func setContentKeepsBook() {
        var (t, _, two) = withForeign()
        t.setContent(.note(path: "y.md", view: .reading), for: two)
        #expect(t.book(two) == "other")
        t.setBook(nil, for: two)
        #expect(!t.isForeign(two))
    }

    @Test("the layout round-trips the book through JSON; old layouts decode without one")
    func codableRoundTrip() throws {
        let (t, _, two) = withForeign()
        let data = try JSONEncoder().encode(t)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"books\""))
        let back = try JSONDecoder().decode(PaneTree.self, from: data)
        #expect(back == t)
        #expect(back.book(two) == "other")

        // A layout saved before cross-book panes.
        var plain = PaneTree(a)
        plain.split(.vertical, content: x)
        var obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        obj["books"] = nil
        let old = try JSONDecoder().decode(PaneTree.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.foreignBooks.isEmpty)
        #expect(old.leaves == plain.leaves)

        // Junk books for unknown leaves are dropped.
        var bad = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        bad["books"] = ["99": "ghost", String(two.raw): "other"]
        let cleaned = try JSONDecoder().decode(PaneTree.self, from: JSONSerialization.data(withJSONObject: bad))
        #expect(cleaned.foreignBooks == ["other"])
    }

    @Test("the layout store keeps the book")
    func storeRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("panes-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let (t, _, two) = withForeign()
        PaneLayoutStore(url: url).save(t, forBook: "home")
        let back = try #require(PaneLayoutStore(url: url).layout(forBook: "home"))
        #expect(back.book(two) == "other")
    }

    // MARK: Never promoted

    @Test("a cross-book pane never becomes the primary")
    func neverPrimary() {
        var (t, one, two) = withForeign()
        #expect(t.mainLeaf == one)
        t.setPrimary(two)
        #expect(t.mainLeaf == one)
        t.focus(two)
        #expect(t.mainLeaf == one)
        // The primary cannot be tagged with another book while it is the only own pane.
        t.setBook("third", for: one)
        #expect(!t.isForeign(one))
    }

    @Test("closing the primary hands it to a pane of the open book, never to a cross-book one")
    func closeHeir() {
        var (t, one, two) = withForeign()
        let three = t.split(.horizontal, content: a, target: one)
        t.focus(two)
        let closed = t.close(one)
        #expect(closed)
        #expect(t.mainLeaf == three)
        #expect(t.book(two) == "other")
    }

    @Test("closing the primary with only cross-book panes left, ⌃w o on one, open-here: its own book opens")
    func opensOwnBookRules() {
        let (t, one, two) = withForeign()
        #expect(t.closeLeavesOnlyForeign(one))
        #expect(CrossBookRules.opensOwnBook(.close, pane: one, in: t))
        // Closing the cross-book pane itself is an ordinary close.
        #expect(!CrossBookRules.opensOwnBook(.close, pane: two, in: t))
        #expect(CrossBookRules.opensOwnBook(.only, pane: two, in: t))
        #expect(!CrossBookRules.opensOwnBook(.only, pane: one, in: t))
        #expect(CrossBookRules.opensOwnBook(.openHereInPrimary, pane: one, in: t))
    }

    @Test("⌃w o / only on the open book's pane drops the cross-book ones")
    func onlyDropsBooks() {
        var (t, one, _) = withForeign()
        t.focus(one)
        t.onlyNote()
        #expect(t.foreignBooks.isEmpty && t.count == 1)
        var (u, _, _) = withForeign()
        u.focus(u.mainLeaf)
        u.only()
        #expect(u.foreignBooks.isEmpty)
    }

    @Test("restore: the open book's own tag goes, books gone from the device close, the primary is own")
    func restored() throws {
        var (t, one, two) = withForeign()
        let three = t.split(.horizontal, content: x, target: two, book: "home")
        let four = t.split(.horizontal, content: x, target: one, book: "gone")
        let r = try #require(t.restored(home: "home", canOpen: { $0 != "gone" }))
        #expect(!r.isForeign(three))
        #expect(r.book(two) == "other")
        #expect(!r.leaves.contains(four))
        #expect(r.mainLeaf == one)

        // Nothing of the open book left: start fresh.
        var lone = PaneTree(x)
        lone.split(.vertical, content: x, book: "other")
        var only = PaneTree(a)
        let f = only.split(.vertical, content: x, book: "other")
        only.focus(f)
        _ = only.close(only.leaves[0])
        #expect(only.restored(home: "home", canOpen: { _ in true }) == nil)
        #expect(lone.restored(home: "home", canOpen: { _ in true }) != nil)
    }

    @Test("prune keeps cross-book panes; pruneForeign closes gone notes, keeps unknowns")
    func prune() {
        var (t, _, two) = withForeign()
        // The open book's list has no x.md: the cross-book pane stays.
        #expect(t.prune { $0 == "a.md" }.isEmpty)
        #expect(t.leaves.contains(two))
        // Its book's list is not loaded yet: stays.
        #expect(t.pruneForeign { _, _ in nil }.isEmpty)
        #expect(t.pruneForeign { b, p in b == "other" && p == "x.md" }.isEmpty)
        #expect(t.pruneForeign { _, _ in false } == [two])
        #expect(t.count == 1 && t.foreignBooks.isEmpty)
    }

    // MARK: Link resolution per pane

    @Test("links resolve in the pane's own book")
    func linkScope() {
        let (t, one, two) = withForeign()
        let home = [ExplorerNote(id: "plan.md", path: "plan.md", title: "Plan")]
        let other = [ExplorerNote(id: "n-1", path: "docs/plan.md", title: "Plano"),
                     ExplorerNote(id: "n-2", path: "ideias.md", title: "Ideias")]
        let scope = PaneBookScope(homeNotes: home) { $0 == "other" ? other : [] }
        #expect(scope.book(of: two, in: t) == "other")
        #expect(scope.book(of: one, in: t) == nil)
        #expect(scope.classify("plan", from: one, fromPath: "a.md", in: t, wiki: true) == .note(home[0]))
        #expect(scope.classify("plan", from: two, fromPath: "x.md", in: t, wiki: true) == .note(other[0]))
        #expect(scope.classify("ideias.md", from: two, fromPath: "x.md", in: t) == .note(other[1]))
        // Not in the open book.
        if case .note = scope.classify("ideias.md", from: one, fromPath: "a.md", in: t) {
            Issue.record("the open book has no ideias.md")
        }
    }

    // MARK: Triggers

    @Test("Início o: own book splits; another book goes beside the current book")
    func inicioTriggers() {
        // Same book, open with a note: split here.
        #expect(CrossBookRules.inicioSplit(noteBook: "a", current: "a", open: "a", noteOpen: true) == .splitHere)
        // Same book, nothing open: open the book (its opening), then split.
        #expect(CrossBookRules.inicioSplit(noteBook: "a", current: "a", open: "a", noteOpen: false) == .openBookThenSplit(book: "a"))
        // No current book at all.
        #expect(CrossBookRules.inicioSplit(noteBook: "a", current: nil, open: nil, noteOpen: false) == .openBookThenSplit(book: "a"))
        // Another book with the current one open: beside it, no move.
        #expect(CrossBookRules.inicioSplit(noteBook: "b", current: "a", open: "a", noteOpen: true)
                == .besideCurrent(current: "a", openFirst: false))
        // Current book not open behind Início (launch): open it first.
        #expect(CrossBookRules.inicioSplit(noteBook: "b", current: "a", open: nil, noteOpen: false)
                == .besideCurrent(current: "a", openFirst: true))
        // The current book cannot open (signed out): today's `o`.
        #expect(CrossBookRules.inicioSplit(noteBook: "b", current: "a", open: nil, noteOpen: false, currentUsable: false)
                == .openBookThenSplit(book: "b"))
    }

    @Test("calendar all-books: o / ⌃v beside without leaving; Enter or nothing beside opens its book")
    func calendarTriggers() {
        #expect(CrossBookRules.calendarOpen(noteBook: "a", open: "a", split: true, noteOpen: true) == .splitHere)
        #expect(CrossBookRules.calendarOpen(noteBook: "b", open: "a", split: true, noteOpen: true)
                == .besideCurrent(current: "a", openFirst: false))
        #expect(CrossBookRules.calendarOpen(noteBook: "b", open: "a", split: false, noteOpen: true) == .openOwnBook)
        #expect(CrossBookRules.calendarOpen(noteBook: "b", open: "a", split: true, noteOpen: false) == .openOwnBook)
    }

    // MARK: Foreign lists and keys

    @Test("other books' lists load on demand, answer unknown until loaded, and drop with the pane")
    @MainActor
    func foreignLists() async {
        var calls = 0
        let lists = ForeignNoteLists { book in
            calls += 1
            if book == "bad" { throw URLError(.notConnectedToInternet) }
            return [ExplorerNote(id: "x.md", path: "x.md"), ExplorerNote(id: "x.md", path: "x.md")]
        }
        #expect(lists.contains("x.md", in: "other") == nil)
        await lists.ensure("other")
        #expect(lists.notes("other").count == 1)
        #expect(lists.contains("x.md", in: "other") == true)
        #expect(lists.contains("y.md", in: "other") == false)
        await lists.ensure("other")
        #expect(calls == 1)
        await lists.refresh("other")
        #expect(calls == 2)
        await lists.ensure("bad")
        #expect(lists.contains("x.md", in: "bad") == nil)
        lists.retain(["bad"])
        #expect(lists.lists["other"] == nil)
        lists.clear()
        #expect(lists.lists.isEmpty)
    }

    @Test("cross-book keys round-trip and never parse a plain path")
    func keys() {
        let k = CrossBookKey.make(book: "b1", path: "dir/n.md")
        #expect(CrossBookKey.parse(k)! == ("b1", "dir/n.md"))
        #expect(CrossBookKey.parse("dir/n.md") == nil)
        #expect(CrossBookKey.parse(CrossBookKey.make(book: "", path: "n.md")) == nil)
    }

    // MARK: The pane book's settings, statuses and tables

    /// A book whose registry adds `r` (Revisado, DONE) after the space.
    static var reviewBook: BookDateSettings {
        var s = BookDateSettings()
        s.taskStatuses = [
            TaskStatus(symbol: " ", name: "A fazer", type: "TODO", next: "r"),
            TaskStatus(symbol: "r", name: "Revisado", type: "DONE", next: "x"),
            TaskStatus(symbol: "x", name: "Feito", type: "DONE", next: " "),
        ]
        s.taskStatusesCustom = true
        return s
    }

    @Test("a book's settings load with its list, stay unknown until then, follow a refresh and drop with the pane")
    @MainActor
    func foreignSettings() async {
        var settingsCalls = 0
        var failSettings = false
        let lists = ForeignNoteLists(fetch: { _ in [ExplorerNote(id: "x.md", path: "x.md")] },
                                     fetchSettings: { _ in
                                         settingsCalls += 1
                                         if failSettings { throw URLError(.notConnectedToInternet) }
                                         return Self.reviewBook
                                     })
        #expect(lists.statuses("other") == nil)
        await lists.ensure("other")
        #expect(settingsCalls == 1)
        #expect(lists.statuses("other")?.map(\.symbol) == [" ", "r", "x"])
        #expect(lists.bookSettings("other") == Self.reviewBook)
        // A list refresh does not re-read settings already in; the feed's
        // settings signal does, and a failure keeps what we had.
        await lists.refresh("other")
        #expect(settingsCalls == 1)
        failSettings = true
        await lists.refreshSettings("other")
        #expect(settingsCalls == 2)
        #expect(lists.statuses("other")?.count == 3)
        // Settings never load for a book no pane holds.
        await lists.refreshSettings("nobody")
        #expect(lists.bookSettings("nobody") == nil)
        lists.retain([])
        #expect(lists.bookSettings("other") == nil && lists.statuses("other") == nil)
    }

    @Test("a reader with the pane book's registry parses its statuses (done-ness) with it, not the open book's")
    func parseWithPaneRegistry() {
        let doc = "- [r] revisar o texto\n"
        let mine = MarkdownParser.parse(doc, statuses: Self.reviewBook.statusSet)
        let open = MarkdownParser.parse(doc, statuses: StatusSet.default)
        func checkbox(_ d: MarkdownDocument) -> ListItemCheckbox? {
            guard case let .unorderedList(items)? = d.blocks.first else { return nil }
            return items.first?.checkbox
        }
        #expect(checkbox(mine) == .checked)
        #expect(checkbox(open) == .unchecked)
    }

    @Test("a status click in a cross-book pane cycles with that book's registry")
    func cycleWithPaneRegistry() {
        let text = "- [ ] revisar\n"
        let edits = MarkdownTasks.statusEdits(in: text, index: 0, change: .cycle, book: Self.reviewBook)
        #expect(edits.map { TextEdit.apply($0, to: text) }?.hasPrefix("- [r] revisar") == true)
        let direct = MarkdownTasks.directStatusEdits(text, markerOffset: 3, change: .cycle, set: Self.reviewBook.statusSet)
        #expect(direct?.first?.replacement == "r")
        let toggled = MarkdownTasks.directStatusEdits("- [r] a", markerOffset: 3, change: .toggle, set: Self.reviewBook.statusSet)
        #expect(toggled?.first?.replacement == " ")
    }

    @Test("a table note in a cross-book pane lists its own book's folder")
    func tableInPaneBook() {
        var (t, one, two) = withForeign()
        _ = one
        t.setContent(.note(path: "proj/tabela.md", view: .reading), for: two)
        let home = [ExplorerNote(id: "proj/casa.md", path: "proj/casa.md")]
        let other = [ExplorerNote(id: "proj/a.md", path: "proj/a.md"), ExplorerNote(id: "proj/tabela.md", path: "proj/tabela.md"),
                     ExplorerNote(id: "outra/b.md", path: "outra/b.md")]
        let scope = PaneBookScope(homeNotes: home) { $0 == "other" ? other : [] }
        let def = TableViewDef.from(.obj(["lumi-view": .str("table")]), notePath: "proj/tabela.md")
        let paths = scope.notes(for: two, in: t).map(\.path)
        #expect(def.sources(paths, selfPath: "proj/tabela.md") == ["proj/a.md"])
    }

    // MARK: Outside edits

    @Test("an outside edit reloads a clean buffer, keeps a dirty one, and adopts an identical file")
    func externalChange() {
        #expect(ExternalFileChange.decide(buffer: "a", baseline: "a", disk: "a b") == .reload)
        #expect(ExternalFileChange.decide(buffer: "a typed", baseline: "a", disk: "a b") == .keepConflict)
        #expect(ExternalFileChange.decide(buffer: "a b", baseline: "a", disk: "a b") == .same)
        #expect(ExternalFileChange.decide(buffer: "a", baseline: "a", disk: "a") == .same)
    }

    @Test("Live Preview in a cross-book pane reads, cycles and toggles statuses with that book's registry")
    func liveWithPaneRegistry() {
        let ns = "- [r] revisar\n- [ ] escrever\n" as NSString
        let mine = LivePreview.scan(ns, statuses: Self.reviewBook.statusSet)
        let open = LivePreview.scan(ns, statuses: StatusSet.default)
        func checked(_ l: [LiveLine], _ i: Int) -> Bool? {
            guard case let .list(item) = l[i].kind else { return nil }
            return item.checked
        }
        #expect(checked(mine, 0) == true)
        #expect(checked(open, 0) == false)
        // A click on the box of line 2 (`[` at offset 16) advances to `r`.
        let text = ns as String
        let at = (text as NSString).range(of: "[ ]").location
        let edits = LivePreview.taskToggleOp(text, at: at, book: Self.reviewBook)
        #expect(edits.map { TextEdit.apply($0, to: text) }?.contains("- [r] escrever") == true)
        #expect(LivePreview.taskToggle(ns, at: at, statuses: Self.reviewBook.statusSet)?.replacement == "r")
        let picked = LivePreview.taskStatusOp(text, at: 2, change: .toggle, book: Self.reviewBook)
        #expect(picked.map { TextEdit.apply($0, to: text) }?.hasPrefix("- [ ] revisar") == true)
    }

    @Test("a board in a cross-book pane finds its project in its own book, not the open one")
    func boardProjectInPaneBook() {
        let open: Set<String> = ["project.md", "backlog.md"]
        let other: Set<String> = ["trabalho/project.md", "trabalho/backlog.md", "trabalho/sprints/s1.md", "trabalho/issues/ABC-1.md"]
        #expect(ProjectPaths.boardProject("trabalho/backlog.md", in: other) == "trabalho/project.md")
        #expect(ProjectPaths.boardProject("trabalho/sprints/s1.md", in: other) == "trabalho/project.md")
        // The same board path resolved against the open book: the open book's root project.
        #expect(ProjectPaths.boardProject("trabalho/backlog.md", in: open) == "project.md")
        #expect(ProjectPaths.boardProject("trabalho/notas.md", in: other) == nil)
        #expect(ProjectPaths.project(holding: "trabalho/issues/ABC-1.md", in: other) == "trabalho/project.md")
        #expect(ProjectPaths.project(holding: "solta.md", in: other) == nil)
        // Issue indexes never collide across books.
        #expect(CrossBookKey.make(book: "other", path: "project.md") != "project.md")
    }

    @Test("an outside change maps to the lines it touched and to the reader blocks holding them")
    func changedLinesAndBlocks() {
        let old = "# Título\n\nprimeiro parágrafo\n\nsegundo parágrafo\n"
        let added = "# Título\n\nprimeiro parágrafo\n\nlinha nova\n\nsegundo parágrafo\n"
        #expect(TextDiff.changedLines(from: old, to: added) == 4...5)
        let edited = "# Título\n\nprimeiro parágrafo editado\n\nsegundo parágrafo\n"
        #expect(TextDiff.changedLines(from: old, to: edited) == 2...2)
        #expect(TextDiff.changedLines(from: old, to: old) == nil)
        // A deletion closes up on one line.
        let removed = "# Título\n\nsegundo parágrafo\n"
        #expect(TextDiff.changedLines(from: old, to: removed)?.count == 1)

        let doc = MarkdownParser.parse(added)
        #expect(doc.sourceLines == [0, 2, 4, 6])
        #expect(doc.blockIndices(touching: 4...5) == [2])
        #expect(doc.blockIndices(touching: 2...2) == [1])
        #expect(doc.blockIndices(touching: 0...7) == [0, 1, 2, 3])
        #expect(MarkdownDocument(blocks: []).blockIndices(touching: 0...1).isEmpty)
    }
}
