#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// A split's new reader pane mounts a pass (or a parse, or a sync) after
/// the shell moved the keyboard to it, so the shell's own focus call found
/// no view and the pane never got the keyboard: j/k/⌃d scrolled nothing in
/// it (owner report 2026-12-03, "the new split can't be scrolled"). The
/// reader asks its host when it lands in a window, like the editor.
@Suite("Reader auto-focus on mount", .serialized)
@MainActor
struct ReaderAutoFocusTests {
    @Observable final class Model { var mounted = false }

    struct Host: View {
        let model: Model
        let other: NSTextView
        let allow: (@MainActor () -> Bool)?
        var body: some View {
            VStack(spacing: 0) {
                EditorAutoFocusTests.Wrap(view: other).frame(height: 100)
                if model.mounted {
                    MarkdownReader(title: "", text: "# Nota\n\nUm parágrafo.\n\nOutro.", showsHeader: false)
                        .environment(\.markdownScrollViewSink, MarkdownScrollViewSink(attach: { _ in }, shouldAutoFocus: allow))
                        .frame(height: 200)
                }
            }
            .environment(\.lumiMotion, false)
            .frame(width: 500, height: 300)
        }
    }

    func firstResponderAfterMount(allow: (@MainActor () -> Bool)?) async -> (NSResponder?, NSTextView) {
        _ = NSApplication.shared
        let window = EditorAutoFocusTests.KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.borderless],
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
        model.mounted = true
        pump()
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            pump()
        }
        return (window.firstResponder, other)
    }

    @Test("the host says the pane has the keyboard: its reader takes it when it mounts")
    func hostAllows() async {
        let (fr, _) = await firstResponderAfterMount(allow: { true })
        #expect(fr is MarkdownDocumentNSTextView)
    }

    @Test("the host says no (another pane, an overlay): the keyboard stays")
    func hostRefuses() async {
        let (fr, other) = await firstResponderAfterMount(allow: { false })
        #expect(fr === other)
    }

    @Test("no host policy: a reader never grabs the keyboard on its own")
    func noPolicy() async {
        let (fr, other) = await firstResponderAfterMount(allow: nil)
        #expect(fr === other)
    }
}
#endif
