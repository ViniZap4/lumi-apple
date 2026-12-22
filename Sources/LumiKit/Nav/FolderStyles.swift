import Foundation

/// Folder styles (SPEC-CORES-TIPOS §7): the book setting
/// `explorer.folders`, a list of `{path, tone?, icon?, inherit?}`. Bound
/// books read it from `GET /api/vaults/:vault/settings` and write it with
/// `PATCH … {explorer: {folders}}` (`vault.manage`); local books keep it
/// in `<book>/.lumi/book.yaml`, edited in place (only the
/// `explorer.folders` node changes). Reads drop invalid entries one by
/// one; writes validate the whole list (`KindStyle.validateFolders`).
public enum FolderStyles {
    public typealias Entry = KindStyle.FolderEntry

    /// The picker's tone choices ("" = no tone of its own).
    public static let pickTones = ["", "ink", "muted", "primary", "secondary", "accent", "success", "warning", "danger", "info"]
    /// The closed icon set, in the §7.2 order (`folder` = the default).
    public static let icons = ["folder", "folder.star", "folder.archive", "folder.inbox", "folder.people",
                               "folder.code", "folder.media", "folder.journal"]

    // MARK: Wire

    /// The list as raw maps (what the validator and the wire take).
    public static func maps(_ list: [Entry]) -> [[String: Any]] {
        list.map { e in
            var m: [String: Any] = ["path": e.path]
            if let t = e.tone { m["tone"] = t }
            if let i = e.icon { m["icon"] = i }
            if let h = e.inherit { m["inherit"] = h }
            return m
        }
    }

    /// `ValidateFolderStyles` over the list (nil = valid).
    public static func validate(_ list: [Entry]) -> String? { KindStyle.validateFolders(maps(list)) }

    /// The read rule (§7.1): every invalid entry is dropped on its own;
    /// a repeated path keeps its first entry.
    public static func read(_ raw: [[String: Any]]) -> [Entry] {
        var out: [Entry] = []
        var seen = Set<String>()
        for e in raw {
            guard KindStyle.validateFolders([e]) == nil, let path = e["path"] as? String, seen.insert(path).inserted else { continue }
            let inherit = (e["inherit"] as? Bool) == false ? false : nil
            out.append(Entry(path: path, tone: e["tone"] as? String, icon: e["icon"] as? String, inherit: inherit))
        }
        return out
    }

    /// `explorer.folders` of a settings document (server JSON).
    public static func from(json v: JV?) -> [Entry] {
        guard let arr = v?["explorer"]?["folders"], arr.isArr else { return [] }
        return read(arr.arr.compactMap { $0.foundation as? [String: Any] })
    }

    /// The PATCH body `{explorer: {folders: [...]}}`.
    public static func patchBody(_ list: [Entry]) -> JV {
        .obj(["explorer": .obj(["folders": .arr(list.map(jv))])])
    }

    static func jv(_ e: Entry) -> JV {
        var pairs: [(GS, JV)] = [("path", .str(e.path))]
        if let t = e.tone { pairs.append(("tone", .str(t))) }
        if let i = e.icon { pairs.append(("icon", .str(i))) }
        if let h = e.inherit { pairs.append(("inherit", .bool(h))) }
        return .obj(pairs: pairs)
    }

    // MARK: Edits

    /// The entry of `path` itself (its own style, not the inherited one).
    public static func own(_ list: [Entry], _ path: String) -> Entry? { list.first { $0.path == path } }

    /// The list with `path`'s entry replaced: `tone` nil/"" = no tone,
    /// `icon` nil/"folder" = no icon, `inherit` is stored only when false
    /// and the entry has a tone. An entry left with neither is removed
    /// (as is every entry when `clear`). Order kept; a new entry goes
    /// last. Throws the validation message.
    public static func set(_ list: [Entry], path rawPath: String, tone: String?, icon: String?, inherit: Bool = true,
                           clear: Bool = false) throws -> [Entry] {
        let path = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let t = (tone?.isEmpty ?? true) ? nil : tone
        let i = (icon == nil || icon == "folder" || icon == "") ? nil : icon
        let entry: Entry? = clear || (t == nil && i == nil) ? nil
            : Entry(path: path, tone: t, icon: i, inherit: !inherit && t != nil ? false : nil)
        var out = list
        if let at = out.firstIndex(where: { $0.path == path }) {
            if let entry { out[at] = entry } else { out.remove(at: at) }
        } else if let entry {
            out.append(entry)
        }
        if let msg = validate(out) { throw FolderStyleError.invalid(msg) }
        return out
    }

