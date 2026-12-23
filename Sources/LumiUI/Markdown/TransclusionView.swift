import SwiftUI
import LumiKit

// Note transclusion rendering (LFM 1.2 §3.16): `![[nota#Título]]` as the
// resolved fragment, rendered by the same prose renderer inside a quiet
// frame (a hairline left rule and a small "nota › Título" header that
// opens the source at that heading). Read-only in the host; recursion
// stops at depth 3 or on a cycle (a "⟲" chip); a missing target is a
// muted "não encontrado" chip that still links.

/// Where transclusions get their notes from. The app installs it for the
/// open book (`TransclusionCenter.shared.source`); every reader, Live
/// widget, split preview, hover card and structured view reads it.
/// Only notes of that book are ever resolved — never across books.
@MainActor
public struct TransclusionSource {
    public struct Note: Hashable, Sendable {
        /// Stable key (book path for local books, note id on a server).
        public var key: String
        public var title: String
        /// Changes whenever the note's text does (`updated_at`, mtime).
        public var version: String
        /// Folder relative media in the fragment resolves against.
        public var baseURL: URL?

        public init(key: String, title: String, version: String, baseURL: URL? = nil) {
            self.key = key
            self.title = title
            self.version = version
            self.baseURL = baseURL
        }
    }

    /// Resolve a note name as written (`pasta/Plano`, `Plano`, a title)
    /// with the book's wikilink router; `host` = the key of the note it
    /// is written in (an empty name means the host itself).
    public var resolve: (_ name: String, _ host: String?) -> Note?
    /// The text of an open session (the live Y.Text / unsaved buffer),
    /// which wins over everything else; nil when the note is not open.
    public var liveText: (Note) -> String?
    /// Fetch the note's text (the REST get / the file). Cached per
    /// (key, version) by the center.
    public var load: (Note) async -> String?
    /// Open the source note at the subpath (nil note: the missing target
    /// as written, for the router's "no note" message).
    public var open: (_ note: Note?, _ target: NoteEmbedTarget) -> Void

    public init(resolve: @escaping (_ name: String, _ host: String?) -> Note?,
                liveText: @escaping (Note) -> String? = { _ in nil },
                load: @escaping (Note) async -> String?,
                open: @escaping (_ note: Note?, _ target: NoteEmbedTarget) -> Void) {
        self.resolve = resolve
        self.liveText = liveText
        self.load = load
        self.open = open
    }
}

/// The open book's transclusion source plus a small text cache keyed by
/// (note, version). `revision` bumps when embedded notes may have changed
/// (feed / list refresh / an open session's edit) so mounted
/// transclusions re-render.
@MainActor
@Observable
public final class TransclusionCenter {
    public static let shared = TransclusionCenter()

    @ObservationIgnored public var source: TransclusionSource? {
        didSet { cache.removeAll(); order.removeAll(); revision += 1 }
    }
    public private(set) var revision = 0

    @ObservationIgnored private var cache: [String: (version: String, text: String)] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var bumpScheduled = false
    private let capacity = 64

    public init() {}

    /// Embedded notes may have changed: re-render (debounced, so typing
    /// in an open source note re-renders its transclusions at most a few
    /// times a second).
    public func invalidate(after delay: TimeInterval = 0.35) {
        guard !bumpScheduled else { return }
        bumpScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.bumpScheduled = false
            self.revision += 1
        }
    }

    /// The text of `note`: an open session first, then the cache for its
    /// version, then a fetch.
    public func text(_ note: TransclusionSource.Note) async -> String? {
        guard let source else { return nil }
        if let live = source.liveText(note) { return live }
        if let hit = cache[note.key], hit.version == note.version { return hit.text }
        guard let text = await source.load(note) else { return nil }
        cache[note.key] = (note.version, text)
        order.removeAll { $0 == note.key }
        order.append(note.key)
        if order.count > capacity { cache[order.removeFirst()] = nil }
        return text
    }
}

