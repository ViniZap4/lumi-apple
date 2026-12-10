import Foundation

/// Colours and styles by kind (SPEC-CORES-TIPOS): which kind an item is,
/// which icon and tone it gets, how issue types and folders override
/// that, and which icon an internal link shows. Pure; held to
/// `spec/vectors/kindstyle`. Tones are names the theme resolves (§2),
/// never colours.
public enum KindStyle {
    // MARK: Tones (§2)

    public static let tones = ["ink", "muted", "primary", "secondary", "accent", "success", "warning", "danger", "info"]
    static let strongable: Set<String> = ["primary", "secondary", "accent", "success", "warning", "danger", "info"]

    /// Whether `v` is a stored tone: the 9 names, `<t>-strong` (not ink or
    /// muted) and the palette slots `1`–`6`. Hex is never a tone.
    public static func validTone(_ v: String) -> Bool {
        if tones.contains(v) { return true }
        if v.count == 1, let d = Int(v), (1...6).contains(d) { return true }
        if v.hasSuffix("-strong") { return strongable.contains(String(v.dropLast(7))) }
        return false
    }

    /// `danger-strong` → (`danger`, strong).
    public static func split(_ tone: String) -> (base: String, strong: Bool) {
        tone.hasSuffix("-strong") ? (String(tone.dropLast(7)), true) : (tone, false)
    }

    // MARK: Inputs

    /// The frontmatter subset of the kind index (§3.1).
    public struct Meta: Hashable, Sendable {
        public var lumi: String?
        public var type: String?
        public var scope: String?
        public var lumiView: String?
        public var kanbanPlugin: String?
        public var overview = false
        public init(lumi: String? = nil, type: String? = nil, scope: String? = nil, lumiView: String? = nil,
                    kanbanPlugin: String? = nil, overview: Bool = false) {
            self.lumi = lumi; self.type = type; self.scope = scope; self.lumiView = lumiView
            self.kanbanPlugin = kanbanPlugin; self.overview = overview
        }

        /// From top-level frontmatter scalars (`key: value`).
        public init(scalars kv: [String: String]) {
            self.init(lumi: kv["lumi"], type: kv["type"], scope: kv["scope"], lumiView: kv["lumi-view"],
                      kanbanPlugin: kv["kanban-plugin"], overview: kv["overview"] == "true")
        }

        /// From (the head of) a note's text; nil without frontmatter.
        public init?(text: String) {
            guard text.hasPrefix("---\n") else { return nil }
            let body = text.dropFirst(4)
            let fm = body.range(of: "\n---").map { String(body[..<$0.lowerBound]) } ?? String(body)
            self.init(scalars: LumiIcon.frontmatterScalars(fm))
        }
    }

    /// One `explorer.folders` entry (§7.1).
    public struct FolderEntry: Equatable, Sendable {
        public var path: String
        public var tone: String?
        public var icon: String?
        public var inherit: Bool?
        public init(path: String, tone: String? = nil, icon: String? = nil, inherit: Bool? = nil) {
            self.path = path; self.tone = tone; self.icon = icon; self.inherit = inherit
        }
    }

    /// The book settings `kindOf` needs.
    public struct Book: Equatable, Sendable {
        public var templatesFolder: String
        public var dailyFolder: String?
        /// The effective issue type registry (nil = the default one).
        public var issueTypes: [P2Type]?
        public var folders: [FolderEntry]
        public init(templatesFolder: String = "Modelos", dailyFolder: String? = nil, issueTypes: [P2Type]? = nil,
                    folders: [FolderEntry] = []) {
            self.templatesFolder = templatesFolder; self.dailyFolder = dailyFolder
            self.issueTypes = issueTypes; self.folders = folders
        }
    }

    /// `{kind, type?, icon, tone, unregistered?}`.
    public struct Result: Equatable, Sendable {
        public var kind: String
        public var type: String?
        public var icon: String
        public var tone: String
        public var unregistered = false
        public init(kind: String, type: String? = nil, icon: String, tone: String, unregistered: Bool = false) {
            self.kind = kind; self.type = type; self.icon = icon; self.tone = tone; self.unregistered = unregistered
        }
        /// The drawable icon (an unknown id draws as a plain note).
        public var lumiIcon: LumiIcon { LumiIcon(rawValue: icon) ?? .note }
    }

    // MARK: Kind table (§4)

    static let noteExtensions: Set<String> = ["md", "markdown", "mdown", "txt"]

    static func plain(_ icon: LumiIcon) -> Result { Result(kind: icon.rawValue, icon: icon.rawValue, tone: icon.tone) }

    @inline(__always) static func nfc(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }

    /// `path` is `folder` or inside it (whole segments, case-sensitive).
    static func inside(_ path: String, _ folder: String) -> Bool {
        let f = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !f.isEmpty else { return false }
        return path.utf8.starts(with: (f + "/").utf8)
    }

