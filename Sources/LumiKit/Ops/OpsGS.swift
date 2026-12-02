import Foundation

// lumi-ops/1 planners (docs/SPEC-OPS.md), the Swift port of the Go
// reference planners in lumi-spec `go/ops`.
//
// Representation. The Go planners work on Go strings (immutable UTF-8
// byte sequences) and byte offsets, and convert to UTF-16 only at the
// wire boundary (`toWire`). The port keeps that exactly: `GS` is a Go
// string (UTF-8 bytes, bytewise ordering, byte indexing and slicing),
// and `GoStr` mirrors the parts of Go's `strings` package the planners
// use. This keeps every offset computation 1:1 with the reference, so
// non-BMP text, CRLF and multi-byte runes behave identically; Swift
// `String` (grapheme clusters, "\r\n" as one Character) never enters the
// planning logic.

/// A Go string: UTF-8 bytes with Go semantics (byte length, byte
/// indexing, bytewise comparison).
public struct GS: Hashable, Comparable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible, CustomDebugStringConvertible {
    public var b: [UInt8]

    @inlinable public init() { b = [] }
    @inlinable public init(_ s: String) { b = Array(s.utf8) }
    @inlinable public init(bytes: [UInt8]) { b = bytes }
    @inlinable public init<S: Sequence>(seq: S) where S.Element == UInt8 { b = Array(seq) }
    public init(stringLiteral value: String) { b = Array(value.utf8) }

    /// Swift String (invalid UTF-8 is replaced, which planners never produce).
    @inlinable public var str: String { String(decoding: b, as: UTF8.self) }
    public var description: String { str }
    public var debugDescription: String { str.debugDescription }

    @inlinable public var count: Int { b.count }
    @inlinable public var isEmpty: Bool { b.isEmpty }
    @inlinable public subscript(i: Int) -> UInt8 { b[i] }
    /// `s[from:to]`
    @inlinable public subscript(r: Range<Int>) -> GS { GS(bytes: Array(b[r])) }
    /// `s[from:to]` in Go spelling.
    @inlinable public func s(_ from: Int, _ to: Int) -> GS { GS(bytes: Array(b[from..<to])) }
    /// `s[from:]`
    @inlinable public func from(_ i: Int) -> GS { GS(bytes: Array(b[i...])) }
    /// `s[:to]`
    @inlinable public func upTo(_ i: Int) -> GS { GS(bytes: Array(b[..<i])) }

    @inlinable public static func + (l: GS, r: GS) -> GS { GS(bytes: l.b + r.b) }
    @inlinable public static func += (l: inout GS, r: GS) { l.b += r.b }
    /// Append one byte (Go `sb.WriteByte`).
    @inlinable public mutating func append(byte c: UInt8) { b.append(c) }
    /// Append a rune as UTF-8 (Go `sb.WriteRune`).
    public mutating func append(rune r: UInt32) { b += GoStr.encodeRune(r) }

    /// Bytewise ordering, like Go's `<` on strings and `sort.Strings`.
    public static func < (l: GS, r: GS) -> Bool {
        let n = Swift.min(l.b.count, r.b.count)
        var i = 0
        while i < n {
            if l.b[i] != r.b[i] { return l.b[i] < r.b[i] }
            i += 1
        }
        return l.b.count < r.b.count
    }
}

/// ASCII byte literal helper: `ch("\n")`.
func ch(_ c: Unicode.Scalar) -> UInt8 { UInt8(c.value) }

/// Mirrors of Go's `strings`, `strconv`, `unicode` and `unicode/utf8`
/// functions used by the planners, with Go semantics.
public enum GoStr {
    public static let runeError: UInt32 = 0xFFFD

    // MARK: utf8

