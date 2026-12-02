#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// An editor that mounts late (a server note after its first sync, a split
/// pane after binding, any editor after a note switch) must not steal the
/// keyboard from the pane / overlay the user is in when the host says no
/// (owner report 2026-12-01: the next explorer Enter changed the wrong
/// pane). Offscreen window: nothing is shown, nothing takes real focus.
@Suite("Editor auto-focus on mount", .serialized)
@MainActor
struct EditorAutoFocusTests {
    struct Wrap: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ v: NSView, context: Context) {}
    }

    @Observable final class Model { var mounted = false }

    final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    struct Host: View {
        let model: Model
        let other: NSTextView
        let allow: (() -> Bool)?
        var body: some View {
            VStack(spacing: 0) {
                Wrap(view: other).frame(height: 100)
                if model.mounted {
                    VimEditor(text: .constant("hello\nworld"))
                        .environment(\.vimControllerSink) { c in c.shouldAutoFocus = allow }
                        .frame(height: 200)
                }
            }
            .environment(\.lumiMotion, false)
            .frame(width: 500, height: 300)
        }
    }

    static func find(in v: NSView) -> VimAppKitTextView? {
        if let t = v as? VimAppKitTextView { return t }
        for s in v.subviews { if let t = find(in: s) { return t } }
        return nil
    }

    /// Mount an editor while `other` holds the keyboard; who has it after?
    func firstResponderAfterMount(allow: (() -> Bool)?) async -> (NSResponder?, NSTextView) {
        _ = NSApplication.shared
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
        other.isEditable = true
        let model = Model()
        let host = NSHostingView(rootView: Host(model: model, other: other, allow: allow))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        window.contentView = host
        func pump() {
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        pump()
        window.makeFirstResponder(other)
        #expect(window.firstResponder === other)
        model.mounted = true
        pump()
        // The grab is a main-queue block: let the queue drain (a nested
        // run loop inside this main-queue job cannot run it).
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            pump()
        }
        return (window.firstResponder, other)
    }

    @Test("a lone editor (no host policy) still takes the keyboard on mount")
    func loneEditorFocuses() async {
        let (fr, other) = await firstResponderAfterMount(allow: nil)
        #expect(fr !== other)
        #expect(fr is VimAppKitTextView)
    }

    @Test("the host says no: the keyboard stays where the user is")
    func hostRefuses() async {
        let (fr, other) = await firstResponderAfterMount(allow: { false })
        #expect(fr === other)
    }

    @Test("the host says yes: the editor takes it")
    func hostAllows() async {
        let (fr, _) = await firstResponderAfterMount(allow: { true })
        #expect(fr is VimAppKitTextView)
    }

    @Test("policy: only the focused pane's editor, and never under an overlay")
    func policy() {
        let a = PaneLeafID(1), b = PaneLeafID(2)
        #expect(EditorAutoFocus.allows(owner: a, focused: a, overlayOpen: false))
        #expect(!EditorAutoFocus.allows(owner: b, focused: a, overlayOpen: false))
        #expect(!EditorAutoFocus.allows(owner: a, focused: a, overlayOpen: true))
    }
}
#endif
