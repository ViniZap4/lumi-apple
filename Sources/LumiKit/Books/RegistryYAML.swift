import Foundation

/// The part of YAML that `books.yaml` and `accounts.yaml` use: block
/// mappings and lists, scalars, literal blocks and one-line `[…]` / `{…}`.
///
/// It exists so that a key this lumi does not know is written back
/// (SPEC-LIVROS §2.3): `text(of:)` renders it as the terminal does (yaml.v3,
/// indent 2, no comments). What it reads but could not write back (anchors,
/// aliases, tags, merge keys, folded and multi-line scalars) is `unkept`:
/// the caller shows the rows and never writes the file.
enum RegistryYAML {
    typealias Failure = BooksFile.DecodeError
    typealias Scalars = [Unicode.Scalar]

    enum Style: Sendable { case plain, single, double, literal }

    indirect enum Node: Sendable {
        case scalar(String, Style)
        case list([Item], flow: Bool)
        case map(Mapping, flow: Bool)
        case unkept

        var isNull: Bool {
            guard case let .scalar(v, .plain) = self else { return false }
            return ["", "~", "null", "Null", "NULL"].contains(v)
        }
    }

    struct Item: Sendable {
        var node: Node
        var line: Int
    }

    struct Pair: Sendable {
        var key: String
        var style: Style
        var value: Node
        var line: Int
    }

    struct Mapping: Sendable {
        var pairs: [Pair] = []

        subscript(_ key: String) -> Pair? { pairs.first { $0.key == key } }

        /// The value of a key that holds one: nil when absent or null.
        func text(_ key: String) throws(Failure) -> String? {
            guard let p = self[key], !p.value.isNull else { return nil }
            switch p.value {
            case let .scalar(v, _): return v
            case .unkept: return nil
            case .list, .map: throw .malformed(line: p.line, reason: "\(key) must be one value")
            }
        }

        /// The pairs other than `known`, as YAML without the last line
        /// break; "" when there are none.
        func rest(_ known: Set<String>) -> String {
            RegistryYAML.text(of: Mapping(pairs: pairs.filter { !known.contains($0.key) }))
        }
    }

    struct File: Sendable {
        /// nil: blank, only comments, or `null`.
        var root: Mapping?
        /// The first line that could not be written back; 0 when none.
        var unkeptLine = 0
    }

    static let maxDepth = 100

    static func parse(_ text: String) throws(Failure) -> File {
        var p = Parser(text)
        return try p.file()
    }

    // MARK: Writing

    /// `rest`, each line that is not blank after `indent`.
    static func lines(_ rest: String, indent: String) -> [String] {
        rest.isEmpty ? [] : rest.components(separatedBy: "\n").map { $0.isEmpty ? "" : indent + $0 }
    }

    static func text(of m: Mapping) -> String { block(.map(m, flow: false)).joined(separator: "\n") }

    /// A block collection, one string per line; the first has no indent.
    private static func block(_ node: Node) -> [String] {
        var out: [String] = []
        switch node {
        case let .map(m, _):
            for p in m.pairs {
                let key = scalar(p.key, p.style, flow: false) + ":"
                switch p.value {
                case .map(_, flow: false), .list(_, flow: false):
                    out.append(key)
                    out += block(p.value).map { $0.isEmpty ? "" : "  " + $0 }
                default: out += head(key, p.value)
                }
            }
        case let .list(items, _):
            for i in items {
                switch i.node {
                case .map(_, flow: false), .list(_, flow: false):
                    for (n, l) in block(i.node).enumerated() { out.append(n == 0 ? "- " + l : (l.isEmpty ? "" : "  " + l)) }
                default: out += head("-", i.node)
                }
            }
        case .scalar, .unkept: break
        }
        return out
    }

    /// `start value`, with the lines of a literal block below it.
    private static func head(_ start: String, _ node: Node) -> [String] {
        if case let .scalar(v, .literal) = node, literalKeeps(v) {
            let ends = v.hasSuffix("\n")
            let body = (ends ? String(v.dropLast()) : v).components(separatedBy: "\n")
            return [start + (ends ? " |" : " |-")] + body.map { $0.isEmpty ? "" : "  " + $0 }
        }
        let v = inline(node, flow: false)
        return [v.isEmpty ? start : start + " " + v]
    }

