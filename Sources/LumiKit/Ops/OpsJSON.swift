import Foundation

// Ordered JSON with JavaScript semantics (canvas.go `jval`): key order is
// kept, a duplicate key keeps its first position and its last value
// (`JSON.parse`), numbers keep their literal for exact re-reads, and
// `stringify` formats numbers and strings like `JSON.stringify`. The same
// type carries op args, ctx meta and typed results (the Go planners'
// `any`), so everything a planner reads or returns is one model.

public final class JV: @unchecked Sendable, CustomStringConvertible {
    public enum Kind: Sendable { case null, bool, num, str, arr, obj }

    public var kind: Kind
    public var b: Bool = false
    public var n: Double = 0
    /// The number's literal as it appeared in the source (nil when built).
    public var lit: GS?
    public var s: GS = GS()
    public var arr: [JV] = []
    public var obj: [(k: GS, v: JV)] = []

    public init(kind: Kind) { self.kind = kind }

    public static var null: JV { JV(kind: .null) }
    public static func bool(_ b: Bool) -> JV { let v = JV(kind: .bool); v.b = b; return v }
    public static func num(_ n: Double) -> JV { let v = JV(kind: .num); v.n = n; return v }
    public static func int(_ n: Int) -> JV { num(Double(n)) }
    public static func str(_ s: GS) -> JV { let v = JV(kind: .str); v.s = s; return v }
    public static func str(_ s: String) -> JV { str(GS(s)) }
    public static func arr(_ a: [JV]) -> JV { let v = JV(kind: .arr); v.arr = a; return v }
    /// An object with the given pairs in order: `.obj(["a": x, "b": y])`.
    public static func obj(_ pairs: KeyValuePairs<GS, JV>) -> JV {
        let v = JV(kind: .obj)
        for (k, x) in pairs { v.set(k, x) }
        return v
    }
    /// An object from computed pairs, in order.
    public static func obj(pairs: [(GS, JV)]) -> JV {
        let v = JV(kind: .obj)
        for (k, x) in pairs { v.set(k, x) }
        return v
    }
    public static func emptyObj() -> JV { JV(kind: .obj) }
    /// A list of strings (`[]string`): an empty non-nil list is `[]`.
    public static func strs(_ a: [GS]) -> JV { arr(a.map { str($0) }) }

    public var isNull: Bool { kind == .null }
    public var isStr: Bool { kind == .str }
    public var isNum: Bool { kind == .num }
    public var isObj: Bool { kind == .obj }
    public var isArr: Bool { kind == .arr }
    public var isBool: Bool { kind == .bool }

    public func get(_ k: GS) -> JV? {
        guard kind == .obj else { return nil }
        for kv in obj where kv.k == k { return kv.v }
        return nil
    }
    public subscript(_ k: GS) -> JV? { self.get(k) }
    public func has(_ k: GS) -> Bool { get(k) != nil }

    /// Replace k in place or append it.
    public func set(_ k: GS, _ x: JV) {
        for i in obj.indices where obj[i].k == k {
            obj[i].v = x
            return
        }
        obj.append((k, x))
    }

    public func del(_ k: GS) {
        if let i = obj.firstIndex(where: { $0.k == k }) { obj.remove(at: i) }
    }

    public var keys: [GS] { obj.map(\.k) }

    public func clone() -> JV {
        let c = JV(kind: kind)
        c.b = b; c.n = n; c.lit = lit; c.s = s
        c.arr = arr.map { $0.clone() }
        c.obj = obj.map { ($0.k, $0.v.clone()) }
        return c
    }

    public func strOr(_ d: GS) -> GS { kind == .str ? s : d }

    public var description: String { JSONText.stringify(self, indent: "").str }

