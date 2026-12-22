import Foundation

/// The YAML subset of `<book>/.lumi/book.yaml` (SPEC-DATES §5,
/// SPEC-TEMPLATES §3, SPEC-PROJECTS §2.1): top-level scalars, flat maps
/// (`daily:`, `templates:`) and lists of flat maps (`rules:`,
/// `task_statuses:`). Scalars may be plain, single- or double-quoted.
/// Top-level sections it does not model are kept verbatim so a rewrite
/// never drops what another client wrote.
public struct BookYAML: Sendable {
    /// One top-level section: its key and raw lines (key line included).
    struct Section: Sendable {
        var key: String
        var lines: [String]
    }

    var sections: [Section] = []
    /// What comes before the first section (comments, `---`).
    var preamble: [String] = []

    /// The text is not one block-style document of `key:` sections (a flow
    /// document, an anchor or tag on a key, a second document): nothing may
    /// be written into it.
    private(set) var isForeign = false

    public static func parse(_ text: String) -> BookYAML {
        var doc = BookYAML()
        for line in TextLines.split(text) {
            let top = !(line.hasPrefix(" ") || line.hasPrefix("\t") || line.hasPrefix("-"))
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("..."), trimmed == "..." { doc.isForeign = true }
            if line.hasPrefix("---"), !doc.sections.isEmpty { doc.isForeign = true }
            if top, !trimmed.isEmpty, !trimmed.hasPrefix("#"), let (key, _) = keyValue(line) {
                if isForeignStart(trimmed[...]) || key == "<<" { doc.isForeign = true }
                doc.sections.append(Section(key: key, lines: [line]))
            } else if !doc.sections.isEmpty {
                doc.sections[doc.sections.count - 1].lines.append(line)
            } else {
                if top, let c = trimmed.first, "{[&*!|>@?`".contains(c) { doc.isForeign = true }
                doc.preamble.append(line)
            }
        }
        return doc
    }

    func section(_ key: String) -> Section? { sections.last { $0.key == key } }

    /// `key: value` → value.
    public func scalar(_ key: String) -> String? {
        guard let s = section(key), let first = s.lines.first, let kv = Self.keyValue(first) else { return nil }
        return Self.value(kv.raw)
    }

    /// `key:` followed by indented `k: v` lines.
    public func map(_ key: String) -> [String: String] {
        guard let s = section(key) else { return [:] }
        var out: [String: String] = [:]
        for line in s.lines.dropFirst() {
            if let (k, v) = Self.pair(line.trimmingCharacters(in: .whitespaces)) { out[k] = v }
        }
        return out
    }

    /// `key:` followed by `- k: v` items (continuation `k: v` lines).
    public func list(_ key: String) -> [[String: String]] {
        guard let s = section(key) else { return [] }
        var out: [[String: String]] = []
        for line in s.lines.dropFirst() {
            var t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            if t == "-" || t.hasPrefix("- ") {
                out.append([:])
                t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                if t.isEmpty { continue }
            }
            guard !out.isEmpty, let (k, v) = Self.pair(t) else { continue }
            out[out.count - 1][k] = v
        }
        return out
    }

    /// The raw text of every section whose key is not in `known`.
    public func unknown(known: Set<String>) -> [String] {
        sections.filter { !known.contains($0.key) }.map { s in
            var lines = s.lines
            while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    static func pair(_ t: String) -> (String, String)? {
        guard !t.hasPrefix("#"), let (k, raw) = keyValue(t), !k.isEmpty else { return nil }
        return (k, value(raw))
    }

    /// `key: rest` → the key (unquoted) and everything after the colon.
    static func keyValue(_ line: String) -> (key: String, raw: String)? {
        guard let c = colon(line) else { return nil }
        let k = line[..<c].trimmingCharacters(in: .whitespaces)
        let quoted = k.hasPrefix("\"") || k.hasPrefix("'")
        return (quoted ? value(k) : k, String(line[line.index(after: c)...]))
    }

    /// The colon that ends the line's key (a quoted key may hold others).
    static func colon(_ line: String) -> String.Index? {
        guard let start = line.firstIndex(where: { $0 != " " && $0 != "\t" }) else { return nil }
        guard line[start] == "\"" || line[start] == "'" else { return line.firstIndex(of: ":") }
        guard let close = closingQuote(line[start...]) else { return nil }
        let rest = line[line.index(after: close)...]
        guard let c = rest.firstIndex(where: { $0 != " " && $0 != "\t" }), rest[c] == ":" else { return nil }
        return c
    }

    /// Where the quoted scalar `s` starts with ends; nil when it does not
    /// end on this line.
    static func closingQuote(_ s: Substring) -> String.Index? {
        guard let q = s.first else { return nil }
        var i = s.index(after: s.startIndex)
        while i < s.endIndex {
            if q == "\"", s[i] == "\\" {
                i = s.index(after: i)
                if i < s.endIndex { i = s.index(after: i) }
                continue
            }
            if s[i] == q {
                let next = s.index(after: i)
                guard q == "'", next < s.endIndex, s[next] == "'" else { return i }
                i = s.index(after: next)
                continue
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// Decode a scalar: quoted strings with their escapes, plain values
    /// without a trailing ` # comment`.
    static func value(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        // Only a comment: the value is empty.
        if t.count > 1, t.hasPrefix("#"), raw.first?.isWhitespace == true { return "" }
        if t.hasPrefix("\"") {
            var out = ""
            var it = t.dropFirst().makeIterator()
            while let c = it.next() {
                if c == "\"" { break }
                if c == "\\", let e = it.next() {
                    switch e {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "u":
                        var hex = ""
                        for _ in 0..<4 { if let h = it.next() { hex.append(h) } }
                        if let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) { out.unicodeScalars.append(u) }
                    default: out.append(e)
                    }
                    continue
                }
                out.append(c)
            }
            return out
        }
        if t.hasPrefix("'") {
            var out = ""
            var chars = Array(t.dropFirst())
            var i = 0
            while i < chars.count {
                if chars[i] == "'" {
                    if i + 1 < chars.count, chars[i + 1] == "'" { out.append("'"); i += 2; continue }
                    break
                }
                out.append(chars[i])
                i += 1
            }
            chars.removeAll()
            return out
        }
        if let r = t.range(of: " #") { return String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return t
    }

    /// A double-quoted scalar.
    public static func quote(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }
}
