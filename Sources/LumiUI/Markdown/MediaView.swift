import SwiftUI
import LumiKit

/// Dispatches a `MediaReference` to the appropriate media view based on its
/// detected kind. The renderer ensures media references are pre-resolved to
/// absolute URLs (file:// for local, https:// for remote and embeds).
public struct MediaView: View {
    public let reference: MediaReference
    @Environment(\.theme) private var theme
    /// Measure the hosted attachment is laid out at (0 outside one).
    @Environment(\.markdownAttachmentWidth) private var measure
    /// The note this is written in (the zoom resolves from it too).
    @Environment(\.markdownEmbedHost) private var notePath

    public init(reference: MediaReference) {
        self.reference = reference
    }

    public var body: some View {
        content
            .modifier(MediaBox(display: reference.display, measure: measure))
    }

    private var fixedHeight: CGFloat? {
        reference.display.height.map { CGFloat($0.resolve(in: Double(measure > 0 ? measure : 760))) }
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
                ImageMediaView(url: reference.url, alt: reference.alt, fill: fixedHeight != nil)
                    .frame(height: fixedHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.text.opacity(0.13), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { MarkdownZoom.shared.present(reference.url, caption: reference.title, notePath: notePath) }
                    #if os(macOS)
                    .onHover { inside in if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
                    #endif
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(L("markdown.media.zoom_hint"))
                if let caption = reference.title {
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
                    EmbedMediaView(embed: .youtube(id: id), fixedHeight: fixedHeight != nil)
                        .frame(height: fixedHeight)
                case let .vimeo(id):
                    EmbedMediaView(embed: .vimeo(id: id), fixedHeight: fixedHeight != nil)
                        .frame(height: fixedHeight)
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
    /// attachment source (token, cache, resolution); else the URL.
    @ViewBuilder
    func bookFile<C: View>(@ViewBuilder _ content: @escaping (URL) -> C) -> some View {
        if isBookAttachment(reference.url), AttachmentCenter.shared.source != nil {
            AttachmentGate(url: reference.url, alt: reference.alt, image: false) { file, _ in
                content(file ?? reference.url)
            }
        } else {
            content(reference.url)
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
                    sized(Image(platformImage: img))
                } else if let file {
                    remote(file)
                }
            }
        } else {
            remote(url)
        }
    }

    @ViewBuilder
    private func sized(_ image: Image) -> some View {
        if fill {
            image.resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            image.resizable().scaledToFit()
        }
    }

    private func remote(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                placeholder("loading…")
            case let .success(image):
                if fill {
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    image
                        .resizable()
                        .scaledToFit()
                }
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
            Text(reference.url.absoluteString)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.textDim)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.overlayBackground)
    }
}
