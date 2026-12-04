import Testing
import Foundation
import LumiKit
@testable import LumiUI

#if canImport(AppKit)
import AppKit
#endif

/// Records what an outside reload pushes into the text view.
@MainActor
private final class ReloadSurface: EditorTextSurface {
    let storage: NSMutableString
    private(set) var selection = NSRange(location: 0, length: 0)
    var scrolled = false
    private(set) var remoteFlashes: [[NSRange]] = []
    var currentSelection: NSRange { selection }

    init(_ text: String) { storage = NSMutableString(string: text) }

    func applyEdits(_ e: [TextEdit]) { for x in e { x.apply(to: storage) } }
    func showSelection(_ range: NSRange, scroll: Bool) {
        selection = range
        if scroll { scrolled = true }
    }
    func discardMarkedText() {}
    func flashRemote(_ ranges: [NSRange]) { remoteFlashes.append(ranges) }
}

@Suite("Cross-book panes and outside edits in the reader and editor")
@MainActor
struct CrossBookPaneUITests {
    // MARK: Attachments in a cross-book pane

    @Test("a cross-book reader resolves attachments in its own book: its folder, its own note path")
    func attachmentRoots() throws {
        let home = URL(fileURLWithPath: "/tmp/livro-aberto")
        let other = URL(fileURLWithPath: "/tmp/outro-livro")
        let source = AttachmentSource(root: home, foreignRoot: { $0 == "local-b" ? other : nil }) { w, _ in .missing(w) }
        let localHost = CrossBookKey.make(book: "local-b", path: "dir/nota.md")
        let serverHost = CrossBookKey.make(book: "server-b", path: "dir/nota.md")

        #expect(source.root(forHost: "a.md") == home)
        #expect(source.root(forHost: nil) == home)
        #expect(source.root(forHost: localHost) == other)
        // A server book never resolves against the open book's folder.
        #expect(source.root(forHost: serverHost) == nil)

        // A file URL under the other book's folder reads relative to the
        // pane note's own folder; under the open book's folder it is not
        // the pane book's file at all.
        let img = other.appendingPathComponent("dir/foto.png")
        #expect(source.written(img, host: localHost) == "foto.png")
        #expect(source.written(home.appendingPathComponent("dir/foto.png"), host: localHost) == nil)
        let deep = other.appendingPathComponent("attachments/foto.png")
        #expect(source.written(deep, host: localHost) == "/attachments/foto.png")
        // A server book's written reference passes through as written.
        #expect(source.written(try #require(URL(string: "attachments/foto.png")), host: serverHost) == "attachments/foto.png")
        // The open book: unchanged.
        #expect(source.written(home.appendingPathComponent("foto.png"), host: "nota.md") == "foto.png")
    }

    // MARK: Task statuses in a cross-book reader

    @Test("a reader style with the pane book's registry draws statuses with it; none = the open book's")
    func styleRegistry() {
        let review = [
            TaskStatus(symbol: " ", name: "A fazer", type: "TODO", next: "r"),
            TaskStatus(symbol: "r", name: "Revisado", type: "DONE", next: "x"),
            TaskStatus(symbol: "x", name: "Feito", type: "DONE", next: " "),
        ]
        let pane = MarkdownRenderStyle(theme: LumiTheme.defaultDark.tokens, statuses: review)
        #expect(TaskStatusLook.resolve("r", set: pane.statusSet).label == "Revisado")
        #expect(TaskStatusLook.resolve("r", set: pane.statusSet).isDone)
        let open = MarkdownRenderStyle(theme: LumiTheme.defaultDark.tokens)
        #expect(open.statusSet === OpsLive.activeStatuses || open.statusSet.list == OpsLive.activeStatuses.list)
        #expect(pane != open)
    }

    @Test("Live Preview options carry the pane book's registry into the styler (glyphs, done-ness, picker)")
    func liveStylerRegistry() {
        var book = BookDateSettings()
        book.taskStatuses = [
            TaskStatus(symbol: " ", name: "A fazer", type: "TODO", next: "r"),
            TaskStatus(symbol: "r", name: "Revisado", type: "DONE", next: "x"),
            TaskStatus(symbol: "x", name: "Feito", type: "DONE", next: " "),
        ]
        book.taskStatusesCustom = true
        let pane = LivePreviewStyler(theme: LumiTheme.defaultDark.tokens, options: LivePreviewOptions(statusBook: book))
        #expect(pane.statusSet?.of("r").isDone == true)
        #expect(pane.style.statuses?.map(\.symbol) == [" ", "r", "x"])
        let open = LivePreviewStyler(theme: LumiTheme.defaultDark.tokens, options: LivePreviewOptions())
        #expect(open.statusSet == nil && open.style.statuses == nil)
        #expect(LivePreviewOptions(statusBook: book) != LivePreviewOptions())
    }

    // MARK: Outside edits reload a clean editor live

