#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Embed size + alignment on the Mac: the reader box geometry (offscreen
/// pixels), the Live Preview widget chrome and the edit path.
@Suite("Embed size and alignment (Mac)", .serialized)
@MainActor
struct MediaEmbedUITests {
    /// A solid-colour PNG inside a fresh "book" folder.
    static func book() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lumi-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 200, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 400, height: 200).fill()
        NSGraphicsContext.restoreGraphicsState()
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("foto.png"))
        return dir
    }

    /// Columns of row `y` that are strongly red.
    static func redSpan(_ rep: NSBitmapImageRep, row y: Int) -> ClosedRange<Int>? {
        guard let data = rep.bitmapData else { return nil }
        var lo: Int?, hi: Int?
        for x in 0..<rep.pixelsWide {
            let o = (y * rep.pixelsWide + x) * 4
            if data[o] > 200, data[o + 1] < 60, data[o + 2] < 60 {
                if lo == nil { lo = x }
                hi = x
            }
        }
        guard let lo, let hi else { return nil }
        return lo...hi
    }

    static func boxRender(_ display: MediaDisplay, measure: CGFloat = 600) throws -> ClosedRange<Int>? {
        let view = NSHostingView(rootView: Color(red: 1, green: 0, blue: 0).frame(height: 40)
            .modifier(MediaBox(display: display, measure: measure))
            .frame(width: measure))
        view.frame = NSRect(x: 0, y: 0, width: measure, height: 40)
        StructuredRenderTests.settle(view, 0.05)
        let rep = try #require(Snapshot.render(view, background: .white))
        return redSpan(rep, row: 20)
    }

    @Test("MediaBox: width and left / center / right placement")
    func boxGeometry() throws {
        let cases: [(MediaDisplay, ClosedRange<Int>)] = [
            (MediaDisplay(size: MediaSize(width: .px(200)), align: .left), 0...199),
            (MediaDisplay(size: MediaSize(width: .px(200)), align: .center), 200...399),
            (MediaDisplay(size: MediaSize(width: .px(200)), align: .right), 400...599),
            (MediaDisplay(size: MediaSize(width: .percent(50)), align: .right), 300...599),
            (MediaDisplay(size: MediaSize(width: .px(2000)), align: .left), 0...599),
            (.none, 0...599),
        ]
        for (display, expected) in cases {
            let span = try Self.boxRender(display)
            #expect(span == expected, "\(display)")
        }
    }

    /// Columns of row `y` that are not the black page background.
    static func inkSpan(_ rep: NSBitmapImageRep, row y: Int) -> ClosedRange<Int>? {
        guard let data = rep.bitmapData else { return nil }
        var lo: Int?, hi: Int?
        for x in 0..<rep.pixelsWide {
            let o = (y * rep.pixelsWide + x) * 4
            if Int(data[o]) + Int(data[o + 1]) + Int(data[o + 2]) > 24 {
                if lo == nil { lo = x }
                hi = x
            }
        }
        guard let lo, let hi else { return nil }
        return lo...hi
    }

    @Test("reader: sized embeds lay out at their width and alignment (offscreen)")
    func readerRender() throws {
        let dir = try Self.book()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("foto.png").absoluteString
        let text = "![a|200|left](\(src))\n\n![b|300|center](\(src))\n\n![c|50%|right](\(src))"
        let size = NSSize(width: 900, height: 900)
        let c = ParityRenderTests.readerView(text, theme: .tokyoNight, size: size, title: "Mídia")
        let page = NSView(frame: NSRect(origin: .zero, size: size))
        c.scrollView.frame = page.bounds
        page.addSubview(c.scrollView)
        c.overlays.layout()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        c.overlays.layout()
        let rep = try #require(Snapshot.render(page, background: .black))
        try ParityRenderTests.png(page, "media-reader-align", background: .black)
        // Each media box (image or its placeholder) is a band of rows
        // with the same horizontal extent.
        var boxes: [ClosedRange<Int>] = []
        var run = 0
        var last: ClosedRange<Int>?
        for y in 150..<rep.pixelsHigh {
            let span = Self.inkSpan(rep, row: y)
            if let span, span == last { run += 1 } else { run = 0 }
            if run == 20, let span { boxes.append(span) }
            last = span
        }
        try #require(boxes.count == 3, "\(boxes)")
        let measureStart = boxes[0].lowerBound
        #expect(abs(boxes[0].count - 200) <= 2)
        #expect(abs(boxes[1].count - 300) <= 2)
        let measure = Double(boxes[2].upperBound - measureStart + 1)
        #expect(abs(Double(boxes[2].count) - measure / 2) <= 2)
        #expect(abs(Double(boxes[1].lowerBound - measureStart) - (measure - 300) / 2) <= 2)
    }

    static func liveEditor(_ text: String, dir: URL, doc: FakeDocument? = nil) -> (VimAppKitTextView, VimController) {
        let c = doc.map { VimController(document: $0) } ?? VimController(initialText: text)
        if doc != nil { c.bindDocument() }
        let (view, _, _) = ParityRenderTests.editor("", theme: .tokyoNight, size: NSSize(width: 900, height: 700))
        view.attach(c)
        let note = dir.appendingPathComponent("nota.md")
        view.applyPresentation(.live(LivePreviewOptions(baseURL: note, vaultRoot: dir, readingWidth: 680)), theme: LumiTheme.tokyoNight.tokens)
        LivePreviewEditorTests.settle(view)
        return (view, c)
    }

    @Test("Live Preview: a sized wikilink embed mounts as a widget at its box")
    func liveWidget() throws {
        let dir = try Self.book()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (view, _) = Self.liveEditor("# T\n\n![[foto.png|200|right]]\n\nfim", dir: dir)
        let overlays = try #require(view.liveOverlays)
        let w = try #require(overlays.mountedViews.first)
        #expect(w.media == MediaDisplay(size: MediaSize(width: .px(200)), align: .right))
        #expect(abs(w.mediaBox.maxX - w.bounds.width) < 0.5 && w.mediaBox.width == 200)
    }

    @Test("toolbar / handle change = one minimal ranged op; read-only shows no chrome")
    func liveEdit() throws {
        let dir = try Self.book()
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = "# T\n\n![[foto.png|200|right]]\n\nfim"
        let doc = FakeDocument(text)
        let (view, c) = Self.liveEditor(text, dir: dir, doc: doc)
        let w = try #require(view.liveOverlays?.mountedViews.first)
        w.showChrome()
        #expect(w.isEditingChromeVisible)
        let lineStart = ("# T\n\n" as NSString).length
        let breaks = doc.groupBreaks
        #expect(view.applyMediaChange(at: lineStart, .align(.center)))
        #expect(doc.localOps.last == [TextEdit(location: lineStart + 16, length: 5, replacement: "center")])
        #expect(doc.text == "# T\n\n![[foto.png|200|center]]\n\nfim")
        #expect(doc.groupBreaks > breaks) // its own undo step
        #expect(view.applyMediaChange(at: lineStart, .size(MediaSize(width: .px(400)))))
        #expect(doc.localOps.last == [TextEdit(location: lineStart + 12, length: 3, replacement: "400")])
        #expect(!view.applyMediaChange(at: lineStart, .size(MediaSize(width: .px(400))))) // no-op
        #expect(view.string == doc.text)
        _ = c

        doc.isEditable = false
        let (ro, _) = Self.liveEditor(doc.text, dir: dir, doc: doc)
        let rw = try #require(ro.liveOverlays?.mountedViews.first)
        rw.showChrome()
        #expect(!rw.isEditingChromeVisible)
        #expect(!ro.applyMediaChange(at: lineStart, .align(.left)))
    }

    @Test("local undo reverts a toolbar change in one step")
    func undo() throws {
        let dir = try Self.book()
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = "![[foto.png|200]]\nfim"
        let (view, c) = Self.liveEditor(text, dir: dir)
        c.send(.character("j"))
        #expect(view.applyMediaChange(at: 0, .align(.left)))
        #expect(c.buffer.text == "![[foto.png|200|left]]\nfim")
        c.send(.character("u"))
        #expect(c.buffer.text == text)
    }

    @Test("render: Live Preview media chrome (LUMI_RENDER_DIR)")
    func chromeRender() throws {
        guard ParityRenderTests.dir != nil else { return }
        let dir = try Self.book()
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = "# Fotos\n\n![[foto.png|300|center]]\n\nfim"
        let doc = FakeDocument(text)
        let c = VimController(document: doc)
        c.bindDocument()
        let (view, _, scroll) = ParityRenderTests.editor("", theme: .tokyoNight, size: NSSize(width: 900, height: 500))
        view.attach(c)
        view.applyPresentation(.live(LivePreviewOptions(baseURL: dir.appendingPathComponent("n.md"), vaultRoot: dir, readingWidth: 680)),
                               theme: LumiTheme.tokyoNight.tokens)
        LivePreviewEditorTests.settle(view)
        c.send(.character("G"))
        view.refreshLive()
        LivePreviewEditorTests.settle(view)
        LivePreviewEditorTests.settle(view)
        let w = try #require(view.liveOverlays?.mountedViews.first)
        w.showChrome()
        w.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try ParityRenderTests.png(scroll, "media-live-chrome", background: MarkdownPalette.concrete(LumiTheme.tokyoNight.tokens.background))
    }

    @Test("resize drag: width follows the trailing edge, snapped to 10")
    func dragWidth() {
        let center = MediaDisplay(size: MediaSize(width: .px(200)), align: .center)
        #expect(LiveWidgetHostView.dragWidth(to: 503, display: center, available: 680) == 330)
        #expect(LiveWidgetHostView.dragWidth(to: 247, display: MediaDisplay(align: .left), available: 680) == 250)
        #expect(LiveWidgetHostView.dragWidth(to: 380, display: MediaDisplay(align: .right), available: 680) == 300)
        #expect(LiveWidgetHostView.dragWidth(to: 5000, display: MediaDisplay(align: .left), available: 680) == 680)
        #expect(LiveWidgetHostView.dragWidth(to: 3, display: MediaDisplay(align: .left), available: 680) == 40)
    }
}
#endif
