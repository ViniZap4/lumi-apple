import Foundation

// Following links (SPEC-PARTE2 §3 "Following links") — one routing table
// for every surface (reader, split preview, Live Preview, the editor's
// normal mode, the hover card). Port of the web's `link-open.ts`; pure.
//
//   - `gf` / Enter / a plain click         → the current pane
//   - `⌃w f` / `⌃w Enter`, ⌘-click          → a vertical split
//   - `⌃w F`, ⇧⌘-click                      → a horizontal split
//
// External links never navigate the app: they open in the browser, and
// only through an explicit action (a click or Enter), never on hover.

/// Where a followed link opens.
public enum LinkOpenWhere: String, Sendable, Hashable, Codable {
    case current, vsplit, hsplit

    /// The split axis a non-current target opens along.
    public var axis: SplitAxis? {
        switch self {
        case .current: return nil
        case .vsplit: return .vertical
        case .hsplit: return .horizontal
        }
    }

    /// Where a click on a note link opens. ⌘ (the platform modifier on a
    /// Mac; ⌃-click is the context menu there) → split; ⇧ picks the
    /// horizontal one. nil = not ours (⌥-click, a non-primary button).
    public static func fromClick(command: Bool, shift: Bool, option: Bool = false, button: Int = 0) -> LinkOpenWhere? {
        if button != 0 || option { return nil }
        if !command { return shift ? nil : .current }
        return shift ? .hsplit : .vsplit
    }
}

/// What a link points at.
public enum LinkTarget: Sendable, Hashable {
    case note(ExplorerNote)
    /// A note link whose target does not exist (yet): its resolved path.
    case missing(String)
    case external(String)
    case anchor(String)
    /// `javascript:`, `data:`, `//host`, unknown schemes — never followed.
    case unsafe
}

/// A link found in source text (editor cursor).
public struct LinkAt: Sendable, Hashable {
    public var href: String
    /// The `[[…]]` form.
    public var wiki: Bool
    /// Character offsets of the whole link in the text.
    public var from: Int
    public var to: Int

    public init(href: String, wiki: Bool, from: Int, to: Int) {
        self.href = href
        self.wiki = wiki
        self.from = from
        self.to = to
    }
}

public enum LinkRouting {
    // MARK: Resolution

    /// Book path of a note (`<id>.md` when the path is empty).
    public static func notePath(_ n: ExplorerNote) -> String {
        NoteTree.normalizePath(n.path.isEmpty ? n.id + ".md" : n.path)
    }

    /// Percent-decoded forms of a link target, most literal first:
    /// `Texto%20e%20cita%C3%A7%C3%B5es` → [raw, once, twice]. A file whose
    /// real name holds `%41` still resolves by its raw spelling.
    public static func decodedForms(_ s: String) -> [String] {
        var out = [s]
        var cur = s
        for _ in 0..<2 {
            guard cur.contains("%"), let d = cur.removingPercentEncoding, d != cur else { break }
            out.append(d)
            cur = d
        }
        return out
    }

