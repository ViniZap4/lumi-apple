import Foundation

public struct SettingsYAMLError: Error, Equatable, CustomStringConvertible {
    public let line: Int
    public let message: String
    public var description: String { "line \(line): \(message)" }
}

/// A small YAML reader for the subset lumi's settings files use: block
/// maps and sequences, single-line flow collections, plain, single and
/// double quoted scalars, comments. It never evaluates anything (no tags,
/// anchors or multi-line scalars: those are errors, and the caller leaves
/// the file untouched). Numbers and booleans follow YAML 1.2 core.
public enum SettingsYAML {
    public static func parse(_ text: String) throws -> SettingValue {
        var p = Parser(text: text)
        return try p.document()
    }

    fileprivate struct Line {
        var indent: Int
        var text: String
        var number: Int
    }

    fileprivate struct Parser {
        var lines: [Line] = []
        var pos = 0

        init(text: String) {
            var t = text
            if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
            var n = 0
            for raw in t.components(separatedBy: "\n") {
                n += 1
                var s = String(raw)
                if s.unicodeScalars.last == "\r" { s.unicodeScalars.removeLast() }
                lines.append(Line(indent: 0, text: s, number: n))
            }
        }

        mutating func document() throws -> SettingValue {
            // Normalise lines: indent, comment/blank removal.
            var out: [Line] = []
            for l in lines {
                var indent = 0
                var chars = Substring(l.text)
                while let c = chars.first, c == " " { indent += 1; chars.removeFirst() }
                if chars.first == "\t" { throw SettingsYAMLError(line: l.number, message: "tab indentation") }
                let body = Self.stripComment(String(chars)).trimmingCharacters(in: .whitespaces)
                if body.isEmpty || body == "---" { continue }
                out.append(Line(indent: indent, text: body, number: l.number))
            }
            lines = out
            pos = 0
            if lines.isEmpty { return .null }
            let v = try block(indent: lines[0].indent)
            if pos < lines.count { throw SettingsYAMLError(line: lines[pos].number, message: "unexpected content") }
            return v
        }

        /// Removes a trailing ` # comment` outside quotes.
        static func stripComment(_ s: String) -> String {
            var inS = false, inD = false
            var prevSpace = true
            var idx = s.startIndex
            while idx < s.endIndex {
                let c = s[idx]
                if inD {
                    if c == "\\" { idx = s.index(after: idx); if idx < s.endIndex { idx = s.index(after: idx) }; continue }
                    if c == "\"" { inD = false }
                } else if inS {
                    if c == "'" { inS = false }
                } else {
                    if c == "\"" && prevSpace { inD = true }
                    else if c == "'" && prevSpace { inS = true }
                    else if c == "#" && prevSpace { return String(s[..<idx]) }
                }
                prevSpace = (c == " " || c == "\t" || c == "[" || c == "{" || c == "," || c == ":" || c == "-") && !inD && !inS
                idx = s.index(after: idx)
            }
            return s
        }

        mutating func block(indent: Int) throws -> SettingValue {
            let first = lines[pos]
            if first.text == "-" || first.text.hasPrefix("- ") { return try sequence(indent: indent) }
            return try mapping(indent: indent)
        }

        mutating func mapping(indent: Int) throws -> SettingValue {
            var map: [String: SettingValue] = [:]
            while pos < lines.count {
                let l = lines[pos]
                if l.indent < indent { break }
                if l.indent > indent { throw SettingsYAMLError(line: l.number, message: "bad indentation") }
                if l.text == "-" || l.text.hasPrefix("- ") { break }
                guard let (key, rest) = try Self.splitKey(l.text, line: l.number) else {
                    throw SettingsYAMLError(line: l.number, message: "expected key: value")
                }
                pos += 1
                let value: SettingValue
                if rest.isEmpty {
                    if pos < lines.count, lines[pos].indent > indent {
                        value = try block(indent: lines[pos].indent)
                    } else if pos < lines.count, lines[pos].indent == indent,
                              lines[pos].text == "-" || lines[pos].text.hasPrefix("- ") {
                        value = try sequence(indent: indent)
                    } else {
                        value = .null
                    }
                } else {
                    value = try Self.inline(rest, line: l.number)
                }
                map[key] = value
            }
            return .map(map)
        }

        mutating func sequence(indent: Int) throws -> SettingValue {
            var items: [SettingValue] = []
            while pos < lines.count {
                let l = lines[pos]
                if l.indent != indent || !(l.text == "-" || l.text.hasPrefix("- ")) { break }
                let rest = l.text == "-" ? "" : String(l.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    pos += 1
                    if pos < lines.count, lines[pos].indent > indent {
                        items.append(try block(indent: lines[pos].indent))
                    } else {
                        items.append(.null)
                    }
                } else if try Self.splitKey(rest, line: l.number) != nil {
                    // `- key: value` opens a map whose keys sit two columns in.
                    let inner = indent + 2
                    lines[pos] = Line(indent: inner, text: rest, number: l.number)
                    items.append(try mapping(indent: inner))
                } else {
                    pos += 1
                    items.append(try Self.inline(rest, line: l.number))
                }
            }
            return .list(items)
        }

        /// `key: rest` -> (key, rest); nil when the line is not a pair.
        static func splitKey(_ s: String, line: Int) throws -> (String, String)? {
            if s.hasPrefix("\"") || s.hasPrefix("'") {
                var sc = Scanner2(Array(s.unicodeScalars), line: line)
                let k = try sc.quoted()
                sc.skipSpaces()
                guard sc.peek == ":" else { return nil }
                sc.advance()
                return (k, sc.remainder().trimmingCharacters(in: .whitespaces))
            }
            let u = Array(s.unicodeScalars)
            var i = 0
            while i < u.count {
                if u[i] == ":" && (i + 1 == u.count || u[i + 1] == " ") {
                    let key = String(String.UnicodeScalarView(u[..<i])).trimmingCharacters(in: .whitespaces)
                    if key.isEmpty || key.hasPrefix("[") || key.hasPrefix("{") { return nil }
                    let rest = String(String.UnicodeScalarView(u[(i + 1)...])).trimmingCharacters(in: .whitespaces)
                    return (key, rest)
                }
                i += 1
            }
            return nil
        }

        static func inline(_ s: String, line: Int) throws -> SettingValue {
            var sc = Scanner2(Array(s.unicodeScalars), line: line)
            let v = try sc.value(inFlow: false)
            sc.skipSpaces()
            if !sc.atEnd { throw SettingsYAMLError(line: line, message: "unexpected trailing content") }
            return v
        }
    }

