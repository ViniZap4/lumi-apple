#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen snapshot comparison for key LumiUI views (Phase 3 quality
/// harness, WP 0.10). Views render into a bitmap through
/// `NSView.cacheDisplay` with no window, so nothing launches and nothing
/// takes focus.
///
/// Baselines live in `Tests/LumiUITests/__Snapshots__/<name>.png`
/// (override with `LUMI_SNAPSHOT_DIR`). They are recorded on the CI
/// macOS image only (fonts differ between macOS versions): CI writes
/// every actual render to `LUMI_SNAPSHOT_OUT` and uploads it, and a
/// reviewer commits the reviewed PNGs. `LUMI_RECORD_SNAPSHOTS=1` writes
/// baselines directly. A view without a baseline is rendered and
/// written to the output folder but does not fail, so adding a view
/// never breaks the build before its reference exists.
@MainActor
enum Snapshot {
    /// A pixel differs when any channel moves by more than this (of 255):
    /// absorbs antialiasing noise.
    static let channelTolerance = 16
    /// Perceptual tolerance: fail when more than 1% of pixels differ.
    static let maxDiffRatio = 0.01

    static var baselineDir: URL {
        if let d = ProcessInfo.processInfo.environment["LUMI_SNAPSHOT_DIR"] { return URL(fileURLWithPath: d) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__")
    }

    static var outputDir: URL {
        let d = ProcessInfo.processInfo.environment["LUMI_SNAPSHOT_OUT"]
            ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("lumi-snapshots")
        let url = URL(fileURLWithPath: d)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var recording: Bool { ProcessInfo.processInfo.environment["LUMI_RECORD_SNAPSHOTS"] == "1" }

    /// Renders `view` at 1x into a normalized 8-bit RGBA bitmap.
    static func render(_ view: NSView, background: NSColor) -> NSBitmapImageRep? {
        let host = NSView(frame: view.bounds)
        host.wantsLayer = true
        host.layer?.backgroundColor = background.cgColor
        host.addSubview(view)
        host.layoutSubtreeIfNeeded()
        defer { view.removeFromSuperview() }
        guard let cached = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: cached)
        return normalize(cached, size: host.bounds.size)
    }

    /// Redraws any bitmap into deviceRGB RGBA8 at `size` points (1x).
    static func normalize(_ rep: NSImageRep, size: NSSize) -> NSBitmapImageRep? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0, h > 0, let out = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: out) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .none
        rep.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        ctx.flushGraphics()
        return out
    }

    /// Fraction of pixels whose channels differ by more than the tolerance
    /// (1.0 when the sizes differ).
    static func diffRatio(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh,
              let pa = a.bitmapData, let pb = b.bitmapData else { return 1 }
        let n = a.pixelsWide * a.pixelsHigh
        var bad = 0
        for i in 0..<n {
            let o = i * 4
            for c in 0..<4 where abs(Int(pa[o + c]) - Int(pb[o + c])) > channelTolerance {
                bad += 1
                break
            }
        }
        return Double(bad) / Double(max(1, n))
    }

    static func png(_ rep: NSBitmapImageRep) -> Data? { rep.representation(using: .png, properties: [:]) }

    /// Compares `view` with its baseline. Returns the diff ratio, or nil
    /// when there was no baseline (recorded or written for review).
    @discardableResult
    static func assertMatches(_ view: NSView, _ name: String, background: NSColor,
                              sourceLocation: SourceLocation = #_sourceLocation) throws -> Double? {
        let actual = try #require(render(view, background: background), sourceLocation: sourceLocation)
        let data = try #require(png(actual), sourceLocation: sourceLocation)
        try data.write(to: outputDir.appendingPathComponent(name + ".png"))
        let baseline = baselineDir.appendingPathComponent(name + ".png")
        if recording {
            try FileManager.default.createDirectory(at: baselineDir, withIntermediateDirectories: true)
            try data.write(to: baseline)
            return nil
        }
        guard let stored = NSBitmapImageRep(data: (try? Data(contentsOf: baseline)) ?? Data()) else {
            print("[snapshot] no baseline for \(name); actual written to \(outputDir.path)")
            return nil
        }
        let expected = try #require(normalize(stored, size: NSSize(width: stored.pixelsWide, height: stored.pixelsHigh)),
                                    sourceLocation: sourceLocation)
        let ratio = diffRatio(actual, expected)
        #expect(ratio <= maxDiffRatio,
                "\(name): \(String(format: "%.3f", ratio * 100))% of pixels differ (limit \(maxDiffRatio * 100)%); actual in \(outputDir.path)",
                sourceLocation: sourceLocation)
        return ratio
    }
}

@Suite("Snapshots (offscreen, compared with baselines)", .serialized)
@MainActor
struct SnapshotTests {

    /// Entrances (`lumiEnter`) are driven by SwiftUI animations that never
    /// advance without a window, so cards and nodes would be captured at
    /// opacity 0. The test-only motion clock renders their rest frame.
    static let restClock: Double = 30

