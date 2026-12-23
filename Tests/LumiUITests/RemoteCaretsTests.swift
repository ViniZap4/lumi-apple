#if canImport(AppKit)
import AppKit
import Testing
import LumiKit
@testable import LumiUI

@Suite("Remote carets — collaborators in the Mac editor", .serialized)
@MainActor
struct RemoteCaretsTests {
    static let text = """
    # Field notes

    Lumi keeps notes as plain markdown,
    portable and readable anywhere.
    Two people can edit the same line at once.
    """

    static func cursor(_ id: UInt64, _ name: String, _ color: String, anchor: Int, head: Int, mode: PeerMode = .none) -> RemoteCursor {
        RemoteCursor(clientID: id, name: name, color: color, colorLight: color + "33", anchor: anchor, head: head, mode: mode)
    }

    /// Maya in NORMAL on "keeps", Rui in VISUAL over "plain markdown",
    /// Lia in REPLACE on "Two", Ivo in INSERT on "edit".
    static func modePeers(in text: String) -> [RemoteCursor] {
        let ns = text as NSString
        let keeps = ns.range(of: "keeps").location
        let plain = ns.range(of: "plain markdown")
        let two = ns.range(of: "Two").location
        let edit = ns.range(of: "edit").location
        return [
            cursor(11, "Maya", "#f7768e", anchor: keeps, head: keeps, mode: .normal),
            cursor(22, "Rui", "#9ece6a", anchor: plain.location, head: NSMaxRange(plain), mode: .visual),
            cursor(33, "Lia", "#e0af68", anchor: two, head: two, mode: .replace),
            cursor(44, "Ivo", "#7dcfff", anchor: edit, head: edit, mode: .insert),
        ]
    }

    static func peers(in text: String) -> [RemoteCursor] {
        let ns = text as NSString
        let keeps = ns.range(of: "keeps").location
        let plain = ns.range(of: "plain markdown")
        return [
            cursor(11, "Maya", "#f7768e", anchor: keeps, head: keeps),
            cursor(22, "Rui", "#9ece6a", anchor: plain.location, head: NSMaxRange(plain)),
        ]
    }

    @Test("a peer's caret sits on its offset's cell; the selection is tinted")
    func placement() {
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        let cursors = Self.peers(in: Self.text)
        view.showRemoteCursors(RemoteCursorUpdate(cursors: cursors, moved: [11, 22]))
        let carets = view.remoteCarets.caretViews
        #expect(carets.count == 2)
        let cell = try! #require(view.cellRect(for: NSRange(location: cursors[0].head, length: 0)))
        #expect(carets[11]?.frame == RemoteCaretView.frame(for: cell))
        #expect(view.remoteCarets.selectionView.spans.count == 1)
        // Peer views sit under the local vim cursor.
        let idx = { (v: NSView) in view.subviews.firstIndex(of: v) ?? -1 }
        #expect(idx(carets[11]!) < idx(view.cursorView))
        #expect(idx(view.remoteCarets.selectionView) < idx(view.cursorView))
        // Tags show on arrival.
        #expect(view.remoteCarets.tagViews[11]?.alphaValue == 1)
    }

    @Test("local typing shifts carets in place; a peer leaving removes its views")
    func shiftAndLeave() {
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        var cursors = Self.peers(in: Self.text)
        view.showRemoteCursors(RemoteCursorUpdate(cursors: cursors, moved: [11, 22]))
        let before = view.remoteCarets.caretViews[11]!.frame
        view.applyEdits([TextEdit(location: cursors[0].head, length: 0, replacement: "really ")])
        cursors = RemoteCursorMath.map(cursors, through: [TextEdit(location: cursors[0].head, length: 0, replacement: "really ")], sticksLeft: [:])
        view.showRemoteCursors(RemoteCursorUpdate(cursors: cursors, moved: []))
        let after = view.remoteCarets.caretViews[11]!.frame
        #expect(after.minX > before.minX)
        #expect(view.remoteCarets.caretViews[11]?.layer?.animation(forKey: "glide") == nil)
        view.showRemoteCursors(RemoteCursorUpdate(cursors: [cursors[1]], moved: []))
        #expect(view.remoteCarets.caretViews.count == 1)
        #expect(view.subviews.filter { $0 is RemoteCaretView }.count == 1)
    }

