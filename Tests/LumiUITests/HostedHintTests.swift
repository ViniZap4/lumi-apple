#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Hint mode reaches the props line under the title (SPEC-NAVEGACAO
/// §3.2; review 2026-12-18): the line is a hosted SwiftUI view inside the
/// reader's text, whose `lumiHint`s can't measure in the shell's space, so
/// they register with the reader's overlays and come back from
/// `MarkdownReading.hintTargets` with their own id, in window space.
@Suite("Reader: hint targets inside the props line under the title", .serialized)
@MainActor
struct HostedHintTests {
    final class Box { var scroll: NSScrollView?; var pressed = 0 }

    @Test("a note with an H1: the props line's target is found, keeps its id, sits under the title and runs")
    func propsLineUnderH1() async throws {
        _ = NSApplication.shared
        let box = Box()
        let text = "# Nota com título\n\nPrimeiro parágrafo.\n"
        let accessory = MarkdownAccessory(id: "n.md#line", view: AnyView(
            HStack {
                Text("status: doing · est 3").lumiHintTarget("note.L.props") { box.pressed += 1 }
            }.frame(height: 24)
        ))
        let root = MarkdownReader(title: "", text: text, readingWidth: 440)
            .environment(\.markdownScrollViewSink, MarkdownScrollViewSink(attach: { box.scroll = $0 }))
            .environment(\.markdownAccessory, accessory)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: 480, height: 400)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 400)
        window.contentView = host
        defer { window.close() }
        var found: MarkdownHintTarget?
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, found == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            host.layoutSubtreeIfNeeded()
            found = MarkdownReading.hintTargets(in: box.scroll).first { $0.id == "note.L.props" }
        }
        let t = try #require(found)
        #expect(t.kind == .control)
        #expect(t.rect.width > 20 && t.rect.height > 4)
        // under the title: below the window top by at least the H1's line,
        // and inside the window
        #expect(t.rect.minY > 20, "\(t.rect)")
        #expect(CGRect(x: 0, y: 0, width: 480, height: 400).contains(CGPoint(x: t.rect.midX, y: t.rect.midY)), "\(t.rect)")
        t.action()
        #expect(box.pressed == 1)
    }
}
#endif