    /// `base/rel` with `.` / `..` applied; nil when it climbs above the root.
    static func join(_ dir: String, _ rel: String) -> String? {
        var parts = dir.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for seg in rel.split(separator: "/", omittingEmptySubsequences: true) {
            if seg == "." { continue }
            if seg == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
                continue
            }
            parts.append(String(seg))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// Obsidian "shortest path" resolution of a link target (no `#…`, no
    /// `|alias`) written in note `fromPath`, over the book's `paths`:
    ///
    ///  1. relative to the note's folder, 2. the book root, 3. a unique
    ///  path suffix (`Nota` → `pasta/Nota.md`, `b/Nota` → `a/b/Nota.md`)
    ///  — each case-sensitive first, then case-insensitive.
    ///
    /// `extensions`: tried when the target names none of them (`Nota` →
    /// `Nota.md`, `Nota.canvas`); pass `[]` for attachments, whose names
    /// carry their extension. Percent-encoded targets are decoded. When
    /// several notes share a name the closest one wins (deepest common
    /// folder with the linking note, then the shortest path, then A→Z) so
    /// a click never lands nowhere. Shared by the reader, the editor, the
    /// hover card, transclusion, kanban cards and canvas nodes.
    public static func resolveLinkPath(_ rawTarget: String, from fromPath: String, paths: [String],
                                       extensions: [String] = ["md", "canvas"]) -> String? {
        let raw = rawTarget.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, !raw.contains("\0") else { return nil }
        var exact: [String: String] = [:]
        var folded: [String: [String]] = [:]
        for p in paths {
            let n = NoteTree.normalizePath(p)
            if exact[n] == nil { exact[n] = n }
            folded[n.lowercased(), default: []].append(n)
        }
        let dir = fromPath.contains("/") ? NoteTree.dirOf(NoteTree.normalizePath(fromPath)) : ""
        for form in decodedForms(raw) {
            let absolute = form.hasPrefix("/")
            let ext = (form as NSString).pathExtension.lowercased()
            let names = extensions.isEmpty || extensions.contains(ext) ? [form] : extensions.map { form + "." + $0 } + [form]
            // 1 + 2: relative to the note's folder, then the root.
            var direct: [String] = []
            for name in names {
                if !absolute, !dir.isEmpty, let rel = join(dir, name) { direct.append(rel) }
                if let root = join("", name) { direct.append(root) }
            }
            if let hit = direct.lazy.compactMap({ exact[$0] }).first { return hit }
            for d in direct {
                if let hits = folded[d.lowercased()], let hit = closest(hits, to: fromPath) { return hit }
            }
            // 3: a path suffix anywhere in the book.
            guard !absolute else { continue }
            for name in names {
                guard let tail = join("", name) else { continue }
                let suffix = "/" + tail
                let cs = exact.keys.filter { $0.hasSuffix(suffix) }
                if let hit = closest(cs, to: fromPath) { return hit }
            }
            for name in names {
                guard let tail = join("", name) else { continue }
                let suffix = "/" + tail.lowercased()
                let ci = exact.keys.filter { $0.lowercased().hasSuffix(suffix) }
                if let hit = closest(ci, to: fromPath) { return hit }
            }
        }
        return nil
    }

    /// The candidate nearest to `fromPath`: most shared leading folders,
    /// then the shortest path, then A→Z.
    static func closest(_ candidates: [String], to fromPath: String) -> String? {
        guard candidates.count > 1 else { return candidates.first }
        let from = NoteTree.normalizePath(fromPath).split(separator: "/").dropLast()
        func shared(_ p: String) -> Int {
            var k = 0
            for (a, b) in zip(from, p.split(separator: "/").dropLast()) where a == b { k += 1 }
            return k
        }
        return candidates.min { a, b in
            let sa = shared(a), sb = shared(b)
            if sa != sb { return sa > sb }
            let da = a.split(separator: "/").count, db = b.split(separator: "/").count
            if da != db { return da < db }
            return a < b
        }
    }

    /// The note part of a wikilink (`folder/Name#Heading|alias` →
    /// `folder/Name`).
    public static func wikiName(_ raw: String) -> String {
        String(raw.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// `[[Name]]`, `[[folder/Name|alias]]`, `[[Name#Heading]]` written in
    /// note `fromPath` → note: Obsidian shortest-path resolution
    /// (`resolveLinkPath`), then the note title as a last resort.
    public static func findNoteByWiki(_ notes: [ExplorerNote], _ raw: String, from fromPath: String = "") -> ExplorerNote? {
        let name = wikiName(raw)
        guard !name.isEmpty else { return nil }
        if let path = resolveLinkPath(name, from: fromPath, paths: notes.map(notePath)) {
            return notes.first { notePath($0) == path }
        }
        let decoded = decodedForms(name).last ?? name
        var lower = decoded.lowercased()
        if lower.hasSuffix(".md") { lower.removeLast(3) }
        return notes.first { $0.title.trimmingCharacters(in: .whitespaces).lowercased() == lower }
    }

    /// Book-relative target of a relative note href written in note
    /// `fromPath` (`../a/b.md`, `/x`, `other`). `.md` is added when the
    /// href has no `.md` / `.canvas` extension. nil when it is not a note
    /// href or climbs above the book root (web `resolveNoteHref`).
    public static func resolveNoteHref(_ href: String, from fromPath: String) -> String? {
        guard let path = LivePreview.resolveNoteLink(href, from: fromPath) else { return nil }
        let lower = path.lowercased()
        if lower.hasSuffix(".md") || lower.hasSuffix(".canvas") { return path }
        return path + ".md"
    }

    /// The note an href points at: the exact path (case-sensitive, then
    /// not), then the shortest-path rules (an Obsidian markdown link
    /// `[x](Nota.md)` written by basename).
    public static func findNoteByHref(_ notes: [ExplorerNote], from fromPath: String, _ href: String) -> ExplorerNote? {
        guard let target = resolveNoteHref(href, from: fromPath) else { return nil }
        if let n = notes.first(where: { notePath($0) == target })
            ?? notes.first(where: { notePath($0).lowercased() == target.lowercased() }) {
            return n
        }
        guard var s = LivePreview.noteHref(href) else { return nil }
        if let i = s.firstIndex(where: { $0 == "#" || $0 == "?" }) { s = String(s[..<i]) }
        guard !s.contains("..") else { return nil }
        guard let path = resolveLinkPath(s, from: fromPath, paths: notes.map(notePath)) else { return nil }
        return notes.first { notePath($0) == path }
    }

    /// Classify an href found in note `fromPath`. `wiki` = the `[[…]]`
    /// form. A relative link that names no existing note falls back to
    /// the wiki rules (the reader turns `[[x]]` into `[x](x.md)`).
    public static func classify(_ notes: [ExplorerNote], from fromPath: String, href raw: String, wiki: Bool = false) -> LinkTarget {
        let h = raw.trimmingCharacters(in: .whitespaces)
        if wiki {
            if let n = findNoteByWiki(notes, h, from: fromPath) { return .note(n) }
            let name = wikiName(h)
            return .missing(decodedForms(name).last ?? name)
        }
        if h.hasPrefix("#") { return .anchor(String(h.dropFirst())) }
        if h.hasPrefix("//") { return .unsafe }
        if h.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil {
            if let safe = LivePreview.safeHref(h) { return .external(safe) }
            return .unsafe
        }
        if let n = findNoteByHref(notes, from: fromPath, h) { return .note(n) }
        guard let p = resolveNoteHref(h, from: fromPath) else { return .unsafe }
        return .missing(p)
    }

    /// The heading / block subpath of a note link (`nota.md#Riscos%20x`,
    /// `[[nota#A#B|alias]]` → `A#B`, `#^id` → `^id`); nil without one.
    public static func anchor(of href: String, wiki: Bool = false) -> String? {
        var h = href.trimmingCharacters(in: .whitespaces)
        if wiki {
            h = String(h.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        }
        guard let hash = h.firstIndex(of: "#") else { return nil }
        var frag = String(h[h.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
        if !wiki { frag = frag.removingPercentEncoding ?? frag }
        return frag.isEmpty ? nil : frag
    }

    /// Wiki targets written in `text` (`[[a]]`, `[[b|B]]` → `a`, `b`),
    /// for telling the reader's rewritten `[x](x.md)` links apart.
    public static func wikiTargets(in text: String) -> Set<String> {
        Set(wikiTargetList(in: text).map { $0.lowercased() })
    }

    /// Wiki targets written in `text`, as written (case kept), in order.
    public static func wikiTargetList(in text: String) -> [String] {
        var out: [String] = []
        var rest = text[...]
        while let open = rest.range(of: "[[") {
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "]]") else { break }
            let inner = after[..<close.lowerBound]
            if !inner.contains("\n") {
                let target = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let name = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let t = name.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, !out.contains(t) { out.append(t) }
            }
            rest = after[close.upperBound...]
        }
        return out
    }

    // MARK: Links in source text

    /// The link under `pos` (character offset) in `text`: `[label](href)`
    /// (images skipped), `<https://…>` autolinks, `[[wiki]]` and bare
    /// http(s) URLs. Only the line holding `pos` is scanned (web `linkAt`).
    public static func linkAt(_ text: String, _ pos: Int) -> LinkAt? {
        let chars = Array(text)
        guard !chars.isEmpty else { return nil }
        let p = max(0, min(pos, chars.count))
        var start = p
        while start > 0, chars[start - 1] != "\n" { start -= 1 }
        var end = p
        while end < chars.count, chars[end] != "\n" { end += 1 }
        let line = String(chars[start..<end])
        let col = p - start
        let ns = line as NSString
        // NSString offsets are UTF-16; map them back to character columns.
        func charCol(_ utf16: Int) -> Int {
            let idx = String.Index(utf16Offset: utf16, in: line)
            return line.distance(from: line.startIndex, to: idx)
        }
        let patterns: [(String, (NSTextCheckingResult) -> (String, Bool)?)] = [
            (#"\[\[([^\]\n]+)\]\]"#, { m in (ns.substring(with: m.range(at: 1)), true) }),
            (#"(!?)\[(?:[^\]\\\n]|\\.)*\]\(\s*(<[^>\n]*>|[^\s)]+)(?:\s+(?:"[^"\n]*"|'[^'\n]*'))?\s*\)"#, { m in
                guard m.range(at: 1).length == 0 else { return nil }
                var href = ns.substring(with: m.range(at: 2))
                if href.hasPrefix("<"), href.hasSuffix(">") { href = String(href.dropFirst().dropLast()) }
                return (href, false)
            }),
            (#"<((?:https?|mailto):[^>\s]+)>"#, { m in (ns.substring(with: m.range(at: 1)), false) }),
            (#"\bhttps?://[^\s<>()\]]+[^\s<>()\].,;:!?'"]"#, { m in (ns.substring(with: m.range), false) }),
        ]
        for (pattern, get) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let from = charCol(m.range.location)
                let to = charCol(m.range.location + m.range.length)
                guard col >= from, col <= to - 1 else { continue }
                if let (href, wiki) = get(m) {
                    return LinkAt(href: href, wiki: wiki, from: start + from, to: start + to)
                }
                break
            }
        }
        return nil
    }

    // MARK: External URL card

    public struct URLCard: Sendable, Hashable {
        public var host: String
        public var path: String
        public var secure: Bool
        public var mail: Bool
    }

    /// Short display parts of an external URL (hover card). Never fetches.
    public static func urlCard(_ raw: String) -> URLCard? {
        guard let safe = LivePreview.safeHref(raw), let comps = URLComponents(string: safe),
              let scheme = comps.scheme?.lowercased() else { return nil }
        if scheme == "mailto" {
            return URLCard(host: comps.path.removingPercentEncoding ?? comps.path, path: "", secure: false, mail: true)
        }
        guard scheme == "http" || scheme == "https", let host = comps.host else { return nil }
        let port = comps.port.map { ":\($0)" } ?? ""
        var path = (comps.percentEncodedPath.removingPercentEncoding ?? comps.path)
            + (comps.percentEncodedQuery.map { "?" + ($0.removingPercentEncoding ?? $0) } ?? "")
        if path.hasSuffix("/") { path.removeLast() }
        if path.count > 80 { path = String(path.prefix(79)) + "…" }
        return URLCard(host: host + port, path: path, secure: scheme == "https", mail: false)
    }
}
