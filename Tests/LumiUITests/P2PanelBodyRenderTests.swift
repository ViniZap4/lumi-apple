#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The floating issue panel renders the note body with the note reader
/// (owner 2026-12-07: it showed `# S3 Escopo de conta` as raw text).
@Suite("Issue panel body (offscreen)", .serialized)
@MainActor
struct P2PanelBodyRenderTests {
    static func textViews(in v: NSView) -> [NSTextView] {
        var out: [NSTextView] = []
        if let t = v as? NSTextView { out.append(t) }
        for s in v.subviews { out += textViews(in: s) }
        return out
    }

    @Test("markdown is rendered, not shown as source")
    func rendered() async throws {
        let md = "# S3 Escopo de conta\n\nTexto com **negrito** e uma lista:\n\n- um\n- [ ] dois\n"
        let size = NSSize(width: 420, height: 400)
        let h = StructuredRenderTests.host(P2PanelBody(text: md), theme: .tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 150_000_000)
            StructuredRenderTests.settle(h, 0.1)
        }
        let shown = Self.textViews(in: h).map(\.string).joined(separator: "\n")
        #expect(shown.contains("S3 Escopo de conta"), "heading text present: \(shown.debugDescription)")
        #expect(!shown.contains("# S3"), "no raw heading marker")
        #expect(!shown.contains("**negrito**"), "no raw emphasis markers")
    }

    @Test("an empty body shows the empty note, not a blank reader")
    func empty() {
        let size = NSSize(width: 420, height: 200)
        let h = StructuredRenderTests.host(P2PanelBody(text: "  \n"), theme: .tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        StructuredRenderTests.settle(h, 0.3)
        #expect(Self.textViews(in: h).isEmpty)
    }
}

/// LUMI-242: the panel's body is hintable (links + task checkboxes) and the
/// layer is the panel alone while it has the focus.
@Suite("Issue panel hints (offscreen)", .serialized)
@MainActor
struct P2PanelHintsTests {
    final class Box { var scroll: NSScrollView? }

    @Test("body links and task checkboxes are hint targets; activating a checkbox runs its toggle path")
    func bodyTargets() async throws {
        _ = NSApplication.shared
        let md = "# O que conferir\n\n- [ ] primeiro\n- [ ] segundo\n\nVeja [[Outra Nota]] e [externo](https://example.com).\n"
        let box = Box()
        var toggled: [Int] = []
        let size = NSSize(width: 420, height: 400)
        let h = StructuredRenderTests.host(P2PanelBody(text: md, onToggleTask: { toggled.append($0) }, onScrollView: { box.scroll = $0 }), theme: .tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        var found: [MarkdownHintTarget] = []
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            StructuredRenderTests.settle(h, 0.1)
            found = MarkdownReading.hintTargets(in: box.scroll)
            if found.count >= 4 { break }
        }
        #expect(found.filter { $0.kind == .task }.count == 2, "tasks: \(found.map(\.kind))")
        #expect(found.filter { $0.kind == .link }.count == 2, "links: \(found.map(\.kind))")
        found.first { $0.kind == .task }?.action()
        #expect(toggled == [0], "hint on the first checkbox toggles task 0")
    }

    @Test("panel layer keeps only the panel's ids; the window layer keeps all")
    func layerSelection() {
        let ids = ["p2.1.card.a", "p2panel.9.field.0", "p2panel.9.close", "p2panel.9.body.0", "p2panel.77.field.0", "chip"]
        let panel = P2PanelHints.select(ids, id: { $0 }, layer: .panel, panelPrefix: "p2panel.9")
        #expect(panel == ["p2panel.9.field.0", "p2panel.9.close", "p2panel.9.body.0"])
        #expect(P2PanelHints.select(ids, id: { $0 }, layer: .window, panelPrefix: "p2panel.9") == ids)
    }
}
#endif
