import Testing
import SwiftUI
import LumiKit
@testable import LumiUI

#if canImport(AppKit)
import AppKit
import ObjectiveC

/// The vim visual selection must actually be *drawn*: the real
/// `VimEditor` (SwiftUI → `VimTextViewBridge` → TextKit 2 text view) in an
/// offscreen window that reports itself key, keys sent through the
/// controller and through `keyDown`, the layer tree rendered to a bitmap
/// and the selected glyph cells sampled against unselected ones. Nothing
/// is shown on screen. The parent re-renders on every status change, as
/// the app's chrome does.
///
/// `CALayer.render(in:)` redraws every view from scratch, so a bitmap
/// alone cannot see a view whose cached drawing went stale: that is how
/// the first version of these tests passed while the Mac showed no
/// selection at all (TextKit 2 never redrew the fragments after the
/// rendering attribute changed). Every check therefore also asserts that
/// the view drawing each changed cell was *redisplayed* by the window's
/// normal display pass (`DrawLedger`), which is what reaches the screen.
@Suite("Vim visual selection — drawn, offscreen")
@MainActor
struct VisualSelectionRenderTests {
    static let text = "hello world again\nsecond line here\nthird line"

    @MainActor
    final class Harness {
        let window: NSWindow
        let host: NSView
        var controller: VimController?
        let theme: ThemeTokens

        init(text: String = VisualSelectionRenderTests.text, presentation: EditorPresentation, theme: ThemeTokens = LumiTheme.tokyoNight.tokens, focused: Bool = true, numbers: Bool = false) {
            _ = NSApplication.shared
            self.theme = theme
            let keyWindow = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            keyWindow.isReleasedWhenClosed = false
            keyWindow.pretendsKey = focused
            window = keyWindow
            let box = Box()
            let root = Host(text: text, presentation: presentation, numbers: numbers, model: model)
                .environment(\.theme, theme)
                .environment(\.lumiMotion, false)
                .environment(\.vimControllerSink, { box.controller = $0 })
                .frame(width: 640, height: 320)
                .background(theme.background)
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
            window.contentView = hosting
            host = hosting
            pump()
            controller = box.controller
            if focused, let tv = textView { window.makeFirstResponder(tv) }
            pump()
        }

        final class Box { var controller: VimController? }

        /// Chrome state the editor reports into, as the app does
        /// (`onStatusChange` → `appState.liveVimStatus`): every key
        /// re-renders the parent and re-runs `updateNSView`.
        @Observable final class Model { var status: VimStatus?; var mode: VimMode? }
        let model = Model()

        struct Host: View {
            let text: String
            let presentation: EditorPresentation
            let numbers: Bool
            let model: Model
            var body: some View {
                VStack(spacing: 0) {
                    VimEditor(text: .constant(text), onModeChange: { model.mode = $0 }, showLineNumbers: numbers,
                              relativeLineNumbers: numbers, onStatusChange: { model.status = $0 })
                        .presentation(presentation)
                    Text(model.status.map { "\($0.mode)" } ?? "-").frame(height: 0).opacity(0)
                }
            }
        }

        /// An offscreen window that reports itself key (as the focused
        /// app window would) without ever being ordered on screen.
        final class KeyWindow: NSWindow {
            var pretendsKey = true
            override var isKeyWindow: Bool { pretendsKey }
            override var canBecomeKey: Bool { true }
            override var isMainWindow: Bool { pretendsKey }
            override var canBecomeMain: Bool { true }
        }

        var textView: VimAppKitTextView? { Self.find(in: host) }

        static func find(in v: NSView) -> VimAppKitTextView? {
            if let t = v as? VimAppKitTextView { return t }
            for s in v.subviews { if let t = find(in: s) { return t } }
            return nil
        }

        func pump() {
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                window.displayIfNeeded()
            }
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        /// Real key events through `keyDown` → `interpretKeyEvents`.
        func type(_ chars: String) {
            startLedger()
            let codes: [Character: UInt16] = ["v": 9, "V": 9, "l": 37, "j": 38, "w": 13, "e": 14, "k": 40]
            for ch in chars {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: ch.isUppercase ? [.shift] : [],
                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: String(ch), charactersIgnoringModifiers: String(ch),
                                         isARepeat: false, keyCode: codes[ch] ?? 0)!
                textView?.keyDown(with: e)
                pump()
            }
        }

        func keys(_ inputs: [VimInput]) {
            startLedger()
            for k in inputs { controller?.send(k); pump() }
        }

        /// Record the displays from here on (the window's own pass).
        func startLedger() {
            if let tv = textView { DrawLedger.track(tv) }
            DrawLedger.reset()
        }