    /// Deep JSON equality (objects compare as maps, numbers as doubles),
    /// what the vector runners mean by "JSON-equal".
    public func jsonEqual(_ o: JV) -> Bool {
        if kind != o.kind { return false }
        switch kind {
        case .null: return true
        case .bool: return b == o.b
        case .num: return n == o.n
        case .str: return s == o.s
        case .arr:
            guard arr.count == o.arr.count else { return false }
            for i in arr.indices where !arr[i].jsonEqual(o.arr[i]) { return false }
            return true
        case .obj:
            guard obj.count == o.obj.count else { return false }
            for kv in obj {
                guard let x = o.get(kv.k), kv.v.jsonEqual(x) else { return false }
            }
            return true
        }
    }

    // MARK: Foundation bridging (network layer)

    /// Foundation JSON object (`JSONSerialization`-compatible).
    public var foundation: Any {
        switch kind {
        case .null: return NSNull()
        case .bool: return b
        case .num: return n == n.rounded() && Swift.abs(n) < 1e15 ? (Int(n) as Any) : (n as Any)
        case .str: return s.str
        case .arr: return arr.map(\.foundation)
        case .obj:
            var d: [String: Any] = [:]
            for kv in obj { d[kv.k.str] = kv.v.foundation }
            return d
        }
    }

    /// Parse JSON text (strict RFC 8259).
    public static func parse(_ text: String) throws -> JV { try JSONText.parse(GS(text)) }
    public static func parse(data: Data) throws -> JV { try JSONText.parse(GS(bytes: Array(data))) }
}

public struct JSONSyntaxError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }
}

public enum JSONText {
    public static func parse(_ s: GS) throws -> JV {
        var p = Parser(s: s.b, i: 0)
        p.ws()
        let v = try p.value(0)
        p.ws()
        if p.i != p.s.count { throw JSONSyntaxError(message: "unexpected data at \(p.i)") }
        return v
    }

    struct Parser {
        let s: [UInt8]
        var i: Int

        mutating func ws() {
            while i < s.count {
                switch s[i] {
                case 0x20, 0x09, 0x0A, 0x0D: i += 1
                default: return
                }
            }
        }

        func hasPrefix(_ lit: String) -> Bool {
            let u = Array(lit.utf8)
            guard i + u.count <= s.count else { return false }
            for k in 0..<u.count where s[i + k] != u[k] { return false }
            return true
        }

        mutating func value(_ depth: Int) throws -> JV {
            if depth > 256 { throw JSONSyntaxError(message: "too deep") }
            guard i < s.count else { throw JSONSyntaxError(message: "unexpected end") }
            let c = s[i]
            switch c {
            case ch("{"):
                i += 1
                let v = JV(kind: .obj)
                ws()
                if i < s.count && s[i] == ch("}") { i += 1; return v }
                while true {
                    ws()
                    guard i < s.count, s[i] == ch("\"") else { throw JSONSyntaxError(message: "expected key at \(i)") }
                    let k = try str()
                    ws()
                    guard i < s.count, s[i] == ch(":") else { throw JSONSyntaxError(message: "expected : at \(i)") }
                    i += 1
                    ws()
                    let x = try value(depth + 1)
                    v.set(k, x)
                    ws()
                    if i < s.count && s[i] == ch(",") { i += 1; continue }
                    if i < s.count && s[i] == ch("}") { i += 1; return v }
                    throw JSONSyntaxError(message: "expected , or } at \(i)")
                }
            case ch("["):
                i += 1
                let v = JV(kind: .arr)
                ws()
                if i < s.count && s[i] == ch("]") { i += 1; return v }
                while true {
                    ws()
                    v.arr.append(try value(depth + 1))
                    ws()
                    if i < s.count && s[i] == ch(",") { i += 1; continue }
                    if i < s.count && s[i] == ch("]") { i += 1; return v }
                    throw JSONSyntaxError(message: "expected , or ] at \(i)")
                }
            case ch("\""):
                return .str(try str())
            case ch("t") where hasPrefix("true"):
                i += 4
                return .bool(true)
            case ch("f") where hasPrefix("false"):
                i += 5
                return .bool(false)
            case ch("n") where hasPrefix("null"):
                i += 4
                return .null
            default:
                let m = scanNumber()
                if m == 0 { throw JSONSyntaxError(message: "unexpected byte at \(i)") }
                let lit = GS(bytes: Array(s[i..<(i + m)]))
                i += m
                let v = JV.num(Double(lit.str) ?? .infinity)
                v.lit = lit
                return v
            }
        }

