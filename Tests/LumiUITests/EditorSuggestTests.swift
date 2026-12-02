#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Editor suggestions on the real TextKit 2 view, offscreen (no window,
/// no focus): the popup only while typing, the keys while it is open
/// (first Esc closes it and stays in INSERT), accept as one ranged op
/// and one undo step, the per-presentation settings, read-only sessions.
@Suite("Editor suggestions — AppKit, offscreen", .serialized)
@MainActor
struct EditorSuggestTests {
    static let notes = [
        SuggestNote(id: "a", path: "projects/lumi.md", title: "Lumi roadmap", updatedAt: Date(timeIntervalSince1970: 300)),
        SuggestNote(id: "b", path: "inbox.md", title: "Inbox", updatedAt: Date(timeIntervalSince1970: 900)),
        SuggestNote(id: "c", path: "diário/日記.md", title: "日記", updatedAt: Date(timeIntervalSince1970: 100)),
    ]

    static func store() -> SuggestIndexStore {
        let s = SuggestIndexStore()
        s.setIndex(SuggestIndex.build(notes: notes, texts: ["inbox.md": "#projeto #lumi\n## Ideias", "projects/lumi.md": "#projeto"],
                                      files: ["img/capa.png"]))
        return s
    }

    static func make(_ text: String, doc: FakeDocument? = nil, theme: LumiTheme = .tokyoNight,
                     size: NSSize = NSSize(width: 520, height: 260)) -> (VimAppKitTextView, VimController, NSScrollView) {
        let c = doc.map { VimController(document: $0) } ?? VimController(initialText: text)
        c.bindDocument()
        c.setFileName("notes/today.md")
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: size))
        scroll.drawsBackground = false
        let view = VimAppKitTextView(usingTextLayoutManager: true)
        view.styler = EditorStyler(theme: theme.tokens, fontSize: 13)
        view.minSize = .zero
        view.maxSize = NSSize(width: 1e6, height: 1e6)
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        view.frame = NSRect(origin: .zero, size: size)
        view.textContainerInset = NSSize(width: 14, height: 14)
        view.drawsBackground = false
        scroll.documentView = view
        view.focusOverride = true
        view.attach(c)
        view.suggest.configure(enabled: c.isEditable, store: store(), theme: theme.tokens)
        return (view, c, scroll)
    }

    /// Types through the engine, then runs the refresh the keyDown hook
    /// schedules (synchronously, as the next runloop turn would).
    static func type(_ c: VimController, _ view: VimAppKitTextView, _ s: String) {
        for ch in s {
            switch ch {
            case "⎋": c.send(.escape)
            default: c.send(.character(ch))
            }
        }
        view.suggest.refresh(mayOpen: true)
    }

    static func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    static let esc = key(53, "\u{1b}")
    static let tab = key(48, "\t")
    static let down = key(125, "\u{F701}")
    static let ctrlP = key(35, "p", .control)
    static let ctrlY = key(16, "y", .control)
    static let enter = key(36, "\r")

    @Test("opens in INSERT after a trigger; first Esc closes only the popup, second leaves INSERT")
    func escape() {
        let (view, c, _) = Self.make("")
        Self.type(c, view, "i[[")
        #expect(view.suggest.isOpen)
        #expect(view.suggest.items.map(\.label) == ["Inbox", "Lumi roadmap", "日記"])
        view.keyDown(with: Self.esc)
        #expect(!view.suggest.isOpen)
        #expect(c.state.mode == .insert)
        view.keyDown(with: Self.esc)
        #expect(c.state.mode == .normal)
    }

    @Test("never opens or takes keys in NORMAL mode")
    func normalMode() {
        let (view, c, _) = Self.make("see [[ro")
        Self.type(c, view, "$")
        #expect(c.state.mode == .normal)
        #expect(!view.suggest.isOpen)
        // With the popup closed the keys reach vim untouched.
        view.keyDown(with: Self.esc)
        #expect(c.state.mode == .normal)
    }

    @Test("↓ / Ctrl-p move, Tab accepts as ONE ranged op; caret after it, still INSERT")
    func accept() {
        let doc = FakeDocument("x  y")
        let (view, c, _) = Self.make(doc.text, doc: doc)
        Self.type(c, view, "la[[ro")
        #expect(view.suggest.items.first?.label == "Lumi roadmap")
        view.keyDown(with: Self.down)
        #expect(view.suggest.selected == 1 || view.suggest.items.count == 1)
        view.keyDown(with: Self.ctrlP)
        #expect(view.suggest.selected == 0)
        let before = doc.localOps.count
        view.keyDown(with: Self.tab)
        #expect(!view.suggest.isOpen)
        #expect(doc.text == "x [Lumi roadmap](../projects/lumi.md) y")
        #expect(doc.localOps.count == before + 1)
        #expect(doc.localOps.last?.count == 1)
        #expect(doc.localOps.last?.first?.location == 3) // `[` is kept
        #expect(c.state.mode == .insert)
        #expect(c.cursorUTF16Offset == ("x [Lumi roadmap](../projects/lumi.md)" as NSString).length)
        #expect(view.string == doc.text)
    }

    @Test("local note: the accepted completion undoes in one step")
    func undo() {
        let (view, c, _) = Self.make("tag ")
        Self.type(c, view, "A#pro")
        #expect(view.suggest.items.first?.insert == "projeto")
        view.suggest.handle(.accept)
        #expect(c.buffer.text == "tag #projeto")
        Self.type(c, view, "⎋u")
        #expect(c.buffer.text == "tag #pro")
    }

    @Test("tags after CJK and emoji: UTF-16 offsets line up")
    func cjk() {
        let (view, c, _) = Self.make("日記😀 ")
        Self.type(c, view, "A#lu")
        view.suggest.handle(.accept)
        #expect(c.buffer.text == "日記😀 #lumi")
        #expect(c.cursorUTF16Offset == ("日記😀 #lumi" as NSString).length)
    }

    @Test("settings: Source and Live gate separately; off → nothing opens; Ctrl-Space still does")
    func gating() {
        #expect(SuggestGate.enabled(.source, inSource: true, inLive: false))
        #expect(!SuggestGate.enabled(.source, inSource: false, inLive: true))
        #expect(SuggestGate.enabled(.live(LivePreviewOptions()), inSource: false, inLive: true))
        #expect(!SuggestGate.enabled(.live(LivePreviewOptions()), inSource: true, inLive: false))
        let (view, c, _) = Self.make("")
        view.suggest.configure(enabled: false, store: Self.store(), theme: LumiTheme.tokyoNight.tokens)
        Self.type(c, view, "i[[")
        #expect(!view.suggest.isOpen)
        view.suggest.refresh(mayOpen: true, explicit: true)
        #expect(view.suggest.isOpen)
    }

    @Test("read-only session: no popup")
    func readOnly() {
        let doc = FakeDocument("see [[")
        doc.isEditable = false
        let (view, _, _) = Self.make(doc.text, doc: doc)
        view.suggest.configure(enabled: true, store: Self.store(), theme: LumiTheme.tokyoNight.tokens)
        view.suggest.refresh(mayOpen: true, explicit: true)
        #expect(!view.suggest.isOpen)
    }

    @Test("popup placement: below the caret, flipped above near the bottom, kept inside")
    func placement() {
        let vis = NSRect(x: 0, y: 0, width: 400, height: 300)
        let below = EditorSuggest.place(size: NSSize(width: 340, height: 100), anchor: NSRect(x: 50, y: 20, width: 8, height: 16), visible: vis)
        #expect(below.minY == 38)
        let above = EditorSuggest.place(size: NSSize(width: 340, height: 100), anchor: NSRect(x: 380, y: 260, width: 8, height: 16), visible: vis)
        #expect(above.maxY <= 260)
        #expect(above.maxX <= 400)
        #expect(SuggestPopupView.windowStart(selected: 10, count: 20) == 3)
        #expect(SuggestPopupView.windowStart(selected: 2, count: 20) == 0)
    }

    /// Offscreen render of the popup over the editor, both themes. Not a
    /// baseline comparison; `LUMI_RENDER_DIR` writes the PNGs for review.
    @Test("offscreen render", arguments: [LumiTheme.tokyoNight, .catppuccinLatte])
    func render(theme: LumiTheme) throws {
        let (view, c, scroll) = Self.make("# Diário\n\nHoje: tudo calmo.", theme: theme, size: NSSize(width: 520, height: 400))
        Self.type(c, view, "Go> [!")
        #expect(view.suggest.isOpen)
        let popup = try #require(view.suggest.popupView)
        #expect(popup.superview === view)
        #expect(popup.frame.height == SuggestPopupView.height(rows: 11, section: true))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let rep = try #require(Snapshot.render(scroll, background: SnapshotTests.bg(theme)))
        // The popup paints its overlay background: the pixel at its
        // centre differs from the editor background.
        let p = popup.convert(NSPoint(x: popup.bounds.midX, y: popup.bounds.midY), to: scroll)
        let y = Int(scroll.isFlipped ? p.y : scroll.bounds.height - p.y)
        let color = try #require(rep.colorAt(x: Int(p.x), y: y))
        let bg = SnapshotTests.bg(theme).usingColorSpace(.deviceRGB)!
        let dc = color.usingColorSpace(.deviceRGB)!
        #expect(abs(dc.redComponent - bg.redComponent) + abs(dc.greenComponent - bg.greenComponent)
                + abs(dc.blueComponent - bg.blueComponent) > 0.01)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"], let data = Snapshot.png(rep) {
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("suggest-popup-\(theme.rawValue).png"))
        }
    }

    // MARK: Suggestions v2

    @Test("words are soft: Enter closes the popup and makes the new line; Tab accepts as one ranged op")
    func softWords() {
        let doc = FakeDocument("projeto projeto\n")
        let (view, c, _) = Self.make(doc.text, doc: doc)
        view.suggest.scanWordsNow()
        Self.type(c, view, "GApro")
        #expect(view.suggest.isOpen)
        #expect(view.suggest.items.first?.kind == .word)
        #expect(view.suggest.items.first?.label == "projeto")
        view.keyDown(with: Self.enter)
        #expect(!view.suggest.isOpen)
        #expect(doc.text == "projeto projeto\npro\n")
        #expect(c.state.mode == .insert)

        Self.type(c, view, "pro")
        #expect(view.suggest.isOpen)
        let before = doc.localOps.count
        view.keyDown(with: Self.tab)
        #expect(doc.text == "projeto projeto\npro\nprojeto")
        #expect(doc.localOps.count == before + 1)
        #expect(doc.localOps.last?.count == 1)
    }

    @Test("Esc on a soft popup closes it and leaves INSERT in one press; it stays closed for that word")
    func softEscape() {
        let (view, c, _) = Self.make("projeto e programa\n")
        view.suggest.scanWordsNow()
        Self.type(c, view, "GApro")
        #expect(view.suggest.isOpen)
        view.keyDown(with: Self.esc)
        #expect(!view.suggest.isOpen)
        #expect(c.state.mode == .normal)
        Self.type(c, view, "aj")
        #expect(!view.suggest.isOpen)
        Self.type(c, view, " pro")
        #expect(view.suggest.isOpen)
    }

    @Test("closers: Ctrl-y closes **; a manual link label becomes [x]() and the note picker opens inside")
    func closers() {
        let (view, c, _) = Self.make("")
        Self.type(c, view, "i**negrito")
        #expect(view.suggest.items.map(\.label) == ["Fechar **"])
        view.keyDown(with: Self.ctrlY)
        #expect(c.buffer.text == "**negrito**")
        #expect(c.cursorUTF16Offset == 11)

        let doc = FakeDocument("")
        let (lv, lc, _) = Self.make(doc.text, doc: doc)
        Self.type(lc, lv, "iver [texto")
        #expect(lv.suggest.items.first?.insert == "]()")
        let before = doc.localOps.count
        lv.keyDown(with: Self.tab)
        #expect(doc.text == "ver [texto]()")
        #expect(doc.localOps.count == before + 1)
        #expect(lc.cursorUTF16Offset == 12)              // between ( and )
        lv.suggest.refresh(mayOpen: true)            // the scheduled re-run
        #expect(lv.suggest.isOpen)
        #expect(lv.suggest.items.first?.kind == .note)
        lv.keyDown(with: Self.tab)
        #expect(doc.text == "ver [texto](../inbox.md)")
    }

    @Test("snippets are hard items: Enter accepts; caret lands on $0")
    func snippets() {
        let (view, c, _) = Self.make("")
        Self.type(c, view, "i/tab")
        #expect(view.suggest.items.first?.label == "Tabela")
        view.keyDown(with: Self.enter)
        #expect(c.buffer.text == "| Coluna 1 | Coluna 2 |\n| -------- | -------- |\n|          |          |")
        #expect(c.cursorUTF16Offset == 50)
        #expect(c.state.mode == .insert)
    }

    @Test("a bare / opens the snippet menu (line start, after a space, list / quote / task markers); soft until a letter")
    func bareSlash() {
        let opts = SuggestOptions(bareSlash: true)
        for prefix in ["", "texto ", "- ", "> ", "- [ ] ", "1. "] {
            let (view, c, _) = Self.make("")
            view.suggest.configure(enabled: true, store: Self.store(), theme: LumiTheme.tokyoNight.tokens, options: opts)
            Self.type(c, view, "i" + prefix + "/")
            #expect(view.suggest.isOpen, "\(prefix)/")
            #expect(view.suggest.items.contains { $0.kind == .snippet }, "\(prefix)/")
        }
        // Not inside a word or a path.
        let (pv, pc, _) = Self.make("")
        pv.suggest.configure(enabled: true, store: Self.store(), theme: LumiTheme.tokyoNight.tokens, options: opts)
        Self.type(pc, pv, "ia/")
        #expect(!pv.suggest.isOpen)
        // Soft: Enter closes and makes the new line.
        let (view, c, _) = Self.make("")
        view.suggest.configure(enabled: true, store: Self.store(), theme: LumiTheme.tokyoNight.tokens, options: opts)
        Self.type(c, view, "i/")
        #expect(view.suggest.isOpen)
        view.keyDown(with: Self.enter)
        #expect(c.buffer.text == "/\n")
        // A letter makes it a hard query: Enter accepts.
        Self.type(c, view, "/tab")
        #expect(view.suggest.items.first?.label == "Tabela")
        view.keyDown(with: Self.enter)
        #expect(c.buffer.text.hasPrefix("/\n| Coluna 1 | Coluna 2 |"))
    }

    @Test("settings sub-toggles: words / snippets / closers off never open")
    func subToggles() {
        let (view, c, _) = Self.make("projeto\n")
        view.suggest.configure(enabled: true, store: Self.store(), theme: LumiTheme.tokyoNight.tokens,
                               options: SuggestOptions(words: false, snippets: false, closers: false))
        view.suggest.scanWordsNow()
        Self.type(c, view, "GA/tab")
        #expect(!view.suggest.isOpen)
        Self.type(c, view, " **neg")
        #expect(!view.suggest.isOpen)
        Self.type(c, view, " pro")
        #expect(!view.suggest.isOpen)
        Self.type(c, view, " [[")
        #expect(view.suggest.isOpen)                 // the §13 providers stay on
    }
}
#endif
