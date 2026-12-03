import Foundation

/// Context-window arithmetic and chunking. Foundation Models has a small
/// window (~4 096 tokens for instructions, prompt and answer together), so
/// a selection or a note is cut on paragraph boundaries and processed in
/// pieces; a whole book is never sent (the panel reads notes one by one
/// through tools).
public enum AIText {
    /// A conservative token estimate: one token per 3 UTF-8 bytes (pt-BR
    /// and code tokenise worse than English; over-estimating only means
    /// smaller chunks).
    public static func estimateTokens(_ s: String) -> Int {
        let bytes = s.utf8.count
        return bytes == 0 ? 0 : (bytes + 2) / 3
    }

    /// Input budget for one request: the window minus the instructions
    /// and the room kept for the answer.
    public static func inputBudget(contextTokens: Int, instructions: String, answerTokens: Int) -> Int {
        max(256, contextTokens - estimateTokens(instructions) - answerTokens - 64)
    }

    /// Cut `text` into pieces of at most `maxTokens` (estimated), on blank
    /// lines first, then line ends, then sentence ends, then characters.
    /// Joining the pieces gives `text` back exactly.
    public static func chunks(_ text: String, maxTokens: Int) -> [String] {
        let limit = max(16, maxTokens)
        guard estimateTokens(text) > limit else { return text.isEmpty ? [] : [text] }
        var out: [String] = []
        var cur = ""
        for piece in split(text, level: 0, limit: limit) {
            if !cur.isEmpty, estimateTokens(cur + piece) > limit {
                out.append(cur)
                cur = ""
            }
            cur += piece
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Pieces no larger than `limit`, each keeping its separator.
    private static func split(_ text: String, level: Int, limit: Int) -> [String] {
        if estimateTokens(text) <= limit { return [text] }
        let seps = ["\n\n", "\n", ". "]
        guard level < seps.count else {
            // Characters (never splits a grapheme, so never a surrogate pair).
            var out: [String] = []
            var rest = Substring(text)
            let bytes = max(3, limit * 3 - 2)
            while !rest.isEmpty {
                var p = prefix(String(rest), bytes: bytes)
                if p.isEmpty { p = String(rest.first!) }
                out.append(p)
                rest = rest.dropFirst(p.count)
            }
            return out
        }
        let sep = seps[level]
        let parts = text.components(separatedBy: sep)
        guard parts.count > 1 else { return split(text, level: level + 1, limit: limit) }
        var out: [String] = []
        for (i, p) in parts.enumerated() {
            let piece = i < parts.count - 1 ? p + sep : p
            if piece.isEmpty { continue }
            out += split(piece, level: level + 1, limit: limit)
        }
        return out
    }

    /// The last `maxTokens` worth of `text` (what "continuar" needs),
    /// started on a paragraph or line boundary when one is near.
    public static func tail(_ text: String, maxTokens: Int) -> String {
        guard estimateTokens(text) > maxTokens else { return text }
        let pieces = chunks(text, maxTokens: max(16, maxTokens / 4))
        var out = ""
        for p in pieces.reversed() {
            if estimateTokens(p + out) > maxTokens { break }
            out = p + out
        }
        return out.isEmpty ? String(text.suffix(maxTokens * 3)) : out
    }

    /// Trim a tool result for the model (keeps the head, says it was cut).
    public static func clip(_ s: String, maxTokens: Int) -> String {
        guard estimateTokens(s) > maxTokens else { return s }
        return prefix(s, bytes: maxTokens * 3) + "\n…[cortado: \(estimateTokens(s) - maxTokens) tokens a mais]"
    }

    /// The longest prefix of whole characters within `bytes` UTF-8 bytes.
    static func prefix(_ s: String, bytes: Int) -> String {
        var used = 0
        var end = s.startIndex
        for i in s.indices {
            let n = s[i].utf8.count
            if used + n > bytes { break }
            used += n
            end = s.index(after: i)
        }
        return String(s[..<end])
    }
}
