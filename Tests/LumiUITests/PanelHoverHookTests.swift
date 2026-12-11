#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-310 ("tooltip não funciona" in the panel): the panel body's live
/// editor carries the app's link hover hook, like a pane's editor, and
/// `K` reports the link under the cursor.
@Suite("Panel body editor: link hover", .serialized)
@MainActor
struct PanelHoverHookTests {
    static func textViews(_ v: NSView) -> [VimAppKitTextView] {
        ((v as? VimAppKitTextView).map { [$0] } ?? []) + v.subviews.flatMap(textViews)
    }

    @Test("the hover hook reaches the panel editor's text view; K reports the link under the cursor")
    func installed() throws {
        var hovered: [LiveLink?] = []
        var keyed: [LinkAt?] = []
        let config = PanelEditorConfig(onHoverLink: { link, _ in hovered.append(link) },
                                       onKeyHover: { keyed.append($0) })
        let hooks = PanelEditorHooks(focused: {}, blurred: {}, leave: {}, paneCommand: { _ in false }, text: { _ in }, focusToken: 0)
        let root = PanelBodyEditorView(text: .constant("Veja [[Quadro vivo]] aqui."), config: config, hooks: hooks)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .frame(width: 420, height: 200)
        let h = NSHostingView(rootView: root)
        h.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        let win = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = h
        defer { win.close() }
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let tv = try #require(Self.textViews(h).first)
        #expect(tv.onHoverLink != nil)
        tv.onHoverLink?(.inert, .zero)
        #expect(hovered.count == 1)
        // K: the editor's `.host("hover")` effect asks for the link under the cursor
        let c = try #require(tv.controller)
        c.onEffect?(.host("hover"))
        #expect(keyed.count == 1)
    }
}
#endif
