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

    public static func parse(_ text: String) -> BookYAML {
        var doc = BookYAML()
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : String(raw)
            let top = !(line.hasPrefix(" ") || line.hasPrefix("\t") || line.hasPrefix("-"))
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if top, !trimmed.isEmpty, !trimmed.hasPrefix("#"), let colon = line.firstIndex(of: ":") {
                doc.sections.append(Section(key: String(line[..<colon]).trimmingCharacters(in: .whitespaces), lines: [line]))
            } else if !doc.sections.isEmpty {
                doc.sections[doc.sections.count - 1].lines.append(line)
            } else {
                doc.preamble.append(line)
            }
        }
        return doc
    }

    /// Whether `key` is written in the subset this reader knows. A flow
    /// value (`rules: [{…}]`, `- {…}`), an anchor or a block scalar would
    /// read as empty or wrong, and a save would then erase it.
    public func understands(_ key: String) -> Bool {
        for s in sections where s.key == key {
            for (i, line) in s.lines.enumerated() {
                var t = line.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("#") || t == "-" { continue }
                if t.hasPrefix("- ") { t = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
                guard let colon = t.firstIndex(of: ":"), !t.hasPrefix("{"), !t.hasPrefix("[") else { return false }
                let v = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if i == 0, v == "[]" || v == "{}" { continue }
                // A one-character mark written bare (`symbol: !`) reads fine.
                if v.count == 1, t.hasPrefix("symbol:") || t.hasPrefix("next:") { continue }
                if let c = v.first, "[{&*!|>".contains(c) { return false }
                // `rules: text`, `daily: text`: not the list or map we read.
                if i == 0, key != "timezone", !v.isEmpty, !v.hasPrefix("#") { return false }
            }
        }
        return true
    }

    private func section(_ key: String) -> Section? { sections.last { $0.key == key } }

    /// `key: value` → value.
    public func scalar(_ key: String) -> String? {
        guard let s = section(key), let first = s.lines.first, let colon = first.firstIndex(of: ":") else { return nil }
        return Self.value(String(first[first.index(after: colon)...]))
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
        guard !t.hasPrefix("#"), let colon = t.firstIndex(of: ":") else { return nil }
        let k = t[..<colon].trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return nil }
        return (k, value(String(t[t.index(after: colon)...])))
    }

    /// Decode a scalar: quoted strings with their escapes, plain values
    /// without a trailing ` # comment`.
    static func value(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\"") {
            var out = ""
            var it = t.dropFirst().makeIterator()
            while let c = it.next() {
                if c == "\"" { break }
                if c == "\\", let e = it.next() {
                    switch e {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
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
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }
}
