import ImageIO
import SwiftUI
import LumiKit

// What a note names on the network is not asked for because the note is
// drawn (reader, Live Preview, hover card, transclusions, cards, canvases):
// a calm placeholder names the site, and a press loads that one item, by
// `RemoteMediaLoader`. What was pressed is forgotten with the note.

/// One item of a note that would have to come from the network.
struct RemoteMediaItem: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case image, video, audio, pdf
        /// A site's own player (YouTube, Vimeo): a page, not a file.
        case player
    }

    let kind: Kind
    /// Who is contacted.
    let address: URL

    init(kind: Kind, address: URL) {
        self.kind = kind
        self.address = address
    }

    /// nil: nothing to load. It is a file of the book, or a `data:`
    /// address, or a note (one of another site is never read).
    init?(_ ref: MediaReference) {
        switch ref.kind {
        case let .youtube(id):
            guard let url = EmbedSource.youtube(id: id).iframeURL else { return nil }
            self.init(kind: .player, address: url)
        case let .vimeo(id):
            guard let url = EmbedSource.vimeo(id: id).iframeURL else { return nil }
            self.init(kind: .player, address: url)
        case .image, .video, .audio, .pdf:
            guard RemoteMedia.isRemote(ref.url) else { return nil }
            let kind: Kind = switch ref.kind {
            case .video: .video
            case .audio: .audio
            case .pdf: .pdf
            default: .image
            }
            self.init(kind: kind, address: ref.url)
        case .markdown, .unknown:
            return nil
        }
    }

    /// Every one of a note, in order, each once.
    static func all(in blocks: [MarkdownBlock]) -> [RemoteMediaItem] {
        var out: [RemoteMediaItem] = [], seen: Set<RemoteMediaItem> = []
        func walk(_ blocks: [MarkdownBlock]) {
            for b in blocks {
                switch b {
                case let .media(ref):
                    if let item = RemoteMediaItem(ref), seen.insert(item).inserted { out.append(item) }
                case let .blockQuote(inner): walk(inner)
                case let .callout(c): walk(c.blocks)
                case let .unorderedList(items), let .orderedList(_, items): items.forEach { walk($0.blocks) }
                case .heading, .paragraph, .codeBlock, .thematicBreak, .mathBlock, .table, .footnotes: break
                }
            }
        }
        walk(blocks)
        return out
    }

    var maxBytes: Int64 {
        switch kind {
        case .image: 32 << 20
        case .pdf: 64 << 20
        case .audio, .video, .player: 256 << 20
        }
    }
}

/// What the person pressed in one note, and what came. Kept in memory for as
/// long as that note is open here; another note, or closing it, forgets it
/// and removes the files.
@MainActor
@Observable
final class RemoteMediaConsent {
    enum Phase {
        case loading
        /// An image from memory, a file for a player, neither for a site's
        /// own player.
        case ready(file: RemoteFile?, image: PlatformImage?)
        case failed(RemoteMediaRefusal)
    }

    /// The only way out to the network (tests put their own in).
    static var load: @Sendable (_ url: URL, _ maxBytes: Int64) async throws(RemoteMediaRefusal) -> RemoteFile = {
        (url: URL, bytes: Int64) async throws(RemoteMediaRefusal) -> RemoteFile in
        try await RemoteMediaLoader().load(url, maxBytes: bytes)
    }

    private var phases: [RemoteMediaItem: Phase] = [:]
    /// The note that `phases` is about. A view that was already given
    /// another note asks with another key, and finds nothing.
    private var note = ""
    /// The placeholder with the keyboard (`Enter` loads it).
    @ObservationIgnored var focused: RemoteMediaItem?
    /// The note's own items now; a placeholder counts them when it appears
    /// and when `revision` moves.
    @ObservationIgnored var items: () -> [RemoteMediaItem] = { [] } {
        didSet { revision += 1 }
    }
    private(set) var revision = 0

