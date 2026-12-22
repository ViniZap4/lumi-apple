import Foundation

// Editing `.lumi/book.yaml` in place: a save touches only the lines of the
// values that changed. Comments, blank lines and keys lumi does not know
// stay where they are, byte for byte.
extension BookYAML {
    /// How a section a form edits is written, with the keys lumi knows.
    enum Shape {
        case scalar
        case map(Set<String>)
        case list(Set<String>)
    }

    static let shapes: [String: Shape] = [
        "timezone": .scalar,
        "daily": .map(["folder", "format", "template"]),
        "templates": .map(["folder"]),
        "rules": .list(["folder", "template", "name", "kind", "promote_target"]),
        "task_statuses": .list(["symbol", "name", "type", "next", "icon", "tone"]),
        "issues": .map(["seq"]),
    ]

    /// One `key: value` of a block, with the lines nested under it.
    struct Field: Equatable {
        var key: String
        var line: Int
        /// The line after its last nested line.
        var end: Int
        var raw: String
        var value: String { BookYAML.value(raw) }
        var isSingleLine: Bool { end == line + 1 }
    }

    /// One `- …` item of a list.
    struct Item: Equatable {
        /// From the dash to the line after its last content line.
        var range: Range<Int>
        /// Where its keys start; nil for a dash with nothing after it.
        var column: Int?
        /// What follows the dash on its line.
        var rest: String
    }

    // MARK: Reading the structure

    /// A key that starts like a flow value, an anchor, an alias or a tag.
    static func isForeignStart(_ t: Substring) -> Bool { t.first.map { "{[&*!|>%@?`".contains($0) } ?? false }

    static func indent(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.count }

    static func isContent(_ line: String) -> Bool {
        guard let c = line.first(where: { $0 != " " && $0 != "\t" }) else { return false }
        return c != "#"
    }

    static func isDash(_ line: String) -> Bool {
        let t = line.drop { $0 == " " || $0 == "\t" }
        return t == "-" || t.hasPrefix("- ") || t.hasPrefix("-\t")
    }

