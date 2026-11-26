import Foundation

/// Deterministic benchmark corpus (docs/PERF-BUDGETS.md, "Corpora").
/// Byte-identical to web-client/src/bench/corpus.ts and the Go
/// perfcorpus packages (server, TUI): mulberry32, fixed seed, fixed word
/// list, real-note block mix. `PerfCorpusTests` pins the hash.
enum PerfCorpus {
    static let kb = 1024

    struct Rand {
        var a: UInt32
        init(_ seed: UInt32) { a = seed }
        mutating func next() -> Double {
            a = a &+ 0x6d2b_79f5
            var t = a
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296
        }
        mutating func int(_ n: Int) -> Int { Int(next() * Double(n)) }
    }

    private static let words = (
        "nota livro papel respira lumi sync editor vim canvas kanban sprint tarefa ideia projeto rascunho " +
        "the quick brown fox jumps over lazy dog paper breathes local first markdown frontmatter yjs crdt " +
        "servidor cliente espelho selado tempo leitura escrita fluxo foco calma luz sombra margem linha " +
        "render preview split pane explorer palette legend motion spring frame budget gate bench corpus"
    ).split(separator: " ").map(String.init)

    static func words(_ r: inout Rand, _ n: Int) -> String {
        var out: [String] = []
        out.reserveCapacity(n)
        for _ in 0..<n { out.append(words[r.int(words.count)]) }
        return out.joined(separator: " ")
    }

    private static func sentence(_ r: inout Rand) -> String {
        let n = 6 + r.int(12)
        let s = words(&r, n)
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }

    /// Wraps the second word (the first " word " match) in open/close.
    private static func wrapSecond(_ s: String, _ f: (String) -> String) -> String {
        let parts = s.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return s }
        return "\(parts[0]) \(f(String(parts[1]))) \(parts[2])"
    }

    private static func inline(_ r: inout Rand) -> String {
        let s = sentence(&r)
        let k = r.next()
        if k < 0.15 { return wrapSecond(s) { "**\($0)**" } }
        if k < 0.25 { return wrapSecond(s) { "*\($0)*" } }
        if k < 0.35 { return wrapSecond(s) { "`\($0)`" } }
        if k < 0.45 { return wrapSecond(s) { "[[\($0)]]" } }
        if k < 0.5 { return wrapSecond(s) { "[\($0)](https://example.com/\($0))" } }
        if k < 0.55 { return wrapSecond(s) { "==\($0)==" } }
        return s
    }

    private static func lines(_ n: Int, _ f: () -> String) -> String {
        var out: [String] = []
        for _ in 0..<n { out.append(f()) }
        return out.joined(separator: "\n")
    }

    private static func proseBlock(_ r: inout Rand, _ i: Int) -> String {
        let k = r.next()
        if i % 9 == 0 {
            let level = 1 + r.int(3)
            let n = 3 + r.int(4)
            return String(repeating: "#", count: level) + " " + words(&r, n)
        }
        if k < 0.45 {
            let n = 2 + r.int(4)
            var out: [String] = []
            for _ in 0..<n { out.append(inline(&r)) }
            return out.joined(separator: " ")
        }
        if k < 0.58 {
            let n = 3 + r.int(4)
            var out: [String] = []
            for _ in 0..<n { out.append("- " + inline(&r)) }
            return out.joined(separator: "\n")
        }
        if k < 0.68 {
            let n = 2 + r.int(4)
            var out: [String] = []
            for _ in 0..<n {
                let mark = r.next() < 0.4 ? "x" : " "
                let w = 4 + r.int(6)
                out.append("- [\(mark)] " + words(&r, w))
            }
            return out.joined(separator: "\n")
        }
        if k < 0.74 {
            let a = inline(&r)
            return "> \(a)\n> \(inline(&r))"
        }
        if k < 0.8 {
            let t = words(&r, 3)
            let a = inline(&r)
            return "> [!note] \(t)\n> \(a)\n> \(inline(&r))"
        }
        if k < 0.87 {
            let n = 3 + r.int(6)
            var out: [String] = []
            for _ in 0..<n { out.append("\t" + words(&r, 3) + "()") }
            return "```go\n" + out.joined(separator: "\n") + "\n```"
        }
        if k < 0.93 {
            var rows: [String] = []
            for _ in 0..<3 {
                let a = words(&r, 1)
                let b = words(&r, 2)
                rows.append("| \(a) | \(b) | \(r.int(1000)) |")
            }
            return (["| a | b | c |", "|---|---|---|"] + rows).joined(separator: "\n")
        }
        let a = inline(&r)
        return "\(a)[^\(i)]\n\n[^\(i)]: \(sentence(&r))"
    }

    nonisolated(unsafe) private static var cache: [Int: String] = [:]
    private static let lock = NSLock()

    /// A real-shaped markdown note of about `bytes` bytes.
    static func prose(_ bytes: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[bytes] { return hit }
        var r = Rand(0x101)
        var parts: [String] = []
        var size = 0
        var i = 0
        while size < bytes {
            let b = proseBlock(&r, i)
            parts.append(b)
            size += b.utf8.count + 2
            i += 1
        }
        let out = parts.joined(separator: "\n\n") + "\n"
        cache[bytes] = out
        return out
    }

    /// FNV-1a 32 over UTF-8 bytes (the corpus is ASCII).
    static func fnv1a(_ s: String) -> String {
        var h: UInt32 = 0x811c_9dc5
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 0x0100_0193 }
        return String(format: "%08x", h)
    }
}