/// The per-rendered-note budget (LFM 1.2 §3.16): at most
/// `Transclusion.maxPerNote` transclusions resolve in one rendered note,
/// all depths together; the rest render as chips. A reader owns one and
/// resets it when its text changes.
@MainActor
@Observable
public final class TransclusionBudget {
    public let limit: Int
    @ObservationIgnored private var claimed = Set<String>()
    /// Bumped by `reset`: mounted transclusions claim again.
    public private(set) var generation = 0

    public init(limit: Int = Transclusion.maxPerNote) {
        self.limit = limit
    }

    /// Claim a slot for a transclusion (stable key); true when it may
    /// resolve. Claiming the same key again is free.
    public func claim(_ key: String) -> Bool {
        if claimed.contains(key) { return true }
        guard claimed.count < limit else { return false }
        claimed.insert(key)
        return true
    }

    public func reset() {
        guard !claimed.isEmpty else { return }
        claimed.removeAll()
        generation += 1
    }
}

public extension EnvironmentValues {
    /// The rendered note's transclusion budget (nil: per-document limit
    /// only).
    @Entry var markdownTransclusionBudget: TransclusionBudget? = nil
    /// Key of the note being rendered (`![[#Título]]` resolves to it).
    @Entry var markdownEmbedHost: String? = nil
    /// Links show their site's icon. Off where the note is another book's
    /// than the open one, whose account the icons belong to: the globe.
    @Entry var markdownSiteIcons: Bool = true
    /// `Transclusion.chainKey`s of the fragments rendered around this
    /// point, outermost first (cycle detection).
    @Entry var markdownEmbedChain: [String] = []
    /// Note embeds draw compact (the floating panel, SPEC-QUADRO-VIVO §11):
    /// one linked title line and a two-line excerpt, expandable in place;
    /// never the target's `# Title` as a heading.
    @Entry var markdownEmbedCompact = false
    /// Headings at a calm, compact scale in the text colour (the panel,
    /// comments; SPEC-QUADRO-VIVO §11).
    @Entry var markdownHeadingsCompact = false
    /// Headings of a note embedded in a board card or canvas node: at most
    /// one step over the body (SPEC-QUADRO-VIVO §11 compact embeds).
    @Entry var markdownHeadingsCard = false
}

/// The excerpt of a compact embed: the first prose lines of a fragment,
/// as plain text (no headings, embeds, tables, callouts or rules).
enum TransclusionExcerpt {
    static func of(_ fragment: String, limit: Int = 180) -> String {
        var out: [String] = []
        var fence = false
        for raw in fragment.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence.toggle(); continue }
            if fence || t.isEmpty || t.hasPrefix("#") || t.hasPrefix("![[") || t.hasPrefix(">") || t.hasPrefix("|")
                || t.hasPrefix("---") || t.hasPrefix("%%") { continue }
            var line = t
            for p in ["- [ ] ", "- [x] ", "- [X] ", "- [/] ", "- [-] ", "- ", "* ", "+ "] where line.hasPrefix(p) {
                line = String(line.dropFirst(p.count)); break
            }
            line = line.replacingOccurrences(of: #"\[\[([^\]|]*\|)?([^\]]*)\]\]"#, with: "$2", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"[*_`=~]"#, with: "", options: .regularExpression)
            out.append(line)
            if out.joined(separator: " ").count >= limit || out.count >= 3 { break }
        }
        let s = out.joined(separator: " ")
        return s.count > limit ? String(s.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : s
    }
}

/// One block transclusion.
struct TransclusionView: View {
    let embed: NoteEmbedTarget
    /// The `.md` URL the parser resolved (disk fallback without a source).
    let url: URL
    let alt: String

    @Environment(\.theme) private var theme
    @Environment(\.markdownEmbedDepth) private var depth
    @Environment(\.markdownEmbedHost) private var host
    @Environment(\.markdownEmbedChain) private var chain
    @Environment(\.markdownLite) private var lite
    @Environment(\.markdownScale) private var scale
    @Environment(\.markdownTransclusionBudget) private var budget
    @Environment(\.markdownEmbedCompact) private var compact
    @State private var center = TransclusionCenter.shared
    @State private var expanded = false
    @State private var excerpt = ""
    @State private var state: LoadState = .loading
    @State private var hovering = false

