import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// Favicons before external links (batch 1203, SPEC-LFM rendering note):
// a 14 pt icon, rounded 3 pt, on the text baseline, before every http(s)
// link in the reader, the hover card, Kanban cards and canvas nodes.
// The icon comes from the open book's server at the moment the person
// follows a link to the site, and stays on this device (`FollowedHosts`):
// drawing reads it from there and never asks. A local-only book, the
// preference off, a site not followed yet, a link to an IP, or a site
// without an icon shows the generic globe. Never inside code spans (a code span holds no link).

/// Where favicons come from for the open book: the account's server.
public struct FaviconSource: Sendable {
    /// The person followed a link to it (`FollowedHosts`).
    public var isFollowed: @MainActor @Sendable (_ host: String) -> Bool
    /// The icon kept on this device. No request.
    public var kept: @MainActor @Sendable (_ host: String) -> Data?
    /// Asks the server, and keeps what comes. Only because the person is
    /// following a link to the host right now, never because one is drawn.
    public var load: @Sendable (_ host: String) async -> Data?

    public init(isFollowed: @escaping @MainActor @Sendable (_ host: String) -> Bool,
                kept: @escaping @MainActor @Sendable (_ host: String) -> Data?,
                load: @escaping @Sendable (_ host: String) async -> Data?) {
        self.isFollowed = isFollowed
        self.kept = kept
        self.load = load
    }
}

@MainActor
@Observable
public final class FaviconCenter {
    public static let shared = FaviconCenter()

    /// Posted (main thread) when an icon arrives; `userInfo["host"]`.
    public static let didLoad = Notification.Name("lumi.favicons.didLoad")

    /// The open book's source; nil (local-only book, signed out) → globe.
    @ObservationIgnored public var source: FaviconSource? {
        didSet { reset() }
    }
    /// "Mostrar ícones de sites nos links" (off → globe).
    @ObservationIgnored public var enabled = true {
        didSet { if oldValue != enabled { reset() } }
    }
    /// Bumped when an icon arrives or the source / setting changes.
    public private(set) var revision = 0

    @ObservationIgnored private var images: [String: MarkdownPlatformImage] = [:]
    /// Looked for on this device already.
    @ObservationIgnored private var looked: Set<String> = []
    @ObservationIgnored private var generation = 0

    public init() {}

    /// The decoded icon for `host`, or nil (draw the globe). Never asks for
    /// one; views re-render through `revision` when a followed link brings it.
    func image(for host: String?) -> MarkdownPlatformImage? {
        _ = revision
        guard let host, enabled, let source, source.isFollowed(host) else { return nil }
        if let img = images[host] { return img }
        guard looked.insert(host).inserted, let img = source.kept(host).flatMap(Self.decode) else { return nil }
        images[host] = img
        return img
    }

    /// The person is following a link to `host`: its icon is asked for now,
    /// and links to it on screen are drawn again when it comes.
    public func hostFollowed(_ host: String) {
        guard enabled, let source, source.isFollowed(host) else { return }
        let gen = generation
        Task { [weak self] in
            let data = await source.load(host)
            guard let self, gen == self.generation, let data, let img = Self.decode(data) else { return }
            self.images[host] = img
            self.revision += 1
            NotificationCenter.default.post(name: Self.didLoad, object: self, userInfo: ["host": host])
        }
    }

    /// Install a decoded icon (tests, previews).
    func setImage(_ img: MarkdownPlatformImage?, for host: String) {
        images[host] = img
        looked.insert(host)
        revision += 1
        NotificationCenter.default.post(name: Self.didLoad, object: self, userInfo: ["host": host])
    }

    /// Sign-out / session ended: forget every icon.
    public func purge() { reset() }

    private func reset() {
        generation += 1
        images.removeAll()
        looked.removeAll()
        revision += 1
        NotificationCenter.default.post(name: Self.didLoad, object: self, userInfo: [:])
    }

    nonisolated static func decode(_ data: Data) -> MarkdownPlatformImage? {
        #if canImport(AppKit)
        guard let img = NSImage(data: data), img.size.width > 0, img.size.height > 0 else { return nil }
        return img
        #else
        return UIImage(data: data)
        #endif
    }
}

/// Drawing the icon: favicon clipped to a 3 pt rounded square, or the
/// globe line glyph in a dimmed tint.
enum LinkFavicon {
    /// Icon side for a text size: 14 pt at the reader's body size,
    /// smaller with smaller text so the line height never moves.
    static func side(fontSize: CGFloat) -> CGFloat {
        min(14, max(9, (fontSize * 0.86).rounded()))
    }