    @Test("idle: the tag fades and the caret dims to 45 %")
    func idle() {
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        view.remoteCarets.timersEnabled = false
        view.showRemoteCursors(RemoteCursorUpdate(cursors: Self.peers(in: Self.text), moved: [11]))
        view.remoteCarets.hideTag(11)
        view.remoteCarets.dim(11)
        #expect(view.remoteCarets.tagViews[11]?.alphaValue == 0)
        #expect(view.remoteCarets.caretViews[11]?.alphaValue == RemoteCaretTiming.idleAlpha)
        // Hovering the caret brings the name back.
        let f = view.remoteCarets.caretViews[11]!.frame
        view.remoteCarets.hover(at: CGPoint(x: f.midX, y: f.midY))
        #expect(view.remoteCarets.tagViews[11]?.alphaValue == 1)
    }

    @Test("the person's own other window: a quieter caret, and a tag only when it is pointed at, without a name")
    func ownWindow() throws {
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        view.remoteCarets.timersEnabled = false
        var mine = Self.peers(in: Self.text)[0]
        mine.isOwn = true
        view.showRemoteCursors(RemoteCursorUpdate(cursors: [mine], moved: [11]))
        let caret = try #require(view.remoteCarets.caretViews[11]), tag = try #require(view.remoteCarets.tagViews[11])
        #expect(abs(caret.alphaValue - RemoteCaretTiming.ownAlpha) < 0.01 && tag.alphaValue == 0)
        view.remoteCarets.hover(at: CGPoint(x: caret.frame.midX, y: caret.frame.midY))
        #expect(tag.alphaValue == 1 && tag.name == L("editor.peer.you") && !tag.name.contains("Maya"))
    }

    @Test("the caret keeps the peer's mode: block over the character, underline, line; visual blocks the last selected character")
    func modeShapes() throws {
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        let peers = Self.modePeers(in: Self.text)
        view.showRemoteCursors(RemoteCursorUpdate(cursors: peers, moved: [11, 22, 33, 44]))
        let carets = view.remoteCarets.caretViews
        #expect(carets[11]?.shape == .block)
        #expect(carets[22]?.shape == .block)
        #expect(carets[33]?.shape == .underline)
        #expect(carets[44]?.shape == .bar)
        let k = try #require(view.cellRect(for: NSRange(location: peers[0].head, length: 1)))
        #expect(carets[11]?.frame == RemoteCaretView.frame(for: k, shape: .block))
        #expect(carets[11]?.glyph?.string == "k")
        // Forward visual: the block sits on the last selected character.
        let n = try #require(view.cellRect(for: NSRange(location: peers[1].head - 1, length: 1)))
        #expect(carets[22]?.frame == RemoteCaretView.frame(for: n, shape: .block))
        #expect(carets[22]?.glyph?.string == "n")
        // A mode change re-shapes in place.
        var moved = peers
        moved[0].mode = .insert
        view.showRemoteCursors(RemoteCursorUpdate(cursors: moved, moved: [11]))
        #expect(carets[11]?.shape == .bar)
        let bar = try #require(view.cellRect(for: NSRange(location: peers[0].head, length: 0)))
        #expect(carets[11]?.frame == RemoteCaretView.frame(for: bar))
    }

    @Test("the name tag holds 1.5 s and hangs below a caret on the first visible line")
    func tagPlacement() throws {
        #expect(RemoteCaretTiming.tagHold == 1.5)
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        view.showRemoteCursors(RemoteCursorUpdate(cursors: [Self.cursor(11, "Maya", "#f7768e", anchor: 2, head: 2)], moved: [11]))
        let tag = try #require(view.remoteCarets.tagViews[11])
        let caret = try #require(view.remoteCarets.caretViews[11])
        #expect(tag.frame.minY + RemoteNameTagView.shadowPad >= view.visibleRect.minY)
        #expect(tag.frame.midY > caret.frame.minY)
    }

    static let pane = CGRect(x: 0, y: 100, width: 400, height: 200)
    static let size = CGSize(width: 60, height: 17)