    /// The extension of the last segment (`\.[^./]+$`), nil when none.
    static func ext(_ path: String) -> String? {
        let last = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
        guard let dot = last.lastIndex(of: ".") else { return nil }
        let e = last[last.index(after: dot)...]
        return e.isEmpty ? nil : String(e)
    }

    // MARK: kindOf (§3)

    public static func kindOf(path rawPath: String, isDir: Bool = false, meta: Meta? = nil, book: Book = Book()) -> Result {
        let path = nfc(rawPath)
        if isDir {
            let s = folderStyle(path: path, folders: book.folders)
            return Result(kind: "folder", icon: s.icon, tone: s.tone)
        }
        if let e = ext(path) {
            let low = e.lowercased()
            if low == "canvas" { return plain(.canvas) }
            if !noteExtensions.contains(low) { return plain(LumiIcon.attachment(forExtension: low)) }
        }
        let templates = nfc(book.templatesFolder.isEmpty ? "Modelos" : book.templatesFolder)
        if inside(path, templates) { return plain(.noteTemplate) }
        if let m = meta {
            switch m.lumi {
            case "project": return plain(m.scope == "all" || m.overview ? .projectOverview : .project)
            case "issue": return issue(type: m.type, registry: book.issueTypes)
            case "epic": return issue(type: "epic", registry: book.issueTypes)
            case "cycle", "sprint": return plain(.cycle)
            case "release", "milestone": return plain(.release)
            case "sheet": return plain(.sheet)
            case "slides": return plain(.slides)
            default: break
            }
            if m.lumiView == "table" { return plain(.viewTable) }
            if let k = m.kanbanPlugin, !k.isEmpty { return plain(.board) }
        }
        if let d = book.dailyFolder, !d.isEmpty, inside(path, nfc(d)) { return plain(.noteDaily) }
        return plain(.note)
    }

    static func issue(type raw: String?, registry: [P2Type]?) -> Result {
        let reg = registry ?? P2Registry.defaultTypes
        var t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { t = (reg.first(where: \.isDefault) ?? reg.first)?.id ?? "task" }
        let s = issueStyle(type: t, registry: registry)
        return Result(kind: "issue", type: t, icon: s.icon, tone: s.tone, unregistered: s.unregistered)
    }

    // MARK: issueStyle (§5)

    /// §5.1 defaults and presets by type id.
    static let issueDefaults: [String: (LumiIcon, String)] = [
        "epic": (.issueEpic, "secondary"), "feature": (.issueFeature, "accent"), "task": (.issueTask, "primary"),
        "bug": (.issueBug, "danger"), "chore": (.issueChore, "muted"), "hotfix": (.issueHotfix, "danger-strong"),
        "test": (.issueTest, "info"), "teste": (.issueTest, "info"), "docs": (.issueDocs, "ink"),
    ]

    /// `issueStyle(type, registry)`: an unregistered type draws the dashed
    /// `issue.unknown` in muted; a registered one takes its entry's valid
    /// icon / tone, else the defaults of its id.
    public static func issueStyle(type: String, registry: [P2Type]?) -> (icon: String, tone: String, unregistered: Bool) {
        let reg = registry ?? P2Registry.defaultTypes
        guard let entry = reg.first(where: { $0.id == type }) else { return (LumiIcon.issueUnknown.rawValue, "muted", true) }
        let def = issueDefaults[type]
        let icon: String
        if let i = LumiIcon(rawValue: entry.icon) { icon = i.rawValue } else { icon = def?.0.rawValue ?? LumiIcon.issueUnknown.rawValue }
        let tone = validTone(entry.tone) ? entry.tone : (def?.1 ?? "muted")
        return (icon, tone, false)
    }

    // MARK: folderStyle (§7.3)

    public static let folderIcons: Set<String> = Set(LumiIcon.allCases.filter(\.isFolder).map(\.rawValue))

    public static func folderStyle(path rawPath: String, folders: [FolderEntry]) -> (icon: String, tone: String) {
        let path = nfc(rawPath)
        func entry(_ p: String) -> FolderEntry? { folders.first { nfc($0.path) == p } }
        let own = entry(path)
        let icon = own?.icon.flatMap { folderIcons.contains($0) ? $0 : nil } ?? "folder"
        if let t = own?.tone, validTone(t) { return (icon, t) }
        var segs = path.split(separator: "/", omittingEmptySubsequences: false)
        while segs.count > 1 {
            segs.removeLast()
            guard let e = entry(segs.joined(separator: "/")), let t = e.tone, validTone(t) else { continue }
            return (icon, e.inherit == false ? "muted" : t)
        }
        return (icon, "muted")
    }

    // MARK: ValidateFolderStyles (§7.1)

