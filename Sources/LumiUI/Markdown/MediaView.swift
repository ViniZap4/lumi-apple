import SwiftUI
import LumiKit

/// Dispatches a `MediaReference` to the appropriate media view based on its
/// detected kind. The renderer ensures media references are pre-resolved to
/// absolute URLs (file:// for local, https:// for remote and embeds). What
/// is remote waits for a press (`RemoteMediaGate`).
public struct MediaView: View {
    public let reference: MediaReference
    @Environment(\.theme) private var theme
    /// Measure the hosted attachment is laid out at (0 outside one).
    @Environment(\.markdownAttachmentWidth) private var measure
    /// The note this is written in (the zoom resolves from it too).
    @Environment(\.markdownEmbedHost) private var notePath
    @Environment(\.markdownLite) private var lite
    @Environment(\.markdownRemoteMedia) private var remoteMedia
    @State private var ownRemote = RemoteMediaConsent()

    public init(reference: MediaReference) {
        self.reference = reference
    }

    public var body: some View {
        content
            .modifier(MediaBox(display: isPlaceholder ? MediaDisplay() : reference.display, measure: measure))
    }

    /// A remote item that was not loaded. The note's own size is for the
    /// item: it could squeeze the site's name out of the placeholder.
    private var isPlaceholder: Bool {
        guard let item = RemoteMediaItem(reference) else { return false }
        if case .ready? = (remoteMedia?.consent ?? ownRemote).phase(item, in: remoteMedia?.note ?? "") { return false }
        return true
    }

    private var fixedHeight: CGFloat? {
        reference.display.height.map { CGFloat($0.resolve(in: Double(measure > 0 ? measure : 760))) }
    }