    /// "Load all": this many at a time, and this much in total for as long
    /// as the note is open (one that is pressed by itself does not count).
    static let atOnce = 3
    static let totalBytes: Int64 = 512 << 20
    @ObservationIgnored private var queue: [RemoteMediaItem] = []
    @ObservationIgnored private var active = 0
    @ObservationIgnored private var left = RemoteMediaConsent.totalBytes
    @ObservationIgnored private var running = Running()

    /// Cancels with its last use: the note was closed.
    private final class Running {
        var tasks: [Task<Void, Never>] = []
        deinit { tasks.forEach { $0.cancel() } }
    }

    func phase(_ item: RemoteMediaItem, in note: String) -> Phase? {
        self.note == note ? phases[item] : nil
    }

    /// It can be pressed: not yet loaded or loading, and allowed.
    func isWaiting(_ item: RemoteMediaItem, in note: String) -> Bool {
        guard RemoteMedia.refusal(item.address) == nil else { return false }
        switch phase(item, in: note) {
        case nil: return true
        case let .failed(why)?: return !why.isFinal
        case .loading?, .ready?: return false
        }
    }

    private func enter(_ note: String) {
        guard self.note != note else { return }
        forget()
        self.note = note
    }

    /// The person pressed it.
    func press(_ item: RemoteMediaItem, in note: String) {
        enter(note)
        guard isWaiting(item, in: note) else { return }
        if item.kind == .player {
            phases[item] = .ready(file: nil, image: nil)
            return
        }
        phases[item] = .loading
        start(item, maxBytes: item.maxBytes) { _, _ in }
    }

    /// `listed`: the items that the button counted. One that somebody wrote
    /// in the note since then is not among them, and one that is gone from
    /// it is not loaded.
    func pressAll(_ listed: [RemoteMediaItem], in note: String) {
        enter(note)
        let now = Set(items())
        for item in listed where now.contains(item) && isWaiting(item, in: note) {
            if item.kind == .player {
                press(item, in: note)
            } else {
                phases[item] = .loading
                queue.append(item)
            }
        }
        next()
    }

    private func next() {
        while active < Self.atOnce, let item = queue.first {
            let most = min(item.maxBytes, left)
            // Room that the running ones may give back.
            if most < item.maxBytes, active > 0 { return }
            queue.removeFirst()
            guard most > 0 else {
                phases[item] = .failed(.total)
                continue
            }
            active += 1
            left -= most
            start(item, maxBytes: most) { [weak self] used, phase in
                guard let self else { return }
                active -= 1
                left += most - min(used, most)
                // It was cut by what was left, not by its own size.
                if most < item.maxBytes, case .failed(.tooLarge) = phase { phases[item] = .failed(.total) }
                next()
            }
        }
    }

    private func start(_ item: RemoteMediaItem, maxBytes: Int64, done: @escaping @MainActor (Int64, Phase) -> Void) {
        let load = Self.load, running = self.running
        running.tasks.append(Task { [weak self, weak running] in
            let (phase, used) = await Self.fetch(item, maxBytes: maxBytes, load)
            // Forgotten meanwhile: the file goes with `phase`.
            guard let self, let running, self.running === running else { return }
            self.phases[item] = phase
            done(used, phase)
        })
    }

    /// With what it brought (what came of one too large counts whole).
    private static func fetch(_ item: RemoteMediaItem, maxBytes: Int64,
                              _ load: @Sendable (URL, Int64) async throws(RemoteMediaRefusal) -> RemoteFile) async -> (Phase, Int64) {
        do {
            let file = try await load(item.address, maxBytes), size = file.size
            guard item.kind == .image else { return (.ready(file: file, image: nil), size) }
            let image = await Task.detached(priority: .userInitiated) { RemoteImage.decode(file.url) }.value
            guard let image else { return (.failed(.unreadable), size) }
            return (.ready(file: nil, image: image.platform), size)
        } catch {
            return (.failed(error), error == .tooLarge ? maxBytes : 0)
        }
    }