    /// `utf8.DecodeRuneInString(s[i:])`: (rune, width); invalid → (RuneError, 1).
    public static func decodeRune(_ s: GS, _ i: Int) -> (UInt32, Int) {
        let b = s.b
        let n = b.count
        guard i < n else { return (runeError, 0) }
        let c0 = b[i]
        if c0 < 0x80 { return (UInt32(c0), 1) }
        func cont(_ k: Int) -> UInt8? {
            guard k < n, b[k] & 0xC0 == 0x80 else { return nil }
            return b[k]
        }
        if c0 >= 0xC2 && c0 <= 0xDF {
            guard let c1 = cont(i + 1) else { return (runeError, 1) }
            return (UInt32(c0 & 0x1F) << 6 | UInt32(c1 & 0x3F), 2)
        }
        if c0 >= 0xE0 && c0 <= 0xEF {
            guard i + 1 < n else { return (runeError, 1) }
            let c1 = b[i + 1]
            let lo: UInt8 = c0 == 0xE0 ? 0xA0 : 0x80
            let hi: UInt8 = c0 == 0xED ? 0x9F : 0xBF
            guard c1 >= lo && c1 <= hi, let c2 = cont(i + 2) else { return (runeError, 1) }
            return (UInt32(c0 & 0x0F) << 12 | UInt32(c1 & 0x3F) << 6 | UInt32(c2 & 0x3F), 3)
        }
        if c0 >= 0xF0 && c0 <= 0xF4 {
            guard i + 1 < n else { return (runeError, 1) }
            let c1 = b[i + 1]
            let lo: UInt8 = c0 == 0xF0 ? 0x90 : 0x80
            let hi: UInt8 = c0 == 0xF4 ? 0x8F : 0xBF
            guard c1 >= lo && c1 <= hi, let c2 = cont(i + 2), let c3 = cont(i + 3) else { return (runeError, 1) }
            return (UInt32(c0 & 0x07) << 18 | UInt32(c1 & 0x3F) << 12 | UInt32(c2 & 0x3F) << 6 | UInt32(c3 & 0x3F), 4)
        }
        return (runeError, 1)
    }

    /// Last rune of s (`utf8.DecodeLastRuneInString`).
    public static func decodeLastRune(_ s: GS) -> (UInt32, Int) {
        let n = s.count
        guard n > 0 else { return (runeError, 0) }
        var start = n - 1
        let lim = Swift.max(0, n - 4)
        while start > lim && !runeStart(s.b[start]) { start -= 1 }
        let (r, w) = decodeRune(s, start)
        if start + w != n { return (runeError, 1) }
        return (r, w)
    }

    /// `utf8.RuneStart`
    @inlinable public static func runeStart(_ c: UInt8) -> Bool { c & 0xC0 != 0x80 }