    private static let blockScalar = try! NSRegularExpression(pattern: #"^\s*(?:[&!]\S*\s+)*[|>](?:[1-9][+-]?|[+-][1-9]?)?(?:\s+#.*)?$"#)

    /// `lines` for reading the structure: the text of a `|` or `>` value
    /// (every deeper line after its header, `#` and `- ` ones included)
    /// reads as plain content.
    static func scanned(_ lines: [String]) -> [String] {
        var out = lines
        var i = 0
        while i < lines.count {
            let l = lines[i]
            i += 1
            guard l.contains("|") || l.contains(">"), isContent(l) else { continue }
            let flat = undashed(l), kv = keyValue(flat)
            let raw = kv?.raw ?? flat
            guard blockScalar.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil else { continue }
            let column = kv == nil ? indent(l) : indent(flat)
            while i < lines.count {
                let blank = lines[i].allSatisfy { $0 == " " || $0 == "\t" }
                guard blank || indent(lines[i]) > column else { break }
                if !blank { out[i] = String(lines[i].prefix(indent(lines[i]))) + "x" }
                i += 1
            }
        }
        return out
    }

    /// `line` with its dash blanked: an item's first line then reads like
    /// the others, at the same column.
    static func undashed(_ line: String) -> String {
        guard isDash(line), let d = line.firstIndex(of: "-") else { return line }
        return line.replacingCharacters(in: d...d, with: " ")
    }

    /// The `key: value` pairs at `column` in `range`; nil when a line there
    /// is something else.
    static func fields(_ lines: [String], _ range: Range<Int>, column: Int) -> [Field]? {
        let lines = scanned(lines)
        var out: [Field] = []
        for i in range where isContent(lines[i]) {
            let ind = indent(lines[i])
            if ind == column, !isDash(lines[i]) {
                guard let kv = keyValue(lines[i]), !kv.key.isEmpty, kv.key != "<<",
                      !isForeignStart(lines[i].dropFirst(ind)) else { return nil }
                out.append(Field(key: kv.key, line: i, end: i + 1, raw: kv.raw))
            } else if ind >= column, !out.isEmpty {
                out[out.count - 1].end = i + 1
            } else {
                return nil
            }
        }
        return out
    }

    /// The direct keys of a section's body (`lines[0]` is its header).
    static func children(_ lines: [String]) -> [Field]? {
        let lines = scanned(lines)
        guard let first = lines.indices.dropFirst().first(where: { isContent(lines[$0]) }) else { return [] }
        return fields(lines, 1..<lines.count, column: indent(lines[first]))
    }

    /// The items of the list in `range`; nil when it is not one.
    static func items(_ lines: [String], _ range: Range<Int>) -> [Item]? {
        let lines = scanned(lines)
        var out: [Item] = []
        var dash = 0
        for i in range where isContent(lines[i]) {
            let ind = indent(lines[i])
            var starts = isDash(lines[i])
            if starts, let last = out.last { starts = last.column.map { ind < $0 } ?? (ind <= dash) }
            if starts {
                let flat = undashed(lines[i])
                let rest = flat.trimmingCharacters(in: .whitespaces)
                let empty = rest.isEmpty || rest.hasPrefix("#")
                out.append(Item(range: i..<(i + 1), column: empty ? nil : indent(flat), rest: empty ? "" : rest))
                dash = ind
                continue
            }
            guard var last = out.last, ind > dash else { return nil }
            if last.column == nil { last.column = ind }
            last.range = last.range.lowerBound..<(i + 1)
            out[out.count - 1] = last
        }
        return out
    }

    static func fields(of item: Item, in lines: [String]) -> [Field]? {
        guard let column = item.column else { return [] }
        var flat = lines
        flat[item.range.lowerBound] = undashed(flat[item.range.lowerBound])
        return fields(flat, item.range, column: column)
    }

    /// A header or key with nothing in it: `k:`, `k: {}`, `k: []`, `k: ~`.
    static func isEmptyValue(_ raw: String) -> Bool { ["", "{}", "[]", "~", "null"].contains(value(raw)) && !quoted(raw) }

    private static func quoted(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("\"") || t.hasPrefix("'")
    }

    /// A value this reader reads whole: plain or quoted, on one line.
    private static func isPlain(_ f: Field) -> Bool {
        guard f.isSingleLine else { return false }
        let t = f.raw.trimmingCharacters(in: .whitespaces)
        // A one-character mark written bare (`symbol: !`) reads fine.
        if t.count == 1, f.key == "symbol" || f.key == "next" { return true }
        guard let c = t.first else { return true }
        if c == "\"" || c == "'" {
            guard let close = closingQuote(t[...]) else { return false }
            let rest = t[t.index(after: close)...].trimmingCharacters(in: .whitespaces)
            return rest.isEmpty || rest.hasPrefix("#")
        }
        return !"[{&*!|>%@`".contains(c)
    }

    /// Whether `key` is written in the subset this reader knows. A flow
    /// value (`rules: [{…}]`, `- {…}`), an anchor or a block scalar would
    /// read as empty or wrong, and a save would then erase it. Keys lumi
    /// does not know may hold anything: they are carried through.
    public func understands(_ key: String) -> Bool {
        guard !isForeign else { return false }
        guard let shape = Self.shapes[key] else { return true }
        return sections.filter { $0.key == key }.allSatisfy { s in
            let raw = Self.keyValue(s.lines[0])?.raw ?? ""
            let hasBody = s.lines.dropFirst().contains(where: Self.isContent)
            func known(_ fields: [Field]?, _ keys: Set<String>) -> Bool {
                guard let fields else { return false }
                let mine = fields.filter { keys.contains($0.key) }
                return mine.allSatisfy(Self.isPlain) && Set(mine.map(\.key)).count == mine.count
            }
            switch shape {
            case .scalar:
                return !hasBody && Self.isPlain(Field(key: key, line: 0, end: 1, raw: raw))
            case let .map(keys):
                return Self.isEmptyValue(raw) && known(Self.children(s.lines), keys)
            case let .list(keys):
                guard Self.isEmptyValue(raw), let items = Self.items(s.lines, 1..<s.lines.count) else { return false }
                return items.allSatisfy { known(Self.fields(of: $0, in: s.lines), keys) }
            }
        }
    }

    /// The direct `key: value` pairs of a section (nested ones left out).
    func direct(_ key: String) -> [String: String] {
        guard let s = section(key), let f = Self.children(s.lines) else { return map(key) }
        return Dictionary(f.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 })
    }

