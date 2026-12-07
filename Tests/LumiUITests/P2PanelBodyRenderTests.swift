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
#endif
