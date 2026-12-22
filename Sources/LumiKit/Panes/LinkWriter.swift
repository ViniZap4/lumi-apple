import Foundation

// Writing links (CONTRACT links §2, owner decision 2026-12-02). One
// writer for everything the Mac puts in a note or on the pasteboard: the
// `[[` suggestion accept, `Space y h` / `Space y b`, dropping a note into
// the editor, kanban `card.promote` (`link_style`), canvas quick links.
//
//   markdown (default): `[Label](<relative/path.md#Fragment>)` — the
//     path relative to the linking note's folder (`../` allowed), `.md`
//     kept, wrapped in `<…>` when it holds spaces or parens, else bare.
//   wiki: `[[shortest/unambiguous#Fragment|alias]]` (Obsidian style).
//   transclusion: always `![[full/path#Fragment]]` (no markdown form).
//   attachment: always `![name](<relative/file.png>)`, whatever the link
//     format (LUMI-337); an `![[file.png]]` already in a note is read.

/// "Formato dos links" (`link_format` in the shared config).
public enum LinkFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case markdown, wiki

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .markdown: return L("prefs.link_format.markdown")
        case .wiki: return L("prefs.link_format.wiki")
        }
    }

    /// The planners' `link_style` / `to` argument.
    public var opsValue: String { rawValue }
}

public enum LinkWriter {
    // MARK: Paths

    /// `to` relative to the folder of `from` (`../` climbs). nil `from`
    /// (a link copied to the pasteboard: the note it lands in is not
    /// known) → rooted at the book (`/a/b.md`), exact from anywhere.
    public static func relativePath(from: String?, to: String) -> String {
        let target = LinkRouting.joinPath("", to)
        guard let from else { return "/" + target }
        let fromDir = LinkRouting.joinPath("", from).split(separator: "/").dropLast().map(String.init)
        let toParts = target.split(separator: "/").map(String.init)
        var i = 0
        while i < fromDir.count, i < toParts.count - 1, fromDir[i] == toParts[i] { i += 1 }
        return (Array(repeating: "..", count: fromDir.count - i) + toParts[i...]).joined(separator: "/")
    }

    /// A link destination: `<…>` when it holds a space, a parenthesis or
    /// an angle bracket (`<`, `>`, `\` escaped inside), else bare; nothing
    /// percent-encoded (spec `wrapDest`).
    public static func destination(_ path: String, fragment: String? = nil) -> String {
        var body = path
        if let fragment, !fragment.isEmpty { body += "#" + fragment }
        return Ops.wrapDest(GS(body)).str
    }

    /// `[`, `]` and `\` escaped; newlines become spaces.
    public static func escapeLabel(_ s: String) -> String { Ops.markdownLabel(GS(s)).str }

    /// The note's display title: frontmatter title, else the file stem.
    public static func title(path: String, title: String?) -> String {
        let t = (title ?? "").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? NoteTree.stem(LinkRouting.joinPath("", path)) : t
    }

    /// The label rule: alias, else the heading for heading links, else
    /// the note title (block links `#^id` read the note title).
    public static func label(title: String, fragment: String?, alias: String?) -> String {
        if let alias, !alias.trimmingCharacters(in: .whitespaces).isEmpty { return alias }
        if let fragment, !fragment.isEmpty, !fragment.hasPrefix("^") { return fragment }
        return title
    }