    /// The host an icon is asked for (nil: not a link that gets an icon).
    static func wantsIcon(_ url: URL) -> Bool {
        let s = url.scheme?.lowercased()
        return s == "http" || s == "https"
    }

    #if canImport(AppKit)
    static func rounded(_ src: NSImage, side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
            NSGraphicsContext.current?.imageInterpolation = .high
            src.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }

    static func globe(side: CGFloat, tint: NSColor) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: side * 0.82, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        let sym = NSImage(systemSymbolName: "globe", accessibilityDescription: "link")?.withSymbolConfiguration(cfg)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let sym else { return true }
            let s = sym.size
            let k = min(rect.width / max(s.width, 1), rect.height / max(s.height, 1), 1)
            let w = s.width * k, h = s.height * k
            sym.draw(in: NSRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h))
            return true
        }
    }
    #endif

    /// SwiftUI prose: the attributed text with an icon piece before each
    /// external link. `wrap` turns each run into its `Text` (link
    /// tracking tags the link runs). Reads `FaviconCenter.revision`, so
    /// the paragraph re-renders when an icon arrives.
    @MainActor
    static func compose(_ attributed: AttributedString, side: CGFloat, dim: Color, siteIcons: Bool,
                        wrap: (AttributedString, URL?) -> Text) -> Text {
        let center = FaviconCenter.shared
        var out = Text(verbatim: "")
        var previous: URL?
        for run in attributed.runs {
            var piece = AttributedString(attributed[run.range])
            let url = run.link
            if let url, url != previous, wantsIcon(url) {
                out = Text("\(out)\(icon(url, side: side, dim: dim, center: siteIcons ? center : nil))\(Text(verbatim: "\u{2009}"))")
            }
            previous = url
            piece.link = url
            out = Text("\(out)\(wrap(piece, url))")
        }
        return out
    }

    @MainActor
    static func icon(_ url: URL, side: CGFloat, dim: Color, center: FaviconCenter?) -> Text {
        #if canImport(AppKit)
        if let img = center?.image(for: FaviconHost.of(url)) {
            return Text(Image(nsImage: rounded(img, side: side))).baselineOffset(-0.18 * side)
        }
        #endif
        return Text(Image(systemName: "globe"))
            .font(.system(size: side * 0.82, weight: .regular))
            .foregroundColor(dim)
            .baselineOffset(-0.08 * side)
    }

    /// Does the text carry an http(s) link run?
    static func hasExternal(_ attributed: AttributedString) -> Bool {
        attributed.runs.contains { $0.link.map(wantsIcon) ?? false }
    }
}

#if canImport(AppKit)
/// The reader's (TextKit 2) icon before an external link: a fixed-size
/// attachment whose image is resolved at draw time, so an icon that
/// arrives later only redraws its own line (no relayout, no rebuild).
final class FaviconAttachment: NSTextAttachment {
    let host: String?
    let side: CGFloat
    let tint: NSColor
    private lazy var globeImage = LinkFavicon.globe(side: side, tint: tint)

    init(host: String?, side: CGFloat, tint: NSColor, capHeight: CGFloat) {
        self.host = host
        self.side = side
        self.tint = tint
        super.init(data: nil, ofType: nil)
        bounds = CGRect(x: 0, y: ((capHeight - side) / 2).rounded(), width: side, height: side)
        image = globeImage
    }

    required init?(coder: NSCoder) { nil }

    private func current() -> NSImage {
        guard Thread.isMainThread else { return globeImage }
        let host = self.host
        let found: NSImage? = MainActor.assumeIsolated { FaviconCenter.shared.image(for: host) }
        return found.map { LinkFavicon.rounded($0, side: side) } ?? globeImage
    }

    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any] = [:], location: any NSTextLocation,
                        textContainer: NSTextContainer?) -> NSImage? {
        current()
    }

    override func image(forBounds imageBounds: NSRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> NSImage? {
        current()
    }
}
#endif

/// A standalone site icon (canvas link nodes): the favicon, else the
/// globe in the current foreground style.
public struct LinkFaviconView: View {
    let url: URL?
    var side: CGFloat = 14
    @State private var center = FaviconCenter.shared
    @Environment(\.markdownSiteIcons) private var siteIcons

    public init(url: URL?, side: CGFloat = 14) {
        self.url = url
        self.side = side
    }

    public var body: some View {
        #if canImport(AppKit)
        if siteIcons, let url, LinkFavicon.wantsIcon(url), let img = center.image(for: FaviconHost.of(url)) {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .accessibilityHidden(true)
        } else {
            globe
        }
        #else
        globe
        #endif
    }

    private var globe: some View {
        Image(systemName: DateIcon.globe.symbol)
            .font(.system(size: side * 0.86, weight: .regular))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}