        func scanNumber() -> Int {
            var k = i
            func digits() -> Int {
                let j = k
                while k < s.count && s[k] >= 0x30 && s[k] <= 0x39 { k += 1 }
                return k - j
            }
            if k < s.count && s[k] == ch("-") { k += 1 }
            if k < s.count && s[k] == ch("0") {
                k += 1
            } else if digits() == 0 {
                return 0
            }
            if k < s.count && s[k] == ch(".") {
                k += 1
                if digits() == 0 { return 0 }
            }
            if k < s.count && (s[k] == ch("e") || s[k] == ch("E")) {
                k += 1
                if k < s.count && (s[k] == ch("+") || s[k] == ch("-")) { k += 1 }
                if digits() == 0 { return 0 }
            }
            return k - i
        }

        mutating func str() throws -> GS {
            i += 1
            var out = GS()
            var pending: [UInt16] = []
            func flush() {
                if !pending.isEmpty {
                    out += GS(String(decoding: pending, as: UTF16.self))
                    pending.removeAll()
                }
            }
            while i < s.count {
                let c = s[i]
                if c == ch("\"") {
                    flush()
                    i += 1
                    return out
                }
                if c == ch("\\") {
                    guard i + 1 < s.count else { throw JSONSyntaxError(message: "bad escape") }
                    let e = s[i + 1]
                    i += 2
                    if e == ch("u") {
                        guard i + 4 <= s.count, let n = UInt16(String(decoding: s[i..<(i + 4)], as: UTF8.self), radix: 16) else {
                            throw JSONSyntaxError(message: "bad \\u escape")
                        }
                        pending.append(n)
                        i += 4
                        continue
                    }
                    flush()
                    switch e {
                    case ch("\""), ch("\\"), ch("/"): out.append(byte: e)
                    case ch("b"): out.append(byte: 0x08)
                    case ch("f"): out.append(byte: 0x0C)
                    case ch("n"): out.append(byte: 0x0A)
                    case ch("r"): out.append(byte: 0x0D)
                    case ch("t"): out.append(byte: 0x09)
                    default: throw JSONSyntaxError(message: "bad escape")
                    }
                    continue
                }
                if c < 0x20 { throw JSONSyntaxError(message: "control character in string") }
                flush()
                let (r, w) = GoStr.decodeRune(GS(bytes: Array(s[i..<Swift.min(s.count, i + 4)])), 0)
                out.append(rune: r)
                i += w
            }
            throw JSONSyntaxError(message: "unterminated string")
        }
    }

    /// `JSON.stringify` for a string (canvas.go `jsQuote`).
    public static func jsQuote(_ s: GS) -> GS {
        var out = GS()
        out.append(byte: ch("\""))
        for x in GoStr.runes(s) {
            switch x.r {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            default:
                if x.r < 0x20 {
                    let h = String(x.r, radix: 16)
                    out += GS("\\u" + String(repeating: "0", count: 4 - h.count) + h)
                } else {
                    out.append(rune: x.r)
                }
            }
        }
        out.append(byte: ch("\""))
        return out
    }

    /// Go `json.Marshal` of a string (HTML-safe escaping of `<`, `>`, `&`
    /// and U+2028/U+2029, invalid UTF-8 as U+FFFD).
    public static func goQuote(_ s: GS) -> GS {
        var out = GS()
        out.append(byte: ch("\""))
        let hex = Array("0123456789abcdef".utf8)
        for x in GoStr.runes(s) {
            let r = x.r
            if r < 0x80 {
                let c = UInt8(r)
                if c >= 0x20 && c != ch("\"") && c != ch("\\") && c != ch("<") && c != ch(">") && c != ch("&") {
                    out.append(byte: c)
                    continue
                }
                switch c {
                case ch("\""): out += "\\\""
                case ch("\\"): out += "\\\\"
                case 0x08: out += "\\b"
                case 0x0C: out += "\\f"
                case 0x0A: out += "\\n"
                case 0x0D: out += "\\r"
                case 0x09: out += "\\t"
                default:
                    out += "\\u00"
                    out.append(byte: hex[Int(c >> 4)])
                    out.append(byte: hex[Int(c & 0xF)])
                }
                continue
            }
            if r == GoStr.runeError && x.w == 1 { out += "\\ufffd"; continue }
            if r == 0x2028 || r == 0x2029 {
                out += "\\u202"
                out.append(byte: hex[Int(r & 0xF)])
                continue
            }
            out.append(rune: r)
        }
        out.append(byte: ch("\""))
        return out
    }

