#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Hint mode in the issue panel (SPEC-NAVEGACAO §3.2): the body's
/// checkboxes and links get labels, not only the header's fields. The
/// panel's Reading hands its scroll view to the host, which is where the
/// app reads those targets from (`P2ViewModel.panelScrollView`).
@Suite("Issue panel: the body's tasks and links get hints", .serialized)
@MainActor
struct PanelBodyHintTests {
    final class Box { var scroll: NSScrollView? }

    @Test("Reading in the panel hands over its scroll view; tasks and links come back as targets")
    func bodyTargets() async throws {
        _ = NSApplication.shared
        let box = Box()
        let text = "- [ ] revisar o quadro\n- [x] contar tarefas\n\nVer [a outra](Issues/LUMI-2.md) e [o site](https://example.com).\n"
        let root = PanelReadingBody(editing: false, text: text, scale: 0.94, emptyText: "",
                                    onLink: { _ in true }, onToggleTask: { _ in },
                                    onDoubleClick: { _ in }, onEnter: {},
                                    onScrollView: { box.scroll = $0 }) { EmptyView() }
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: 420, height: 400)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 400)
        window.contentView = host
        defer { window.close() }
        var found: [MarkdownHintTarget] = []
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            host.layoutSubtreeIfNeeded()
            found = MarkdownReading.hintTargets(in: box.scroll)
            if found.count >= 4 { break }
        }
        #expect(box.scroll != nil)
        #expect(found.filter { $0.kind == .task }.count == 2, "got \(found.map(\.kind))")
        #expect(found.filter { $0.kind == .link }.count == 2, "got \(found.map(\.kind))")
    }
}
#endif
