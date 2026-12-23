#if canImport(AppKit)
import AppKit
import Testing
import LumiKit
@testable import LumiUI

/// No request because of what a note says: a link that is only drawn asks
/// nobody for its site's icon.
@Suite("Site icons: nothing is asked for a link that was not followed")
@MainActor
struct FaviconPrivacyTests {
    @MainActor
    final class Asked {
        var hosts: [String] = []
        var followed: Set<String> = []
        var kept: [String: Data] = [:]
    }

    static func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    static func center(_ asked: Asked) -> FaviconCenter {
        let center = FaviconCenter(), data = png()
        center.source = FaviconSource(isFollowed: { asked.followed.contains($0) }, kept: { asked.kept[$0] }) { host in
            await MainActor.run { asked.hosts.append(host) }
            return data
        }
        return center
    }

    @Test("drawn many times: no request; followed: one, and the icon comes")
    func onlyFollowed() async throws {
        let asked = Asked(), center = Self.center(asked)
        for _ in 0..<5 { #expect(center.image(for: "hostile.example") == nil) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked.hosts.isEmpty)

        asked.followed = ["hostile.example"]
        center.hostFollowed("hostile.example")
        #expect(center.image(for: "hostile.example") == nil && center.image(for: "other.example") == nil)
        for _ in 0..<100 where center.image(for: "hostile.example") == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(center.image(for: "hostile.example") != nil)
        #expect(asked.hosts == ["hostile.example"], "one request, at the click")
    }

    @Test("drawn later, or opened again: from this device, never a request, with a kept icon or without")
    func drawnLater() async throws {
        let asked = Asked(), center = Self.center(asked)
        asked.followed = ["swift.org", "none.example"]
        asked.kept = ["swift.org": Self.png(), "erased.example": Self.png()]
        for _ in 0..<3 {
            #expect(center.image(for: "swift.org") != nil)
            #expect(center.image(for: "none.example") == nil && center.image(for: "erased.example") == nil)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.hosts.isEmpty)
    }

    @Test("not on the list, or with the setting off: following asks for nothing")
    func notAsked() async throws {
        let asked = Asked(), center = Self.center(asked)
        center.hostFollowed("other.example")
        asked.followed = ["swift.org"]
        center.enabled = false
        center.hostFollowed("swift.org")
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked.hosts.isEmpty)
    }

    @Test("a note of another book than the open one: the globe, never the open book's account", arguments: [true, false])
    func otherBook(siteIcons: Bool) throws {
        var style = MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens)
        style.siteIcons = siteIcons
        let block = try #require(MarkdownParser.parse("[x](https://swift.org/)").blocks.first)
        let text = MarkdownAttributedBuilder(style: style).fragment(for: block)
        var hosts: [String?] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { v, _, _ in
            if let f = v as? FaviconAttachment { hosts.append(f.host) }
        }
        #expect(hosts == [siteIcons ? "swift.org" : nil])
    }

    @Test("a list that was erased hides the icon at once")
    func erased() {
        let asked = Asked(), center = Self.center(asked)
        asked.followed = ["swift.org"]
        center.setImage(NSImage(size: NSSize(width: 2, height: 2)), for: "swift.org")
        #expect(center.image(for: "swift.org") != nil)
        asked.followed = []
        #expect(center.image(for: "swift.org") == nil)
    }
}
#endif