    private static func inline(_ node: Node, flow: Bool) -> String {
        switch node {
        case let .scalar(v, style): return scalar(v, style, flow: flow)
        case let .list(items, _): return "[" + items.map { inline($0.node, flow: true) }.joined(separator: ", ") + "]"
        case let .map(m, _):
            return "{" + m.pairs.map { scalar($0.key, $0.style, flow: true) + ": " + inline($0.value, flow: true) }.joined(separator: ", ") + "}"
        case .unkept: return ""
        }
    }

    /// What yaml.v3 writes without a `\` escape.
    private static func isPrintable(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x0A, 0x20...0x7E, 0xA0...0xD7FF, 0xE000...0xFEFE, 0xFF00...0xFFFD: true
        default: false // also everything above U+FFFF
        }
    }

    private static func isBreak(_ s: Unicode.Scalar) -> Bool { [0x0A, 0x0D, 0x85, 0x2028, 0x2029].contains(s.value) }

    /// A literal block can hold this text (it has no line that ends in a
    /// space, nor a character that must be escaped).
    private static func literalKeeps(_ v: String) -> Bool {
        let s = Scalars(v.unicodeScalars)
        for (i, c) in s.enumerated() {
            if !isPrintable(c), c != "\t" { return false }
            if c == " ", i + 1 == s.count || isBreak(s[i + 1]) { return false }
        }
        return true
    }

    private static func scalar(_ v: String, _ style: Style, flow: Bool) -> String {
        let s = Scalars(v.unicodeScalars)
        let escapes = s.contains { !isPrintable($0) }
        switch style {
        case .double, .literal: break
        case .plain, .single:
            if escapes { break }
            var quote = style == .single
            if v.hasPrefix("---") || v.hasPrefix("...") { quote = true }
            if flow {
                if let f = s.first, "?:".unicodeScalars.contains(f) { quote = true }
                if s.dropFirst().contains(where: { ",?[]{}:".unicodeScalars.contains($0) }) { quote = true }
            }
            return quote ? "'" + v.replacingOccurrences(of: "'", with: "''") + "'" : v
        }
        var out = "\""
        for c in s {
            switch c.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case _ where isPrintable(c) && !isBreak(c): out.unicodeScalars.append(c)
            case 0x00: out += "\\0"
            case 0x07: out += "\\a"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0B: out += "\\v"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0x1B: out += "\\e"
            case 0x85: out += "\\N"
            case 0x2028: out += "\\L"
            case 0x2029: out += "\\P"
            case ...0xFF: out += String(format: "\\x%02X", c.value)
            case ...0xFFFF: out += String(format: "\\u%04X", c.value)
            default: out += String(format: "\\U%08X", c.value)
            }
        }
        return out + "\""
    }

    // MARK: Reading

    private struct Line {
        var number: Int
        var indent: Int
        /// After the indent.
        var text: Scalars
        var isBlank: Bool { text.allSatisfy { $0 == " " || $0 == "\t" } }
        /// The next line of the structure, not a comment.
        var counts: Bool { !isBlank && text.first != "#" }
    }

    private struct Parser {
        var lines: [Line] = []
        var pos = 0
        var unkeptLine = 0

        init(_ text: String) {
            var all: [Scalars] = [[]]
            var last: Unicode.Scalar?
            for (i, s) in text.unicodeScalars.enumerated() {
                defer { last = s }
                if i == 0, s == "\u{FEFF}" { continue }
                if s == "\n", last == "\r" { continue }
                if s == "\n" || s == "\r" { all.append([]) } else { all[all.count - 1].append(s) }
            }
            for (i, l) in all.enumerated() {
                let indent = l.prefix { $0 == " " }.count
                lines.append(Line(number: i + 1, indent: indent, text: Scalars(l.dropFirst(indent))))
            }
        }

        var current: Line? { pos < lines.count ? lines[pos] : nil }

        mutating func skip() { while let l = current, !l.counts { pos += 1 } }

        mutating func unkept(_ line: Int) { if unkeptLine == 0 { unkeptLine = line } }

        mutating func file() throws(Failure) -> File {
            skip()
            if let l = current, l.indent == 0, l.text.starts(with: Array("---".unicodeScalars)),
               l.text.dropFirst(3).allSatisfy({ $0 == " " }) {
                pos += 1
                skip()
            }
            guard let first = current else { return File() }
            let node = try block(depth: 0)
            if let l = current { throw .malformed(line: l.number, reason: "wrong indentation") }
            if node.isNull { return File() }
            guard case let .map(m, _) = node else { throw .malformed(line: first.number, reason: "expected key: value") }
            return File(root: m, unkeptLine: unkeptLine)
        }

        /// The collection or the value at the current line.
        mutating func block(depth: Int) throws(Failure) -> Node {
            guard let l = current else { return .scalar("", .plain) }
            guard depth < maxDepth else { throw .malformed(line: l.number, reason: "too many levels") }
            if l.text.first == "\t" { throw .malformed(line: l.number, reason: "tab in the indentation") }
            if Self.isDash(l.text) { return try list(l.indent, depth) }
            if try key(l) != nil { return try map(l.indent, depth) }
            pos += 1
            return try value(l.text, indent: l.indent - 1, line: l.number, depth)
        }

        static func isDash(_ t: Scalars) -> Bool { t.first == "-" && (t.count == 1 || t[1] == " " || t[1] == "\t") }

        mutating func list(_ indent: Int, _ depth: Int) throws(Failure) -> Node {
            var items: [Item] = []
            while let l = current, l.indent == indent, Self.isDash(l.text) {
                let rest = Scalars(l.text.dropFirst().drop { $0 == " " || $0 == "\t" })
                let inner = Line(number: l.number, indent: indent + l.text.count - rest.count, text: rest)
                var nests = false
                if inner.counts, !Self.isDash(rest) { nests = try key(inner) != nil } else { nests = inner.counts }
                if nests {
                    lines[pos] = inner
                    items.append(Item(node: try block(depth: depth + 1), line: l.number))
                } else if inner.counts {
                    pos += 1
                    items.append(Item(node: try value(rest, indent: indent, line: l.number, depth), line: l.number))
                } else {
                    pos += 1
                    skip()
                    let deeper = (current?.indent ?? -1) > indent
                    items.append(Item(node: try deeper ? block(depth: depth + 1) : .scalar("", .plain), line: l.number))
                }
                skip()
            }
            return .list(items, flow: false)
        }

        mutating func map(_ indent: Int, _ depth: Int) throws(Failure) -> Node {
            var m = Mapping()
            var seen: Set<String> = []
            while let l = current, l.indent == indent, !Self.isDash(l.text) {
                guard let k = try key(l) else { throw .malformed(line: l.number, reason: "expected key: value") }
                guard seen.insert(k.name).inserted else { throw .malformed(line: l.number, reason: "\(k.name) is there twice") }
                if k.odd { unkept(l.number) }
                pos += 1
                let node: Node
                let rest = Scalars(l.text.dropFirst(k.end).drop { $0 == " " || $0 == "\t" })
                if rest.isEmpty || rest.first == "#" {
                    skip()
                    if let n = current, n.indent > indent || (n.indent == indent && Self.isDash(n.text)) {
                        node = try n.indent > indent ? block(depth: depth + 1) : list(indent, depth + 1)
                    } else {
                        node = .scalar("", .plain)
                    }
                } else {
                    node = try value(rest, indent: indent, line: l.number, depth)
                }
                m.pairs.append(Pair(key: k.name, style: k.style, value: node, line: l.number))
                skip()
            }
            return .map(m, flow: false)
        }

        /// The key a line starts with, and where its value begins; nil when
        /// the line is not `key: value`.
        func key(_ l: Line) throws(Failure) -> (name: String, style: Style, end: Int, odd: Bool)? {
            var s = Scan(l.text, line: l.number)
            guard let first = l.text.first else { return nil }
            var name = "", style = Style.plain
            if first == "\"" || first == "'" {
                guard let q = try s.quoted() else { return nil }
                (name, style) = q
                s.blanks()
                guard s.colon else { return nil }
            } else {
                if "[{".unicodeScalars.contains(first) { return nil }
                while s.i < s.s.count, !s.colon {
                    if s.comment { return nil }
                    s.i += 1
                }
                guard s.colon else { return nil }
                name = Scan.string(s.s[..<s.i])
                if name.isEmpty || "&*!|>%@`?,]}".unicodeScalars.contains(first) {
                    throw .malformed(line: l.number, reason: "expected key: value")
                }
            }
            let odd = (style == .plain && name == "<<") || name.unicodeScalars.count > 128 || name.contains("\n")
            return (name, style, s.i + 1, odd)
        }

        /// A value that starts on this line; `pos` is already past it.
        mutating func value(_ text: Scalars, indent: Int, line: Int, _ depth: Int) throws(Failure) -> Node {
            var s = Scan(text, line: line, depth: depth)
            let node: Node?
            switch text[0] {
            case "|":
                let head = Scan.string(text.prefix { $0 != "#" })
                if head == "|" || head == "|-" { return try literal(indent, line, strips: head == "|-") }
                node = nil
            case ">", "&", "*", "!": node = nil
            case "%", "@", "`", ",", "]", "}": throw .malformed(line: line, reason: "a value cannot start with \(text[0])")
            case "\"", "'": node = try s.quoted().map { .scalar($0.0, $0.1) }
            case "[", "{": node = try s.flow()
            default:
                while s.i < text.count, !s.comment {
                    if s.colon { throw .malformed(line: line, reason: "a second key on the line") }
                    s.i += 1
                }
                node = .scalar(Scan.string(text[..<s.i]), .plain)
            }
            if node != nil {
                s.blanks()
                guard s.i == text.count || s.comment else { throw .malformed(line: line, reason: "text after the value") }
                if s.odd { unkept(line) }
            }
            // The rest of a value that takes more lines.
            skip()
            var goesOn = false
            while let l = current, l.isBlank || l.indent > indent {
                goesOn = goesOn || !l.isBlank
                pos += 1
            }
            if let node, !goesOn { return node }
            if node == nil, !goesOn, "\"'[{".unicodeScalars.contains(text[0]) { throw .malformed(line: line, reason: "the value does not end") }
            unkept(line)
            return .unkept
        }

        mutating func literal(_ indent: Int, _ line: Int, strips: Bool) throws(Failure) -> Node {
            var body: [Line] = []
            while let l = current, l.isBlank || l.indent > indent {
                body.append(l)
                pos += 1
            }
            while body.last?.isBlank == true { body.removeLast() }
            // A first line that is blank, or none at all, needs a longer header.
            guard let first = body.first, !first.isBlank else { unkept(line); return .unkept }
            var out: [String] = []
            for l in body {
                if l.isBlank {
                    if l.indent + l.text.count > first.indent { unkept(line) }
                    out.append("")
                    continue
                }
                guard l.indent >= first.indent else { throw .malformed(line: l.number, reason: "wrong indentation") }
                if l.text.contains(where: { [0x85, 0x2028, 0x2029].contains($0.value) }) { unkept(line) }
                out.append(String(repeating: " ", count: l.indent - first.indent) + Scan.string(l.text, trims: false))
            }
            return .scalar(out.joined(separator: "\n") + (strips ? "" : "\n"), .literal)
        }
    }

    /// One line, read from the left.
    private struct Scan {
        let s: Scalars
        let line: Int
        var depth: Int
        var i = 0
        /// Something that is read but not written back.
        var odd = false

        init(_ s: Scalars, line: Int, depth: Int = 0) {
            self.s = s
            self.line = line
            self.depth = depth
        }

        static func string(_ s: some Sequence<Unicode.Scalar>, trims: Bool = true) -> String {
            var v = String.UnicodeScalarView()
            v.append(contentsOf: s)
            let text = String(v)
            return trims ? text.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) : text
        }

        var now: Unicode.Scalar? { i < s.count ? s[i] : nil }

        /// A `:` that ends a key.
        var colon: Bool { now == ":" && (i + 1 == s.count || s[i + 1] == " " || s[i + 1] == "\t") }
        /// A `#` that starts a comment.
        var comment: Bool { now == "#" && (i == 0 || s[i - 1] == " " || s[i - 1] == "\t") }

        mutating func blanks() { while now == " " || now == "\t" { i += 1 } }

        /// The quoted text at `i`; nil when it does not end on this line.
        mutating func quoted() throws(Failure) -> (String, Style)? {
            guard let q = now else { return nil }
            i += 1
            var out = String.UnicodeScalarView()
            while let c = now {
                i += 1
                if c == q {
                    if q == "'", now == "'" { out.append("'"); i += 1; continue }
                    return (String(out), q == "'" ? .single : .double)
                }
                guard q == "\"", c == "\\" else { out.append(c); continue }
                guard let e = now else { return nil }
                i += 1
                out.append(try escape(e))
            }
            return nil
        }

        private mutating func escape(_ e: Unicode.Scalar) throws(Failure) -> Unicode.Scalar {
            let count: Int
            switch e {
            case "\\", "\"", "/", " ", "\t": return e
            case "0": return "\0"
            case "a": return "\u{7}"
            case "b": return "\u{8}"
            case "t": return "\t"
            case "n": return "\n"
            case "v": return "\u{B}"
            case "f": return "\u{C}"
            case "r": return "\r"
            case "e": return "\u{1B}"
            case "N": return "\u{85}"
            case "_": return "\u{A0}"
            case "L": return "\u{2028}"
            case "P": return "\u{2029}"
            case "x": count = 2
            case "u": count = 4
            case "U": count = 8
            default: throw .malformed(line: line, reason: "unknown escape \\\(e)")
            }
            let hex = Self.string(s[i...].prefix(count), trims: false)
            guard hex.count == count, hex.allSatisfy(\.isHexDigit), let v = UInt32(hex, radix: 16), let c = Unicode.Scalar(v) else {
                throw .malformed(line: line, reason: "bad escape \\\(e)\(hex)")
            }
            i += count
            return c
        }

        /// `[…]` or `{…}`; nil when it does not end on this line.
        mutating func flow() throws(Failure) -> Node? {
            depth += 1
            defer { depth -= 1 }
            guard depth < maxDepth else { throw .malformed(line: line, reason: "too many levels") }
            let isMap = now == "{"
            let close: Unicode.Scalar = isMap ? "}" : "]"
            i += 1
            var items: [Item] = []
            var m = Mapping()
            while true {
                blanks()
                guard let c = now, !comment else { return nil }
                if c == close { i += 1; return isMap ? .map(m, flow: true) : .list(items, flow: true) }
                if isMap {
                    guard let k = try flowScalar(), case let .scalar(name, style) = k else { return nil }
                    blanks()
                    guard now != nil, !comment else { return nil }
                    if style == .plain && name == "<<" || name.isEmpty { odd = true }
                    if m[name] != nil { throw .malformed(line: line, reason: "\(name) is there twice") }
                    var v = Node.scalar("", .plain)
                    if now == ":" {
                        i += 1
                        blanks()
                        guard let c = now, !comment else { return nil }
                        // yaml.v3 writes a value that is not there as ''
                        if c == "," || c == close { odd = true } else {
                            guard let n = try flowValue() else { return nil }
                            v = n
                        }
                    } else {
                        odd = true
                    }
                    m.pairs.append(Pair(key: name, style: style, value: v, line: line))
                } else {
                    guard let n = try flowValue() else { return nil }
                    items.append(Item(node: n, line: line))
                }
                blanks()
                guard let after = now, !comment else { return nil }
                if after == "," { i += 1 } else if after != close { throw .malformed(line: line, reason: "expected , or \(close)") }
            }
        }

        private mutating func flowValue() throws(Failure) -> Node? {
            if now == "[" || now == "{" { return try flow() }
            return try flowScalar()
        }

        private mutating func flowScalar() throws(Failure) -> Node? {
            guard let first = now else { return nil }
            if first == "\"" || first == "'" { return try quoted().map { .scalar($0.0, $0.1) } }
            if "&*!|>%@`".unicodeScalars.contains(first) { odd = true }
            let from = i
            while let c = now, !",[]{}".unicodeScalars.contains(c), !comment {
                if c == ":", i + 1 == s.count || " \t,[]{}".unicodeScalars.contains(s[i + 1]) { break }
                i += 1
            }
            guard i > from else { throw .malformed(line: line, reason: "expected a value") }
            return .scalar(Self.string(s[from..<i]), .plain)
        }
    }
}
