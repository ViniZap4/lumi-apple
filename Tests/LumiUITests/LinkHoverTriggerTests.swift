#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The hover card's trigger (SPEC-PARTE2 §4.1, owner v0.4.1 "the hover
/// preview is not working"): a pointer over a link in the reader reports
/// the link to the host's `markdownLinkHover` hook, and leaving it reports
/// nil. Offscreen window, synthesized `mouseMoved`: nothing takes focus.
@Suite("Link hover trigger (offscreen)", .serialized)
@MainActor
struct LinkHoverTriggerTests {
    final class Calls { var urls: [URL?] = [] }

    static func host(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        return (window, host)
    }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let v = view as? T { return v }
        for s in view.subviews { if let v = find(type, in: s) { return v } }
        return nil
    }

    /// The first `.link` run's centre, in window coordinates.
    static func linkPoint(_ tv: NSTextView) -> NSPoint? {
        guard let storage = tv.textStorage, let tlm = tv.textLayoutManager, let content = tlm.textContentManager else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, r, stop in
            if let v, (v as? URL)?.scheme?.hasPrefix("lumi-") != true { found = r; stop.pointee = true }
        }
        guard let r = found, let s = content.location(content.documentRange.location, offsetBy: r.location),
              let e = content.location(s, offsetBy: r.length), let tr = NSTextRange(location: s, end: e) else { return nil }
        var rect: CGRect?
        tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, f, _, _ in rect = f; return false }
        guard let rect else { return nil }
        let o = tv.textContainerOrigin
        return tv.convert(NSPoint(x: rect.midX + o.x, y: rect.midY + o.y), to: nil)
    }

    static func move(_ tv: NSTextView, to p: NSPoint) {
        let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: 0,
                                   windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                   clickCount: 0, pressure: 0)!
        tv.mouseMoved(with: e)
    }

    @Test("the reader reports the hovered link to the hover hook, then nil off it")
    func readerTrigger() async throws {
        let calls = Calls()
        let hook = MarkdownLinkHover { url, _ in calls.urls.append(url); return url != nil }
        let reader = MarkdownReader(title: "", text: "Veja [Alfa](alfa.md) e mais texto aqui.\n\nOutro parágrafo.",
                                    baseURL: URL(fileURLWithPath: "/tmp/book"), vaultRoot: URL(fileURLWithPath: "/tmp/book"))
            .environment(\.markdownLinkHover, hook)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
        let (window, host) = Self.host(reader, size: CGSize(width: 600, height: 300))
        defer { window.close() }
        var tv: MarkdownDocumentNSTextView?
        var point: NSPoint?
        let deadline = Date().addingTimeInterval(60)
        while point == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 30_000_000)
            host.layoutSubtreeIfNeeded()
            tv = Self.find(MarkdownDocumentNSTextView.self, in: host)
            if let tv { tv.layoutSubtreeIfNeeded(); point = Self.linkPoint(tv) }
        }
        let text = try #require(tv)
        let p = try #require(point)
        // AppKit installs tracking areas on its first display cycle; an
        // offscreen window has none, so ask for them as AppKit would.
        text.updateTrackingAreas()
        // The trigger is installed: a tracking area that reports moves.
        #expect(text.trackingAreas.contains { $0.options.contains(.mouseMoved) && $0.owner === text })
        Self.move(text, to: p)
        #expect(calls.urls.last??.lastPathComponent == "alfa.md")
        Self.move(text, to: text.convert(NSPoint(x: text.bounds.maxX - 4, y: text.bounds.maxY - 4), to: nil))
        #expect(calls.urls.count >= 2)
        #expect(calls.urls.last! == nil)
    }

    @Test("board / canvas prose records its link runs (the tracked hover's hit test)")
    func trackedRuns() async throws {
        var a = AttributedString("Veja ")
        var link = AttributedString("Alfa")
        link.link = URL(string: "alfa.md")
        a.append(link)
        a.append(AttributedString(" e mais."))
        let box = LinkRunBox()
        let calls = Calls()
        let view = LinkTrackingText(attributed: a, hover: MarkdownLinkHover { u, _ in calls.urls.append(u); return true }, box: box)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
        let (window, host) = Self.host(view, size: CGSize(width: 300, height: 60))
        defer { window.close() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        let deadline = Date().addingTimeInterval(30)
        while box.runs.isEmpty, Date() < deadline {
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: rep)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        #expect(box.runs.map(\.url.absoluteString) == ["alfa.md"])
        let r = try #require(box.runs.first?.rect)
        #expect(box.link(at: CGPoint(x: r.midX, y: r.midY))?.url.absoluteString == "alfa.md")
    }
}

@Suite("Link drag rules (SPEC-NAVEGACAO §5.6)")
struct LinkDragRulesTests {
    @Test("payload round-trips with the explorer's prefix and type")
    func payload() {
        #expect(LinkDragPayload.typeIdentifier == "com.vinizap.lumi.note-ref")
        #expect(LinkDragPayload.payload("a/b.md") == "lumi-note:a/b.md")
        #expect(LinkDragPayload.path(from: "lumi-note:a/b.md") == "a/b.md")
        #expect(LinkDragPayload.path(from: "https://x") == nil)
    }

    @Test("a press becomes a drag past 4 points")
    func threshold() {
        #expect(!LinkDragPayload.started(from: .zero, to: CGPoint(x: 3, y: 2)))
        #expect(LinkDragPayload.started(from: .zero, to: CGPoint(x: 4, y: 3)))
    }

    @Test("only an untaken drop outside every window opens a new window")
    func detached() {
        let w = [CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: 900, y: 0, width: 400, height: 400)]
        #expect(LinkDragPayload.detached(accepted: false, at: CGPoint(x: 850, y: 100), windows: w))
        #expect(!LinkDragPayload.detached(accepted: false, at: CGPoint(x: 100, y: 100), windows: w))
        #expect(!LinkDragPayload.detached(accepted: false, at: CGPoint(x: 1000, y: 100), windows: w))
        #expect(!LinkDragPayload.detached(accepted: true, at: CGPoint(x: 850, y: 100), windows: w))
    }
}
#endif