    /// The §7.4 rewrite of a folder move (`to`) or delete (`to == nil`).
    /// A moved entry whose new path already has an entry that did not
    /// move is dropped. `changed` is false when nothing was touched.
    public static func follow(_ list: [Entry], from: String, to: String?) -> (list: [Entry], changed: Bool) {
        let after = KindStyle.rewrite(list, from: from, to: to)
        guard let _ = to else { return (after, after.count != list.count) }
        var stay = Set<String>()
        var changed = false
        for (a, b) in zip(after, list) {
            if a.path == b.path { stay.insert(a.path) } else { changed = true }
        }
        guard changed else { return (list, false) }
        var out: [Entry] = []
        for (a, b) in zip(after, list) where !(a.path != b.path && stay.contains(a.path)) { out.append(a) }
        return (out, true)
    }

    /// Folders a book has, from its note / file paths ("pasta ausente").
    public static func existingFolders(_ paths: [String]) -> Set<String> {
        var out = Set<String>()
        for p in paths {
            let segs = p.split(separator: "/", omittingEmptySubsequences: false)
            guard segs.count > 1 else { continue }
            for n in 1..<segs.count { out.insert(segs[0..<n].joined(separator: "/")) }
        }
        return out
    }

    /// The crumb style of a folder segment (§7.5): its effective icon and
    /// tone when it has an entry of its own or inherits a tone; nil for
    /// an unstyled segment (text only).
    public static func crumb(_ path: String, _ folders: [Entry]) -> (icon: String, tone: String)? {
        guard !folders.isEmpty else { return nil }
        let p = path.precomposedStringWithCanonicalMapping
        let s = KindStyle.folderStyle(path: p, folders: folders)
        if folders.contains(where: { $0.path.precomposedStringWithCanonicalMapping == p }) { return s }
        return s.tone != "muted" ? s : nil
    }

    // MARK: .lumi/book.yaml

    /// `explorer.folders` of a book.yaml text (read rule applies).
    public static func parseYAML(_ text: String) -> [Entry] {
        let lines = splitLines(text)
        guard let sec = explorerSection(lines), let node = foldersNode(lines, sec) else { return [] }
        return read(items(lines, node))
    }

    /// Load a local book's list.
    public static func loadLocal(root: URL) -> [Entry] {
        guard let t = try? String(contentsOf: root.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8) else { return [] }
        return parseYAML(t)
    }

    /// Store a local book's list: only `explorer.folders` changes (every
    /// other key, comment and section stays); an empty list removes the
    /// node, and `explorer` when nothing else is left in it.
    public static func saveLocal(root: URL, _ list: [Entry]) throws {
        if let msg = validate(list) { throw FolderStyleError.invalid(msg) }
        // Throws when the file is there and cannot be read.
        let before = try BookSettingsFile.text(root: root) ?? ""
        let after = writingYAML(before, list)
        guard after != before else { return }
        try BookSettingsFile.write(after, root: root)
    }

    /// Remove one folder's entry, starting from what is on disk.
    public static func removeLocal(root: URL, path: String) throws {
        guard let t = try BookSettingsFile.text(root: root) else { return }
        try saveLocal(root: root, parseYAML(t).filter { $0.path != path })
    }

    /// Follow a folder move / delete in a local book (best effort: the
    /// move already happened). True when the file changed.
    @discardableResult
    public static func followLocal(root: URL, from: String, to: String?) -> Bool {
        let r = follow(loadLocal(root: root), from: from, to: to)
        guard r.changed else { return false }
        return (try? saveLocal(root: root, r.list)) != nil
    }