    private func figure<C: View>(@ViewBuilder _ image: () -> C, zoom: @escaping () -> Void) -> some View {
        image()
            .frame(height: fixedHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.text.opacity(0.13), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: zoom)
            #if os(macOS)
            .onHover { inside in if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
            #endif
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(L("markdown.media.zoom_hint"))
    }

    @ViewBuilder
    private var content: some View {
        // Markdown embeds have their own styled container (left rail +
        // header strip showing the source path) and shouldn't get the
        // generic rounded border the other media types share. Splitting
        // the dispatch keeps both cases readable.
        switch reference.kind {
        case .markdown:
            EmbeddedMarkdownView(url: reference.url, alt: reference.alt, embed: reference.embed)
                .frame(maxWidth: .infinity)
        case .image:
            // Figure (`.md-figure`): rounded image with a hairline ring,
            // optional caption from the title; click zooms.
            VStack(spacing: 9) {
                if let item = RemoteMediaItem(reference) {
                    RemoteMediaGate(item: item, alt: reference.alt, own: ownRemote) { _, image in
                        if let image {
                            figure { FittedImage(image: Image(platformImage: image), fill: fixedHeight != nil) } zoom: {
                                MarkdownZoom.shared.present(reference.url, caption: reference.title, notePath: notePath, image: image)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    figure { ImageMediaView(url: reference.url, alt: reference.alt, fill: fixedHeight != nil) } zoom: {
                        MarkdownZoom.shared.present(reference.url, caption: reference.title, notePath: notePath)
                    }
                }
                if let caption = reference.title, !isPlaceholder {
                    Text(caption)
                        .font(.system(size: 14))
                        .lineSpacing(2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(theme.text.opacity(0.82))
                }
            }
            .frame(maxWidth: .infinity)
        case .video, .audio, .pdf, .youtube, .vimeo, .unknown:
            Group {
                switch reference.kind {
                case .video:
                    bookFile { url in
                        VideoMediaView(url: url, fixedHeight: fixedHeight != nil)
                            .frame(height: fixedHeight)
                    }
                case .audio:
                    bookFile { url in AudioMediaView(url: url) }
                case .pdf:
                    bookFile { url in PDFMediaView(url: url, height: fixedHeight) }
                case let .youtube(id):
                    player(.youtube(id: id))
                case let .vimeo(id):
                    player(.vimeo(id: id))
                case .unknown:
                    UnknownMediaView(reference: reference)
                case .image, .markdown:
                    EmptyView() // handled in outer switch
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(theme.border, lineWidth: 1)
            )
            .frame(maxWidth: .infinity)
        }
    }
}

extension MediaView {
    /// Video / audio / PDF from the book: through the open book's
    /// attachment source (token, cache, resolution); else the URL. A
    /// remote one is loaded to a file first: a player given its address
    /// would ask for it by itself.
    @ViewBuilder
    func bookFile<C: View>(@ViewBuilder _ content: @escaping (URL) -> C) -> some View {
        if reference.url.scheme?.lowercased() == "data" {
            // Only an image is written into a note; whoever plays a `data:`
            // address could find other addresses in it.
            UnknownMediaView(reference: reference)
        } else if let item = RemoteMediaItem(reference) {
            if lite {
                // The compact line: a name, nothing is opened.
                content(reference.url)
            } else {
                RemoteMediaGate(item: item, alt: reference.alt, own: ownRemote) { file, _ in
                    if let file { content(file) }
                }
            }
        } else if isBookAttachment(reference.url), AttachmentCenter.shared.source != nil {
            AttachmentGate(url: reference.url, alt: reference.alt, image: false) { file, _ in
                content(file ?? reference.url)
            }
        } else {
            content(reference.url)
        }
    }

    /// A site's own player: its page is not opened before a press either.
    @ViewBuilder
    func player(_ embed: EmbedSource) -> some View {
        let view = EmbedMediaView(embed: embed, fixedHeight: fixedHeight != nil).frame(height: fixedHeight)
        if !lite, let item = RemoteMediaItem(reference) {
            RemoteMediaGate(item: item, alt: reference.alt, own: ownRemote) { _, _ in view }
        } else {
            view
        }
    }
}

/// Display size + alignment of a block embed (`![[foto.png|400|center]]`):
/// the media lays out in a box of the requested width (px, or % of the
/// measure; never wider than the measure), placed left / centre / right
/// inside the full-width row. Without a width the box spans the measure.
struct MediaBox: ViewModifier {
    let display: MediaDisplay
    /// Measure in points; 0 when unknown (then `%` widths span it all and
    /// px widths are capped by the parent's proposal).
    let measure: CGFloat

    static func alignment(_ align: MediaAlign?) -> Alignment {
        switch align ?? .center {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private var width: CGFloat? {
        guard let w = display.width else { return nil }
        if measure > 0 { return CGFloat(display.box(available: Double(measure)).width) }
        if case let .px(v) = w { return CGFloat(v) }
        return nil
    }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: width ?? .infinity)
            .frame(maxWidth: .infinity, alignment: Self.alignment(display.align))
    }
}

private struct FittedImage: View {
    let image: Image
    var fill = false

    var body: some View {
        if fill {
            image.resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            image.resizable().scaledToFit()
        }
    }
}

/// An image of the book, or a `data:` one.
private struct ImageMediaView: View {
    let url: URL
    let alt: String
    /// A fixed box (`WxH`): fit the image inside it.
    var fill = false
    @Environment(\.theme) private var theme

    var body: some View {
        if isBookAttachment(url), AttachmentCenter.shared.source != nil {
            AttachmentGate(url: url, alt: alt, image: true) { file, img in
                if let img {
                    FittedImage(image: Image(platformImage: img), fill: fill)
                } else if let file {
                    byURL(file)
                }
            }
        } else {
            byURL(url)
        }
    }

    /// `AsyncImage` asks for any address: only what is on this device.
    @ViewBuilder
    private func byURL(_ url: URL) -> some View {
        if RemoteMedia.isRemote(url) { placeholder(alt.isEmpty ? "image" : alt) } else { local(url) }
    }

    private func local(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                placeholder("loading…")
            case let .success(image):
                FittedImage(image: image, fill: fill)
            case .failure:
                placeholder("image unavailable")
            @unknown default:
                placeholder(alt.isEmpty ? "image" : alt)
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .foregroundStyle(theme.textDim)
            .frame(maxWidth: .infinity, minHeight: 80)
            .background(theme.overlayBackground)
    }
}

private struct UnknownMediaView: View {
    let reference: MediaReference
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(reference.alt.isEmpty ? L("markdown.media.media") : reference.alt)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(theme.text)
            Text(reference.url.scheme?.lowercased() == "data" ? "data:" : reference.url.absoluteString)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.textDim)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.overlayBackground)
    }
}