    /// The items of a section, each with its direct pairs only.
    func directList(_ key: String) -> [[String: String]] {
        guard let s = section(key), let items = Self.items(s.lines, 1..<s.lines.count) else { return list(key) }
        let each = items.map { Self.fields(of: $0, in: s.lines) }
        guard !each.contains(where: { $0 == nil }) else { return list(key) }
        return each.map { Dictionary(($0 ?? []).map { ($0.key, $0.value) }, uniquingKeysWith: { $1 }) }
    }

    // MARK: Editing

    /// One value lumi writes: `text` compares, `raw` is what goes to disk.
    struct Value: Equatable {
        var key: String
        var text: String
        var raw: String
        /// Written even when empty.
        var always = false

        init(_ key: String, _ text: String, always: Bool = false) {
            (self.key, self.text, self.raw, self.always) = (key, text, BookYAML.quote(text), always)
        }

        /// A bare word.
        init(_ key: String, plain: String) { (self.key, self.text, self.raw) = (key, plain, plain) }

        var isAbsent: Bool { text.isEmpty && !always }
    }

    /// `line` (`key: value  # why`) with another value; the key, the spacing
    /// and the comment stay.
    static func replacingValue(_ line: String, with raw: String) -> String {
        guard let colon = colon(undashed(line)) else { return line }
        // Same characters, same offsets: only the dash was blanked.
        let flat = undashed(line)
        let at = line.index(line.startIndex, offsetBy: flat.distance(from: flat.startIndex, to: colon))
        let rest = line[line.index(after: at)...]
        let space = rest.prefix { $0 == " " || $0 == "\t" }
        let body = rest[space.endIndex...]
        var tail: Substring
        if let c = body.first, c == "\"" || c == "'", let close = closingQuote(body) {
            tail = body[body.index(after: close)...]
        } else if body.count > 1, body.hasPrefix("#"), !space.isEmpty {
            return line[...at] + " " + raw + " " + body
        } else if let r = body.range(of: " #") {
            var from = r.lowerBound
            while from > body.startIndex, body[body.index(before: from)] == " " { from = body.index(before: from) }
            tail = body[from...]
        } else {
            tail = ""
        }
        if tail.allSatisfy({ $0 == " " || $0 == "\t" }) { tail = "" }
        return line[...at] + (space.isEmpty ? " " : String(space)) + raw + tail
    }

    /// The comment at the end of `line`, if any.
    static func comment(_ line: String) -> String? {
        let bare = replacingValue(line, with: "")
        guard let r = bare.range(of: "#") else { return nil }
        return String(bare[r.lowerBound...])
    }

    /// `lines` (a map's body, or one item from its dash on) with the values
    /// that differ between `old` and `new` written.
    static func editing(_ lines: [String], column: Int, old: [Value], new: [Value]) -> [String] {
        var out = lines
        let flat = lines.enumerated().map { $0.offset == 0 ? undashed($0.element) : $0.element }
        let fields = fields(flat, 0..<flat.count, column: column) ?? []
        let known = Set(new.map(\.key))
        // New lines go after the last key lumi knows.
        var anchor = fields.last { known.contains($0.key) }?.line
        var gone = Set<Int>()
        var added: [String] = []
        for (o, n) in zip(old, new) where !o.text.utf8.elementsEqual(n.text.utf8) {
            if let f = fields.last(where: { $0.key == n.key }) {
                if n.isAbsent { gone.insert(f.line) } else { out[f.line] = replacingValue(lines[f.line], with: n.raw) }
            } else if !n.isAbsent {
                added.append(String(repeating: " ", count: column) + "\(n.key): \(n.raw)")
            }
        }
        if gone.contains(0), let d = lines[0].firstIndex(of: "-") {
            // The dash moves to the item's next key.
            let at = lines[0].distance(from: lines[0].startIndex, to: d)
            func dashed(_ l: String) -> String {
                let i = l.index(l.startIndex, offsetBy: at)
                return l.replacingCharacters(in: i...i, with: "-")
            }
            if let f = fields.first(where: { !gone.contains($0.line) }) {
                out[f.line] = dashed(out[f.line])
                // Nothing of the item may come before its dash.
                if let a = anchor, a < f.line { anchor = f.end - 1 }
            } else if !added.isEmpty {
                added[0] = dashed(added[0])
            } else {
                return Array(lines)
            }
        }
        var text: [String] = []
        for (i, l) in out.enumerated() {
            // An emptied value takes its line away, not the comment on it.
            if !gone.contains(i) { text.append(l) } else if let c = comment(l) { text.append(String(repeating: " ", count: column) + c) }
            if i == anchor { text += added }
        }
        return anchor == nil ? text + added : text
    }