    fileprivate struct Scanner2 {
        let u: [Unicode.Scalar]
        var i = 0
        let line: Int
        init(_ u: [Unicode.Scalar], line: Int) { self.u = u; self.line = line }

        var atEnd: Bool { i >= u.count }
        var peek: Unicode.Scalar? { i < u.count ? u[i] : nil }
        mutating func advance() { i += 1 }
        mutating func skipSpaces() { while let c = peek, c == " " || c == "\t" { i += 1 } }
        func remainder() -> String { String(String.UnicodeScalarView(u[min(i, u.count)...])) }
        func err(_ m: String) -> SettingsYAMLError { SettingsYAMLError(line: line, message: m) }

        mutating func value(inFlow: Bool) throws -> SettingValue {
            skipSpaces()
            guard let c = peek else { return .null }
            switch c {
            case "[": return try flowList()
            case "{": return try flowMap()
            case "\"", "'": return .string(try quoted())
            case "&", "*", "!", "|", ">":
                throw err("unsupported YAML feature")
            default: return Self.resolve(try plain(inFlow: inFlow))
            }
        }

        mutating func flowList() throws -> SettingValue {
            advance()
            var items: [SettingValue] = []
            while true {
                skipSpaces()
                guard let c = peek else { throw err("unclosed [") }
                if c == "]" { advance(); return .list(items) }
                items.append(try value(inFlow: true))
                skipSpaces()
                if peek == "," { advance() } else if peek != "]" { throw err("expected , or ]") }
            }
        }

        mutating func flowMap() throws -> SettingValue {
            advance()
            var map: [String: SettingValue] = [:]
            while true {
                skipSpaces()
                guard let c = peek else { throw err("unclosed {") }
                if c == "}" { advance(); return .map(map) }
                let key: String
                if c == "\"" || c == "'" { key = try quoted() } else { key = try plain(inFlow: true, isKey: true) }
                skipSpaces()
                guard peek == ":" else { throw err("expected : in map") }
                advance()
                let v = try value(inFlow: true)
                map[key] = v
                skipSpaces()
                if peek == "," { advance() } else if peek != "}" { throw err("expected , or }") }
            }
        }

        mutating func plain(inFlow: Bool, isKey: Bool = false) throws -> String {
            var out = String.UnicodeScalarView()
            while let c = peek {
                if inFlow, c == "," || c == "]" || c == "}" { break }
                if isKey, c == ":" { break }
                if inFlow, c == ":" , i + 1 < u.count, u[i + 1] == " " { break }
                out.append(c)
                advance()
            }
            return String(out).trimmingCharacters(in: .whitespaces)
        }

        mutating func quoted() throws -> String {
            guard let q = peek else { throw err("expected quote") }
            advance()
            var out = String.UnicodeScalarView()
            while true {
                guard let c = peek else { throw err("unterminated string") }
                advance()
                if q == "'" {
                    if c == "'" {
                        if peek == "'" { out.append("'"); advance(); continue }
                        return String(out)
                    }
                    out.append(c)
                } else {
                    if c == "\"" { return String(out) }
                    if c == "\\" {
                        guard let e = peek else { throw err("bad escape") }
                        advance()
                        switch e {
                        case "n": out.append("\n")
                        case "t": out.append("\t")
                        case "r": out.append("\r")
                        case "0": out.append("\0")
                        case "\"": out.append("\"")
                        case "\\": out.append("\\")
                        case "/": out.append("/")
                        case " ": out.append(" ")
                        case "u", "x", "U":
                            let n = e == "x" ? 2 : (e == "u" ? 4 : 8)
                            guard i + n <= u.count,
                                  let code = UInt32(String(String.UnicodeScalarView(u[i..<(i + n)])), radix: 16),
                                  let sc = Unicode.Scalar(code)
                            else { throw err("bad unicode escape") }
                            out.append(sc)
                            i += n
                        default: throw err("unknown escape")
                        }
                    } else {
                        out.append(c)
                    }
                }
            }
        }

        static func resolve(_ s: String) -> SettingValue {
            switch s {
            case "", "~", "null", "Null", "NULL": return .null
            case "true", "True", "TRUE": return .bool(true)
            case "false", "False", "FALSE": return .bool(false)
            default: break
            }
            if s.range(of: #"^[-+]?[0-9]+$"#, options: .regularExpression) != nil, let d = Double(s) { return .number(d) }
            if s.range(of: #"^[-+]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][-+]?[0-9]+)?$"#, options: .regularExpression) != nil,
               let d = Double(s) { return .number(d) }
            return .string(s)
        }
    }
}