    @Test("an outside edit reloads the editor as one ranged edit: cursor mapped, no scroll, a remote flash, own undo dropped")
    func externalReload() {
        let before = "# Título\n\nprimeira linha\nsegunda linha\n"
        let c = VimController(initialText: before)
        let surface = ReloadSurface(before)
        c.surface = surface
        var pushed: String?
        c.onTextChange = { pushed = $0 }
        // Cursor on "segunda".
        let cursor = (before as NSString).range(of: "segunda").location
        c.revealUTF16Offset(cursor)
        c.state.history.push(.init(text: "antes", cursor: 0))
        surface.scrolled = false

        // The TUI inserted a line above the cursor.
        let after = "# Título\n\nprimeira linha\nlinha nova do TUI\nsegunda linha\n"
        c.applyExternalReload(after)

        #expect(c.buffer.text == after)
        #expect(surface.storage as String == after)
        #expect(pushed == after)
        let mapped = (after as NSString).range(of: "segunda").location
        #expect(c.cursorUTF16Offset == mapped)
        #expect(surface.scrolled == false)
        #expect(surface.remoteFlashes.count == 1)
        let flashed = surface.remoteFlashes[0].map { (after as NSString).substring(with: $0) }.joined()
        #expect(flashed.contains("linha nova do TUI"))
        // Undo would have put the outside change back: its snapshots go.
        #expect(c.state.history.undo.isEmpty)

        // The same text again: nothing happens.
        c.applyExternalReload(after)
        #expect(surface.remoteFlashes.count == 1)
    }

    @Test("with vim off, an outside reload is one minimal edit and the caret stays on its text")
    func plainReload() throws {
        let old = "alfa\nbeta\ngama\n"
        let new = "alfa\nlinha do TUI\nbeta\ngama\n"
        let caret = NSRange(location: (old as NSString).range(of: "gama").location, length: 0)
        let r = try #require(PlainTextReload.plan(from: old, to: new, selection: caret))
        #expect(r.edit.length == 0 && r.edit.replacement == "linha do TUI\n")
        #expect(r.selection.location == (new as NSString).range(of: "gama").location)
        // A selection spanning the change grows with it; one after a
        // deletion moves back; nothing to do for the same text.
        let sel = NSRange(location: 0, length: (old as NSString).length)
        #expect(PlainTextReload.plan(from: old, to: new, selection: sel)?.selection.length == (new as NSString).length)
        let shorter = "beta\ngama\n"
        #expect(PlainTextReload.plan(from: old, to: shorter, selection: caret)?.selection.location == (shorter as NSString).range(of: "gama").location)
        #expect(PlainTextReload.plan(from: old, to: old, selection: caret) == nil)
        // Applied to a text view: the storage changes in place, the caret
        // follows, nothing else moves.
        #if canImport(AppKit)
        let tv = NSTextView()
        tv.string = old
        tv.setSelectedRange(caret)
        tv.textStorage?.replaceCharacters(in: NSRange(location: r.edit.location, length: r.edit.length), with: r.edit.replacement)
        tv.setSelectedRange(r.selection)
        #expect(tv.string == new)
        #expect((tv.string as NSString).substring(with: NSRange(location: tv.selectedRange().location, length: 4)) == "gama")
        #endif
    }

    #if canImport(AppKit)
    @Test("a reader flashes the blocks an outside change touched, once per change, without scrolling")
    func readerChangeFlash() throws {
        let text = "# Título\n\nprimeiro parágrafo\n\nlinha nova\n\nsegundo parágrafo\n"
        let c = MarkdownDocumentController()
        c.scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        c.update(header: nil, document: MarkdownParser.parse(text), style: MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens),
                 readingWidth: 560, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0, source: text)
        c.textView.sizeToFit()
        let before = c.textView.subviews.count
        let origin = c.scrollView.contentView.bounds.origin
        #expect(c.flashSourceLines(4...5))
        #expect(c.textView.subviews.count == before + 1)
        let flash = try #require(c.textView.subviews.last)
        // The flash sits on the third block, below the first two.
        #expect(flash.frame.minY > 0 && flash.frame.height >= 20)
        #expect(c.scrollView.contentView.bounds.origin == origin)
        // One flash per change id.
        c.requestChangeFlash(MarkdownChangeFlash(id: 7, text: text, lines: 4...5))
        #expect(c.lastChangeFlash == 7)
        c.requestChangeFlash(MarkdownChangeFlash(id: 7, text: text, lines: 4...5))
        #expect(c.lastChangeFlash == 7)
        c.requestChangeFlash(nil)
        #expect(c.lastChangeFlash == 7)
    }
    #endif

    @Test("a live (CRDT) editor never takes a file reload — its changes come from the document")
    func externalReloadSkipsDocuments() {
        let doc = ReloadDocument("abc")
        let c = VimController(document: doc)
        c.bindDocument()
        c.applyExternalReload("abc def")
        #expect(c.buffer.text == "abc")
    }
}

@MainActor
private final class ReloadDocument: CollaborativeDocument {
    var text: String
    var isEditable = true
    var changeHandler: ((DocumentChange) -> Void)?
    init(_ text: String) { self.text = text }
    func applyLocal(_ edits: [TextEdit]) { text = TextEdit.apply(edits, to: text) }
    func undo() -> Bool { false }
    func redo() -> Bool { false }
    func breakUndoGroup() {}
}
