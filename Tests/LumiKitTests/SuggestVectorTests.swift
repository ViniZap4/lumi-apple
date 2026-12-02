import Foundation
import Testing
@testable import LumiKit

/// Shared vectors `spec/vectors/suggest/cases.json` (Suggestions v2:
/// snippets, closers, words), run by every client. Read at test time from
/// `$LUMI_SPEC_DIR` (a `spec/` checkout), else this repo's `spec/`
/// submodule, else the umbrella's `spec/` (this repo checked out inside
/// it); skipped cleanly when none has them.
@Suite("Editor suggestions v2 — shared vectors (spec/vectors/suggest)")
struct SuggestVectorTests {
    static func casesFile() -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] {
            dirs.insert(URL(fileURLWithPath: dir), at: 0)
        }
        for dir in dirs {
            let url = dir.appendingPathComponent("vectors/suggest/cases.json")
            if let data = try? Data(contentsOf: url) {
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return nil
    }

    /// Open note + book (the open note included in the book count).
    static func view(_ words: [String: Any]?) -> SuggestIndexView {
        let note = SuggestWordScan.words(words?["note"] as? String ?? "")
        let book = (words?["book"] as? [String] ?? []).map { SuggestWordScan.words($0) }
        var idx = SuggestIndex()
        idx.words = WordTable(notes: [note] + book)
        return SuggestIndexView(index: idx, openWords: WordTable(notes: [note]))
    }

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: s)
    }

    /// The id the vectors use: snippet keyword, closer marker, indexed word.
    static func id(_ item: SuggestItem) -> String {
        switch item.kind {
        case .snippet: return item.detail ?? item.label
        case .closer: return item.insert
        default: return item.label
        }
    }

    @Test("the snippet table is the vectors' verbatim")
    func snippetTable() throws {
        guard let file = Self.casesFile() else { return }
        let table = try #require(file["snippets"] as? [[String: Any]])
        #expect(table.count == SuggestProviders.snippetList.count)
        for (want, have) in zip(table, SuggestProviders.snippetList) {
            #expect(want["keyword"] as? String == have.keyword)
            #expect(want["label"] as? String == have.label, "\(have.keyword)")
            #expect(want["aliases"] as? [String] == have.aliases, "\(have.keyword)")
            #expect(want["body"] as? String == have.body, "\(have.keyword)")
            #expect(want["line_start"] as? Bool == have.lineStart, "\(have.keyword)")
        }
    }

    @Test("every case: span, kind, soft, items, details and the accepted insert + caret")
    func cases() throws {
        guard let file = Self.casesFile() else {
            // Vectors not checked out: skip — unless a spec dir was named.
            if ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] != nil { Issue.record("LUMI_SPEC_DIR has no vectors/suggest") }
            return
        }
        let list = try #require(file["cases"] as? [[String: Any]])
        #expect(!list.isEmpty)
        var ran = 0
        defer { #expect(ran == list.count) }
        let defaultView = Self.view(file["words"] as? [String: Any])
        for c in list {
            let name = c["name"] as? String ?? "?"
            ran += 1
            let before = try #require(c["line_before"] as? String, "\(name)")
            let after = c["line_after"] as? String ?? ""
            let view = (c["words"] as? [String: Any]).map(Self.view) ?? defaultView
            let options = SuggestOptions(now: Self.date(c["now"] as? String) ?? Date())
            let inp = SuggestInput(before: before, after: after, pos: (before as NSString).length,
                                   inCode: c["in_code"] as? Bool ?? false)
            let r = SuggestProviders.suggestV2(inp, view, options: options)
            if let atStart = c["at_line_start"] as? Bool, let got = SuggestProviders.snippetAtLineStart(before) {
                #expect(got == atStart, "\(name): at_line_start")
            }
            guard let expect = c["expect"] as? [String: Any] else {
                #expect(r == nil, "\(name): expected nothing, got \(r?.items.map(Self.id) ?? [])")
                continue
            }
            guard let r else { Issue.record("\(name): expected a suggestion, got none"); continue }
            let ids = r.items.map(Self.id)
            #expect(r.from == (expect["from"] as? NSNumber)?.intValue, "\(name): from \(r.from)")
            #expect(r.to == (expect["to"] as? NSNumber)?.intValue, "\(name): to \(r.to)")
            #expect(r.items.first?.kind.rawValue == expect["kind"] as? String, "\(name): kind")
            #expect(r.isSoft == (expect["soft"] as? Bool), "\(name): soft")
            if let items = expect["items"] as? [String] { #expect(ids == items, "\(name): items \(ids)") }
            for want in expect["items_include"] as? [String] ?? [] { #expect(ids.contains(want), "\(name): includes \(want) — \(ids)") }
            for no in expect["items_exclude"] as? [String] ?? [] { #expect(!ids.contains(no), "\(name): excludes \(no) — \(ids)") }
            if let details = expect["details"] as? [String] {
                #expect(Array(r.items.prefix(details.count).map { $0.detail ?? "" }) == details, "\(name): details")
            }
            if let acc = expect["accept"] as? [String: Any] {
                let pick = acc["item"] as? String
                guard let item = pick.map({ p in r.items.first { Self.id($0) == p } }) ?? r.items.first else {
                    Issue.record("\(name): no item \(pick ?? "")"); continue
                }
                #expect(item.insert == acc["insert"] as? String, "\(name): insert \(item.insert.debugDescription)")
                #expect((item.caret ?? item.insert.utf16.count) == (acc["caret"] as? NSNumber)?.intValue, "\(name): caret \(item.caret ?? -1)")
                // The planner turns it into one edit over from…to.
                let text = (before + after) as NSString
                let plan = SuggestAcceptPlan.make(item, result: r, in: text)
                #expect(plan?.caret == r.from + (item.caret ?? item.insert.utf16.count), "\(name): plan caret")
            }
        }
    }
}
