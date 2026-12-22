import Foundation

/// A note the link / embed providers offer.
public struct SuggestNote: Sendable, Hashable {
    public var id: String
    /// Book-relative path (`a/b/note.md`); empty → `<id>.md`.
    public var path: String
    /// Display title; empty → the file stem.
    public var title: String
    public var updatedAt: Date?

    public init(id: String, path: String, title: String = "", updatedAt: Date? = nil) {
        self.id = id
        self.path = path
        self.title = title
        self.updatedAt = updatedAt
    }

    /// Normalised book path, always with an extension.
    public var bookPath: String {
        let p = SuggestLinks.normalize(path.isEmpty ? id + ".md" : path)
        return p
    }

    /// Path without the `.md` extension.
    public var linkTarget: String {
        let p = bookPath
        return p.lowercased().hasSuffix(".md") ? String(p.dropLast(3)) : p
    }

    public var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? (linkTarget as NSString).lastPathComponent : t
    }
}

/// Facts about one note for the providers: tags (LFM §3.8 plus
/// frontmatter `tags:`), frontmatter keys, ATX headings, block ids
/// (`^id` at a line end) and the media it embeds.
public struct NoteFacts: Sendable, Hashable {
    public var tags: [String] = []
    public var fmKeys: [String] = []
    public var headings: [String] = []
    public var blocks: [String] = []
    /// Book-relative media paths (as a `![[…]]` target names them).
    public var media: [String] = []
    /// Prose words (5–40 characters, as written), first-seen order.
    public var words: [WordCount] = []

    public init(tags: [String] = [], fmKeys: [String] = [], headings: [String] = [], blocks: [String] = [], media: [String] = [],
                words: [WordCount] = []) {
        self.tags = tags
        self.fmKeys = fmKeys
        self.headings = headings
        self.blocks = blocks
        self.media = media
        self.words = words
    }
}

/// Book-wide data behind the providers, read as an immutable snapshot.
/// Built off the typing path; memory only (nothing is persisted).
public struct SuggestIndex: Sendable {
    public var notes: [SuggestNote]
    /// Facts per note, keyed by `SuggestIndex.key(path)`.
    public var facts: [String: NoteFacts]
    /// Media files known in the book (on disk for local books, plus every
    /// embedded target).
    public var files: [String]

    public init(notes: [SuggestNote] = [], facts: [String: NoteFacts] = [:], files: [String] = []) {
        self.notes = notes
        self.facts = facts
        self.files = files
        recount()
    }

    public static let empty = SuggestIndex()

    /// Tag (spelling as first seen) → number of notes using it.
    public private(set) var tags: [String: Int] = [:]
    /// Frontmatter key → number of notes using it.
    public private(set) var fmKeys: [String: Int] = [:]
    /// Sorted media targets.
    public private(set) var media: [String] = []
    /// Book words (capped), rebuilt with the facts off the typing path;
    /// `setting(_:for:)` leaves it alone (the open note's words come from
    /// the editor's own scan).
    public internal(set) var words: WordTable = .empty

    /// Recount tags, keys, media and — unless `words` is false — the
    /// book's word table (the costly part; background builds only).
    mutating func recount(words: Bool = true) {
        if words {
            // Notes in path order: ties keep the first spelling seen.
            self.words = WordTable(notes: facts.sorted { $0.key < $1.key }.lazy.map(\.value.words))
        }
        var tags: [String: Int] = [:]
        var spelling: [String: String] = [:]
        var keys: [String: Int] = [:]
        var media = Set(files)
        for f in facts.values {
            for t in Set(f.tags) {
                let name = spelling[t.lowercased()] ?? t
                spelling[t.lowercased()] = name
                tags[name, default: 0] += 1
            }
            for k in Set(f.fmKeys) { keys[k, default: 0] += 1 }
            media.formUnion(f.media)
        }
        self.tags = tags
        self.fmKeys = keys
        self.media = media.sorted()
    }

    /// Lookup key for a note path (case-insensitive, no `.md`).
    public static func key(_ path: String) -> String {
        var p = SuggestLinks.normalize(path).lowercased()
        if p.hasSuffix(".md") { p.removeLast(3) }
        return p
    }

    /// The note a wikilink target names: by path, then title, then file
    /// name (case-insensitive, LFM §3.7).
    public func resolve(_ target: String) -> SuggestNote? {
        let k = Self.key(target.trimmingCharacters(in: .whitespaces))
        guard !k.isEmpty else { return nil }
        if let n = notes.first(where: { Self.key($0.bookPath) == k }) { return n }
        if let n = notes.first(where: { $0.title.trimmingCharacters(in: .whitespaces).lowercased() == k }) { return n }
        return notes.first { (Self.key($0.bookPath) as NSString).lastPathComponent == k }
    }