    /// The first error of a raw `explorer.folders` list, nil when valid.
    public static func validateFolders(_ raw: [[String: Any]]) -> String? {
        if raw.count > 500 { return "too many entries" }
        if let d = try? JSONSerialization.data(withJSONObject: raw), d.count > 64 * 1024 { return "too large" }
        var seen = Set<String>()
        for e in raw {
            if e.keys.contains(where: { !["path", "tone", "icon", "inherit"].contains($0) }) { return "unknown key" }
            guard let path = e["path"] as? String, !path.isEmpty, path.utf8.count <= 512 else { return "invalid path" }
            if path.unicodeScalars.contains(where: { $0 == "\\" || $0.value < 0x20 || $0.value == 0x7f }) { return "backslash or control character" }
            if path.hasPrefix("/") || path.hasSuffix("/") { return "leading or trailing slash" }
            if path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
                return "empty, . or .. segment"
            }
            if path == ".lumi" || path.hasPrefix(".lumi/") { return ".lumi is reserved" }
            if Array(path.unicodeScalars) != Array(nfc(path).unicodeScalars) { return "path not NFC" }
            if !seen.insert(path).inserted { return "duplicate path" }
            if let t = e["tone"] { guard let s = t as? String, validTone(s) else { return "invalid tone" } }
            if let i = e["icon"] { guard let s = i as? String, folderIcons.contains(s) else { return "invalid icon" } }
            if let h = e["inherit"] { guard let n = h as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return "inherit is a boolean" } }
            if e["tone"] == nil && e["icon"] == nil { return "needs tone or icon" }
        }
        return nil
    }

    /// The folder move / delete rewrite (§7.4): entries at or under `from`
    /// move to `to`; `to == nil` (delete) drops them.
    public static func rewrite(_ folders: [FolderEntry], from: String, to: String?) -> [FolderEntry] {
        folders.compactMap { e in
            let under = e.path == from || e.path.utf8.starts(with: (from + "/").utf8)
            guard under else { return e }
            guard let to else { return nil }
            var n = e
            n.path = to + e.path.dropFirst(from.count)
            return n
        }
    }

    // MARK: linkIcon (§8)

    public struct Link: Equatable, Sendable {
        public enum Form: Sendable { case wikilink, link }
        public var form: Form
        public var href = ""
        public var target = ""
        public var embed = false
        public var inCode = false
        public var imageOnly = false
        public init(form: Form, href: String = "", target: String = "", embed: Bool = false, inCode: Bool = false, imageOnly: Bool = false) {
            self.form = form; self.href = href; self.target = target; self.embed = embed; self.inCode = inCode; self.imageOnly = imageOnly
        }
    }

    public struct Resolution: Equatable, Sendable {
        public var path: String
        public var isDir = false
        public var meta: Meta?
        public var ambiguous = false
        /// The kind index knows the target's frontmatter.
        public var kindKnown = true
        public init(path: String, isDir: Bool = false, meta: Meta? = nil, ambiguous: Bool = false, kindKnown: Bool = true) {
            self.path = path; self.isDir = isDir; self.meta = meta; self.ambiguous = ambiguous; self.kindKnown = kindKnown
        }
    }

    public struct LinkIcon: Equatable, Sendable {
        public enum Style: String, Sendable { case normal, ambiguous, unresolved }
        public var icon: String
        /// A tone, or `link` (the link colour).
        public var tone: String
        public var style: Style
        public var dash = false
        public init(icon: String, tone: String, style: Style, dash: Bool = false) {
            self.icon = icon; self.tone = tone; self.style = style; self.dash = dash
        }
        public var lumiIcon: LumiIcon { LumiIcon(rawValue: icon) ?? .note }
    }

    static func hasScheme(_ href: String) -> Bool {
        guard let c = href.firstIndex(of: ":"), let f = href.unicodeScalars.first, CharacterSet.letters.contains(f), f.isASCII else { return false }
        return href[..<c].unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "+.-".unicodeScalars.contains($0)) }
    }

    /// The kind icon an internal link leads with, nil for none.
    public static func linkIcon(_ link: Link, from: String, resolution: Resolution?, book: Book,
                                linkKindIcons: Bool = true, kindTones: Bool = true) -> LinkIcon? {
        if link.embed || link.inCode || link.imageOnly || !linkKindIcons { return nil }
        if link.form == .link, link.href.hasPrefix("#") || hasScheme(link.href) { return nil }
        guard let r = resolution else { return LinkIcon(icon: LumiIcon.linkNote.rawValue, tone: "muted", style: .unresolved) }
        if nfc(r.path) == nfc(from) { return nil }
        let style: LinkIcon.Style = r.ambiguous ? .ambiguous : .normal
        // Not in the kind index yet: the path-only result (§3.1).
        let k = kindOf(path: r.path, isDir: r.isDir, meta: r.kindKnown ? r.meta : nil, book: book)
        let tone = (!kindTones || k.tone == "ink") ? "link" : k.tone
        return LinkIcon(icon: k.icon, tone: tone, style: style, dash: k.unregistered)
    }
}

public extension BookDateSettings {
    /// The book side of `kindOf` (templates, daily folder, issue types).
    var kindBook: KindStyle.Book {
        let daily = daily.folder.str
        return KindStyle.Book(templatesFolder: effectiveTemplatesFolder, dailyFolder: daily.isEmpty ? nil : daily,
                              issueTypes: projects2.types.isEmpty ? nil : projects2.types, folders: folderStyles)
    }
}