    enum LoadState: Equatable {
        case loading
        case fragment(MarkdownDocument, note: TransclusionSource.Note?, chainKey: String)
        case missing
        case cycle
        /// Over the per-note budget: a plain link chip.
        case limit
    }

    private var label: String {
        if case let .fragment(_, note?, _) = state { return embed.label(noteTitle: embed.note.isEmpty ? nil : note.title) }
        return embed.label()
    }

    private var taskKey: String {
        "\(embed.note)#\(embed.subpath ?? "")|\(center.revision)|\(host ?? "")|\(chain.joined(separator: "\u{1F}"))|\(depth)|\(budget?.generation ?? 0)"
    }

    var body: some View {
        content
            .task(id: taskKey) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            frame(header: true) {
                Text("…")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.textDim)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            }
        case let .fragment(_, note, _) where compact && !expanded:
            compactLine(note)
        case let .fragment(doc, note, key):
            frame(header: true) {
                MarkdownView(doc)
                    .environment(\.markdownEmbedDepth, depth + 1)
                    .environment(\.markdownEmbedHost, note?.key ?? host)
                    .environment(\.markdownEmbedChain, effectiveChain + [key])
                    .environment(\.markdownStagger, false)
                    .environment(\.markdownHeadingsCard, lite && !compact)
                    .frame(maxHeight: lite && !compact ? 160 : nil, alignment: .top)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        if lite && !compact {
                            LinearGradient(colors: [theme.background.opacity(0), theme.background],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 28)
                                .allowsHitTesting(false)
                        }
                    }
                    .allowsHitTesting(!lite || compact)
                    .environment(\.markdownLite, compact ? false : lite)
            }
        case .missing:
            chip(L("markdown.transclusion.not_found", written), symbol: "questionmark.circle", note: nil)
        case .cycle:
            chip("⟲ " + embed.label(), symbol: nil, note: resolvedNote)
        case .limit:
            chip(embed.label(), symbol: "link", note: resolvedNote)
        }
    }

    /// The compact embed (§11): kind icon, the title as a link, a quiet
    /// chevron that expands the fragment in place, then the excerpt.
    private func compactLine(_ note: TransclusionSource.Note?) -> some View {
        VStack(alignment: .leading, spacing: 3 * scale) {
            HStack(spacing: 6) {
                Button(action: open) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text").font(.system(size: 10.5 * scale)).foregroundStyle(theme.textDim)
                        Text(label).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(hovering ? theme.toneText("accent") : theme.text.opacity(0.88))
                        Image(systemName: "arrow.up.right").font(.system(size: 8.5 * scale, weight: .semibold))
                            .foregroundStyle(theme.textDim)
                    }
                    .font(.system(size: 12.5 * scale, weight: .medium))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(L("markdown.transclusion.open_help", label))
                .accessibilityLabel(L("markdown.transclusion.a11y", label))
                Spacer(minLength: 4)
                Button { expanded = true } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9 * scale, weight: .semibold))
                        .foregroundStyle(theme.textDim).frame(width: 18, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("markdown.transclusion.expand"))
                .accessibilityLabel(L("markdown.transclusion.expand"))
            }
            if !excerpt.isEmpty {
                Text(excerpt)
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(theme.textDim)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 10 * scale)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            Rectangle().fill(theme.text.opacity(0.16)).frame(width: 1)
        }
        .accessibilityElement(children: .contain)
    }

    /// `nota#Título` as written (missing chip).
    private var written: String {
        embed.note + (embed.subpath.map { "#" + $0 } ?? "")
    }

    private var resolvedNote: TransclusionSource.Note? {
        center.source?.resolve(embed.note, host)
    }

    private var effectiveChain: [String] {
        if chain.isEmpty, let host { return [Transclusion.chainKey(host, subpath: nil)] }
        return chain
    }

    private func open() {
        var note: TransclusionSource.Note?
        if case let .fragment(_, n, _) = state { note = n }
        center.source?.open(note ?? resolvedNote, embed)
    }

    /// The calm frame: a hairline left rule, the source header, the body.
    @ViewBuilder
    private func frame<Content: View>(header: Bool, @ViewBuilder _ body: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6 * scale) {
            if header {
                Button(action: open) {
                    HStack(spacing: 4) {
                        Text(label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if compact {
                            Spacer(minLength: 6)
                        } else if lite {
                            // Compact (Kanban card, canvas node): say it opens.
                            Spacer(minLength: 6)
                            Text(L("markdown.transclusion.open"))
                                .foregroundStyle(theme.toneText("accent"))
                        } else {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9 * scale, weight: .semibold))
                                .opacity(hovering ? 1 : 0)
                        }
                    }
                    .font(.system(size: 11.5 * scale, weight: .medium))
                    .foregroundStyle(hovering ? theme.text.opacity(0.85) : theme.textDim)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(L("markdown.transclusion.open_help", label))
                .accessibilityLabel(L("markdown.transclusion.a11y", label))
                .overlay(alignment: .trailing) {
                    if compact {
                        Button { expanded = false } label: {
                            Image(systemName: "chevron.up").font(.system(size: 9 * scale, weight: .semibold))
                                .foregroundStyle(theme.textDim).frame(width: 18, height: 16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("markdown.transclusion.collapse"))
                    }
                }
            }
            body()
        }
        .padding(.leading, 14 * scale)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(theme.text.opacity(0.16))
                .frame(width: 1)
        }
        .accessibilityElement(children: .contain)
    }

    /// A muted inline chip (missing target, cycle, depth limit): still a
    /// link to the note.
    private func chip(_ text: String, symbol: String?, note: TransclusionSource.Note?) -> some View {
        Button {
            center.source?.open(note, embed)
        } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10 * scale)) }
                Text(text).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 12 * scale))
            .foregroundStyle(theme.textDim)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(theme.text.opacity(0.06)))
            .overlay(Capsule().strokeBorder(theme.text.opacity(0.12), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(text)
    }

    // MARK: Loading

    private func load() async {
        let thisDepth = depth + 1
        // Resolve the note.
        let note: TransclusionSource.Note?
        if let source = center.source {
            note = source.resolve(embed.note, host)
        } else {
            note = nil
        }
        if thisDepth > Transclusion.maxDepth {
            state = .cycle
            return
        }
        let key = Transclusion.chainKey(note?.key ?? (embed.note.isEmpty ? (host ?? "") : url.path), subpath: embed.subpath)
        if effectiveChain.contains(key) {
            state = .cycle
            return
        }
        if let budget, !budget.claim(effectiveChain.joined(separator: "\u{1F}") + "|\(embed.ordinal)") {
            state = .limit
            return
        }
        var text: String?
        if let note {
            text = await center.text(note)
        } else if center.source == nil, url.isFileURL, !embed.note.isEmpty {
            text = await Task.detached(priority: .userInitiated) { [url] in
                (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
            }.value
        }
        guard !Task.isCancelled else { return }
        guard let text, let fragment = Transclusion.fragment(text, subpath: embed.subpath) else {
            state = .missing
            return
        }
        let base = note?.baseURL ?? (url.isFileURL ? url.deletingLastPathComponent() : nil)
        let doc: MarkdownDocument
        if fragment.utf8.count < 16_000 {
            doc = MarkdownParser.parse(fragment, baseURL: base)
        } else {
            doc = await Task.detached(priority: .userInitiated) { MarkdownParser.parse(fragment, baseURL: base) }.value
        }
        guard !Task.isCancelled else { return }
        excerpt = TransclusionExcerpt.of(fragment)
        state = .fragment(doc, note: note, chainKey: key)
    }
}