    /// Build from note texts (book path → markdown). Pure.
    public static func build(notes: [SuggestNote], texts: [String: String], files: [String] = []) -> SuggestIndex {
        var facts: [String: NoteFacts] = [:]
        for (path, text) in texts { facts[key(path)] = SuggestScan.scan(text, path: path) }
        return SuggestIndex(notes: notes, facts: facts, files: files)
    }

    /// A copy with one note's facts replaced.
    public func setting(_ f: NoteFacts?, for path: String) -> SuggestIndex {
        var copy = self
        copy.facts[Self.key(path)] = f
        copy.recount(words: false)
        return copy
    }

    static let imageExt: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "avif", "bmp", "heic", "heif", "tiff"]
    static let videoExt: Set<String> = ["mp4", "webm", "mov", "m4v", "ogv"]
    static let audioExt: Set<String> = ["mp3", "wav", "ogg", "m4a", "flac"]

    /// `image`, `video`, `audio`, `pdf` (LFM §3.7), or nil.
    public static func fileKind(_ path: String) -> String? {
        let base = path.split(separator: "#").first.map(String.init) ?? path
        let e = (base as NSString).pathExtension.lowercased()
        if imageExt.contains(e) { return "image" }
        if videoExt.contains(e) { return "video" }
        if audioExt.contains(e) { return "audio" }
        if e == "pdf" { return "pdf" }
        return nil
    }

    /// Scan a local book directory: every `.md` note's facts plus media
    /// files. Synchronous file IO — background only, never on a keystroke.
    public static func scan(root: URL, notes: [SuggestNote], maxBytes: Int = 1 << 20, maxNotes: Int = 5000) -> SuggestIndex {
        var texts: [String: String] = [:]
        var files: [String] = []
        let rootPath = root.standardizedFileURL.path
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let url as URL in e {
                if Task.isCancelled { break }
                let ext = url.pathExtension.lowercased()
                let isNote = ext == "md"
                guard isNote || fileKind(url.lastPathComponent) != nil else { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }
                var rel = url.standardizedFileURL.path
                if rel.hasPrefix(rootPath) { rel.removeFirst(rootPath.count) }
                while rel.hasPrefix("/") { rel.removeFirst() }
                if isNote {
                    guard texts.count < maxNotes, (values?.fileSize ?? 0) <= maxBytes,
                          let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                    texts[rel] = text
                } else {
                    files.append(rel)
                }
            }
        }
        return build(notes: notes, texts: texts, files: files)
    }
}