    @Test("a tag: above, else below, else nowhere; whole inside the pane")
    func spots() throws {
        func spot(_ x: CGFloat, _ y: CGFloat, _ avoid: [CGRect] = []) -> RemoteTagSpot? {
            RemoteTagSpot.place(caret: CGRect(x: x, y: y, width: 0, height: 18), size: Self.size, pane: Self.pane, avoid: avoid)
        }
        let above = try #require(spot(50, 200))
        #expect(above == RemoteTagSpot(box: CGRect(x: 48, y: 184, width: 60, height: 17)))
        // The first visible line.
        #expect(spot(50, 105)?.below == true)
        // At the sides: pushed in, and pointing at nothing.
        #expect(spot(398, 200) == RemoteTagSpot(box: CGRect(x: 336, y: 184, width: 60, height: 17), aside: true))
        #expect(spot(1, 200)?.box.minX == 4)
        // Scrolled away.
        #expect(spot(50, 60) == nil && spot(50, 310) == nil && spot(-20, 200) == nil)
        // The line typed on is just above, then on both sides.
        let up = CGRect(x: 0, y: 185, width: 400, height: 12), down = CGRect(x: 0, y: 221, width: 400, height: 12)
        #expect(spot(50, 200, [up])?.below == true && spot(50, 200, [down])?.below == false)
        #expect(spot(50, 200, [up, down]) == nil)
        // Another tag there already; one beside it does not matter.
        #expect(spot(60, 200, [above.box])?.below == true)
        #expect(spot(120, 200, [above.box])?.below == false)
        #expect(RemoteTagSpot.width(in: Self.pane) == 240 && RemoteTagSpot.width(in: CGRect(x: 0, y: 0, width: 100, height: 9)) == 92)
    }

    static func pill(_ v: RemoteNameTagView) -> CGRect { v.frame.insetBy(dx: RemoteNameTagView.shadowPad, dy: RemoteNameTagView.shadowPad) }

    @Test("people at the same place: their tags never lie on each other; a third has no room until one goes")
    func crowd() throws {
        let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        view.focusOverride = false
        let overlay = view.remoteCarets
        overlay.timersEnabled = false
        let at = (Self.text as NSString).range(of: "portable").location
        let all = [Self.cursor(1, "Maya", "#f7768e", anchor: at, head: at), Self.cursor(2, "Rui", "#9ece6a", anchor: at, head: at),
                   Self.cursor(3, "Lia", "#e0af68", anchor: at, head: at)]
        view.showRemoteCursors(RemoteCursorUpdate(cursors: all, moved: [1, 2, 3]))
        let tags = overlay.tagViews
        #expect(!tags[1]!.isHidden && !tags[2]!.isHidden && tags[3]!.isHidden)
        #expect(!Self.pill(tags[1]!).intersects(Self.pill(tags[2]!)))
        #expect(tags[1]!.corner == .bottomLeft && tags[2]!.corner == .topLeft)
        // The first one's tag goes: the third takes the place.
        overlay.hideTag(1)
        overlay.relayoutNow()
        #expect(!tags[3]!.isHidden && !Self.pill(tags[2]!).intersects(Self.pill(tags[3]!)))
    }