    /// A heading / block id as a wiki subpath (no `#`, `|`, `[`, `]`).
    public static func wikiFragment(_ s: String) -> String {
        if s.hasPrefix("^") { return s }
        return s.filter { !"#|[]".contains($0) }.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Forms

    /// `[Label](<rel/path.md#Fragment>)`.
    public static func markdown(label: String, path: String, fragment: String? = nil, from: String?) -> String {
        let frag = fragment.flatMap { $0.isEmpty ? nil : $0 }
        if let from {
            return Ops.markdownLink(GS(from), GS(LinkRouting.joinPath("", path)), GS(label), GS(frag ?? ""), frag != nil).str
        }
        return "[\(escapeLabel(label))](\(destination(relativePath(from: nil, to: path), fragment: frag)))"
    }

    /// The book's link index for `paths` (one cached: the `[[` popup and
    /// the copy commands ask with the same list).
    static func index(_ paths: [String]) -> Ops.LinkIndex {
        cache.withLock { c in
            if let c = c, c.paths == paths { return c.index }
            let ix = Ops.LinkIndex(paths.map { GS($0) })
            c = (paths, ix)
            return ix
        }
    }

    private static let cache = LinkWriterCache()

    /// The shortest path suffix a wikilink written in `from` resolves to
    /// `path` without ambiguity, `/full/path` when none does (spec
    /// `ShortestWikiTarget`). nil `from` (the pasteboard): the shortest
    /// suffix no other note shares, unambiguous wherever it lands.
    public static func wikiTarget(_ path: String, paths: [String], from: String?) -> String {
        if let from, let t = index(paths).shortestWikiTarget(GS(from), GS(path)) { return t.str }
        return wikiTarget(path, paths: paths)
    }

    /// The shortest path suffix that names `path` and no other note
    /// (case-insensitive, NFC, over `.md` / `.canvas` names, so it stays
    /// unambiguous wherever it is written): `Texto e citações`, else
    /// `Formatação/Texto e citações`. `.md` dropped, other extensions kept.
    public static func wikiTarget(_ path: String, paths: [String]) -> String {
        let clean = LinkRouting.joinPath("", path)
        let isMD = clean.lowercased().hasSuffix(".md")
        let stem = isMD ? String(clean.dropLast(3)) : clean
        let segs = stem.split(separator: "/").map(String.init)
        guard !segs.isEmpty else { return stem }
        // Every other note's names as a bare `[[x]]` could reach them.
        let others: [String] = paths.compactMap { p in
            let c = LinkRouting.nfc(LinkRouting.joinPath("", p)).lowercased()
            guard c != LinkRouting.nfc(clean).lowercased() else { return nil }
            return c
        }
        func names(_ cand: String) -> [String] {
            let c = LinkRouting.nfc(cand).lowercased()
            let hasExt = (c as NSString).lastPathComponent.range(of: #"\.[a-z0-9]{1,8}$"#, options: .regularExpression) != nil
            return (hasExt ? [c] : []) + [c + ".md", c + ".canvas"]
        }
        for k in 1...segs.count {
            let cand = segs.suffix(k).joined(separator: "/")
            let want = names(cand)
            let clash = others.contains { o in want.contains { o == $0 || o.hasSuffix("/" + $0) } }
            if !clash { return cand }
        }
        return stem
    }

    /// `[[target#fragment|alias]]` (alias left out when it equals the
    /// name the target shows).
    public static func wiki(path: String, fragment: String? = nil, alias: String? = nil, paths: [String],
                            from: String? = nil) -> String {
        let target = wikiTarget(path, paths: paths, from: from)
        var out = "[[" + target
        if let fragment, !fragment.isEmpty { out += "#" + wikiFragment(fragment) }
        if let alias, !alias.isEmpty, alias != target, alias != NoteTree.baseName(target) {
            out += "|" + alias.replacingOccurrences(of: "]]", with: "] ]")
        }
        return out + "]]"
    }

    /// `![[full/path#Fragment]]` — the book-root path without `.md`,
    /// never a bare name.
    public static func embed(path: String, fragment: String? = nil) -> String {
        let clean = LinkRouting.joinPath("", path)
        let stem = clean.lowercased().hasSuffix(".md") ? String(clean.dropLast(3)) : clean
        let frag = fragment.map(wikiFragment).flatMap { $0.isEmpty ? nil : "#" + $0 } ?? ""
        return "![[" + stem + frag + "]]"
    }

    /// `![name](<../attachments/file.png>)`: the file at book path `path`,
    /// written in note `from` (nil: rooted at the book).
    public static func attachment(_ path: String, from: String?) -> String {
        var dest = relativePath(from: from, to: path)
        // These would end the path, or read as an escape.
        for (c, e) in [("%", "%25"), ("#", "%23"), ("?", "%3F")] { dest = dest.replacingOccurrences(of: c, with: e) }
        // `|` in the text starts the size and alignment.
        let name = (path as NSString).lastPathComponent.replacingOccurrences(of: "|", with: " ")
        return "![\(escapeLabel(name))](\(destination(dest)))"
    }

    /// The link to note `path` in `format`, written in note `from` (nil:
    /// the pasteboard). `title` = the target's display title.
    public static func link(_ format: LinkFormat, path: String, title: String, fragment: String? = nil,
                            alias: String? = nil, from: String?, paths: [String]) -> String {
        switch format {
        case .markdown:
            return markdown(label: label(title: title, fragment: fragment, alias: alias), path: path,
                            fragment: fragment, from: from)
        case .wiki:
            return wiki(path: path, fragment: fragment, alias: alias, paths: paths, from: from)
        }
    }
}

/// One cached link index (the last book's paths).
final class LinkWriterCache: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (paths: [String], index: Ops.LinkIndex)?

    func withLock<T>(_ body: (inout (paths: [String], index: Ops.LinkIndex)?) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
