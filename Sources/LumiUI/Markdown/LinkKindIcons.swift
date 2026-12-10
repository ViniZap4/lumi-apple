import SwiftUI
import LumiKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// Internal link kind icons (SPEC-CORES-TIPOS §8): the icon of the link's
// target before its text, toned by the target's kind, in the reader and
// in Live Preview (off the cursor line). The host (the app) decides per
// link from its link resolver and in-memory kind index; nothing here
// reads files.

/// The host's link-kind decision for the note being rendered. `key`
/// names everything the decisions depend on besides the kind index's
/// learned kinds (book, linking note, path list revision, settings): it
/// is part of the reader's fragment-cache key. Learned kinds change only
/// the glyph and tone, redrawn in place (`didChange`).
public final class MarkdownLinkKinds: Hashable, @unchecked Sendable {
    public let key: String
    /// A rendered link URL (reader).
    let url: @MainActor (URL) -> KindStyle.LinkIcon?
    /// A source href (Live Preview): the wikilink's inner text when
    /// `wiki`, else the markdown destination.
    let href: @MainActor (String, Bool) -> KindStyle.LinkIcon?

    public init(key: String, url: @escaping @MainActor (URL) -> KindStyle.LinkIcon?,
                href: @escaping @MainActor (String, Bool) -> KindStyle.LinkIcon?) {
        self.key = key
        self.url = url
        self.href = href
    }

    /// The kind index learned kinds: icons redraw in place.
    public static let didChange = Notification.Name("lumi.linkKinds.didChange")

    public static func == (a: MarkdownLinkKinds, b: MarkdownLinkKinds) -> Bool { a.key == b.key }
    public func hash(into h: inout Hasher) { h.combine(key) }
}

public extension EnvironmentValues {
    /// nil = no kind icons (setting off, or a surface without a book).
    @Entry var markdownLinkKinds: MarkdownLinkKinds? = nil
}

extension NSAttributedString.Key {
    /// `LiveLinkKindBox` on the hidden character before a Live Preview
    /// link: the fragment draws the icon in its reserved kern.
    static let lumiLinkKind = NSAttributedString.Key("lumi.link.kind")
    /// An internal link with no target (quiet dashed style, §8.2).
    static let lumiLinkUnresolved = NSAttributedString.Key("lumi.link.unresolved")
}

/// Metrics and drawing shared by the reader and Live Preview.
enum LinkKindIcon {
    /// The site icon's metrics (§8.3): 14 pt at the body size.
    static func side(fontSize: CGFloat) -> CGFloat { LinkFavicon.side(fontSize: fontSize) }
    /// Gap between icon and text (the favicon's).
    static func gap(fontSize: CGFloat) -> CGFloat { 0.28 * fontSize }

    /// A rendered URL the decision applies to: a book path or a relative
    /// href, never a same-note anchor, an external or a `lumi-*` scheme.
    static func isInternal(_ url: URL) -> Bool {
        if url.isFileURL { return true }
        guard url.scheme == nil else { return false }
        let s = url.absoluteString
        return !s.isEmpty && !s.hasPrefix("#")
    }

    /// The icon colour: the tone over the theme (`link`: the link colour,
    /// quieter, like the web's `.lk-ic`).
    @MainActor
    static func color(_ k: KindStyle.LinkIcon, theme: ThemeTokens, palette: MarkdownPalette) -> MarkdownPlatformColor {
        if k.tone == "link" { return palette.link.withAlphaComponent(0.72) }
        return MarkdownPalette.concrete(theme.toneIcon(k.tone))
    }

    static func weight(_ k: KindStyle.LinkIcon) -> MarkdownPlatformFont.Weight {
        KindStyle.split(k.tone).strong ? .bold : .regular
    }

    #if canImport(AppKit)
    private nonisolated(unsafe) static var images: [String: NSImage] = [:]
    private static let lock = NSLock()

    /// The glyph in a fixed `side` box, cached per glyph / colour / side.
    static func image(_ k: KindStyle.LinkIcon, side: CGFloat, color: NSColor) -> NSImage {
        let rgb = MarkdownPalette.rgb(color)
        let key = "\(k.icon)|\(k.tone)|\(side)|\(rgb.r),\(rgb.g),\(rgb.b),\(rgb.a)"
        lock.lock()
        defer { lock.unlock() }
        if let hit = images[key] { return hit }
        let w: NSFont.Weight = weight(k) == .bold ? .bold : .regular
        let cfg = NSImage.SymbolConfiguration(pointSize: side * 0.82, weight: w)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let sym = NSImage(systemSymbolName: k.lumiIcon.symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            ?? NSImage(systemSymbolName: LumiIcon.note.symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let sym else { return true }
            let s = sym.size
            let f = min(rect.width / max(s.width, 1), rect.height / max(s.height, 1), 1)
            let iw = s.width * f, ih = s.height * f
            sym.draw(in: NSRect(x: (rect.width - iw) / 2, y: (rect.height - ih) / 2, width: iw, height: ih))
            return true
        }
        if images.count > 512 { images.removeAll() }
        images[key] = img
        return img
    }
    #endif
}

#if canImport(AppKit)
/// The reader's (TextKit 2) kind icon before an internal link: a fixed
/// box from the first paint (§8.3 "swap without shift"); the glyph and
/// tone are asked again at draw time, so a kind the index learns later
/// redraws only this box.
final class LinkKindAttachment: NSTextAttachment {
    let url: URL
    let hook: MarkdownLinkKinds
    let side: CGFloat
    let theme: ThemeTokens
    private let built: KindStyle.LinkIcon

    @MainActor
    init(url: URL, hook: MarkdownLinkKinds, icon: KindStyle.LinkIcon, side: CGFloat, theme: ThemeTokens, capHeight: CGFloat) {
        self.url = url
        self.hook = hook
        self.side = side
        self.theme = theme
        self.built = icon
        super.init(data: nil, ofType: nil)
        bounds = CGRect(x: 0, y: ((capHeight - side) / 2).rounded(), width: side, height: side)
        image = Self.render(icon, side: side, theme: theme)
    }

    required init?(coder: NSCoder) { nil }

    @MainActor
    static func render(_ k: KindStyle.LinkIcon, side: CGFloat, theme: ThemeTokens) -> NSImage {
        LinkKindIcon.image(k, side: side, color: LinkKindIcon.color(k, theme: theme, palette: MarkdownPalette.shared(theme)))
    }

    private func current() -> NSImage? {
        guard Thread.isMainThread else { return image }
        let (hook, url, built, side, theme) = (self.hook, self.url, self.built, self.side, self.theme)
        let out: NSImage = MainActor.assumeIsolated {
            // nil now (the link became a same-note link): keep the box.
            let k = hook.url(url) ?? built
            return Self.render(k, side: side, theme: theme)
        }
        return out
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

/// A Live Preview kind icon, drawn by `LiveLayoutFragment` in the kern
/// reserved after the hidden character that carries it.
final class LiveLinkKindBox: NSObject {
    let icon: KindStyle.LinkIcon
    let color: MarkdownPlatformColor
    let side: CGFloat
    init(icon: KindStyle.LinkIcon, color: MarkdownPlatformColor, side: CGFloat) {
        self.icon = icon
        self.color = color
        self.side = side
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? LiveLinkKindBox else { return false }
        return o.icon == icon && o.color == color && o.side == side
    }
    override var hash: Int { icon.icon.hashValue }
}