    /// `text` with its `explorer.folders` node replaced by `list`.
    public static func writingYAML(_ text: String, _ list: [Entry]) -> String {
        var lines = splitLines(text)
        let hadFinalNewline = text.isEmpty || text.hasSuffix("\n")
        if hadFinalNewline, lines.last == "" { lines.removeLast() }
        func entryLine(_ e: Entry, indent: Int) -> String {
            var parts = ["path: \(BookYAML.quote(e.path))"]
            if let t = e.tone { parts.append("tone: \(t)") }
            if let i = e.icon { parts.append("icon: \(i)") }
            if e.inherit == false { parts.append("inherit: false") }
            return String(repeating: " ", count: indent) + "- {" + parts.joined(separator: ", ") + "}"
        }
        func block(keyIndent: Int) -> [String] {
            [String(repeating: " ", count: keyIndent) + "folders:"] + list.map { entryLine($0, indent: keyIndent + 2) }
        }
        if let sec = explorerSection(lines) {
            if let node = foldersNode(lines, sec) {
                lines.replaceSubrange(node.key..<node.end, with: list.isEmpty ? [] : block(keyIndent: node.indent))
                if list.isEmpty, let s2 = explorerSection(lines),
                   !lines[(s2.header + 1)..<s2.end].contains(where: { isContent($0) }),
                   value(after: lines[s2.header]).isEmpty {
                    lines.removeSubrange(s2.header..<s2.end)
                }
            } else if !list.isEmpty {
                // Children keep the section's indent (default 2).
                let child = lines[(sec.header + 1)..<sec.end].first(where: isContent).map(indent) ?? 2
                var at = sec.end
                while at > sec.header + 1, !isContent(lines[at - 1]) { at -= 1 }
                if !value(after: lines[sec.header]).isEmpty { lines[sec.header] = "explorer:" }
                lines.insert(contentsOf: block(keyIndent: max(1, child)), at: at)
            }
        } else if !list.isEmpty {
            lines.append("explorer:")
            lines.append(contentsOf: block(keyIndent: 2))
        }
        var out = lines.joined(separator: "\n")
        if !out.isEmpty, hadFinalNewline || !list.isEmpty { out += "\n" }
        return out
    }

    // MARK: YAML scanning

    struct Section { var header: Int; var end: Int }
    struct Node { var key: Int; var end: Int; var indent: Int }

