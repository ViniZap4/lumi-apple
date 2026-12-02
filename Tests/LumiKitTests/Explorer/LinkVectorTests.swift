import Foundation
import Testing
@testable import LumiKit

/// Shared vectors `spec/vectors/links/cases.json` (Obsidian shortest-path
/// link resolution), run by every client. Read from `$LUMI_SPEC_DIR`, else
/// this repo's `spec/`, else the umbrella's `spec/`; skipped when absent.
@Suite("Link resolution — shared vectors (spec/vectors/links)")
struct LinkVectorTests {
    static func file() -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { dirs.insert(URL(fileURLWithPath: dir), at: 0) }
        for dir in dirs {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("vectors/links/cases.json")) {
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return nil
    }

    @Test("every case resolves as the vectors say")
    func vectors() throws {
        guard let f = Self.file() else { return }
        let books = try #require(f["books"] as? [String: [String]])
        let defaults = (f["default_exts"] as? [String]) ?? [".md", ".canvas"]
        let cases = try #require(f["cases"] as? [[String: Any]])
        #expect(cases.count >= 30)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let paths = books[c["files"] as? String ?? ""] ?? []
            let exts = (c["exts"] as? [String]) ?? defaults
            let got = LinkRouting.resolveLinkPath(c["target"] as? String ?? "", from: c["from"] as? String ?? "",
                                                  paths: paths, extensions: exts)
            let want = c["expect"] as? String
            #expect(got.map(LinkRouting.nfc) == want.map(LinkRouting.nfc), "\(name): got \(got ?? "nil")")
        }
    }
}
