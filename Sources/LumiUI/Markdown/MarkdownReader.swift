import SwiftUI
import LumiKit

/// The reading pane: parses the note (off the main actor, cached by
/// mtime) and renders title, tags and body through one TextKit 2
/// document view with a centred reading column, themed link tooltips,
/// cross-paragraph selection and a yank-flash overlay. The reader is
/// its own scroll view; hosts that drive keyboard scrolling receive it
/// through `\.markdownScrollViewSink`. Lives in LumiUI so both the local-vault
/// `NoteDetailView` and the server-vault `RemoteNoteDetailView` render
/// through the same pipeline.
///
/// The reader is intentionally *unaware* of `AppState`. The host supplies
/// configuration (scale, font, width, animations) and behaviors (in-app
/// link routing, yank-flash trigger) via init parameters. That keeps
/// LumiUI free of `App/` imports and makes the reader testable in
/// isolation.
public struct MarkdownReader: View {
    public let title: String
    public let tags: [String]
    public let text: String

    /// The note's own file URL — used as the `MarkdownDocumentCache` key.
    /// Pass `nil` for non-disk-backed notes (server vaults); cache writes
    /// are skipped when absent.
    public let noteURL: URL?
    /// Resolution base for relative markdown links inside the parsed AST.
    /// Pass the parent directory for local notes; nil for server notes
    /// (slice 3 doesn't support cross-note linking from server vaults).
    public let baseURL: URL?
    /// Active vault root. Threaded into the markdown env so leaf views
    /// (`LinkAwareTextView`) can render in-vault `file://` URLs as
    /// vault-relative paths inside their hover tooltips.
    public let vaultRoot: URL?

    /// True when the host has unsaved in-memory edits. Disables the
    /// document cache (cache is keyed on disk mtime; a hit on a dirty
    /// buffer would surface a pre-edit parse).
    public let isDirty: Bool

    public let scale: Double
    public let fontFamily: MarkdownFontFamily
    /// Kept for API compatibility. The TextKit reader renders the note
    /// as one text flow, so there is no per-block stagger; hosts animate
    /// note switches themselves (`NoteDetailView`'s `.transition`).
    public let contentAnimations: Bool
    public let readingWidth: CGFloat

    /// Optional in-app link handler. Receives every tap/click on a link
    /// inside the rendered markdown. Return `true` if the URL was handled
    /// in-app (the system handler is then skipped); `false` to let the
    /// system handle it (https, mailto, etc.). Pass `nil` to skip in-app
    /// handling entirely.
    public let onInAppLink: ((URL) -> Bool)?

    /// Bump this `Date` to fire a yank-flash overlay (vim `y` / ⌘C copy
    /// feedback). Each change → 0.28 opacity flash that fades to 0 over
    /// 0.45 s. Pass `nil` to disable.
    public let yankFlashTrigger: Date?

    /// Toggle task checkbox `index` (document order). nil → read-only
    /// checkboxes.
    public let onToggleTask: ((DrawnTask) -> Void)?
    /// Apply an editable-table request (writable notes); nil → tables
    /// stay read-only. Returns false when it could not be applied.
    public let onTableEdit: ((TableRequest) -> Bool)?
    /// Title + tags above the body (off in the split preview, which
    /// mirrors the source only).
    public let showsHeader: Bool

    @Environment(\.theme) private var theme
    @Environment(\.markdownHrStyle) private var hrStyle
    @Environment(\.markdownHeadingsCompact) private var compactHeadings
    /// A cross-book pane's status registry (nil: the open book's).
    @Environment(\.markdownStatuses) private var statuses
    /// Internal link kind icons (SPEC-CORES-TIPOS §8).
    @Environment(\.markdownLinkKinds) private var linkKinds
    @Environment(\.markdownSiteIcons) private var siteIcons
    @Environment(\.markdownChangeFlash) private var changeFlash
    /// The host's view under the title (the quiet properties line).
    @Environment(\.markdownAccessory) private var accessory
    /// The text `parsed` was built from (the flash waits for it).
    @State private var parsedText: String?
    @State private var zoom = MarkdownZoom.shared
    @State private var parsed: MarkdownDocument?
    @State private var parsedFor: String = ""
    @State private var yankFlashOpacity: Double = 0
    /// At most 20 transclusions resolve in this rendered note.
    @State private var transclusionBudget = TransclusionBudget()
    /// What the person pressed in this note, until it is closed.
    @State private var remoteMedia = RemoteMediaConsent()
    @Environment(\.markdownEmbedHost) private var embedHost
    @Environment(\.markdownRemoteNote) private var remoteNote

    public init(
        title: String,
        tags: [String] = [],
        text: String,
        noteURL: URL? = nil,
        baseURL: URL? = nil,
        vaultRoot: URL? = nil,
        isDirty: Bool = false,
        scale: Double = 1.0,
        fontFamily: MarkdownFontFamily = .system,
        contentAnimations: Bool = false,
        readingWidth: CGFloat = 720,
        onInAppLink: ((URL) -> Bool)? = nil,
        yankFlashTrigger: Date? = nil,
        onToggleTask: ((DrawnTask) -> Void)? = nil,
        onTableEdit: ((TableRequest) -> Bool)? = nil,
        showsHeader: Bool = true
    ) {
        self.onToggleTask = onToggleTask
        self.onTableEdit = onTableEdit
        self.showsHeader = showsHeader
        self.title = title
        self.tags = tags
        self.text = text
        self.noteURL = noteURL
        self.baseURL = baseURL
        self.vaultRoot = vaultRoot
        self.isDirty = isDirty
        self.scale = scale
        self.fontFamily = fontFamily
        self.contentAnimations = contentAnimations
        self.readingWidth = readingWidth
        self.onInAppLink = onInAppLink
        self.yankFlashTrigger = yankFlashTrigger
    }

