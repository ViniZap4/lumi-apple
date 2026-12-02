import Foundation
import Testing
@testable import LumiKit

/// Shared vectors `spec/vectors/suggest/cases.json` (Suggestions v2):
/// snippets, closers and word ranking, run by every client. Read at test
/// time from this repo's `spec/` submodule, else the umbrella's `spec/`
/// (this repo checked out inside it), else `$LUMI_SPEC_DIR`; skipped
/// cleanly when none has them.
@Suite("Editor suggestions v2 — shared vectors (spec/vectors/suggest)")
struct SuggestVectorTests {
    static func casesFile() -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var bases = [repo, repo.deletingLastPathComponent()]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] {
            bases.insert(URL(fileURLWithPath: dir).deletingLastPathComponent(), at: 0)
        }
        for base in bases {
            let url = base.appendingPathComponent("spec/vectors/suggest/cases.json")
            if let data = try? Data(contentsOf: url) {
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return nil
    }

    /// A words fixture side: markdown text, a list of texts, or word → count.
    static func counts(_ any: Any?) -> [String: Int] {
        switch any {
        case let s as String: return SuggestWordScan.words(s)
        case let list as [String]:
            var out: [String: Int] = [:]
            for s in list { out.merge(SuggestWordScan.words(s), uniquingKeysWith: +) }
            return out
        case let d as [String: Any]:
            var out: [String: Int] = [:]
            for (k, v) in d {
                if let n = (v as? NSNumber)?.intValue { out[k] = n } else if let s = v as? String { out.merge(SuggestWordScan.words(s), uniquingKeysWith: +); _ = k }
            }
            return out
        default: return [:]
        }
    }

    static func view(_ fixture: [String: Any]?) -> SuggestIndexView {
        let open = counts(fixture?["open"] ?? fixture?["note"])
        let book = counts(fixture?["book"])
        let idx = SuggestIndex(notes: [], facts: ["\u{1}book": NoteFacts(words: book)])
        return SuggestIndexView(index: idx, openWords: WordTable(counts: open))
    }

    static func now(_ file: [String: Any]) -> Date {
        if let s = file["now"] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            for fmt in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] {
                f.dateFormat = fmt
                if let d = f.date(from: s) { return d }
            }
        }
        return Date()
    }

    @Test("every case: span, kind, items and the accepted insert + caret")
    func cases() throws {
        guard let file = Self.casesFile() else { return } // vectors not published yet: skip
        let list = try #require(file["cases"] as? [[String: Any]], "cases.json has no `cases` array")
        let defaultView = Self.view(file["words"] as? [String: Any])
        let options = SuggestOptions(now: Self.now(file))
        for c in list {
            let name = c["name"] as? String ?? "?"
            let before = try #require(c["line_before"] as? String, "\(name): line_before")
            let after = c["line_after"] as? String ?? ""
            let view = (c["words"] as? [String: Any]).map(Self.view) ?? defaultView
            let text = (before + after) as NSString
            let caret = (before as NSString).length
            let result = SuggestInput.make(text: text, caret: caret).flatMap { SuggestProviders.suggest($0, view, options: options) }
            guard let expect = c["expect"] as? [String: Any], expect["kind"] as? String != nil || expect["from"] != nil else {
                #expect(result == nil, "\(name): expected no suggestion, got \(result?.items.map(\.label) ?? [])")
                continue
            }
            guard let r = result else { Issue.record("\(name): expected a suggestion, got none"); continue }
            if let from = (expect["from"] as? NSNumber)?.intValue { #expect(r.from == from, "\(name): from") }
            if let to = (expect["to"] as? NSNumber)?.intValue { #expect(r.to == to, "\(name): to") }
            if let kind = expect["kind"] as? String { #expect(r.items.first?.kind.rawValue == kind, "\(name): kind") }
            if let include = expect["items_include"] as? [String] {
                for want in include {
                    #expect(r.items.contains { $0.label == want || $0.insert == want || $0.detail == want },
                            "\(name): items include \(want) — got \(r.items.map(\.label))")
                }
            }
            if let order = expect["items"] as? [String] {
                #expect(r.items.map(\.label) == order || r.items.map(\.insert) == order, "\(name): items \(r.items.map(\.label))")
            }
            if let acc = expect["accept"] as? [String: Any], let item = r.items.first {
                if let insert = acc["insert"] as? String { #expect(item.insert == insert, "\(name): insert") }
                if let caretWant = (acc["caret"] as? NSNumber)?.intValue {
                    let plan = SuggestAcceptPlan.make(item, result: r, in: text)
                    // Either the absolute line offset or the offset into the insert.
                    let rel = item.caret ?? item.insert.utf16.count
                    #expect(plan?.caret == caretWant || rel == caretWant, "\(name): caret \(plan?.caret ?? -1) / \(rel)")
                }
            }
        }
    }
}