    public static func encodeRune(_ r: UInt32) -> [UInt8] {
        var r = r
        if r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) { r = runeError }
        switch r {
        case 0..<0x80: return [UInt8(r)]
        case 0x80..<0x800: return [UInt8(0xC0 | (r >> 6)), UInt8(0x80 | (r & 0x3F))]
        case 0x800..<0x10000:
            return [UInt8(0xE0 | (r >> 12)), UInt8(0x80 | ((r >> 6) & 0x3F)), UInt8(0x80 | (r & 0x3F))]
        default:
            return [UInt8(0xF0 | (r >> 18)), UInt8(0x80 | ((r >> 12) & 0x3F)),
                    UInt8(0x80 | ((r >> 6) & 0x3F)), UInt8(0x80 | (r & 0x3F))]
        }
    }

    /// `for i, r := range s` as an array of (byte offset, rune, width).
    public static func runes(_ s: GS) -> [(i: Int, r: UInt32, w: Int)] {
        var out: [(i: Int, r: UInt32, w: Int)] = []
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            let (r, w) = decodeRune(s, i)
            out.append((i, r, w))
            i += w
        }
        return out
    }

    /// `utf8.RuneCountInString`
    public static func runeCount(_ s: GS) -> Int {
        var n = 0
        for c in s.b where runeStart(c) { n += 1 }
        return n
    }

    // MARK: unicode

    /// `unicode.IsSpace`
    public static func isSpace(_ r: UInt32) -> Bool {
        switch r {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        case 0x2000...0x200A:
            return true
        default:
            return false
        }
    }

    public static func isLetter(_ r: UInt32) -> Bool {
        if r < 0x80 { return (r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A) }
        guard let u = Unicode.Scalar(r) else { return false }
        switch u.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// `unicode.IsDigit` (Nd)
    public static func isDigit(_ r: UInt32) -> Bool {
        if r < 0x80 { return r >= 0x30 && r <= 0x39 }
        guard let u = Unicode.Scalar(r) else { return false }
        return u.properties.generalCategory == .decimalNumber
    }

    /// `unicode.IsNumber` (N)
    public static func isNumber(_ r: UInt32) -> Bool {
        if r < 0x80 { return r >= 0x30 && r <= 0x39 }
        guard let u = Unicode.Scalar(r) else { return false }
        switch u.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// `unicode.ToLower` (simple mapping).
    public static func toLowerRune(_ r: UInt32) -> UInt32 {
        if r < 0x80 { return (r >= 0x41 && r <= 0x5A) ? r + 32 : r }
        guard let u = Unicode.Scalar(r) else { return r }
        let m = u.properties.lowercaseMapping.unicodeScalars
        return m.count == 1 ? m.first!.value : (m.first?.value ?? r)
    }

    public static func toUpperRune(_ r: UInt32) -> UInt32 {
        if r < 0x80 { return (r >= 0x61 && r <= 0x7A) ? r - 32 : r }
        guard let u = Unicode.Scalar(r) else { return r }
        let m = u.properties.uppercaseMapping.unicodeScalars
        return m.count == 1 ? m.first!.value : r
    }

    // MARK: strings

    public static func toLower(_ s: GS) -> GS {
        var out = GS()
        out.b.reserveCapacity(s.count)
        for x in runes(s) {
            if x.r == runeError && x.w == 1 { out.b.append(s.b[x.i]); continue }
            out.append(rune: toLowerRune(x.r))
        }
        return out
    }

    public static func toUpper(_ s: GS) -> GS {
        var out = GS()
        for x in runes(s) {
            if x.r == runeError && x.w == 1 { out.b.append(s.b[x.i]); continue }
            out.append(rune: toUpperRune(x.r))
        }
        return out
    }

    public static func hasPrefix(_ s: GS, _ p: GS) -> Bool {
        guard p.count <= s.count else { return false }
        var i = 0
        while i < p.count { if s.b[i] != p.b[i] { return false }; i += 1 }
        return true
    }

    public static func hasSuffix(_ s: GS, _ p: GS) -> Bool {
        guard p.count <= s.count else { return false }
        let o = s.count - p.count
        var i = 0
        while i < p.count { if s.b[o + i] != p.b[i] { return false }; i += 1 }
        return true
    }

    /// `strings.Index`: byte offset of the first `sub`, or -1.
    public static func index(_ s: GS, _ sub: GS) -> Int {
        let n = sub.count
        if n == 0 { return 0 }
        if n > s.count { return -1 }
        let first = sub.b[0]
        var i = 0
        let last = s.count - n
        while i <= last {
            if s.b[i] == first {
                var k = 1
                while k < n && s.b[i + k] == sub.b[k] { k += 1 }
                if k == n { return i }
            }
            i += 1
        }
        return -1
    }

    /// `strings.LastIndex`
    public static func lastIndex(_ s: GS, _ sub: GS) -> Int {
        let n = sub.count
        if n == 0 { return s.count }
        if n > s.count { return -1 }
        var i = s.count - n
        while i >= 0 {
            var k = 0
            while k < n && s.b[i + k] == sub.b[k] { k += 1 }
            if k == n { return i }
            i -= 1
        }
        return -1
    }

    /// `strings.IndexByte`
    public static func indexByte(_ s: GS, _ c: UInt8) -> Int {
        s.b.firstIndex(of: c) ?? -1
    }

    /// `strings.LastIndexByte`
    public static func lastIndexByte(_ s: GS, _ c: UInt8) -> Int {
        s.b.lastIndex(of: c) ?? -1
    }

    /// `strings.IndexByte(s[from:], c)` mapped back to s (−1 when absent).
    public static func indexByte(_ s: GS, _ c: UInt8, from: Int) -> Int {
        var i = from
        while i < s.count { if s.b[i] == c { return i }; i += 1 }
        return -1
    }

    /// `strings.LastIndexByte(s[:to], c)`
    public static func lastIndexByte(_ s: GS, _ c: UInt8, before to: Int) -> Int {
        var i = to - 1
        while i >= 0 { if s.b[i] == c { return i }; i -= 1 }
        return -1
    }

    public static func contains(_ s: GS, _ sub: GS) -> Bool { index(s, sub) >= 0 }

    /// `strings.ContainsAny`
    public static func containsAny(_ s: GS, _ chars: GS) -> Bool {
        let set = Set(runes(chars).map(\.r))
        return runes(s).contains { set.contains($0.r) }
    }

    /// `strings.IndexAny`
    public static func indexAny(_ s: GS, _ chars: GS) -> Int {
        let set = Set(runes(chars).map(\.r))
        for x in runes(s) where set.contains(x.r) { return x.i }
        return -1
    }

    /// `strings.Count` (non-overlapping).
    public static func count(_ s: GS, _ sub: GS) -> Int {
        if sub.isEmpty { return runeCount(s) + 1 }
        var n = 0
        var i = 0
        while i <= s.count - sub.count {
            let j = index(s.from(i), sub)
            if j < 0 { break }
            n += 1
            i += j + sub.count
        }
        return n
    }

    /// `strings.TrimSpace`
    public static func trimSpace(_ s: GS) -> GS {
        trimFunc(s, isSpace)
    }

    public static func trimLeftFunc(_ s: GS, _ f: (UInt32) -> Bool) -> GS {
        var i = 0
        while i < s.count {
            let (r, w) = decodeRune(s, i)
            if !f(r) { break }
            i += w
        }
        return s.from(i)
    }

    public static func trimRightFunc(_ s: GS, _ f: (UInt32) -> Bool) -> GS {
        var end = s.count
        while end > 0 {
            let (r, w) = decodeLastRune(s.upTo(end))
            if !f(r) { break }
            end -= w
        }
        return s.upTo(end)
    }

    public static func trimFunc(_ s: GS, _ f: (UInt32) -> Bool) -> GS {
        trimRightFunc(trimLeftFunc(s, f), f)
    }

    private static func cutset(_ c: GS) -> Set<UInt32> { Set(runes(c).map(\.r)) }

    /// `strings.TrimLeft(s, cutset)`
    public static func trimLeft(_ s: GS, _ cs: GS) -> GS {
        let set = cutset(cs)
        return trimLeftFunc(s) { set.contains($0) }
    }

    /// `strings.TrimRight(s, cutset)`
    public static func trimRight(_ s: GS, _ cs: GS) -> GS {
        let set = cutset(cs)
        return trimRightFunc(s) { set.contains($0) }
    }

    /// `strings.Trim(s, cutset)`
    public static func trim(_ s: GS, _ cs: GS) -> GS {
        let set = cutset(cs)
        return trimFunc(s) { set.contains($0) }
    }

    public static func trimPrefix(_ s: GS, _ p: GS) -> GS { hasPrefix(s, p) ? s.from(p.count) : s }
    public static func trimSuffix(_ s: GS, _ p: GS) -> GS { hasSuffix(s, p) ? s.upTo(s.count - p.count) : s }

    /// `strings.Split` (sep non-empty).
    public static func split(_ s: GS, _ sep: GS) -> [GS] { splitN(s, sep, -1) }

    /// `strings.SplitN`
    public static func splitN(_ s: GS, _ sep: GS, _ n: Int) -> [GS] {
        if n == 0 { return [] }
        if sep.isEmpty {
            var out = runes(s).map { s.s($0.i, $0.i + $0.w) }
            if n > 0 && out.count > n {
                let rest = out[(n - 1)...].reduce(GS(), +)
                out = Array(out[..<(n - 1)]) + [rest]
            }
            return out
        }
        var out: [GS] = []
        var rest = s
        while n < 0 || out.count < n - 1 {
            let i = index(rest, sep)
            if i < 0 { break }
            out.append(rest.upTo(i))
            rest = rest.from(i + sep.count)
        }
        out.append(rest)
        return out
    }

    /// `strings.Cut`
    public static func cut(_ s: GS, _ sep: GS) -> (GS, GS, Bool) {
        let i = index(s, sep)
        if i >= 0 { return (s.upTo(i), s.from(i + sep.count), true) }
        return (s, GS(), false)
    }

    public static func join(_ parts: [GS], _ sep: GS) -> GS {
        var out = GS()
        for (i, p) in parts.enumerated() {
            if i > 0 { out += sep }
            out += p
        }
        return out
    }

    public static func repeatStr(_ s: GS, _ n: Int) -> GS {
        var out = GS()
        if n <= 0 { return out }
        for _ in 0..<n { out += s }
        return out
    }

    /// `strings.ReplaceAll` (old non-empty).
    public static func replaceAll(_ s: GS, _ old: GS, _ new: GS) -> GS { replace(s, old, new, -1) }

    /// `strings.Replace(s, old, new, n)` (old non-empty).
    public static func replace(_ s: GS, _ old: GS, _ new: GS, _ n: Int) -> GS {
        if old.isEmpty || n == 0 { return s }
        var out = GS()
        var rest = s
        var done = 0
        while n < 0 || done < n {
            let i = index(rest, old)
            if i < 0 { break }
            out += rest.upTo(i)
            out += new
            rest = rest.from(i + old.count)
            done += 1
        }
        out += rest
        return out
    }

    /// `strings.NewReplacer(pairs...).Replace(s)` for the generic
    /// algorithm: at each position the first matching old string in
    /// argument order wins (Go's generic replacer picks the
    /// lexicographically-earliest... in practice planners only pass
    /// non-overlapping olds or CRLF-first lists, where both agree).
    public static func replacer(_ pairs: [(GS, GS)], _ s: GS) -> GS {
        var out = GS()
        var i = 0
        outer: while i < s.count {
            for (old, new) in pairs where !old.isEmpty && i + old.count <= s.count {
                var k = 0
                while k < old.count && s.b[i + k] == old.b[k] { k += 1 }
                if k == old.count {
                    out += new
                    i += old.count
                    continue outer
                }
            }
            out.b.append(s.b[i])
            i += 1
        }
        return out
    }

    /// `strings.Fields`
    public static func fields(_ s: GS) -> [GS] {
        var out: [GS] = []
        var start = -1
        for x in runes(s) {
            if isSpace(x.r) {
                if start >= 0 { out.append(s.s(start, x.i)); start = -1 }
            } else if start < 0 {
                start = x.i
            }
        }
        if start >= 0 { out.append(s.from(start)) }
        return out
    }

    /// `strings.EqualFold` (simple folding).
    public static func equalFold(_ a: GS, _ b: GS) -> Bool { toLower(a) == toLower(b) }

    // MARK: strconv

    public static func itoa(_ n: Int) -> GS { GS(String(n)) }

    /// `strconv.Atoi` (decimal, optional sign).
    public static func atoi(_ s: GS) -> Int? {
        let str = s.str
        guard !str.isEmpty else { return nil }
        var body = Substring(str)
        if body.first == "+" || body.first == "-" { body = body.dropFirst() }
        guard !body.isEmpty, body.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(str)
    }

    /// `strconv.ParseFloat(s, 64)` for the decimal forms the planners
    /// pass (no hex floats, no underscores). Out-of-range values yield ±Inf
    /// with ok=false like Go's range error.
    public static func parseFloat(_ s: GS) -> Double? {
        let str = s.str
        guard !str.isEmpty else { return nil }
        let lower = str.lowercased()
        let body = lower.hasPrefix("+") || lower.hasPrefix("-") ? String(lower.dropFirst()) : lower
        if body == "inf" || body == "infinity" { return lower.hasPrefix("-") ? -.infinity : .infinity }
        if body == "nan" { return .nan }
        // Only digits, one dot, exponent.
        var sawDigit = false
        var idx = body.startIndex
        while idx < body.endIndex, body[idx].isASCII, body[idx].isNumber { sawDigit = true; idx = body.index(after: idx) }
        if idx < body.endIndex, body[idx] == "." {
            idx = body.index(after: idx)
            while idx < body.endIndex, body[idx].isASCII, body[idx].isNumber { sawDigit = true; idx = body.index(after: idx) }
        }
        guard sawDigit else { return nil }
        if idx < body.endIndex, body[idx] == "e" {
            idx = body.index(after: idx)
            if idx < body.endIndex, body[idx] == "+" || body[idx] == "-" { idx = body.index(after: idx) }
            var expDigit = false
            while idx < body.endIndex, body[idx].isASCII, body[idx].isNumber { expDigit = true; idx = body.index(after: idx) }
            guard expDigit else { return nil }
        }
        guard idx == body.endIndex else { return nil }
        return Double(str)
    }

    /// Shortest round-trip decimal digits of a finite, non-zero |f|:
    /// (digits without leading/trailing zeros, decimal exponent `e` such
    /// that f = 0.d1d2… × 10^(e+1)), i.e. scientific `d.ddd × 10^e`.
    static func shortest(_ f: Double) -> (digits: String, exp: Int) {
        // Swift's description is the shortest round-trip representation.
        var d = "\(Swift.abs(f))"
        var exp = 0
        if let e = d.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exp = Int(d[d.index(after: e)...])!
            d = String(d[..<e])
        }
        let parts = d.split(separator: ".", omittingEmptySubsequences: false)
        let intPart = String(parts[0])
        let frac = parts.count > 1 ? String(parts[1]) : ""
        var all = intPart + frac
        var pointPos = intPart.count + exp // digits before the decimal point
        // strip leading zeros
        while all.first == "0" { all.removeFirst(); pointPos -= 1 }
        while all.last == "0" { all.removeLast() }
        if all.isEmpty { return ("0", 0) }
        return (all, pointPos - 1)
    }

    /// `strconv.FormatFloat(f, 'f', -1, 64)`
    public static func formatFloatF(_ f: Double) -> GS {
        if f.isNaN { return "NaN" }
        if f.isInfinite { return f < 0 ? "-Inf" : "+Inf" }
        if f == 0 { return f.sign == .minus ? "-0" : "0" }
        let (digits, e) = shortest(f)
        let neg = f < 0
        var out: String
        let n = e + 1 // digits before the point
        if n <= 0 {
            out = "0." + String(repeating: "0", count: -n) + digits
        } else if n >= digits.count {
            out = digits + String(repeating: "0", count: n - digits.count)
        } else {
            let i = digits.index(digits.startIndex, offsetBy: n)
            out = String(digits[..<i]) + "." + String(digits[i...])
        }
        return GS((neg ? "-" : "") + out)
    }

    /// `strconv.FormatFloat(f, 'e', -1, 64)`: d.ddde±XX
    public static func formatFloatE(_ f: Double) -> GS {
        if f.isNaN { return "NaN" }
        if f.isInfinite { return f < 0 ? "-Inf" : "+Inf" }
        if f == 0 { return f.sign == .minus ? "-0e+00" : "0e+00" }
        let (digits, e) = shortest(f)
        var m = String(digits.first!)
        if digits.count > 1 { m += "." + digits.dropFirst() }
        let ae = Swift.abs(e)
        let es = ae < 10 ? "0\(ae)" : "\(ae)"
        return GS((f < 0 ? "-" : "") + m + "e" + (e < 0 ? "-" : "+") + es)
    }

    /// `fmt.Sprintf("%08x", v)`
    public static func hex8(_ v: UInt32) -> GS {
        let h = String(v, radix: 16)
        return GS(String(repeating: "0", count: Swift.max(0, 8 - h.count)) + h)
    }
}