    static func bg(_ theme: LumiTheme) -> NSColor { MarkdownPalette.concrete(theme.tokens.background) }

    static func boardView(_ theme: LumiTheme) -> NSView {
        let m = KanbanBoardModel(doc: MemoryLiveText(StructuredRenderTests.fixture("kanban/basic.md")))
        m.setCursor(KanbanCursor(lane: 0, card: 1))
        let h = StructuredRenderTests.host(KanbanBoardView(model: m, title: "Launch board", status: nil, motion: false, onSource: {})
                                               .environment(\.lumiMotionClock, Self.restClock),
                                           theme: theme, size: NSSize(width: 1000, height: 560))
        StructuredRenderTests.settle(h)
        return h
    }

    static func canvasView(_ theme: LumiTheme) -> NSView {
        let m = CanvasBoardModel(doc: MemoryLiveText(StructuredRenderTests.fixture("canvas/obsidian.canvas")))
        m.setPreview("Projects/Roadmap.md", .ok("# Roadmap\n\n- [x] Kanban board\n- [ ] Canvas view\n\nShip **part 2** by December."))
        m.select(["b1c2d3e4f5a6b7c8"])
        let h = StructuredRenderTests.host(CanvasBoardView(model: m, title: "Launch plan", motion: false, onSource: {}, onSourceAt: { _ in })
                                               .environment(\.lumiMotionClock, Self.restClock),
                                           theme: theme, size: NSSize(width: 1100, height: 680))
        StructuredRenderTests.settle(h, 0.4)
        return h
    }

    static func readerView(_ theme: LumiTheme) -> NSView {
        let size = NSSize(width: 900, height: 1400)
        let c = ParityRenderTests.readerView(ParitySample.note, theme: theme, size: size)
        let page = NSView(frame: NSRect(origin: .zero, size: size))
        c.scrollView.frame = page.bounds
        page.addSubview(c.scrollView)
        c.overlays.layout()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        c.overlays.layout()
        return page
    }

    static func editorView(_ theme: LumiTheme) -> NSView {
        let (view, c, scroll) = ParityRenderTests.editor(ParityRenderTests.editorSample, theme: theme, size: NSSize(width: 640, height: 240))
        for ch in "jjw" { c.send(.character(ch)) }
        ParityRenderTests.applyHighlights(view, c, theme: theme)
        view.updateCursor()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return scroll
    }

    @Test("board", arguments: [LumiTheme.tokyoNight, .catppuccinLatte])
    func board(theme: LumiTheme) throws {
        try Snapshot.assertMatches(Self.boardView(theme), "board-\(theme.rawValue)", background: Self.bg(theme))
    }

    @Test("canvas", arguments: [LumiTheme.tokyoNight, .catppuccinLatte])
    func canvas(theme: LumiTheme) throws {
        try Snapshot.assertMatches(Self.canvasView(theme), "canvas-\(theme.rawValue)", background: Self.bg(theme))
    }

    @Test("reader", arguments: [LumiTheme.tokyoNight, .catppuccinLatte])
    func reader(theme: LumiTheme) throws {
        try Snapshot.assertMatches(Self.readerView(theme), "reader-\(theme.rawValue)", background: Self.bg(theme))
    }

    @Test("editor (normal mode, cursor on a task)", arguments: [LumiTheme.tokyoNight, .catppuccinLatte])
    func editor(theme: LumiTheme) throws {
        try Snapshot.assertMatches(Self.editorView(theme), "editor-\(theme.rawValue)", background: Self.bg(theme))
    }

    /// The renders must be deterministic, or baselines recorded in CI
    /// would flake: the same view twice gives the same pixels.
    @Test("renders are deterministic")
    func deterministic() throws {
        for make in [Self.boardView, Self.canvasView, Self.editorView] {
            let a = try #require(Snapshot.render(make(.tokyoNight), background: Self.bg(.tokyoNight)))
            let b = try #require(Snapshot.render(make(.tokyoNight), background: Self.bg(.tokyoNight)))
            #expect(Snapshot.diffRatio(a, b) == 0)
        }
    }

    /// The comparator sees a real change and ignores none: another theme
    /// differs by far more than the tolerance.
    @Test("comparator flags a theme change")
    func comparator() throws {
        let dark = try #require(Snapshot.render(Self.boardView(.tokyoNight), background: Self.bg(.tokyoNight)))
        let light = try #require(Snapshot.render(Self.boardView(.catppuccinLatte), background: Self.bg(.catppuccinLatte)))
        #expect(Snapshot.diffRatio(dark, dark) == 0)
        #expect(Snapshot.diffRatio(dark, light) > 0.5)
        let small = try #require(Snapshot.normalize(dark, size: NSSize(width: 10, height: 10)))
        #expect(Snapshot.diffRatio(dark, small) == 1)
    }
}
#endif
