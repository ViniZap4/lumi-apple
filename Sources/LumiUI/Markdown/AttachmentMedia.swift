import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

// Attachments in the reader (batch 2026-12-02 #18, ATTACHMENTS.md
// "Rendering"): `![[foto.png]]` / `![alt](img/x.png)` resolve like links
// (note folder → book root → unique basename) and load through the open
// book's source — the file on disk for a local book, the files API with
// the account token (ETag cache) for a server book. Not found → a calm
// "missing" chip with the name, never a broken image.

/// What the open book's source answers for a written reference.
public enum AttachmentLoad: Sendable {
    case file(URL)
    case data(Data, ext: String)
    case missing(String)
    case failed(String)
}

/// The open book's attachment source (installed by the app, like the
/// transclusion source). `load(written, notePath)`.
public struct AttachmentSource: Sendable {
    public var root: URL?
    /// `notePath` is the reader's embed host: a plain book path, or a
    /// `CrossBookKey` for a note of another book (a cross-book pane,
    /// SPEC-PARTE2 §3.1) — the app routes that one to the pane book's
    /// folder or account.
    public var load: @Sendable (_ written: String, _ notePath: String?) async -> AttachmentLoad
    /// The folder of another book (a cross-book pane's local book) by
    /// its id; nil for a server book.
    public var foreignRoot: (@MainActor @Sendable (_ book: String) -> URL?)?

    public init(root: URL?, foreignRoot: (@MainActor @Sendable (_ book: String) -> URL?)? = nil,
                load: @escaping @Sendable (_ written: String, _ notePath: String?) async -> AttachmentLoad) {
        self.root = root
        self.foreignRoot = foreignRoot
        self.load = load
    }

    /// The folder a reader's file URLs resolve against: the open book's,
    /// or — under a cross-book embed host — that book's own (nil for a
    /// server book: never the open book's folder).
    @MainActor
    public func root(forHost host: String?) -> URL? {
        guard let host, let k = CrossBookKey.parse(host) else { return root }
        return foreignRoot?(k.book)
    }

    /// The written reference of `url` in the note under `host`, as the
    /// book's attachment resolution reads it (cross-book hosts resolve in
    /// their own book, relative to their own note path).
    @MainActor
    public func written(_ url: URL, host: String?) -> String? {
        AttachmentRef.written(url, root: root(forHost: host), notePath: host.map { CrossBookKey.parse($0)?.path ?? $0 })
    }
}

@MainActor
@Observable
public final class AttachmentCenter {
    public static let shared = AttachmentCenter()

    @ObservationIgnored public var source: AttachmentSource? {
        didSet { revision += 1 }
    }
    /// Bumped when the source changes or files changed on the server:
    /// views reload.
    public private(set) var revision = 0
    @ObservationIgnored private var observer: NSObjectProtocol?

    public init() {
        observer = NotificationCenter.default.addObserver(forName: AttachmentCache.didInvalidate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    /// Temp copies of remote media (AVPlayer / PDFKit want a file).
    /// Process-private, removed on `purge()` (sign-out) and at launch.
    nonisolated static let tempDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("lumi-media-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    public func purge() {
        AttachmentCache.shared.clear()
        try? FileManager.default.removeItem(at: Self.tempDir)
        revision += 1
    }

    nonisolated static func tempFile(_ data: Data, ext: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = tempDir.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
        do { try data.write(to: url, options: [.atomic, .completeFileProtection]) } catch { return nil }
        return url
    }
}

/// Does `url` name a book attachment (not http, not a data URL)?
func isBookAttachment(_ url: URL) -> Bool {
    let scheme = url.scheme?.lowercased()
    return scheme == nil || scheme == "file"
}

/// Loads a book attachment and hands its local URL / image to `content`;
/// a missing file is a calm chip. Without a source (previews, tests) the
/// URL is used as is.
struct AttachmentGate<Content: View>: View {
    let url: URL
    let alt: String
    /// Images render from memory; other media need a file.
    var image: Bool
    @ViewBuilder var content: (_ file: URL?, _ image: PlatformImage?) -> Content

    @Environment(\.markdownEmbedHost) private var notePath
    @Environment(\.theme) private var theme
    @State private var state: Loaded = .loading
    @State private var tempURL: URL?

    enum Loaded {
        case loading
        case ready(URL?, PlatformImage?)
        case missing(String)
        case failed(String)
    }

    var body: some View {
        let center = AttachmentCenter.shared
        Group {
            switch state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("markdown.media.loading")).font(.system(.callout)).foregroundStyle(theme.textDim)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            case let .ready(file, img):
                content(file, img)
            case let .missing(name):
                AttachmentChip(name: name, detail: L("markdown.media.not_found"), symbol: image ? "photo" : "doc", framed: !image)
            case let .failed(msg):
                AttachmentChip(name: displayName, detail: msg, symbol: "exclamationmark.triangle", framed: !image)
            }
        }
        .task(id: "\(url.absoluteString)|\(center.revision)") { await load() }
        .onDisappear { if let t = tempURL { try? FileManager.default.removeItem(at: t); tempURL = nil } }
    }

    private var displayName: String {
        let w = AttachmentCenter.shared.source?.written(url, host: notePath)
        return NoteTree.baseName(w ?? url.lastPathComponent)
    }

    private func load() async {
        guard let source = AttachmentCenter.shared.source,
              let written = source.written(url, host: notePath) else {
            state = .ready(url, nil)
            return
        }
        switch await source.load(written, notePath) {
        case let .file(f):
            if image {
                let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: f) }.value
                if let data, let img = PlatformImage(data: data) { state = .ready(f, img) } else { state = .failed(L("markdown.media.unreadable")) }
            } else {
                state = .ready(f, nil)
            }
        case let .data(d, ext):
            if image {
                if let img = PlatformImage(data: d) { state = .ready(nil, img) } else { state = .failed(L("markdown.media.unreadable")) }
            } else if let f = AttachmentCenter.tempFile(d, ext: ext) {
                if let t = tempURL { try? FileManager.default.removeItem(at: t) }
                tempURL = f
                state = .ready(f, nil)
            } else {
                state = .failed(L("markdown.media.cannot_open"))
            }
        case let .missing(name):
            state = .missing(NoteTree.baseName(name))
        case let .failed(msg):
            state = .failed(msg)
        }
    }
}

#if canImport(AppKit)
typealias PlatformImage = NSImage
extension Image {
    init(platformImage: NSImage) { self.init(nsImage: platformImage) }
}
#else
import UIKit
typealias PlatformImage = UIImage
extension Image {
    init(platformImage: UIImage) { self.init(uiImage: platformImage) }
}
#endif

/// The calm "missing" chip: an icon, the file name, a dim reason.
struct AttachmentChip: View {
    let name: String
    let detail: String
    var symbol = "photo"
    /// False inside the image figure, whose ring is the chip's border.
    var framed = true
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(theme.textDim)
            Text(name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.text.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.textDim)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: framed ? nil : .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.text.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.text.opacity(framed ? 0.10 : 0), lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(detail)")
    }
}