/// `jsNumber` (meta.go): a float64 formatted like JavaScript's
/// Number#toString / JSON.stringify.
func jsNumber(_ f: Double) -> GS {
    if f.isNaN || f.isInfinite { return "null" }
    if f == 0 { return "0" }
    if f == f.rounded(.towardZero) && Swift.abs(f) < 1e21 {
        return GoStr.formatFloatF(f)
    }
    let neg = f < 0
    let (digitsS, e) = GoStr.shortest(f)
    let digits = GS(digitsS)
    let k = digits.count
    let n = e + 1
    var out: GS
    if k <= n && n <= 21 {
        out = digits + GoStr.repeatStr("0", n - k)
    } else if 0 < n && n <= 21 {
        out = digits.upTo(n) + "." + digits.from(n)
    } else if -6 < n && n <= 0 {
        out = "0." + GoStr.repeatStr("0", -n) + digits
    } else {
        let sign: GS = n - 1 < 0 ? "-" : "+"
        var m = digits.upTo(1)
        if k > 1 { m += "." + digits.from(1) }
        out = m + "e" + sign + GoStr.itoa(Swift.abs(n - 1))
    }
    if neg { out = "-" + out }
    return out
}

// MARK: - Regular expressions (Go RE2 syntax subset → ICU)

/// A compiled regular expression with Go `regexp` semantics over a `GS`,
/// returning byte offsets. Patterns are written in Go syntax; the
/// translation makes ICU match like RE2 for the constructs the planners
/// use: `\d` → `[0-9]`, `\s`/`\S` → Go's ASCII space set, `.` never
/// matches `\n` only (unix line separators), and a non-multiline `$` is
/// end of text (`\z`), not "before a final newline".
public final class GoRegexp: @unchecked Sendable {
    let re: NSRegularExpression
    public let pattern: String

