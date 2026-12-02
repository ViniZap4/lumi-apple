import Foundation
import Testing
@testable import LumiKit

/// The shared vectors of `spec/vectors/transclusion` (SPEC-LFM 1.2 §3.16):
/// `fragment`, `slug` and the depth / cycle / limit walk. Read from this
/// repo's `spec/` submodule, else the umbrella's `spec/` (this repo
/// checked out inside it), else `$LUMI_SPEC_DIR`; skipped when absent.
enum TransclusionVectorsDir {
    static let url: URL? = {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var bases = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let env = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { bases.insert(URL(fileURLWithPath: env), at: 0) }
        for base in bases {
            let d = base.appendingPathComponent("vectors/transclusion")
            if FileManager.default.fileExists(atPath: d.appendingPathComponent("fragment.cases.json").path) { return d }
        }
        return nil
    }()
}

@Suite("Transclusion: shared spec vectors", .enabled(if: TransclusionVectorsDir.url != nil))
struct TransclusionVectorTests {
    static var dir: URL? { TransclusionVectorsDir.url }

    static func json(_ name: String) throws -> [String: Any] {
        let dir = try #require(dir)
        let data = try Data(contentsOf: dir.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("fragment.cases.json")
    func fragments() throws {
        let cases = try #require(try Self.json("fragment.cases.json")["cases"] as? [[String: Any]])
        #expect(!cases.isEmpty)
        for c in cases {
            let id = c["id"] as? String ?? "?"
            let text: String
            if let fixture = c["fixture"] as? String {
                text = try String(contentsOf: try #require(Self.dir).appendingPathComponent(fixture), encoding: .utf8)
            } else {
                text = try #require(c["md"] as? String, "\(id): md")
            }
            let got = Transclusion.fragment(text, subpath: c["subpath"] as? String)
            let want = c["expect"] as? String
            #expect(got == want, "\(id)")
        }
    }

    @Test("slug.cases.json")
    func slugs() throws {
        let cases = try #require(try Self.json("slug.cases.json")["cases"] as? [[String: Any]])
        for c in cases {
            let text = try #require(c["text"] as? String)
            #expect(Transclusion.slug(text) == c["slug"] as? String, "\(text)")
        }
    }

    @Test("expand.cases.json")
    func walk() throws {
        let file = try Self.json("expand.cases.json")
        let book = try #require(file["book"] as? [[String: Any]])
        let root = try #require(Self.dir).appendingPathComponent("fixtures/book")
        var texts: [String: String] = [:]
        var notes: [ExplorerNote] = []
        for b in book {
            let path = try #require(b["path"] as? String)
            texts[path] = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            notes.append(ExplorerNote(id: path, path: path, title: b["title"] as? String ?? ""))
        }
        let cases = try #require(file["cases"] as? [[String: Any]])
        for c in cases {
            let id = c["id"] as? String ?? "?"
            let host = try #require(c["host"] as? String)
            let want = try #require(c["expect"] as? [[String: Any]]).map {
                Transclusion.WalkStep(depth: $0["depth"] as? Int ?? 0, embed: $0["embed"] as? String ?? "",
                                      status: Transclusion.WalkStep.Status(rawValue: $0["status"] as? String ?? "") ?? .missing,
                                      note: $0["note"] as? String)
            }
            let got = Transclusion.walk(host: host, notes: notes) { texts[$0] }
            #expect(got == want, "\(id)")
        }
    }
}