    /// A reader is given other notes: what was pressed in one says nothing
    /// about the next.
    private var noteKey: String {
        [noteURL?.absoluteString ?? "", embedHost ?? "", remoteNote, title].joined(separator: "\u{1}")
    }

    private var style: MarkdownRenderStyle {
        var s = MarkdownRenderStyle(theme: theme, scale: scale, fontFamily: fontFamily, tasksInteractive: onToggleTask != nil, hrStyle: hrStyle,
                                    statuses: statuses, linkKinds: linkKinds)
        s.compactHeadings = compactHeadings
        s.siteIcons = siteIcons
        return s
    }

    /// The header, minus the title when the body already opens with the
    /// same `# Title` (web `startsWithTitle`). The host's accessory sits
    /// under the title either way (after that `# Title` block when the
    /// body carries it).
    private var header: MarkdownHeader? {
        guard showsHeader else { return nil }
        let shownTitle = MarkdownText.startsWithTitle(text, title: title) ? "" : title
        if shownTitle.isEmpty && tags.isEmpty && accessory == nil { return nil }
        return MarkdownHeader(title: shownTitle, tags: tags, accessory: accessory?.id)
    }

    public var body: some View {
        // One TextKit 2 document view renders title, tags and body as a
        // single attributed string (see `MarkdownDocumentView`). Until the
        // first parse lands the header renders alone, so opening a note
        // never flashes an empty pane.
        MarkdownDocumentView(
            header: header,
            document: parsed ?? Self.emptyDocument,
            style: style,
            readingWidth: readingWidth,
            onToggleTask: onToggleTask,
            source: text,
            onTableEdit: onTableEdit,
            changeFlash: changeFlash.flatMap { $0.text == parsedText && $0.text == text ? $0 : nil }
        )
        .environment(\.markdownVaultRoot, vaultRoot)
        .environment(\.markdownTransclusionBudget, transclusionBudget)
        .environment(\.markdownRemoteMedia, RemoteMediaScope(consent: remoteMedia, note: noteKey))
        .onChange(of: noteKey) { _, _ in remoteMedia.forget() }
        .onDisappear { remoteMedia.forget() }
        .environment(\.markdownLinkAction, MarkdownLinkAction { url in
            onInAppLink?(url) ?? false
        })
        // Yank-flash overlay. Non-interactive so it doesn't swallow
        // selection-drags or clicks. Animates opacity → 0 on every change
        // of `yankFlashTrigger`.
        .overlay {
            if yankFlashTrigger != nil {
                Rectangle()
                    .fill(theme.accent)
                    .opacity(yankFlashOpacity)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.3), value: yankFlashOpacity)
            }
        }
        .overlay {
            if let item = zoom.item, showsHeader {
                MarkdownZoomOverlay(item: item)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: zoom.item)
        .onAppear { reparseIfNeeded() }
        .onChange(of: text) { _, _ in
            transclusionBudget.reset()
            reparseIfNeeded()
        }
        // The pane's book registry arrived (or changed): done-ness and
        // glyphs follow it.
        .onChange(of: statuses) { _, _ in
            parsedFor = ""
            reparseIfNeeded()
        }
        .onChange(of: yankFlashTrigger) { _, _ in
            guard yankFlashTrigger != nil else { return }
            // Two-step: instant peak, then drain to zero on the next tick.
            // The modifier's animation curve handles the actual fade —
            // without the tick, SwiftUI coalesces the up + down into a
            // single transition with no visible flash.
            yankFlashOpacity = 0.16
            Task { @MainActor in
                yankFlashOpacity = 0
            }
        }
    }

    private static let emptyDocument = MarkdownDocument(blocks: [])

    // MARK: - Parsing

    private func show(_ document: MarkdownDocument) {
        parsed = document
        remoteMedia.items = { RemoteMediaItem.all(in: document.blocks) }
    }

    private func reparseIfNeeded() {
        guard text != parsedFor else { return }
        parsedFor = text

        // Cache hit path: same noteURL + mtime → reuse the prior parse.
        // Disabled when the buffer is dirty (cache is keyed on disk mtime;
        // in-memory edits don't bump it, so a cache hit would surface a
        // pre-edit parse).
        if !isDirty, statuses == nil,
           let url = noteURL,
           url.isFileURL,
           let mtime = Self.mtime(for: url),
           let cached = MarkdownDocumentCache.shared.document(for: url, mtime: mtime) {
            show(cached)
            parsedText = text
            return
        }

        // Always async — parsing a large note takes tens of milliseconds
        // (~100 ms for 5k lines); off-loading keeps the link click that
        // opened it responsive. Old content stays on screen meanwhile, and
        // when the parse lands only the blocks that changed are re-rendered.
        let snapshot = text
        let resolveBase = baseURL
        let cacheURL = noteURL
        let canCache = !isDirty && statuses == nil
        let registry = statuses.map { StatusSet($0) }
        Task.detached(priority: .userInitiated) {
            let document = MarkdownParser.parse(snapshot, baseURL: resolveBase, statuses: registry)
            await MainActor.run {
                // Only apply if no newer text has landed since we started.
                if parsedFor == snapshot {
                    show(document)
                    parsedText = snapshot
                    if canCache,
                       let url = cacheURL,
                       url.isFileURL,
                       let mtime = Self.mtime(for: url) {
                        MarkdownDocumentCache.shared.store(document, for: url, mtime: mtime)
                    }
                }
            }
        }
    }

    private static func mtime(for url: URL) -> Date? {
        guard url.isFileURL else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
    }
}
