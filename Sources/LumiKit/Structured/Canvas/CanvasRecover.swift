import Foundation

/// One top-level JSON document inside a canvas file (UTF-16 offsets).
public struct CanvasJSONDocument: Sendable, Equatable {
    /// The document's own text (no surrounding whitespace).
    public let text: String
    public let from: Int
    public let to: Int
}

/// Recovery helpers for the "JSON inválido" banner — port of web
/// `canvas-recover.ts` (`splitJsonDocuments`, `newerDocument`,
/// `keepDocumentText`).
public enum CanvasRecover {
    /// Exactly two valid top-level JSON objects one after the other (only
    /// whitespace around and between them), else nil. This is what two
    /// replicas writing a first document into an EMPTY text produce:
    /// concurrent inserts at index 0 are both kept (`{…}{…}`).
    public static func splitDocuments(_ s: String) -> (CanvasJSONDocument, CanvasJSONDocument)? {
        let u = Array(s.utf16)
        var out: [CanvasJSONDocument] = []
        var i = skipWS(u, 0)
        while i < u.count {
            guard out.count < 2, u[i] == 0x7B, let end = objectEnd(u, i) else { return nil }
            let text = String(decoding: u[i..<end], as: UTF16.self)
            guard (try? JSONValue.parse(text)) != nil else { return nil }
            out.append(CanvasJSONDocument(text: text, from: i, to: end))
            i = skipWS(u, end)
        }
        return out.count == 2 ? (out[0], out[1]) : nil
    }

    /// Which of two concatenated documents is "the most recent": the one
    /// that is not the last valid text this client saw (that one is old
    /// state); otherwise the later one in the file.
    public static func newerDocument(_ docs: (CanvasJSONDocument, CanvasJSONDocument), lastValid: String?) -> CanvasJSONDocument {
        let last = lastValid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let (a, b) = docs
        if let last, b.text == last, a.text != last { return a }
        return b
    }

    /// The full text keeping only `doc`, with the file's trailing-newline
    /// convention.
    public static func keepDocumentText(_ current: String, _ doc: CanvasJSONDocument) -> String {
        doc.text + (current.hasSuffix("\n") ? "\n" : "")
    }

    private static func skipWS(_ u: [UInt16], _ start: Int) -> Int {
        var i = start
        while i < u.count, u[i] == 0x20 || u[i] == 0x09 || u[i] == 0x0A || u[i] == 0x0D { i += 1 }
        return i
    }

    /// End (exclusive) of the object starting at `start`, by bracket depth
    /// outside strings; nil when it never closes.
    private static func objectEnd(_ u: [UInt16], _ start: Int) -> Int? {
        var depth = 0
        var inString = false
        var i = start
        while i < u.count {
            let c = u[i]
            if inString {
                if c == 0x5C { i += 1 } else if c == 0x22 { inString = false }
            } else if c == 0x22 {
                inString = true
            } else if c == 0x7B || c == 0x5B {
                depth += 1
            } else if c == 0x7D || c == 0x5D {
                depth -= 1
                if depth == 0 { return i + 1 }
            }
            i += 1
        }
        return nil
    }
}
