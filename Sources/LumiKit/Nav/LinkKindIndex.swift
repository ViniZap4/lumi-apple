import Foundation

/// Where an internal link goes, for its kind icon (SPEC-CORES-TIPOS §8.2):
/// the shared link resolver over the book's path index (wikilinks by
/// shortest path, markdown links exact), then folders and attachments by
/// path. Port of the web's `link-kind.ts` `resolveLink`. Built once per
/// note list; one memoised resolve per (folder of the linking note,
/// target). Pure: no file reads.
public struct LinkKindIndex: Sendable {
    public let paths: [String]
    let index: LinkRouting.PathIndex
    let exact: [String: String]
    let lower: [String: String]
    let folders: Set<String>
    let titles: [String: String]
    var memo: [String: KindStyle.Resolution?] = [:]

    static let noteExtensions: Set<String> = ["md", "markdown", "mdown", "txt", "canvas"]

    /// `titles`: lowercased note title → path (the wikilink last resort).
    public init(paths: [String], titles: [String: String] = [:]) {
        self.paths = paths
        self.index = LinkRouting.PathIndex(paths)
        var exact: [String: String] = [:], lower: [String: String] = [:]
        var folders = Set<String>()
        for p in paths {
            let clean = LinkRouting.nfc(LinkRouting.joinPath("", p))
            guard !clean.isEmpty else { continue }
            if exact[clean] == nil { exact[clean] = p }
            let low = clean.lowercased()
            if lower[low] == nil { lower[low] = p }
            let parts = clean.split(separator: "/")
            if parts.count > 1 { for i in 1..<parts.count { folders.insert(parts[..<i].joined(separator: "/")) } }
        }
        self.exact = exact
        self.lower = lower
        self.folders = folders
        self.titles = titles
    }

    /// The target of `raw` written in `from`; nil = unresolved. `wiki`:
    /// the `[[…]]` form (`raw` is its inner text), else a markdown href.
    public mutating func resolve(_ raw: String, wiki: Bool, from: String) -> KindStyle.Resolution? {
        let fromClean = LinkRouting.nfc(LinkRouting.joinPath("", from))
        let dir = fromClean.contains("/") ? NoteTree.dirOf(fromClean) : ""
        let key = (wiki ? "w" : "m") + "\u{1}" + dir + "\u{1}" + raw
        if let hit = memo[key] { return hit }
        let r = wiki ? resolveWiki(raw, from: fromClean) : resolveHref(raw, from: fromClean, dir: dir)
        if memo.count > 4096 { memo.removeAll() }
        memo[key] = .some(r)
        return r
    }

    static func hasOtherExtension(_ p: String) -> Bool {
        let last = p.split(separator: "/").last.map(String.init) ?? p
        guard let dot = last.lastIndex(of: "."), last.index(after: dot) < last.endIndex else { return false }
        return !noteExtensions.contains(last[last.index(after: dot)...].lowercased())
    }

    func resolveWiki(_ raw: String, from: String) -> KindStyle.Resolution? {
        let name = LinkRouting.linkTargetPath(raw)
        guard !name.isEmpty else { return nil }
        let c = LinkRouting.resolveLinkCandidates(name, from: from, index: index)
        if let p = c.path { return KindStyle.Resolution(path: p, ambiguous: c.candidates.count > 1, kindKnown: false) }
        let dec = LinkRouting.nfc(LinkRouting.decodeTarget(name))
        var want = dec.lowercased()
        if want.hasSuffix(".md") { want.removeLast(3) }
        if let p = titles[want] { return KindStyle.Resolution(path: p, kindKnown: false) }
        // A hand-typed `[[foto.png]]`: an attachment, by its extension.
        return Self.hasOtherExtension(dec) ? KindStyle.Resolution(path: dec, kindKnown: false) : nil
    }

    func resolveHref(_ raw: String, from: String, dir: String) -> KindStyle.Resolution? {
        var h = raw.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("<"), h.hasSuffix(">") { h = String(h.dropFirst().dropLast()) }
        guard !h.isEmpty, !h.hasPrefix("#"), !h.hasPrefix("//"), !KindStyle.hasScheme(h) else { return nil }
        if let target = LinkRouting.resolveNoteHref(h, from: from) {
            var wants = [LinkRouting.nfc(target)]
            let file = LinkRouting.rawFile(h)
            if (file as NSString).pathExtension.isEmpty, target.lowercased().hasSuffix(".md") {
                wants.append(LinkRouting.nfc(String(target.dropLast(3)) + ".canvas"))
            }
            for w in wants { if let p = exact[w] { return KindStyle.Resolution(path: p, kindKnown: false) } }
            for w in wants { if let p = lower[w.lowercased()] { return KindStyle.Resolution(path: p, kindKnown: false) } }
        }
        let file = LinkRouting.rawFile(h)
        guard !file.isEmpty else { return nil }
        let path = LinkRouting.nfc(file.hasPrefix("/") ? LinkRouting.joinPath("", file) : LinkRouting.joinPath(dir, file))
        guard !path.isEmpty else { return nil }
        if folders.contains(path) { return KindStyle.Resolution(path: path, isDir: true, kindKnown: false) }
        if file.hasSuffix("/") { return nil }
        return Self.hasOtherExtension(path) ? KindStyle.Resolution(path: path, kindKnown: false) : nil
    }
}

public extension KindStyle {
    /// A kind learned by the app's kind index (§3.1): icon id and tone.
    struct Learned: Equatable, Sendable {
        public var icon: String
        public var tone: String
        public init(icon: String, tone: String) { self.icon = icon; self.tone = tone }
    }

    /// The icon of a link as the surfaces see it: `raw` is the wikilink's
    /// inner text (`wiki`) or the markdown href. Path-only result from
    /// `linkIcon`, upgraded by what the kind index learned of the target
    /// (§8.2 "swapped in place when the index learns the kind").
    static func linkIcon(raw: String, wiki: Bool, from: String, resolution: Resolution?, book: Book,
                         learned: Learned?, linkKindIcons: Bool = true, kindTones: Bool = true) -> LinkIcon? {
        let link: Link
        if wiki {
            // `[[#Título]]` names the note it is written in.
            let target = LinkRouting.linkTargetPath(raw)
            guard !target.isEmpty else { return nil }
            link = Link(form: .wikilink, target: target)
        } else {
            link = Link(form: .link, href: raw.trimmingCharacters(in: .whitespaces))
        }
        guard var out = linkIcon(link, from: from, resolution: resolution, book: book,
                                 linkKindIcons: linkKindIcons, kindTones: kindTones) else { return nil }
        if out.style != .unresolved, resolution?.isDir != true, let learned {
            out.icon = LumiIcon(rawValue: learned.icon)?.rawValue ?? out.icon
            out.tone = (!kindTones || learned.tone == "ink") ? "link" : learned.tone
            out.dash = learned.icon == LumiIcon.issueUnknown.rawValue
        }
        return out
    }
}
