import Foundation

/// What the app knows about the open book, cheaply (in memory).
public struct SuggestSource: Sendable {
    /// Identity of the open book; a change drops everything indexed.
    public var bookID: String
    public var notes: [SuggestNote]
    /// Local book directory, scanned in the background. Nil for server books.
    public var root: URL?
    /// Texts already in memory (open / pooled notes), book path → markdown.
    public var texts: [String: String]
    /// Server books: fetches one note's body (REST), in the background.
    public var fetch: (@Sendable (SuggestNote) async -> String?)?

    public init(bookID: String, notes: [SuggestNote], root: URL? = nil, texts: [String: String] = [:],
                fetch: (@Sendable (SuggestNote) async -> String?)? = nil) {
        self.bookID = bookID
        self.notes = notes
        self.root = root
        self.texts = texts
        self.fetch = fetch
    }
}

/// The per-book index behind editor suggestions (SPEC-PARTE2 §13). The
/// note list refreshes instantly from the app's stores; facts (tags,
/// keys, headings, block ids, media) are rebuilt in a background task —
/// never on a keystroke — when the book changed or the last build is
/// older than `maxAge`. Server notes not in memory are fetched one at a
/// time, at most `maxFetched`, skipped while their `updated_at` is
/// unchanged. Memory only: dropped when the book changes.
@MainActor
public final class SuggestIndexStore {
    public private(set) var index: SuggestIndex = .empty
    /// Bumped whenever `index` changes.
    public private(set) var version = 0
    /// Reads the app's notes / feed stores. Set by the app.
    public var source: (@MainActor () -> SuggestSource)?
    public var maxAge: TimeInterval = 30
    public var maxFetched = 500

    private var bookID: String?
    private var lastSignature: Int?
    private var lastBuild = Date.distantPast
    private var task: Task<Void, Never>?
    private var generation = 0
    /// Server notes fetched so far: key → (updated_at, facts).
    private var fetched: [String: FetchedFacts] = [:]

    struct FetchedFacts: Sendable {
        var updatedAt: Date?
        var facts: NoteFacts
    }

    public init(source: (@MainActor () -> SuggestSource)? = nil) {
        self.source = source
    }

    /// A suggestion session starts: take the current note list now and,
    /// if stale, rebuild the facts in the background.
    public func prepare(now: Date = Date()) {
        guard let source else { return }
        let s = source()
        if s.bookID != bookID {
            task?.cancel()
            bookID = s.bookID
            fetched = [:]
            lastSignature = nil
            index = .empty
        }
        if index.notes != s.notes {
            index.notes = s.notes
            version += 1
        }
        var h = Hasher()
        h.combine(s.root)
        for n in s.notes { h.combine(n.path); h.combine(n.updatedAt) }
        for (k, v) in s.texts.sorted(by: { $0.key < $1.key }) { h.combine(k); h.combine(v.utf16.count) }
        let sig = h.finalize()
        guard sig != lastSignature || now.timeIntervalSince(lastBuild) > maxAge else { return }
        lastSignature = sig
        lastBuild = now
        rebuild(s)
    }

    private func rebuild(_ s: SuggestSource) {
        generation += 1
        let gen = generation
        let known = fetched
        let cap = maxFetched
        task?.cancel()
        task = Task.detached(priority: .utility) { [weak self] in
            var built: SuggestIndex
            if let root = s.root {
                built = SuggestIndex.scan(root: root, notes: s.notes)
            } else {
                built = SuggestIndex(notes: s.notes)
            }
            // In-memory texts are newer than the files.
            for (path, text) in s.texts { built.facts[SuggestIndex.key(path)] = SuggestScan.scan(text, path: path) }
            // A note that is not listed any more suggests nothing.
            let listed = Set(s.notes.map { SuggestIndex.key($0.bookPath) })
            var cache = known.filter { listed.contains($0.key) }
            if s.root == nil {
                for (k, f) in cache where built.facts[k] == nil { built.facts[k] = f.facts }
            }
            built.recount()
            guard !Task.isCancelled else { return }
            await self?.publish(built, fetched: nil, gen: gen)

            guard s.root == nil, let fetch = s.fetch else { return }
            let todo = s.notes
                .filter { n in
                    let k = SuggestIndex.key(n.bookPath)
                    return s.texts[n.bookPath] == nil && built.facts[k] == nil || (cache[k].map { $0.updatedAt != n.updatedAt } ?? false)
                }
                .filter { !$0.bookPath.lowercased().hasSuffix(".canvas") }
                .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
                .prefix(max(0, cap - cache.count))
            var sinceFlush = 0
            for n in todo {
                guard !Task.isCancelled else { return }
                guard let text = await fetch(n) else { continue }
                let k = SuggestIndex.key(n.bookPath)
                let f = SuggestScan.scan(text, path: n.bookPath)
                cache[k] = FetchedFacts(updatedAt: n.updatedAt, facts: f)
                built.facts[k] = f
                sinceFlush += 1
                if sinceFlush >= 25 {
                    sinceFlush = 0
                    built.recount()
                    await self?.publish(built, fetched: cache, gen: gen)
                }
            }
            built.recount()
            await self?.publish(built, fetched: cache, gen: gen)
        }
    }

    private func publish(_ built: SuggestIndex, fetched: [String: FetchedFacts]?, gen: Int) {
        guard generation == gen else { return }
        var b = built
        b.notes = index.notes
        index = b
        if let fetched { self.fetched = fetched }
        version += 1
    }

    /// Wait for the background build (tests).
    public func settle() async {
        await task?.value
    }

    /// Install an index directly (tests, previews).
    public func setIndex(_ index: SuggestIndex) {
        task?.cancel()
        self.index = index
        version += 1
    }
}