    /// The header of a section about to get a body: `rules: []` → `rules:`.
    static func opened(_ header: String) -> String {
        guard let kv = keyValue(header), !value(kv.raw).isEmpty, let c = colon(header) else { return header }
        return header[...c] + (comment(header).map { " " + $0 } ?? "")
    }

    /// Where a section's last content line ends; comments and blank lines
    /// after it belong to what follows.
    static func contentEnd(_ lines: [String]) -> Int { (scanned(lines).lastIndex(where: isContent) ?? 0) + 1 }

    /// A map section with its changed values written; the header goes away
    /// with the last key.
    static func editingMap(_ lines: [String], old: [Value], new: [Value]) -> [String] {
        let end = max(1, contentEnd(lines))
        let body = Array(lines[1..<end])
        let column = body.first(where: isContent).map(indent) ?? 2
        let edited = editing(body, column: column, old: old, new: new)
        let has = edited.contains(where: isContent)
        let comments = edited.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let head = has ? [opened(lines[0])] : comments || comment(lines[0]) != nil ? [lines[0]] : []
        return head + edited + lines[end...]
    }

    /// A list section after a form's edit. `origins[i]` is the item on disk
    /// the new item `i` came from (nil: a new one): that item's comments and
    /// unknown keys go with it.
    static func editingList(_ lines: [String], old: [[Value]], new: [[Value]], origins: [Int?]) -> [String] {
        let items = items(lines, 1..<lines.count) ?? []
        guard items.count == old.count else { return lines }
        let end = max(1, items.last?.range.upperBound ?? 1)
        // The comments above an item, and the item.
        let lead = items.indices.map { Array(lines[($0 == 0 ? 1 : items[$0 - 1].range.upperBound)..<items[$0].range.lowerBound]) }
        let dash = items.first.map { indent(lines[$0.range.lowerBound]) } ?? 2
        let used = Set(origins.compactMap { $0 })
        var out: [String] = []
        var next = 0
        func skip(to i: Int) {
            while next < i { if !used.contains(next) { out += lead[next] }; next += 1 }
        }
        for (i, values) in new.enumerated() {
            guard let o = origins[i], items.indices.contains(o) else {
                out += item(values, dash: dash)
                continue
            }
            skip(to: o)
            out += lead[o]
            let block = Array(lines[items[o].range])
            out += editing(block, column: items[o].column ?? dash + 2, old: old[o], new: values)
            next = max(next, o + 1)
        }
        skip(to: items.count)
        guard !new.isEmpty else {
            // The list is gone; what was written around it is not.
            return (comment(lines[0]).map { [$0] } ?? []) + out + lines[end...]
        }
        return [opened(lines[0])] + out + lines[end...]
    }

    /// A new block item.
    static func item(_ values: [Value], dash: Int) -> [String] {
        let pad = String(repeating: " ", count: dash)
        return values.filter { !$0.isAbsent }.enumerated().map { pad + ($0.offset == 0 ? "- " : "  ") + "\($0.element.key): \($0.element.raw)" }
    }
}
