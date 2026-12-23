#if canImport(AppKit)
import AppKit
import AVKit
import PDFKit
import SwiftUI
import Testing
import WebKit
@testable import LumiKit
@testable import LumiUI

/// Whoever asks the network behind the loader's back (`AsyncImage`,
/// `Data(contentsOf:)` go through the shared session).
private final class NetworkSpy: URLProtocol, @unchecked Sendable {
    static let host = "remote-media.test"
    private static let lock = NSLock()
    private nonisolated(unsafe) static var log: [String] = []
    static var asked: [String] { lock.withLock { log } }

    override class func canInit(with request: URLRequest) -> Bool {
        guard request.url?.host()?.hasSuffix(host) == true else { return false }
        lock.withLock { log.append(request.url!.absoluteString) }
        return true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
    override func stopLoading() {}
}

/// Drawing a note asks nobody for what it names on the network; a press
/// asks for that one item.
@Suite("Remote media: nothing before a press", .serialized)
@MainActor
struct RemoteMediaViewTests {
    final class Pressed: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ s: String) { lock.withLock { list.append(s) } }
        var all: [String] { lock.withLock { list } }
    }

    static func at(_ path: String) -> String { "https://\(NetworkSpy.host)/\(path)" }

    static let files = """
    # Uma nota de outra pessoa

    ![foto](\(at("a.png")))

    > ![outra](\(at("b.png")))

    ![filme](\(at("c.mp4")))

    ![som](\(at("d.mp3")))

    ![papel](\(at("e.pdf")))

    ![nota](\(at("f.md")))

    ![sem https](http://\(NetworkSpy.host)/g.png)
    """

    /// Never pressed here: a site's own player really asks for its page.
    static let note = files + """


    ![](https://www.youtube.com/watch?v=dQw4w9WgXcQ)

    ![](https://vimeo.com/123456)
    """

    /// With the loader and the shared session watched. `answer` nil: it fails.
    func watched(_ run: @MainActor (Pressed) async throws -> Void) async throws {
        let pressed = Pressed(), before = RemoteMediaConsent.load, spied = NetworkSpy.asked.count
        URLProtocol.registerClass(NetworkSpy.self)
        RemoteMediaConsent.load = { (url: URL, _: Int64) async throws(RemoteMediaRefusal) -> RemoteFile in
            pressed.add(url.lastPathComponent)
            guard let file = RemoteFile.make(ext: url.pathExtension) else { throw .failed }
            if url.pathExtension == "png" { try? Self.png.write(to: file.url) }
            return file
        }
        defer {
            RemoteMediaConsent.load = before
            URLProtocol.unregisterClass(NetworkSpy.self)
        }
        try await run(pressed)
        #expect(NetworkSpy.asked.count == spied, "\(NetworkSpy.asked)")
    }

    nonisolated static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }()

    @MainActor final class Shown {
        var scroll: NSScrollView?
        let since = Date()
        let window: NSWindow
        init(_ view: some View, size: NSSize = NSSize(width: 800, height: 2400)) {
            _ = NSApplication.shared
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view
                .environment(\.markdownScrollViewSink, MarkdownScrollViewSink(attach: { [weak self] in self?.scroll = $0 }))
                .environment(\.theme, LumiTheme.tokyoNight.tokens)
                .environment(\.lumiMotion, false)
                .frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
        }

        /// The placeholders' buttons on screen.
        var hints: [MarkdownHintTarget] {
            MarkdownReading.hintTargets(in: scroll).filter { $0.id?.hasPrefix("remote.") == true && $0.id?.hasSuffix(".all") == false }
                .sorted { $0.rect.minY < $1.rect.minY }
        }
        var all: [MarkdownHintTarget] {
            MarkdownReading.hintTargets(in: scroll).filter { $0.id?.hasSuffix(".all") == true }
        }

        func wait(_ until: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(60)
            repeat {
                try await Task.sleep(for: .milliseconds(50))
                window.contentView?.layoutSubtreeIfNeeded()
            } while !until() && Date() < deadline
        }

        /// Views that would open an address by themselves.
        var players: [NSView] {
            func under(_ v: NSView) -> [NSView] { v.subviews.flatMap { [$0] + under($0) } }
            return under(window.contentView!).filter { $0 is WKWebView || $0 is AVPlayerView || $0 is PDFView }
        }
    }

    func reader(_ text: String, title: String = "Nota") -> some View { MarkdownReader(title: title, text: text) }

    @Test("a note with every kind: drawn, nothing is asked for; what can be loaded says so to `f`")
    func drawn() async throws {
        try await watched { pressed in
            let shown = Shown(reader(Self.note))
            defer { shown.window.close() }
            try await shown.wait { shown.hints.count >= 7 }
            try await Task.sleep(for: .milliseconds(300))
            // Not the note of another site, nor the one without https.
            #expect(shown.hints.count == 7 && shown.all.count == 7)
            #expect(shown.players.isEmpty)
            #expect(pressed.all.isEmpty)
        }
    }

    @Test("one press loads only that one; the second action loads the rest of this note, each once")
    func press() async throws {
        try await watched { pressed in
            let shown = Shown(reader(Self.files))
            defer { shown.window.close() }
            try await shown.wait { shown.hints.count >= 5 }
            try #require(shown.hints.first).action()
            try await shown.wait { shown.hints.count == 4 }
            #expect(pressed.all == ["a.png"] && shown.players.isEmpty)
            try #require(shown.all.first).action()
            try await shown.wait { shown.hints.isEmpty && pressed.all.count >= 5 }
            #expect(pressed.all.sorted() == ["a.png", "b.png", "c.mp4", "d.mp3", "e.pdf"], "never the http one, nor the note")
        }
    }

    @Test("Enter on the selected placeholder loads it, and only it")
    func enter() async throws {
        try await watched { pressed in
            let shown = Shown(reader("Texto.\n\n![foto](\(Self.at("a.png")))\n\n![outra](\(Self.at("b.png")))\n"))
            defer { shown.window.close() }
            try await shown.wait { shown.hints.count == 2 }
            let text = try #require(shown.scroll?.documentView as? NSTextView), storage = try #require(text.textStorage)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(!MarkdownReading.loadSelectedMedia(in: shown.scroll))
            var second = NSNotFound
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
                if let a = v as? MarkdownBlockAttachment, case let .media(ref) = a.payload, ref.alt == "outra" { second = r.location }
            }
            try #require(second != NSNotFound)
            text.setSelectedRange(NSRange(location: second, length: 1))
            #expect(MarkdownReading.loadSelectedMedia(in: shown.scroll))
            try await shown.wait { shown.hints.count == 1 }
            #expect(pressed.all == ["b.png"])
            #expect(!MarkdownReading.loadSelectedMedia(in: shown.scroll), "it is there already")
        }
    }

    @Test("the hover card, a card and the zoom ask for nothing")
    func otherPlaces() async throws {
        try await watched { pressed in
            for view in [AnyView(CompactProse(text: Self.note)),
                         AnyView(reader(Self.note).environment(\.markdownLite, true)),
                         AnyView(MarkdownZoomOverlay(item: .init(url: URL(string: Self.at("a.png"))!)))] {
                let shown = Shown(view)
                try await Task.sleep(for: .milliseconds(400))
                shown.window.contentView?.layoutSubtreeIfNeeded()
                #expect(shown.players.isEmpty)
                shown.window.close()
            }
            #expect(pressed.all.isEmpty)
        }
    }

    @Test("Live Preview: drawn, nothing is asked for, not by Enter on the line either; the placeholder takes the click")
    func livePreview() async throws {
        try await watched { pressed in
            let dir = try MediaEmbedUITests.book()
            defer { try? FileManager.default.removeItem(at: dir) }
            let text = "# T\n\n![foto](\(Self.at("a.png")))\n\n![outra](\(Self.at("b.png")))\n\nfim"
            let (view, c) = MediaEmbedUITests.liveEditor(text, dir: dir)
            let widgets = try #require(view.liveOverlays).mountedViews
            #expect(widgets.count == 2 && widgets.allSatisfy { $0.takesClicks() })
            #expect(pressed.all.isEmpty)
            c.userMovedSelection(to: NSRange(location: (text as NSString).range(of: "![outra]").location, length: 0))
            // Its source is shown there, and no placeholder.
            c.send(.return)
            try await Task.sleep(for: .milliseconds(200))
            #expect(pressed.all.isEmpty)
            #expect(view.remoteMedia.items().map(\.address.lastPathComponent) == ["a.png", "b.png"])
        }
    }

    @Test("another note, or the note closed: nothing is remembered, and the file goes")
    func forgotten() async throws {
        try await watched { pressed in
            let consent = RemoteMediaConsent(), item = RemoteMediaItem(kind: .video, address: URL(string: Self.at("c.mp4"))!)
            @MainActor func file(_ note: String) -> URL? {
                if case let .ready(f, _)? = consent.phase(item, in: note) { f?.url } else { nil }
            }
            consent.press(item, in: "um")
            for _ in 0..<100 where file("um") == nil { try await Task.sleep(for: .milliseconds(20)) }
            let url = try #require(file("um"))
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(consent.phase(item, in: "dois") == nil && consent.isWaiting(item, in: "dois"), "a view already on another note")
            consent.press(RemoteMediaItem(kind: .player, address: URL(string: Self.at("p"))!), in: "dois")
            #expect(consent.phase(item, in: "um") == nil && consent.phase(item, in: "dois") == nil)
            #expect(!FileManager.default.fileExists(atPath: url.path))

            // Closed while it loads: what comes is dropped.
            consent.press(item, in: "dois")
            consent.forget()
            try await Task.sleep(for: .milliseconds(200))
            #expect(consent.phase(item, in: "dois") == nil)
            #expect(pressed.all.count == 2)
        }
    }

    @Test("a reader given another note shows its placeholder again")
    func readerReused() async throws {
        try await watched { pressed in
            let text = "![foto](\(Self.at("a.png")))\n"
            let state = Title()
            let shown = Shown(Reused(state: state, text: text))
            defer { shown.window.close() }
            try await shown.wait { shown.hints.count == 1 }
            try #require(shown.hints.first).action()
            try await shown.wait { shown.hints.isEmpty }
            #expect(shown.all.isEmpty)
            state.title = "Outra"
            try await shown.wait { shown.hints.count == 1 }
            #expect(shown.hints.count == 1 && pressed.all == ["a.png"])
        }
    }

    @MainActor @Observable final class Title { var title = "Uma" }

    struct Reused: View {
        let state: Title
        let text: String
        var body: some View { MarkdownReader(title: state.title, text: text) }
    }

    @Test("a data address is only an image: a video, an audio and a PDF get no player and no PDF view", arguments: ["mp4", "mp3", "pdf"])
    func dataAddress(ext: String) async throws {
        try await watched { pressed in
            let list = Data("#EXTM3U\n#EXTINF:1,\n\(Self.at("s.ts"))\n".utf8).base64EncodedString()
            let url = try #require(URL(string: "data:application/vnd.apple.mpegurl;base64,\(list)/x.\(ext)"))
            let kind: MediaKind = ext == "mp4" ? .video : ext == "mp3" ? .audio : .pdf
            let shown = Shown(MediaView(reference: MediaReference(url: url, alt: "x", kind: kind)), size: NSSize(width: 500, height: 400))
            defer { shown.window.close() }
            try await shown.wait { !shown.players.isEmpty || Date() > shown.since.addingTimeInterval(0.6) }
            #expect(shown.players.isEmpty && pressed.all.isEmpty)
        }
    }

    @Test("a playlist under the name of a video or an audio gets no player; a file with other bytes does", arguments: ["mp4", "mp3"])
    func playlist(ext: String) async throws {
        try await watched { _ in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-playlist-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let list = dir.appendingPathComponent("a." + ext), other = dir.appendingPathComponent("b." + ext)
            try Data("\u{FEFF}\n #EXTM3U\n\(Self.at("s.ts"))\n".utf8).write(to: list)
            try Data([0, 0, 0, 24] + Array("ftypmp42".utf8)).write(to: other)
            for (url, plays) in [(list, false), (other, true)] {
                let shown = Shown(MediaView(reference: MediaReference(url: url, alt: "x", kind: ext == "mp4" ? .video : .audio)),
                                  size: NSSize(width: 500, height: 400))
                try await shown.wait { Date() > shown.since.addingTimeInterval(0.8) }
                let played = shown.players.contains { ($0 as? AVPlayerView)?.player != nil }
                #expect(played == plays, "\(url.lastPathComponent)")
                shown.window.close()
            }
        }
    }

    @Test("the note's width is not the placeholder's: the whole name of the site has room, in a narrow pane too")
    func width() throws {
        func height(_ text: String, _ width: CGFloat) throws -> CGFloat {
            guard case let .media(ref)? = MarkdownParser.parse(text).blocks.first else { throw CocoaError(.featureUnsupported) }
            let host = NSHostingView(rootView: MediaView(reference: ref).environment(\.markdownAttachmentWidth, width)
                .frame(width: width).fixedSize(horizontal: false, vertical: true))
            return host.fittingSize.height
        }
        let plain = try height("![foto](\(Self.at("a.png")))", 600)
        #expect(try height("![foto|1](\(Self.at("a.png")))", 600) == plain)
        #expect(try height("![foto|60x20](\(Self.at("a.png")))", 600) == plain)
        let long = "https://" + String(repeating: "known-site.example.", count: 6) + "other.test/a.png"
        #expect(try height("![foto](\(long))", 220) > height("![foto](\(Self.at("a.png")))", 220) + 20, "it wraps, and is never cut")
    }

    /// A loader that waits for `open`, and says how many run at once.
    actor Gate {
        var running = 0, most = 0, caps: [Int64] = []
        private var isOpen = false
        func enter(_ cap: Int64) async {
            running += 1
            most = max(most, running)
            caps.append(cap)
            while !isOpen { try? await Task.sleep(for: .milliseconds(10)) }
            running -= 1
        }
        func open() { isOpen = true }
    }

    @Test("load all: three at a time, what is listed and still there, and no more than the total")
    func loadAll() async throws {
        let before = RemoteMediaConsent.load, gate = Gate()
        defer { RemoteMediaConsent.load = before }
        RemoteMediaConsent.load = { (url: URL, cap: Int64) async throws(RemoteMediaRefusal) -> RemoteFile in
            await gate.enter(cap)
            // As large as it may be, without writing it.
            guard let file = RemoteFile.make(ext: "bin") else { throw .failed }
            truncate(file.url.path, off_t(cap))
            return file
        }
        let consent = RemoteMediaConsent()
        let sounds = (0..<5).map { RemoteMediaItem(kind: .audio, address: URL(string: "https://s\($0).test/a.mp3")!) }
        let later = RemoteMediaItem(kind: .audio, address: URL(string: "https://later.test/a.mp3")!)
        consent.items = { Array(sounds.dropLast()) + [later] }
        consent.pressAll(sounds, in: "um")
        try await Task.sleep(for: .milliseconds(500))
        #expect(await gate.running == 2, "two of the largest take the whole total: the third waits for what they leave")
        await gate.open()
        func failed(_ i: Int) -> Bool { if case .failed(.total)? = consent.phase(sounds[i], in: "um") { true } else { false } }
        for _ in 0..<200 where !failed(3) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(failed(2) && failed(3) && !failed(0) && !failed(1))
        #expect(await gate.caps.reduce(0, +) <= RemoteMediaConsent.totalBytes)
        #expect(consent.isWaiting(sounds[4], in: "um") && consent.isWaiting(later, in: "um"), "gone from the note; written after the count")
        #expect(consent.isWaiting(sounds[2], in: "um"), "it can still be loaded by itself")
        consent.forget()

        let small = (0..<8).map { RemoteMediaItem(kind: .image, address: URL(string: "https://i.test/\($0).png")!) }
        let images = Gate()
        RemoteMediaConsent.load = { (url: URL, cap: Int64) async throws(RemoteMediaRefusal) -> RemoteFile in
            await images.enter(cap)
            throw .failed
        }
        consent.items = { small }
        consent.pressAll(small, in: "um")
        try await Task.sleep(for: .milliseconds(200))
        #expect(await images.running == RemoteMediaConsent.atOnce)
        await images.open()
        try await Task.sleep(for: .milliseconds(1000))
        #expect(await images.caps.count == 8)
        #expect(await images.most == RemoteMediaConsent.atOnce)
    }

    @Test("the button counts items and sites; the note's own text is said to be its own")
    func said() {
        let items = ["https://a.test/1.png", "https://a.test/2.png", "https://b.test/3.png"].map { RemoteMediaItem(kind: .image, address: URL(string: $0)!) }
        let title = RemoteMediaPlaceholder.allTitle(items)
        #expect(title.contains("3") && title.contains(L("markdown.remote.sites", 2)))
        #expect(L("markdown.remote.written", "Image from apple").hasPrefix("Image") == false)
    }

    @Test("an image is decoded no larger than the limit; bytes that are none, and an SVG, are refused")
    func decoded() throws {
        let file = try #require(RemoteFile.make(ext: "png"))
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 6000, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try #require(rep.representation(using: .png, properties: [:])).write(to: file.url)
        #expect(RemoteImage.decode(file.url)?.cgImage.width == RemoteImage.side)
        try Self.png.write(to: file.url)
        #expect(RemoteImage.decode(file.url)?.cgImage.width == 40)
        for text in ["nada", "<svg xmlns='http://www.w3.org/2000/svg' width='9' height='9'/>"] {
            try Data(text.utf8).write(to: file.url)
            #expect(RemoteImage.decode(file.url) == nil)
        }
    }

    @Test("the items of a note: nested ones too, each once, and nothing of the book")
    func items() {
        let text = Self.note + "\n\n- item\n\n  ![de novo](\(Self.at("a.png")))\n\n> [!note]- Fechado\n>\n> ![z](\(Self.at("z.png")))\n\n![](local.png)\n\n![](data:image/png;base64,AA)\n"
        let all = RemoteMediaItem.all(in: MarkdownParser.parse(text).blocks)
        #expect(Set(all).count == all.count)
        #expect(all.filter { $0.kind == .image }.map(\.address.lastPathComponent) == ["a.png", "b.png", "g.png", "z.png"])
        #expect(all.filter { $0.kind == .player }.map { RemoteMedia.host($0.address) } == ["www.youtube-nocookie.com", "player.vimeo.com"])
    }

    @Test("math web views open only the page that lumi wrote; a link goes out as it was written")
    func math() {
        #expect(MathWebView.allows(URL(fileURLWithPath: "/tmp/p.html"), isLink: false) && MathWebView.allows(URL(string: "about:blank"), isLink: false))
        #expect(!MathWebView.allows(URL(string: "https://example.com/"), isLink: false))
        #expect(!MathWebView.allows(URL(fileURLWithPath: "/tmp/p.html"), isLink: true) && !MathWebView.allows(nil, isLink: false))
        let page = URL(fileURLWithPath: "/nowhere/web", isDirectory: true)
        #expect(MathWebViewGuard.asWritten(URL(string: "file:///nowhere/web/Pasta/b.md#x")!, page: page).absoluteString == "Pasta/b.md#x")
        #expect(MathWebViewGuard.asWritten(URL(string: "file:///nowhere/web/r.html#x")!, shown: URL(string: "file:///nowhere/web/r.html"), page: page).absoluteString == "#x")
        let out = URL(string: "https://example.com/a")!
        #expect(MathWebViewGuard.asWritten(out, page: page) == out)
        let cfg = MathWebView.configuration(script: false)
        #expect(!cfg.websiteDataStore.isPersistent && !cfg.websiteDataStore.proxyConfigurations.isEmpty)
        #expect(!cfg.defaultWebpagePreferences.allowsContentJavaScript)
    }
}
#endif