    public init(_ pattern: String) {
        self.pattern = pattern
        let translated = GoRegexp.translate(pattern)
        // swiftlint:disable:next force_try
        re = try! NSRegularExpression(pattern: translated, options: [.useUnixLineSeparators])
    }

    static func translate(_ p: String) -> String {
        let multiline = p.hasPrefix("(?m)")
        var out = ""
        var inClass = false
        var it = Array(p.unicodeScalars)
        var i = 0
        let space = "\\t\\n\\f\\r "
        while i < it.count {
            let c = it[i]
            if c == "\\" && i + 1 < it.count {
                let n = it[i + 1]
                switch n {
                case "d": out += inClass ? "0-9" : "[0-9]"
                case "D": out += "[^0-9]"
                case "s": out += inClass ? space : "[\(space)]"
                case "S": out += "[^\(space)]"
                default: out += "\\" + String(n)
                }
                i += 2
                continue
            }
            if inClass {
                if c == "]" { inClass = false }
                out.unicodeScalars.append(c)
            } else if c == "[" {
                inClass = true
                out.unicodeScalars.append(c)
                // a leading ']' or '^]' is literal
                if i + 1 < it.count, it[i + 1] == "^" { out += "^"; i += 1 }
                if i + 1 < it.count, it[i + 1] == "]" { out += "\\]"; i += 1 }
            } else if c == "$" && !multiline {
                out += "\\z"
            } else {
                out.unicodeScalars.append(c)
            }
            i += 1
        }
        it.removeAll()
        return out
    }

