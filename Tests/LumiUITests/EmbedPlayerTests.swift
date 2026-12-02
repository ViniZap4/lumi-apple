#if canImport(AppKit)
import AppKit
import Testing
import WebKit
@testable import LumiUI

/// YouTube "Error 153" (#17): the player loads inside a local wrapper
/// with an https base URL so it gets a Referer, and the web view stays
/// locked down (main frame pinned, everything else to the browser).
@Suite("Embed player", .serialized)
@MainActor
struct EmbedPlayerTests {
    @Test("the wrapper frames the nocookie player with origin and a referrer policy")
    func wrapper() throws {
        let html = try #require(EmbedPlayerPage.html(.youtube(id: "dQw4w9WgXcQ")))
        #expect(html.contains("src=\"https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?origin=https://lumi.app&amp;rel=0&amp;playsinline=1\""))
        #expect(html.contains("referrerpolicy=\"strict-origin-when-cross-origin\""))
        #expect(html.contains("default-src 'none'"))
        #expect(!html.contains("<script"))
        #expect(EmbedPlayerPage.baseURL.absoluteString == "https://lumi.app/")
    }

    @Test("navigation policy: wrapper and player stay, the rest goes to the browser")
    func policy() {
        let d = EmbedPlayerPage.decide
        #expect(d(URL(string: "about:blank"), true, false) == .allow)
        #expect(d(URL(string: "https://lumi.app/"), true, false) == .allow)
        let yt = URL(string: "https://www.youtube-nocookie.com/embed/x")!
        #expect(d(yt, false, false) == .allow)
        let watch = URL(string: "https://www.youtube.com/watch?v=x")!
        #expect(d(watch, true, false) == .external(watch))
        #expect(d(watch, false, true) == .external(watch))
        #expect(d(URL(string: "https://evil.example/x"), false, false) == .cancel)
        #expect(d(URL(string: "javascript:alert(1)"), true, false) == .cancel)
        #expect(d(URL(string: "file:///etc/passwd"), false, false) == .cancel)
    }

    /// Live check (network + window server): the player renders instead
    /// of the error card. Only with `LUMI_EMBED_LIVE=1`; the PNG lands in
    /// `LUMI_RENDER_DIR`.
    @Test("live: YouTube plays from the wrapper", .enabled(if: ProcessInfo.processInfo.environment["LUMI_EMBED_LIVE"] == "1"))
    func live() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 360), configuration: config)
        let delegate = EmbedPlayerDelegate()
        delegate.openExternal = { _ in }
        view.navigationDelegate = delegate
        view.uiDelegate = delegate
        view.loadHTMLString(try #require(EmbedPlayerPage.html(.youtube(id: "jNQXAC9IVRw"))), baseURL: EmbedPlayerPage.baseURL)
        try await Task.sleep(for: .seconds(8))
        let image = try await view.takeSnapshot(configuration: nil)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"],
           let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("mac-youtube-embed.png"))
        }
    }
}
#endif