    @Test("the line being typed on is not covered, and only by whoever has the keyboard")
    func typingLine() throws {
        let (view, c, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: 520, height: 220))
        view.remoteCarets.timersEnabled = false
        let ns = Self.text as NSString
        let at = ns.range(of: "portable").location, above = ns.range(of: "Lumi keeps").location
        view.showRemoteCursors(RemoteCursorUpdate(cursors: [Self.cursor(1, "Maya", "#f7768e", anchor: at, head: at)], moved: [1]))
        let tag = try #require(view.remoteCarets.tagViews[1])
        #expect(tag.corner == .bottomLeft)
        // "Lumi keeps…", right above.
        c.send(.character("j"))
        c.send(.character("j"))
        #expect(c.cursorUTF16Offset == above)
        view.updateCursor()
        view.remoteCarets.relayoutNow()
        let line = try #require(view.remoteLocalLine)
        #expect(tag.corner == .topLeft && !Self.pill(tag).intersects(line.insetBy(dx: 0, dy: 3)))
        view.focusOverride = false
        view.remoteCarets.relayoutNow()
        #expect(view.remoteLocalLine == nil && tag.corner == .bottomLeft)
    }

    @Test("a long name is cut to 240, and to a narrow pane")
    func longName() throws {
        for (width, most) in [(520.0, 240.0), (160.0, 152.0)] {
            let (view, _, _) = ParityRenderTests.editor(Self.text, theme: .tokyoNight, size: NSSize(width: width, height: 220))
            let at = (Self.text as NSString).range(of: "anywhere").location
            view.showRemoteCursors(RemoteCursorUpdate(cursors: [Self.cursor(1, String(repeating: "Maria ", count: 12), "#f7768e", anchor: at, head: at)], moved: [1]))
            let tag = try #require(view.remoteCarets.tagViews[1])
            #expect(!tag.isHidden && Self.pill(tag).width <= most + 0.5 && Self.pill(tag).width > most - 20)
            #expect(view.visibleRect.contains(Self.pill(tag)))
        }
    }

    @Test("the glide spring settles within 220 ms")
    func glideBudget() {
        let a = CASpringAnimation(keyPath: "position")
        a.mass = 1
        a.stiffness = LumiSpring.glide.stiffness
        a.damping = LumiSpring.glide.damping
        #expect(min(a.settlingDuration, RemoteCaretTiming.maxGlide) <= 0.22)
        #expect(remoteColor("#f7768e33").alphaComponent < 0.25)
    }

    /// Offscreen PNGs (LUMI_RENDER_DIR): Source and Live Preview, dark
    /// and light, with a caret + tag and a tinted selection.
    @Test("render remote carets")
    func render() throws {
        guard ParityRenderTests.dir != nil else { return }
        let cases: [(LumiTheme, Bool, String)] = [
            (.tokyoNight, false, "remote-carets-source-dark"),
            (.catppuccinLatte, false, "remote-carets-source-light"),
            (.tokyoNight, true, "remote-carets-live-dark"),
        ]
        for (theme, live, name) in cases {
            let size = NSSize(width: 560, height: 220)
            let (view, c, scroll): (VimAppKitTextView, VimController, NSScrollView)
            if live {
                (view, c, scroll) = LivePreviewEditorTests.editor(Self.text, theme: theme, size: size)
            } else {
                (view, c, scroll) = ParityRenderTests.editor(Self.text, theme: theme, size: size)
            }
            ParityRenderTests.applyHighlights(view, c, theme: theme)
            view.remoteCaretRing = MarkdownPalette.concrete(theme.tokens.background)
            view.remoteCarets.timersEnabled = false
            view.showRemoteCursors(RemoteCursorUpdate(cursors: Self.peers(in: Self.text), moved: [11, 22]))
            // Rui's tag already faded (idle), Maya just moved.
            view.remoteCarets.hideTag(22)
            try ParityRenderTests.png(scroll, name, background: MarkdownPalette.concrete(theme.tokens.background))
        }
    }

    /// Offscreen PNGs of the mode-shaped carets (CRDT protocol §4.5):
    /// block (NORMAL), tinted range + block (VISUAL), underline
    /// (REPLACE), line (INSERT).
    @Test("render mode-shaped remote carets")
    func renderModes() throws {
        guard ParityRenderTests.dir != nil else { return }
        let cases: [(LumiTheme, Bool, String)] = [
            (.tokyoNight, false, "cursor-mac-modes-source-dark"),
            (.catppuccinLatte, false, "cursor-mac-modes-source-light"),
            (.tokyoNight, true, "cursor-mac-modes-live-dark"),
        ]
        for (theme, live, name) in cases {
            let size = NSSize(width: 560, height: 220)
            let (view, c, scroll): (VimAppKitTextView, VimController, NSScrollView)
            if live {
                (view, c, scroll) = LivePreviewEditorTests.editor(Self.text, theme: theme, size: size)
            } else {
                (view, c, scroll) = ParityRenderTests.editor(Self.text, theme: theme, size: size)
            }
            ParityRenderTests.applyHighlights(view, c, theme: theme)
            view.remoteCaretRing = MarkdownPalette.concrete(theme.tokens.background)
            view.remoteCarets.timersEnabled = false
            view.showRemoteCursors(RemoteCursorUpdate(cursors: Self.modePeers(in: Self.text), moved: [11, 22, 33, 44]))
            view.remoteCarets.hideTag(22)
            view.remoteCarets.hideTag(44)
            try ParityRenderTests.png(scroll, name, background: MarkdownPalette.concrete(theme.tokens.background))
        }
    }
}
#endif