/// One-pass note scan (fences skipped). Mirrors the web's `scan.ts`.
public enum SuggestScan {
    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }

    private static let fenceRE = re(#"^\s{0,3}(`{3,}|~{3,})"#)
    private static let atxRE = re(#"^\s{0,3}#{1,6}[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$"#)
    private static let blockRE = re(#"(?:^|\s)\^([A-Za-z0-9-]+)\s*$"#)
    private static let fmKeyRE = re(#"^([A-Za-z_][\w-]*)\s*:(.*)$"#)
    private static let fmItemRE = re(#"^\s*-\s+(.+)$"#)
    private static let tagInLineRE = re(#"(^|[\s(])#([\p{L}\p{N}_][\p{L}\p{N}_/-]*)"#)
    private static let wikiEmbedRE = re(#"!\[\[([^\]|#\n]+)(?:#[^\]|\n]*)?(?:\|[^\]\n]*)?\]\]"#)
    private static let mdImageRE = re(#"!\[[^\]\n]*\]\(<?([^)\s>]+)>?(?:\s+"[^"]*")?\)"#)
    /// Code spans, wikilinks, link text + destination, autolinks, URLs.
    private static let notTagRE = re(#"`[^`\n]*`|\[\[[^\]\n]*\]\]|\[[^\]\n]*\]\([^)\n]*\)|<[^>\n]*>|[a-z][a-z0-9+.-]*://\S+"#, .caseInsensitive)

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }

    /// LFM §3.8 tag name with at least one non-digit.
    public static func isTagName(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first != "-", first != "/" else { return false }
        return s.unicodeScalars.allSatisfy(isTagScalar) && s.unicodeScalars.contains { $0.properties.numericType == nil }
    }

    static func isTagScalar(_ u: Unicode.Scalar) -> Bool {
        u == "_" || u == "/" || u == "-" || u.properties.isAlphabetic || u.properties.numericType != nil
    }

    /// Tags of one line of prose.
    public static func lineTags(_ line: String) -> [String] {
        guard line.contains("#") else { return [] }
        let ns = NSMutableString(string: line)
        for m in notTagRE.matches(in: line, range: NSRange(location: 0, length: ns.length)).reversed() {
            ns.replaceCharacters(in: m.range, with: String(repeating: " ", count: m.range.length))
        }
        let clean = ns as String
        return tagInLineRE.matches(in: clean, range: NSRange(location: 0, length: ns.length)).compactMap {
            let t = ns.substring(with: $0.range(at: 2))
            return isTagName(t) ? t : nil
        }
    }

    private static func fmTagValues(_ rest: String) -> [String] {
        var v = rest.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("[") { v.removeFirst() }
        if v.hasSuffix("]") { v.removeLast() }
        return v.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"'#")).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }.filter(isTagName)
    }

    /// Scan a note. `path` (book-relative) resolves relative markdown
    /// image destinations; `skipLine` (0-based) is left out — the line
    /// being typed, so a half-typed `#ta` never suggests itself.
    public static func scan(_ text: String, path: String = "", skipLine: Int = -1, words: Bool = true) -> NoteFacts {
        let lines = TextLines.split(text)
        var tags: [String] = [], tagSet = Set<String>()
        var keys: [String] = [], keySet = Set<String>()
        var headings: [String] = [], blocks: [String] = []
        var media: [String] = [], mediaSet = Set<String>()
        func addTag(_ t: String) { if tagSet.insert(t).inserted { tags.append(t) } }
        func addMedia(_ m: String) { if mediaSet.insert(m).inserted { media.append(m) } }

        var fmEnd = 0
        if lines.first.map({ $0.trimmingCharacters(in: .whitespaces) == "---" }) == true {
            for i in 1..<max(1, lines.count) {
                let l = lines[i].trimmingCharacters(in: .whitespaces)
                if l == "---" || l == "..." { fmEnd = i + 1; break }
            }
        }
        var listKey: String?
        if fmEnd > 0 {
            for i in 1..<(fmEnd - 1) where i != skipLine {
                let l = lines[i]
                if let m = groups(fmKeyRE, l), let k = m[1] {
                    if keySet.insert(k).inserted { keys.append(k) }
                    listKey = k.lowercased()
                    if listKey == "tags" || listKey == "tag" { fmTagValues(m[2] ?? "").forEach(addTag) }
                    continue
                }
                if let m = groups(fmItemRE, l), listKey == "tags" || listKey == "tag" { fmTagValues(m[1] ?? "").forEach(addTag) }
            }
        }

        var fence: String?
        var i = fmEnd
        while i < lines.count {
            let l = lines[i]
            defer { i += 1 }
            // Each pattern needs one of these: most lines have none, and an
            // open list scans the whole note between two keystrokes.
            var tick = false, hash = false, caret = false, bang = false
            for b in l.utf8 {
                switch b {
                case 0x60, 0x7E: tick = true
                case 0x23: hash = true
                case 0x5E: caret = true
                case 0x21: bang = true
                default: break
                }
            }
            let f = tick ? groups(fenceRE, l)?[1] : nil
            if let open = fence {
                if let f, f.first == open.first, f.count >= open.count, l.trimmingCharacters(in: .whitespaces) == f { fence = nil }
                continue
            }
            if let f { fence = f; continue }
            if i == skipLine { continue }
            let h = hash ? groups(atxRE, l)?[1] : nil
            if let h { headings.append(h.trimmingCharacters(in: .whitespaces)) }
            if caret, let b = groups(blockRE, l)?[1] { blocks.append(b) }
            if hash { lineTags(h ?? l).forEach(addTag) }
            if bang, l.contains("![") {
                let ns = l as NSString
                for m in wikiEmbedRE.matches(in: l, range: NSRange(location: 0, length: ns.length)) {
                    let t = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    if SuggestIndex.fileKind(t) != nil { addMedia(t) }
                }
                for m in mdImageRE.matches(in: l, range: NSRange(location: 0, length: ns.length)) {
                    let href = ns.substring(with: m.range(at: 1))
                    guard SuggestIndex.fileKind(href) != nil, !href.contains("://") else { continue }
                    let decoded = href.removingPercentEncoding ?? href
                    let dir = (SuggestLinks.normalize(path) as NSString).deletingLastPathComponent
                    let joined = decoded.hasPrefix("/") ? decoded : (dir.isEmpty ? decoded : dir + "/" + decoded)
                    addMedia(SuggestLinks.normalize(joined))
                }
            }
        }
        return NoteFacts(tags: tags, fmKeys: keys, headings: headings, blocks: blocks, media: media,
                         words: words ? SuggestWordScan.words(lines: lines, skipLine: skipLine) : [])
    }
}
