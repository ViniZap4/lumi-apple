import Foundation

/// One change to a book's folder styles. It is applied to the list as it
/// is where it lives (the file, the server) at that moment.
public enum FolderStyleEdit: Equatable, Sendable {
    /// `tone` nil/"" = none, `icon` nil/"folder" = none; both none clears.
    case set(path: String, tone: String?, icon: String?, inherit: Bool)
    case clear(path: String)
    /// A folder moved (`to`) or was deleted (nil), §7.4.
    case follow(from: String, to: String?)
}

// Storing folder styles without losing what is there: an edit changes its
// own entry. Every other one is carried as it is written, also one with a
// tone, an icon or a key this version does not know.
extension FolderStyles {
    // MARK: The plan

    enum Change {
        case keep, drop
        /// The keys to write; nil removes one.
        case update([(key: String, value: Any?)])
    }

    /// What `edit` does to each entry of `entries`, and the one it adds.
    static func plan(_ entries: [[String: Any]], _ edit: FolderStyleEdit) throws -> (changes: [Change], add: Entry?) {
        var out = [Change](repeating: .keep, count: entries.count)
        func at(_ path: String) -> [Int] { entries.indices.filter { entries[$0]["path"] as? String == path } }
        switch edit {
        case let .clear(raw):
            // A repeated path would show again once the first one is gone.
            for i in at(trim(raw)) { out[i] = .drop }
        case let .follow(from, to):
            var moved: [Int: String] = [:]
            var stay = Set<String>()
            for (i, e) in entries.enumerated() {
                guard let path = e["path"] as? String else { continue }
                if path == from || path.utf8.starts(with: (from + "/").utf8) {
                    moved[i] = to.map { $0 + path.dropFirst(from.count) }
                    if to == nil { out[i] = .drop }
                } else {
                    stay.insert(path)
                }
            }
            for (i, path) in moved { out[i] = stay.contains(path) ? .drop : .update([("path", path)]) }
        case let .set(raw, tone, icon, inherit):
            let path = trim(raw)
            let want = try set([], path: path, tone: tone, icon: icon, inherit: inherit).first
            let mine = at(path)
            guard let i = mine.first(where: { KindStyle.validateFolders([entries[$0]]) == nil }) ?? mine.first else {
                if want != nil, entries.count >= 500 { throw FolderStyleError.invalid("too many entries") }
                return (out, want)
            }
            guard let want else { return try plan(entries, .clear(path: path)) }
            var next = entries[i]
            var keys: [(key: String, value: Any?)] = []
            func put(_ key: String, _ value: Any?) {
                let same = (next[key] as? String) == (value as? String) && (next[key] as? Bool) == (value as? Bool)
                guard !same else { return }
                next[key] = value
                keys.append((key, value))
            }
            put("tone", want.tone)
            put("icon", want.icon)
            if want.inherit == false || (next["inherit"] as? Bool) != true { put("inherit", want.inherit) }
            // It holds something this version does not know: styled or not,
            // it would not be shown.
            guard KindStyle.validateFolders([next]) == nil else { throw BookSettingsFileError.unsupported("explorer.folders") }
            if !keys.isEmpty { out[i] = .update(keys) }
        }
        return (out, nil)
    }