    /// The note was closed, or it is another one now.
    func forget() {
        running = Running()
        focused = nil
        queue = []
        active = 0
        left = Self.totalBytes
        if !phases.isEmpty { phases = [:] }
    }
}

/// A few bytes can say that they are a huge image: it is decoded no larger
/// than a screen shows it, and one beyond all measure is not decoded. Only
/// bitmaps: an SVG is a document of somebody else.
struct RemoteImage: @unchecked Sendable {
    static let side = 4096
    static let pixels = 200_000_000

    let cgImage: CGImage

    static func decode(_ url: URL) -> RemoteImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= pixels / h,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        return RemoteImage(cgImage: image)
    }

    var platform: PlatformImage {
        #if canImport(AppKit)
        PlatformImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #else
        PlatformImage(cgImage: cgImage)
        #endif
    }
}

/// The note whose items a view shows, handed down to hosted views.
struct RemoteMediaScope: Equatable {
    let consent: RemoteMediaConsent
    let note: String

    static func == (a: Self, b: Self) -> Bool { a.consent === b.consent && a.note == b.note }

    @MainActor func isWaiting(_ ref: MediaReference) -> Bool {
        RemoteMediaItem(ref).map { consent.isWaiting($0, in: note) } ?? false
    }

    /// `Enter` on it. False: there is nothing to load.
    @MainActor func press(_ ref: MediaReference) -> Bool {
        guard let item = RemoteMediaItem(ref), consent.isWaiting(item, in: note) else { return false }
        consent.press(item, in: note)
        return true
    }

    @MainActor func pressFocused() -> Bool {
        guard let item = consent.focused, consent.isWaiting(item, in: note) else { return false }
        consent.press(item, in: note)
        return true
    }
}

extension EnvironmentValues {
    /// nil (a card, a canvas): each placeholder remembers its own press,
    /// for as long as it is shown.
    @Entry var markdownRemoteMedia: RemoteMediaScope? = nil
}

public extension EnvironmentValues {
    /// Tells apart two notes that a host shows in the same reader, when
    /// neither the file nor the title does.
    @Entry var markdownRemoteNote: String = ""
}

/// The item once it was pressed; until then, its placeholder.
struct RemoteMediaGate<Content: View>: View {
    let item: RemoteMediaItem
    let alt: String
    /// Remembers the press where there is no scope (`MediaView`'s own).
    let own: RemoteMediaConsent
    @ViewBuilder var content: (_ file: URL?, _ image: PlatformImage?) -> Content

    @Environment(\.markdownRemoteMedia) private var scope
    @Environment(\.markdownEmbedDepth) private var depth
    @State private var listed: [RemoteMediaItem] = []

    private var consent: RemoteMediaConsent { scope?.consent ?? own }
    private var note: String { scope?.note ?? "" }

    var body: some View {
        Group {
            if case let .ready(file, image)? = consent.phase(item, in: note) {
                content(file?.url, image)
            } else {
                RemoteMediaPlaceholder(item: item, alt: alt, phase: consent.phase(item, in: note),
                                       load: { consent.press(item, in: note) }, others: others,
                                       loadAll: { consent.pressAll(others, in: note) },
                                       focus: { on in
                                           if on { consent.focused = item } else if consent.focused == item { consent.focused = nil }
                                       })
            }
        }
        .onChange(of: consent.revision, initial: true) { _, _ in listed = scope == nil || depth > 0 ? [] : consent.items() }
        .onChange(of: item) { _, _ in own.forget() }
        .onDisappear { own.forget() }
    }

    /// Only in the note itself: a note shown inside it is another one.
    private var others: [RemoteMediaItem] {
        let waiting = listed.filter { consent.isWaiting($0, in: note) }
        return waiting.count > 1 ? waiting : []
    }
}

struct RemoteMediaPlaceholder: View {
    let item: RemoteMediaItem
    let alt: String
    let phase: RemoteMediaConsent.Phase?
    let load: () -> Void
    /// Every one that waits in the note, this one too; none when alone.
    let others: [RemoteMediaItem]
    let loadAll: () -> Void
    var focus: (Bool) -> Void = { _ in }

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool
    @State private var hint = UUID().uuidString