        /// The view that draws `range`'s glyph cell: the smallest leaf
        /// under the text view holding the cell's centre (the TextKit 2
        /// fragment view), not the cursor overlay.
        func drawingView(for range: NSRange) -> NSView? {
            guard let tv = textView, let cell = tv.cellRect(for: range) else { return nil }
            let p = CGPoint(x: cell.midX, y: cell.midY)
            var best: (view: NSView, area: CGFloat)?
            func walk(_ v: NSView) {
                for sub in v.subviews where !sub.isHidden && sub !== tv.cursorView && !(sub is NSTextInsertionIndicator) {
                    let f = tv.convert(sub.bounds, from: sub)
                    guard f.width > 0, f.height > 0, f.contains(p) else { continue }
                    if sub.subviews.isEmpty, f.width * f.height < best?.area ?? .infinity {
                        best = (sub, f.width * f.height)
                    }
                    walk(sub)
                }
            }
            walk(tv)
            return best?.view
        }

        /// Was the view drawing `range`'s cell redisplayed since the keys?
        func redisplayed(_ range: NSRange) -> Bool {
            guard let v = drawingView(for: range) else { return false }
            return DrawLedger.drawn.contains(ObjectIdentifier(v))
        }

        /// What the window's layer tree holds after a normal display
        /// pass — the cached layer contents, as on screen. (`cacheDisplay`
        /// would redraw every view from scratch and hide a missing
        /// invalidation.)
        func snapshot() -> NSBitmapImageRep? {
            window.displayIfNeeded()
            guard let layer = host.layer else { return nil }
            let scale = window.backingScaleFactor
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale),
                                             pixelsHigh: Int(host.bounds.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
            ctx.scaleBy(x: scale, y: scale)
            // CG is bottom-up; the hosting layer tree is top-down.
            ctx.translateBy(x: 0, y: host.bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            layer.render(in: ctx)
            return rep
        }

        /// Share of pixels in `range`'s first cell that are exactly the
        /// page background (selection paints the whole cell).
        func backgroundShare(_ range: NSRange, in rep: NSBitmapImageRep) -> Double? {
            guard let tv = textView, var cell = tv.cellRect(for: range) else { return nil }
            cell = cell.insetBy(dx: 1, dy: 2)
            let r = host.convert(cell, from: tv)
            let scale = CGFloat(rep.pixelsWide) / host.bounds.width
            // Reference: an empty corner of the page, as rendered.
            guard let bg = rep.colorAt(x: rep.pixelsWide - 4, y: rep.pixelsHigh - 4)?.usingColorSpace(.sRGB) else { return nil }
            var total = 0, same = 0
            var y = r.minY
            while y < r.maxY {
                var x = r.minX
                while x < r.maxX {
                    // host is flipped? NSHostingView is flipped (SwiftUI).
                    let py = host.isFlipped ? y : host.bounds.height - y
                    if let c = rep.colorAt(x: Int(x * scale), y: Int(py * scale))?.usingColorSpace(.sRGB) {
                        total += 1
                        if abs(c.redComponent - bg.redComponent) < 0.02, abs(c.greenComponent - bg.greenComponent) < 0.02,
                           abs(c.blueComponent - bg.blueComponent) < 0.02 { same += 1 }
                    }
                    x += 1
                }
                y += 1
            }
            return total > 0 ? Double(same) / Double(total) : nil
        }

        func save(_ rep: NSBitmapImageRep, _ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"],
                  let data = rep.representation(using: .png, properties: [:]) else { return }
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("visual-\(name).png"))
        }
    }

    static let presentations: [EditorPresentation] = [.source, .live(LivePreviewOptions())]

    private func check(_ h: Harness, selected: [NSRange], unselected: [NSRange], name: String) throws {
        // On screen first: the cells that changed were redisplayed by the
        // window's own display pass (the bitmap below redraws everything).
        for r in selected {
            let shown = h.redisplayed(r)
            #expect(shown, "\(name): selected cell \(r) never redisplayed: the screen keeps the old drawing")
        }
        let rep = try #require(h.snapshot())
        h.save(rep, name)
        for r in selected {
            let share = try #require(h.backgroundShare(r, in: rep))
            #expect(share < 0.2, "\(name): selected cell \(r) not painted (bg share \(share))")
        }
        for r in unselected {
            let share = try #require(h.backgroundShare(r, in: rep))
            #expect(share > 0.4, "\(name): unselected cell \(r) painted (bg share \(share))")
        }
    }

    @Test("v + l l l paints the selected characters", arguments: [0, 1])
    func charwise(p: Int) throws {
        let h = Harness(presentation: Self.presentations[p])
        _ = try #require(h.controller)
        h.keys([.character("v"), .character("l"), .character("l"), .character("l")])
        #expect(h.controller?.visualHighlightRanges == [NSRange(location: 0, length: 4)])
        try check(h, selected: [NSRange(location: 1, length: 1), NSRange(location: 2, length: 1)],
                  unselected: [NSRange(location: 7, length: 1)], name: "char-\(p)")
    }

    @Test("V paints the whole line", arguments: [0, 1])
    func linewise(p: Int) throws {
        let h = Harness(presentation: Self.presentations[p])
        _ = try #require(h.controller)
        h.keys([.character("V")])
        try check(h, selected: [NSRange(location: 1, length: 1), NSRange(location: 12, length: 1)],
                  unselected: [NSRange(location: 20, length: 1)], name: "line-\(p)")
    }

    @Test("Ctrl-v paints the block", arguments: [0, 1])
    func block(p: Int) throws {
        let h = Harness(presentation: Self.presentations[p])
        _ = try #require(h.controller)
        h.keys([.control("v"), .character("j"), .character("l")])
        // 19 is the cursor cell (drawn by the cursor overlay).
        try check(h, selected: [NSRange(location: 1, length: 1), NSRange(location: 18, length: 1)],
                  unselected: [NSRange(location: 7, length: 1), NSRange(location: 24, length: 1)], name: "block-\(p)")
    }

    @Test("real key events, headings and line numbers (Source and Live)", arguments: [0, 1])
    func headings(p: Int) throws {
        let t = "# test\ntest\n## test\ntest\n### test\ntest\n"
        let h = Harness(text: t, presentation: Self.presentations[p], numbers: true)
        _ = try #require(h.controller)
        h.type("jjvl")
        // "## test": anchor 12 ('#'), cursor 13; both lines' cells.
        #expect(h.controller?.visualHighlightRanges == [NSRange(location: 12, length: 2)])
        try check(h, selected: [NSRange(location: 12, length: 1)], unselected: [NSRange(location: 16, length: 1)], name: "head-v-\(p)")
        h.keys([.escape])
        h.type("Vj")
        try check(h, selected: [NSRange(location: 16, length: 1), NSRange(location: 20, length: 1)],
                  unselected: [NSRange(location: 2, length: 1)], name: "head-V-\(p)")
    }

    @Test("Esc clears the painted selection on screen", arguments: [0, 1])
    func escapeClears(p: Int) throws {
        let h = Harness(presentation: Self.presentations[p])
        _ = try #require(h.controller)
        h.keys([.character("v"), .character("l"), .character("l"), .character("l")])
        h.keys([.escape])
        #expect(h.controller?.visualHighlightRanges == [])
        let shown = h.redisplayed(NSRange(location: 1, length: 1))
        #expect(shown, "unpainted cell never redisplayed")
        try check(h, selected: [], unselected: [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1)], name: "esc-\(p)")
    }

    @Test("unfocused window still paints the selection")
    func unfocused() throws {
        let h = Harness(presentation: .source, focused: false)
        _ = try #require(h.controller)
        h.keys([.character("v"), .character("l"), .character("l")])
        try check(h, selected: [NSRange(location: 1, length: 1)], unselected: [NSRange(location: 7, length: 1)], name: "unfocused")
    }
}

/// Which views the window displayed (`drawRect:`), recorded by wrapping
/// the method on the runtime classes found under the text view
/// (TextKit 2's fragment views are private; the wrapper only records,
/// then calls the original).
@MainActor
enum DrawLedger {
    nonisolated(unsafe) static var drawn = Set<ObjectIdentifier>()
    private static var wrapped = Set<ObjectIdentifier>()

    static func reset() { drawn.removeAll() }

    static func track(_ root: NSView) {
        func walk(_ v: NSView) {
            wrap(type(of: v))
            v.subviews.forEach(walk)
        }
        walk(root)
    }

    private static func wrap(_ cls: AnyClass) {
        guard wrapped.insert(ObjectIdentifier(cls)).inserted else { return }
        let sel = NSSelectorFromString("drawRect:")
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        typealias Draw = @convention(c) (AnyObject, Selector, NSRect) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Draw.self)
        let block: @convention(block) (AnyObject, NSRect) -> Void = { view, rect in
            DrawLedger.drawn.insert(ObjectIdentifier(view))
            original(view, sel, rect)
        }
        class_replaceMethod(cls, sel, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }
}
#endif