    /// Byte offsets of each UTF-16 offset of `s` (length utf16Count + 1).
    private static func u16ToByte(_ s: GS) -> [Int] {
        var map: [Int] = []
        map.reserveCapacity(s.count + 1)
        var i = 0
        while i < s.count {
            let (r, w) = GoStr.decodeRune(s, i)
            map.append(i)
            if r >= 0x10000 && w == 4 { map.append(i) }
            i += w
        }
        map.append(s.count)
        return map
    }

    private func groups(_ m: NSTextCheckingResult, _ map: [Int]) -> [Int] {
        var out: [Int] = []
        for g in 0..<m.numberOfRanges {
            let r = m.range(at: g)
            if r.location == NSNotFound {
                out += [-1, -1]
            } else {
                out += [map[r.location], map[r.location + r.length]]
            }
        }
        return out
    }

    /// `FindStringSubmatchIndex`: [start0, end0, start1, end1, …] or nil.
    public func findIndex(_ s: GS) -> [Int]? {
        let str = s.str
        let ns = str as NSString
        guard let m = re.firstMatch(in: str, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return groups(m, GoRegexp.u16ToByte(s))
    }

    /// `FindAllStringSubmatchIndex(s, -1)`
    public func findAllIndex(_ s: GS) -> [[Int]] {
        let str = s.str
        let ns = str as NSString
        let ms = re.matches(in: str, options: [], range: NSRange(location: 0, length: ns.length))
        guard !ms.isEmpty else { return [] }
        let map = GoRegexp.u16ToByte(s)
        return ms.map { groups($0, map) }
    }

    /// `FindStringSubmatch`: the group texts ("" for unmatched groups) or nil.
    public func find(_ s: GS) -> [GS]? {
        guard let ix = findIndex(s) else { return nil }
        return stride(from: 0, to: ix.count, by: 2).map { ix[$0] < 0 ? GS() : s.s(ix[$0], ix[$0 + 1]) }
    }

    /// `FindAllStringSubmatch(s, -1)`
    public func findAll(_ s: GS) -> [[GS]] {
        findAllIndex(s).map { ix in
            stride(from: 0, to: ix.count, by: 2).map { ix[$0] < 0 ? GS() : s.s(ix[$0], ix[$0 + 1]) }
        }
    }

    /// `MatchString`
    public func matches(_ s: GS) -> Bool {
        let str = s.str
        return re.firstMatch(in: str, options: [], range: NSRange(location: 0, length: (str as NSString).length)) != nil
    }

    /// `QuoteMeta`
    public static func quoteMeta(_ s: String) -> String {
        NSRegularExpression.escapedPattern(for: s)
    }
}