    private var host: String { RemoteMedia.host(item.address) }

    private enum Showing { case waiting, loading, failed(String), refused(String) }

    private var state: Showing {
        if let r = RemoteMedia.refusal(item.address) { return .refused(Self.reason(r)) }
        switch phase {
        case .loading?: return .loading
        case let .failed(r)?: return r.isFinal ? .refused(Self.reason(r)) : .failed(Self.reason(r))
        case nil, .ready?: return .waiting
        }
    }

    static func reason(_ r: RemoteMediaRefusal) -> String {
        switch r {
        case .notHTTPS: L("markdown.remote.only_https")
        case .address: L("markdown.remote.private_address")
        case .tooLarge: L("markdown.remote.too_large")
        case .failed: L("markdown.remote.failed")
        case .unreadable: L("markdown.media.unreadable")
        case .total: L("markdown.remote.total")
        }
    }

    private var symbol: String {
        switch item.kind {
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .pdf: "doc"
        case .player: "play.rectangle"
        }
    }

    private var label: String {
        switch item.kind {
        case .image: L("markdown.remote.image")
        case .video, .player: L("markdown.remote.video")
        case .audio: L("markdown.remote.audio")
        case .pdf: L("markdown.remote.pdf")
        }
    }

    /// Whoever wrote the note wrote this too: it is never drawn as lumi's.
    private var written: String? {
        let t = alt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? nil : L("markdown.remote.written", String(t.prefix(200)))
    }

    private var hintText: String {
        item.kind == .player ? L("markdown.remote.load_hint_player", host, EmbedPlayerPage.baseURL.absoluteString) : L("markdown.remote.load_hint", host)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(theme.textDim)
                VStack(alignment: .leading, spacing: 2) {
                    // The whole name, on as many lines as it takes: its end
                    // says whose it is.
                    Text(host).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(label).font(.system(size: 11.5)).foregroundStyle(theme.textDim)
                    if let detail {
                        Text(detail).font(.system(size: 11.5)).foregroundStyle(theme.textDim)
                    }
                    if let written {
                        Text(written).font(.system(size: 11.5)).italic().foregroundStyle(theme.textDim).lineLimit(2)
                    }
                }
            }
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .background(theme.text.opacity(0.05).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel([host, label, detail, written].compactMap { $0 }.joined(separator: ", "))
    }

    private var detail: String? {
        switch state {
        case .waiting: nil
        case .loading: L("markdown.media.loading")
        case let .failed(why), let .refused(why): why
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch state {
        case .waiting: buttons(L("markdown.remote.load"))
        case .failed: buttons(L("markdown.remote.retry"))
        case .loading, .refused: EmptyView()
        }
    }

    private func buttons(_ title: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { loadButton(title); allButton }
            VStack(alignment: .leading, spacing: 6) { loadButton(title); allButton }
        }
    }

    private func loadButton(_ title: String) -> some View {
        Button(action: load) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.primary.opacity(focused ? 0.22 : 0.12)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.primary.opacity(focused ? 0.8 : 0), lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.return, .space]) { _ in
            load()
            return .handled
        }
        .onChange(of: focused) { _, on in focus(on) }
        .onDisappear { focus(false) }
        .help(hintText)
        .accessibilityHint(hintText)
        .lumiHint("remote.\(hint)", action: load)
    }

    @ViewBuilder
    private var allButton: some View {
        if !others.isEmpty {
            Button(action: loadAll) {
                Text(Self.allTitle(others))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textDim)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lumiHint("remote.\(hint).all", action: loadAll)
        }
    }

    /// How many, and from how many sites.
    static func allTitle(_ items: [RemoteMediaItem]) -> String {
        L("markdown.remote.load_all", items.count, L("markdown.remote.sites", Set(items.map { RemoteMedia.host($0.address) }).count))
    }
}