    private static func trim(_ path: String) -> String { path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    // MARK: Server

    /// The PATCH body of `edit` over the server's document as it is now;
    /// nil when it changes nothing.
    static func patchBody(_ raw: JV, _ edit: FolderStyleEdit) throws -> JV? {
        var list: [JV] = []
        if let e = raw["explorer"], !e.isNull {
            guard e.isObj else { throw BookSettingsFileError.unsupported("explorer") }
            if let f = e["folders"], !f.isNull {
                guard f.isArr else { throw BookSettingsFileError.unsupported("explorer.folders") }
                list = f.arr
            }
        }
        let p = try plan(list.map { $0.foundation as? [String: Any] ?? [:] }, edit)
        var changed = p.add != nil
        var out: [JV] = []
        for (item, change) in zip(list, p.changes) {
            switch change {
            case .keep: out.append(item)
            case .drop: changed = true
            case let .update(keys):
                changed = true
                var pairs = item.obj.map { ($0.k, $0.v) }
                for (key, value) in keys {
                    let v: JV? = (value as? Bool).map { .bool($0) } ?? (value as? String).map { .str($0) }
                    let at = pairs.firstIndex { $0.0 == GS(key) }
                    if let at, let v { pairs[at].1 = v } else if let at { pairs.remove(at: at) } else if let v { pairs.append((GS(key), v)) }
                }
                out.append(.obj(pairs: pairs))
            }
        }
        if let e = p.add {
            var pairs: [(GS, JV)] = [("path", .str(e.path))]
            if let t = e.tone { pairs.append(("tone", .str(t))) }
            if let i = e.icon { pairs.append(("icon", .str(i))) }
            if let h = e.inherit { pairs.append(("inherit", .bool(h))) }
            out.append(.obj(pairs: pairs))
        }
        return changed ? .obj(["explorer": .obj(["folders": .arr(out)])]) : nil
    }

    /// Apply `edit` where the book keeps its settings, over what is there
    /// now. Returns the settings after it.
    public static func apply(_ edit: FolderStyleEdit, in place: BookSettingsPlace) async throws -> BookDateSettings {
        switch place {
        case let .local(root):
            try editLocal(root: root, edit)
            return try BookDateSettings.read(root: root)
        case let .remote(server):
            let raw = try await server.get()
            guard let body = try patchBody(raw, edit) else { return try LumiAPIClient.settingsAnswer(raw) }
            let answer = try await server.patch(body)
            var s = try LumiAPIClient.settingsAnswer(answer)
            // An older server echoes settings without `explorer`.
            if answer["explorer"] == nil { s.folderStyles = from(json: body) }
            return s
        }
    }

    // MARK: .lumi/book.yaml

    /// `explorer.folders` of a book.yaml text (read rule applies).
    public static func parseYAML(_ text: String) -> [Entry] {
        guard let node = try? node(BookYAML.parse(text)) else { return [] }
        return read(node.entries.map(\.map))
    }

    /// Load a local book's list.
    public static func loadLocal(root: URL) -> [Entry] {
        guard let t = try? BookSettingsFile.text(root: root) else { return [] }
        return parseYAML(t)
    }

    /// Apply `edit` to a local book's file. True when the file changed.
    @discardableResult
    public static func editLocal(root: URL, _ edit: FolderStyleEdit) throws -> Bool {
        try BookSettingsFile.change(root: root) { try writingYAML($0, edit) }.changed
    }

    /// Follow a folder move / delete in a local book. True when the file
    /// changed; throws when a style could not follow (the move itself
    /// already happened).
    @discardableResult
    public static func followLocal(root: URL, from: String, to: String?) throws -> Bool {
        try editLocal(root: root, .follow(from: from, to: to))
    }

    /// `text` after `edit`: only the lines of the entry it is about change.
    public static func writingYAML(_ text: String, _ edit: FolderStyleEdit) throws -> String {
        let out = try rewriting(text, edit)
        // What was asked for must read back, or nothing is written.
        if case let .set(path, tone, icon, inherit) = edit {
            let want = try set([], path: path, tone: tone, icon: icon, inherit: inherit).first
            guard own(parseYAML(out), trim(path)) == want else { throw BookSettingsFileError.unsupported("explorer.folders") }
        }
        return out
    }

    private static func rewriting(_ text: String, _ edit: FolderStyleEdit) throws -> String {
        let doc = BookYAML.parse(text)
        guard !doc.isForeign else { throw BookSettingsFileError.unsupported("explorer") }
        let node = try node(doc)
        try readable(node, edit)
        let p = try plan(node.entries.map(\.map), edit)
        guard p.add != nil || p.changes.contains(where: { if case .keep = $0 { false } else { true } }) else { return text }

        var sections = doc.sections
        let block = ["folders:"] + (p.add.map { ["  - " + flow($0)] } ?? [])
        if let s = node.section {
            var lines = sections[s].lines
            if let f = node.folders {
                lines.replaceSubrange(f.line..<f.end, with: try rewritten(lines, node, p.changes, adding: p.add.map(flow)))
                // Nothing left in it: the header goes, the comments stay.
                if !lines.dropFirst().contains(where: BookYAML.isContent) {
                    lines = (BookYAML.comment(lines[0]).map { [$0] } ?? []) + lines.dropFirst()
                }
            } else {
                let pad = String(repeating: " ", count: node.indent)
                lines[0] = BookYAML.opened(lines[0])
                lines.insert(contentsOf: block.map { pad + $0 }, at: BookYAML.contentEnd(lines))
            }
            sections[s].lines = lines
        } else {
            var last = sections.isEmpty ? doc.preamble : sections[sections.count - 1].lines
            if last.last == "" { last.removeLast() }
            last += ["explorer:"] + block.map { "  " + $0 } + [""]
            if sections.isEmpty {
                return TextLines(text).text(with: last)
            }
            sections[sections.count - 1].lines = last
        }
        let out = doc.preamble + sections.flatMap(\.lines)
        return TextLines(text).text(with: out)
    }

    /// An entry this reader does not take apart and that names the folder
    /// may be the one `edit` is about: refuse, never write a second one.
    private static func readable(_ node: Node, _ edit: FolderStyleEdit) throws {
        let path: String
        switch edit {
        case let .set(p, _, _, _), let .clear(p):
            path = trim(p)
            // Its own readable entry is the one that counts.
            if node.entries.contains(where: { $0.map["path"] as? String == path }) { return }
        case let .follow(from, _): path = from
        }
        func plain(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let name = plain(path)
        for w in node.entries {
            let own = w.isOpaque ? nil : w.map["path"] as? String
            // What stands behind an alias or a merge key may name any folder.
            if own.map({ $0.hasPrefix("*") }) ?? true, holdsAlias(w.source) { throw BookSettingsFileError.unsupported("explorer.folders") }
            guard w.isOpaque || (w.map["path"] != nil && own == nil) else { continue }
            // An escape may spell the name in another way.
            if w.source.contains("\\") || plain(w.source).contains(name) || w.source.contains(name.replacingOccurrences(of: "'", with: "''")) {
                throw BookSettingsFileError.unsupported("explorer.folders")
            }
        }
    }

    private static let quoted = try! NSRegularExpression(pattern: #""(?:[^"\\]|\\.)*"|'(?:[^']|'')*'"#)
    private static let alias = try! NSRegularExpression(pattern: #"(?:^|[\s,\[{])(?:\*[^\s,\]}]|<<\s*:)"#)

    /// `*name` or `<<:` outside quotes.
    private static func holdsAlias(_ source: String) -> Bool {
        let bare = quoted.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "\"\"")
        return alias.firstMatch(in: bare, range: NSRange(bare.startIndex..., in: bare)) != nil
    }

    /// One entry as it is written.
    struct Written {
        var map: [String: Any]
        /// Its lines in the section (the whole node when inline).
        var lines: Range<Int>
        /// Its flow map text (`{…}`), "" for a block item.
        var text = ""
        var item: BookYAML.Item?
        /// Written in a way this reader does not take apart: only kept or
        /// dropped whole.
        var isOpaque = false
        /// Everything written for it.
        var source = ""
    }

    struct Node {
        var section: Int?
        var folders: BookYAML.Field?
        /// `folders: [{…}, …]` on one line.
        var isInline = false
        /// Where the section's keys start.
        var indent = 2
        var dash: Int?
        var entries: [Written] = []
    }

    /// `explorer.folders` as it is written. Throws when it is written in a
    /// way a rewrite would erase (`explorer: {…}`, `folders: *x`).
    static func node(_ doc: BookYAML) throws -> Node {
        var out = Node()
        guard let s = doc.sections.lastIndex(where: { $0.key == "explorer" }) else { return out }
        let lines = doc.sections[s].lines
        out.section = s
        guard BookYAML.isEmptyValue(BookYAML.keyValue(lines[0])?.raw ?? ""), let keys = BookYAML.children(lines) else {
            throw BookSettingsFileError.unsupported("explorer")
        }
        if let first = keys.first { out.indent = max(1, BookYAML.indent(lines[first.line])) }
        guard let f = keys.last(where: { $0.key == "folders" }) else { return out }
        out.folders = f
        let raw = f.raw.trimmingCharacters(in: .whitespaces)
        if raw.hasPrefix("["), !BookYAML.isEmptyValue(f.raw) {
            guard f.isSingleLine, let body = enclosed(raw, "[") else { throw BookSettingsFileError.unsupported("explorer.folders") }
            out.isInline = true
            out.entries = splitFlow(body).map { part in
                let t = part.trimmingCharacters(in: .whitespaces)
                let map = enclosed(t, "{").map(flowMap)
                return Written(map: map ?? [:], lines: f.line..<f.end, text: t, isOpaque: map == nil, source: t)
            }
            return out
        }
        guard BookYAML.isEmptyValue(f.raw), let items = BookYAML.items(lines, (f.line + 1)..<f.end) else {
            throw BookSettingsFileError.unsupported("explorer.folders")
        }
        out.dash = items.first.map { BookYAML.indent(lines[$0.range.lowerBound]) }
        out.entries = items.map { item in
            let source = lines[item.range].joined(separator: " ")
            if item.rest.hasPrefix("{") {
                // Written over more than one line, it still is one value.
                let text = ([item.rest] + lines[item.range].dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
                    .joined(separator: " ")
                let whole = enclosed(text, "{")
                return Written(map: whole.map(flowMap) ?? [:], lines: item.range, text: text, item: item, isOpaque: whole == nil, source: source)
            }
            let fields = BookYAML.fields(of: item, in: lines)
            let map = Dictionary((fields ?? []).map { ($0.key, $0.isSingleLine ? typed($0.raw) : [:] as [String: Any]) }, uniquingKeysWith: { $1 })
            return Written(map: map, lines: item.range, item: item, isOpaque: fields == nil, source: source)
        }
        return out
    }

    /// The node's lines after `changes`, with a new entry last.
    private static func rewritten(_ lines: [String], _ node: Node, _ changes: [Change], adding: String?) throws -> [String] {
        guard let f = node.folders else { return [] }
        for (w, c) in zip(node.entries, changes) where w.isOpaque {
            if case .update = c { throw BookSettingsFileError.unsupported("explorer.folders") }
        }
        let empty = adding == nil && changes.allSatisfy { if case .drop = $0 { true } else { false } }
        // The key goes with its last entry; its comments stay.
        let note = BookYAML.comment(lines[f.line]).map { [String(repeating: " ", count: node.indent) + $0] } ?? []
        if node.isInline { return empty ? note : [inline(lines[f.line], node.entries.map(\.text), changes, adding: adding)] }
        var out = [lines[f.line]]
        var at = f.line + 1
        for (w, c) in zip(node.entries, changes) {
            out += lines[at..<w.lines.lowerBound]
            at = w.lines.upperBound
            switch c {
            case .keep: out += lines[w.lines]
            case .drop: break
            case let .update(keys):
                guard let item = w.item else { break }
                if w.text.isEmpty {
                    let old = keys.map { BookYAML.Value($0.key, plain: w.map[$0.key].map(scalar) ?? "") }
                    let new = keys.map { BookYAML.Value($0.key, plain: $0.value.map(scalar) ?? "") }
                    out += BookYAML.editing(Array(lines[w.lines]), column: item.column ?? 0, old: old, new: new)
                } else {
                    // `rest` ends its line.
                    let line = lines[item.range.lowerBound]
                    let head = line.range(of: item.rest, options: .backwards)?.lowerBound ?? line.endIndex
                    out.append(line[..<head] + updating(w.text, keys))
                }
            }
        }
        out += lines[at..<f.end]
        if let adding {
            out[0] = BookYAML.opened(out[0])
            out.append(String(repeating: " ", count: node.dash ?? node.indent + 2) + "- " + adding)
        }
        return empty ? note + out.dropFirst() : out
    }

    private static func inline(_ line: String, _ texts: [String], _ changes: [Change], adding: String?) -> String {
        var parts: [String] = []
        for (t, c) in zip(texts, changes) {
            switch c {
            case .keep: parts.append(t)
            case .drop: break
            case let .update(keys): parts.append(updating(t, keys))
            }
        }
        if let adding { parts.append(adding) }
        guard let raw = BookYAML.keyValue(line)?.raw, let open = raw.firstIndex(of: "["), let close = closing(raw[open...]) else { return line }
        return line.dropLast(raw.count) + raw[..<open] + "[" + parts.joined(separator: ", ") + raw[close...]
    }

    /// `{k: v, …}` (and a comment after it) with `keys` written.
    private static func updating(_ text: String, _ keys: [(key: String, value: Any?)]) -> String {
        guard let close = closing(text[...]) else { return text }
        var parts = splitFlow(String(text[text.index(after: text.startIndex)..<close])).map { $0.trimmingCharacters(in: .whitespaces) }
        for (key, value) in keys {
            let at = parts.firstIndex { BookYAML.keyValue($0)?.key == key }
            let part = value.map { "\(key): \(scalar($0))" }
            if let at, let part { parts[at] = part } else if let at { parts.remove(at: at) } else if let part { parts.append(part) }
        }
        return "{" + parts.joined(separator: ", ") + text[close...]
    }

    /// A tone or icon name bare, anything else quoted.
    private static func scalar(_ v: Any) -> String {
        if let b = v as? Bool { return b ? "true" : "false" }
        let s = v as? String ?? ""
        return pickTones.contains(s) && !s.isEmpty || icons.contains(s) ? s : BookYAML.quote(s)
    }

    private static func flow(_ e: Entry) -> String {
        var parts = ["path: \(BookYAML.quote(e.path))"]
        if let t = e.tone { parts.append("tone: \(t)") }
        if let i = e.icon { parts.append("icon: \(i)") }
        if e.inherit == false { parts.append("inherit: false") }
        return "{" + parts.joined(separator: ", ") + "}"
    }

    // MARK: Flow values

    /// The braces, brackets and commas of `s` that are not inside quotes or
    /// a comment.
    private static func marks(_ s: Substring) -> [String.Index] {
        var out: [String.Index] = []
        var i = s.startIndex
        // A quote opens a string only where a value starts.
        var fresh = true
        while i < s.endIndex {
            let c = s[i]
            if fresh, c == "\"" || c == "'" {
                guard let end = BookYAML.closingQuote(s[i...]) else { break }
                i = end
                fresh = false
            } else if "{}[],".contains(c) {
                out.append(i)
                fresh = true
            } else if c == ":" {
                fresh = true
            } else if c == "#", i > s.startIndex, s[s.index(before: i)].isWhitespace {
                break
            } else if !c.isWhitespace {
                fresh = false
            }
            i = s.index(after: i)
        }
        return out
    }

    /// The sign that closes the one `s` starts with.
    private static func closing(_ s: Substring) -> String.Index? {
        var depth = 0
        for i in marks(s) where s[i] != "," {
            depth += s[i] == "{" || s[i] == "[" ? 1 : -1
            if depth == 0 { return i }
        }
        return nil
    }

    /// What is between `open` and its close, when nothing but a comment
    /// comes after.
    private static func enclosed(_ t: String, _ open: Character) -> String? {
        guard t.first == open, let close = closing(t[...]) else { return nil }
        let rest = t[t.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty || rest.hasPrefix("#") ? String(t[t.index(after: t.startIndex)..<close]) : nil
    }

    private static func typed(_ raw: String) -> Any {
        let src = raw.trimmingCharacters(in: .whitespaces)
        let v = BookYAML.value(raw)
        let quoted = src.hasPrefix("\"") || src.hasPrefix("'")
        return !quoted && (v == "true" || v == "false") ? v == "true" : v
    }

    /// The inside of `{k: v, k: "v, w"}` → map.
    static func flowMap(_ body: String) -> [String: Any] {
        var out: [String: Any] = [:]
        for part in splitFlow(body) {
            if let kv = BookYAML.keyValue(part) { out[kv.key] = typed(kv.raw) }
        }
        return out
    }

    /// Split at commas outside quotes and braces.
    static func splitFlow(_ s: String) -> [String] {
        var out: [String] = []
        var start = s.startIndex
        var depth = 0
        for i in marks(s[...]) {
            switch s[i] {
            case "{", "[": depth += 1
            case "}", "]": depth -= 1
            default:
                guard depth == 0 else { continue }
                out.append(String(s[start..<i]))
                start = s.index(after: i)
            }
        }
        let last = String(s[start...])
        if !last.allSatisfy(\.isWhitespace) { out.append(last) }
        return out
    }
}