    /// `JSON.stringify(v)` (indent "") or `JSON.stringify(v, null, indent)`.
    public static func stringify(_ v: JV, indent: GS) -> GS {
        var out = GS()
        write(&out, v, indent, GS())
        return out
    }

    static func write(_ out: inout GS, _ v: JV, _ indent: GS, _ cur: GS) {
        switch v.kind {
        case .null: out += "null"
        case .bool: out += v.b ? "true" : "false"
        case .num: out += jsNumber(v.n)
        case .str: out += jsQuote(v.s)
        case .arr:
            if v.arr.isEmpty { out += "[]"; return }
            out.append(byte: ch("["))
            let inner = cur + indent
            for (i, x) in v.arr.enumerated() {
                if i > 0 { out.append(byte: ch(",")) }
                if !indent.isEmpty { out += "\n" + inner }
                write(&out, x, indent, inner)
            }
            if !indent.isEmpty { out += "\n" + cur }
            out.append(byte: ch("]"))
        case .obj:
            if v.obj.isEmpty { out += "{}"; return }
            out.append(byte: ch("{"))
            let inner = cur + indent
            for (i, kv) in v.obj.enumerated() {
                if i > 0 { out.append(byte: ch(",")) }
                if !indent.isEmpty { out += "\n" + inner }
                out += jsQuote(kv.k)
                out.append(byte: ch(":"))
                if !indent.isEmpty { out.append(byte: ch(" ")) }
                write(&out, kv.v, indent, inner)
            }
            if !indent.isEmpty { out += "\n" + cur }
            out.append(byte: ch("}"))
        }
    }

    /// Go `json.Marshal` (compact) of a value: object keys sorted (Go
    /// maps), HTML-safe strings, numbers as Go formats float64.
    public static func goMarshal(_ v: JV) -> GS {
        var out = GS()
        goWrite(&out, v)
        return out
    }

    static func goWrite(_ out: inout GS, _ v: JV) {
        switch v.kind {
        case .null: out += "null"
        case .bool: out += v.b ? "true" : "false"
        case .num: out += goFloat(v.n)
        case .str: out += goQuote(v.s)
        case .arr:
            out.append(byte: ch("["))
            for (i, x) in v.arr.enumerated() {
                if i > 0 { out.append(byte: ch(",")) }
                goWrite(&out, x)
            }
            out.append(byte: ch("]"))
        case .obj:
            out.append(byte: ch("{"))
            for (i, kv) in v.obj.sorted(by: { $0.k < $1.k }).enumerated() {
                if i > 0 { out.append(byte: ch(",")) }
                out += goQuote(kv.k)
                out.append(byte: ch(":"))
                goWrite(&out, kv.v)
            }
            out.append(byte: ch("}"))
        }
    }

    /// encoding/json float64 format ('f' unless the exponent is < -6 or ≥ 21).
    static func goFloat(_ f: Double) -> GS {
        let a = Swift.abs(f)
        if a != 0 && (a < 1e-6 || a >= 1e21) {
            // 'e' format, with e-07 cleaned to e-7 (encoding/json).
            var e = GoStr.formatFloatE(f).str
            if let r = e.range(of: "e-0") { e.replaceSubrange(r, with: "e-") }
            if let r = e.range(of: "e+0") { e.replaceSubrange(r, with: "e+") }
            return GS(e)
        }
        return GoStr.formatFloatF(f)
    }
}