    static func splitLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasSuffix("\r") ? String($0.dropLast()) : String($0) }
    }

    static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

    static func isContent(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && !t.hasPrefix("#")
    }

    static func value(after keyLine: String) -> String {
        guard let c = keyLine.firstIndex(of: ":") else { return "" }
        return BookYAML.value(String(keyLine[keyLine.index(after: c)...]))
    }

    /// The top-level `explorer:` section (the last one wins, like
    /// `BookYAML`): its header line and the line after its last line.
    static func explorerSection(_ lines: [String]) -> Section? {
        var found: Section?
        var i = 0
        while i < lines.count {
            let l = lines[i]
            let top = isContent(l) && !l.hasPrefix(" ") && !l.hasPrefix("\t") && !l.hasPrefix("-")
            if top, let c = l.firstIndex(of: ":"), l[..<c].trimmingCharacters(in: .whitespaces) == "explorer" {
                var j = i + 1
                while j < lines.count {
                    let m = lines[j]
                    if isContent(m), !m.hasPrefix(" "), !m.hasPrefix("\t"), !m.hasPrefix("-") { break }
                    j += 1
                }
                found = Section(header: i, end: j)
                i = j
                continue
            }
            i += 1
        }
        return found
    }

    /// The `folders:` key inside the section and the end of its value.
    static func foldersNode(_ lines: [String], _ sec: Section) -> Node? {
        var k = sec.header + 1
        var key: Int?
        var keyIndent = 0
        while k < sec.end {
            let l = lines[k]
            if isContent(l) {
                let t = l.trimmingCharacters(in: .whitespaces)
                if key == nil, t.hasPrefix("folders:") || t == "folders" {
                    // Only a direct child of explorer (the shallowest indent).
                    let minIndent = lines[(sec.header + 1)..<sec.end].filter(isContent).map(indent).min() ?? 0
                    if indent(l) == minIndent { key = k; keyIndent = indent(l) }
                }
            }
            k += 1
            if key != nil { break }
        }
        guard let key else { return nil }
        var end = key + 1
        var lastContent = key + 1
        while end < sec.end {
            let l = lines[end]
            if isContent(l) {
                let ind = indent(l)
                let t = l.trimmingCharacters(in: .whitespaces)
                if ind < keyIndent || (ind == keyIndent && !t.hasPrefix("-")) { break }
                lastContent = end + 1
            }
            end += 1
        }
        return Node(key: key, end: max(lastContent, key + 1), indent: keyIndent)
    }

    /// The raw items of the node: block items (`- k: v` + continuation
    /// lines) and flow maps (`- {k: v, …}`), plus a one-line flow list.
    static func items(_ lines: [String], _ node: Node) -> [[String: Any]] {
        let inline = value(after: lines[node.key])
        if inline.hasPrefix("[") {
            let body = inline.dropFirst().reversed().drop(while: { $0 == " " || $0 == "]" }).reversed()
            return splitFlow(String(body)).compactMap { s in
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("{") ? flowMap(t) : nil
            }
        }
        var out: [[String: Any]] = []
        for l in lines[(node.key + 1)..<node.end] where isContent(l) {
            var t = l.trimmingCharacters(in: .whitespaces)
            if t == "-" || t.hasPrefix("- ") {
                t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("{") { out.append(flowMap(t)); continue }
                out.append([:])
                if t.isEmpty { continue }
            }
            guard !out.isEmpty, let (k, v) = pair(t) else { continue }
            out[out.count - 1][k] = v
        }
        return out
    }

    static func pair(_ t: String) -> (String, Any)? {
        guard let (k, raw) = BookYAML.pair(t), let c = t.firstIndex(of: ":") else { return nil }
        let src = t[t.index(after: c)...].trimmingCharacters(in: .whitespaces)
        let quoted = src.hasPrefix("\"") || src.hasPrefix("'")
        if !quoted, raw == "true" || raw == "false" { return (k, raw == "true") }
        return (k, raw)
    }

    /// `{k: v, k: "v, w"}` → map.
    static func flowMap(_ t: String) -> [String: Any] {
        var body = t.dropFirst()
        if let close = lastUnquoted(String(body), "}") { body = body[..<body.index(body.startIndex, offsetBy: close)] }
        var out: [String: Any] = [:]
        for part in splitFlow(String(body)) {
            if let (k, v) = pair(part.trimmingCharacters(in: .whitespaces)) { out[k] = v }
        }
        return out
    }

    /// Split at commas outside quotes and braces.
    static func splitFlow(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var depth = 0
        var prev: Character?
        for c in s {
            if let q = quote {
                cur.append(c)
                if c == q, !(q == "\"" && prev == "\\") { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c; cur.append(c)
            } else if c == "{" || c == "[" {
                depth += 1; cur.append(c)
            } else if c == "}" || c == "]" {
                depth -= 1; cur.append(c)
            } else if c == ",", depth == 0 {
                out.append(cur); cur = ""
            } else {
                cur.append(c)
            }
            prev = c
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
        return out
    }

    static func lastUnquoted(_ s: String, _ ch: Character) -> Int? {
        var quote: Character?
        var last: Int?
        var prev: Character?
        for (i, c) in s.enumerated() {
            if let q = quote {
                if c == q, !(q == "\"" && prev == "\\") { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ch {
                last = i
            }
            prev = c
        }
        return last
    }
}

public enum FolderStyleError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    public var description: String { if case let .invalid(m) = self { return m }; return "" }
}

/// The `s` picker's state (§7.5): two lines, Cor and Ícone; `h`/`l`
/// move within a line, `j`/`k` switch lines, `i` toggles "Aplicar às
/// subpastas", `x` clears, Enter applies, Esc reverts. `list` is the
/// book's list with the choice applied (the live preview and the write).
public struct FolderStylePick: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case handled, ignored, apply, clear, cancel }

    public let path: String
    /// 0 Cor, 1 Ícone.
    public var line = 0
    /// Index in `FolderStyles.pickTones`.
    public var tone = 0
    /// Index in `FolderStyles.icons`.
    public var icon = 0
    public var inherit = true
    /// The list when the picker opened (Esc returns to it).
    public let orig: [KindStyle.FolderEntry]

    public init(path: String, folders: [KindStyle.FolderEntry]) {
        self.path = path
        self.orig = folders
        if let own = FolderStyles.own(folders, path) {
            tone = own.tone.flatMap { FolderStyles.pickTones.firstIndex(of: $0) } ?? 0
            icon = own.icon.flatMap { FolderStyles.icons.firstIndex(of: $0) } ?? 0
            inherit = own.inherit != false
        }
    }

    public var toneID: String { FolderStyles.pickTones[tone] }
    public var iconID: String { FolderStyles.icons[icon] }

    /// The list with the choice applied (the original on a validation
    /// error).
    public var list: [KindStyle.FolderEntry] {
        (try? FolderStyles.set(orig, path: path, tone: toneID, icon: iconID, inherit: inherit)) ?? orig
    }

    /// The list `x` writes (the entry removed).
    public var cleared: [KindStyle.FolderEntry] { orig.filter { $0.path != path } }

    /// Whether the choice differs from what is stored.
    public var changed: Bool { list != orig }

    /// The ancestor whose tone the folder inherits when it has no tone
    /// of its own (the "herda … de …" hint).
    public var inheritedFrom: (path: String, tone: String)? {
        guard toneID.isEmpty else { return nil }
        var segs = path.split(separator: "/", omittingEmptySubsequences: false)
        let l = list
        while segs.count > 1 {
            segs.removeLast()
            let p = segs.joined(separator: "/")
            if let e = l.first(where: { $0.path == p }), let t = e.tone, KindStyle.validTone(t) {
                return e.inherit == false ? nil : (p, t)
            }
        }
        return nil
    }

    /// One key (`h l j k i x` and the arrows, `enter`, `esc`/`q`).
    /// `readOnly`: only Enter / Esc close it.
    public mutating func key(_ k: String, readOnly: Bool = false) -> Outcome {
        guard let cmd = Self.command(for: k) else { return .ignored }
        switch cmd {
        case "folder.style.cancel": return .cancel
        case "folder.style.apply": return readOnly || !changed ? .cancel : .apply
        default: break
        }
        if readOnly { return .handled }
        switch cmd {
        case "cursor.left": step(-1)
        case "cursor.right": step(1)
        case "cursor.down": line = 1
        case "cursor.up": line = 0
        case "line.toggle": line = 1 - line
        case "folder.style.inherit": inherit.toggle()
        case "folder.style.clear":
            tone = 0; icon = 0; inherit = true
            return FolderStyles.own(orig, path) == nil ? .cancel : .clear
        default: return .ignored
        }
        return .handled
    }

    /// The `folderstyle` keymap context (SPEC-KEYMAP A6, vectors
    /// `km.folderstyle.*`): key → command id.
    public static func command(for k: String) -> String? {
        switch k {
        case "h", "left": return "cursor.left"
        case "l", "right": return "cursor.right"
        case "j", "down": return "cursor.down"
        case "k", "up": return "cursor.up"
        case "tab": return "line.toggle"
        case "i": return "folder.style.inherit"
        case "x": return "folder.style.clear"
        case "enter": return "folder.style.apply"
        case "esc", "q": return "folder.style.cancel"
        default: return nil
        }
    }

    mutating func step(_ d: Int) {
        if line == 0 {
            let n = FolderStyles.pickTones.count
            tone = (tone + d + n) % n
        } else {
            let n = FolderStyles.icons.count
            icon = (icon + d + n) % n
        }
    }
}
