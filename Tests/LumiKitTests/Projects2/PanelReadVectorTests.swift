import Foundation
import Testing
@testable import LumiKit

/// Shared vectors `spec/vectors/panelread/panelread.json` (SPEC-QUADRO-VIVO
/// §11 "Reading first": the hidden title H1 and the entry caret; Go
/// reference `go/panelread`). Read from `$LUMI_SPEC_DIR`, this repo's
/// `spec/` or the umbrella's; skipped cleanly when none has them.
@Suite("Panel reads first — shared vectors (spec/vectors/panelread)")
struct PanelReadVectorTests {
    static func cases() -> [[String: Any]]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] {
            dirs.insert(URL(fileURLWithPath: dir), at: 0)
        }
        for dir in dirs {
            let url = dir.appendingPathComponent("vectors/panelread/panelread.json")
            if let data = try? Data(contentsOf: url),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj["cases"] as? [[String: Any]]
            }
        }
        return nil
    }

    @Test("hidden title and landing match every vector")
    func vectors() throws {
        guard let cases = Self.cases() else { return }
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let input = try #require(c["input"] as? [String: Any])
            let expect = try #require(c["expect"] as? [String: Any])
            let body = input["body"] as? String ?? ""
            let title = input["title"] as? String ?? ""
            let hidden = PanelReading.hidden(body, title: title)
            if let h = expect["hidden"] as? [String: Any] {
                #expect(hidden == (h["start"] as? Int ?? -1)..<(h["end"] as? Int ?? -1), "\(name)")
            } else {
                #expect(hidden == nil, "\(name)")
            }
            #expect(PanelReading.landing(body, title: title) == expect["landing"] as? Int, "\(name)")
        }
    }
}
