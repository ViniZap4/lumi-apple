import Foundation
import Testing
@testable import LumiKit

/// Another program saves the file while lumi changes it.
@Suite("BookFiles: a save between the look and the swap")
struct BookFilesRaceTests {
    private func said(_ root: URL, _ name: String) -> String? {
        (try? Data(contentsOf: root.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func names(_ root: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() }

    @Test("one save: it is put back, and nothing else is left")
    func once() throws {
        let root = makeTempDir("race"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "a.md", "velho")
        var files = BookFiles(root: root)
        files.meanwhile = { if $0 == .swap { writeFile(root, "a.md", "meu") } }
        var kept: [String] = []
        #expect(throws: BookFiles.Problem.changed) { try files.write(Data("novo".utf8), to: "a.md", over: Data("velho".utf8), kept: { kept.append($0) }) }
        #expect(said(root, "a.md") == "meu" && kept.isEmpty)
        #expect(try names(root) == ["a.md"])
    }

    @Test("another save before it is back: both stay, and the path of the second is told")
    func twice() throws {
        let root = makeTempDir("race"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "sub/a.md", "velho")
        writeFile(root, "sub/a (2).md", "outra nota")
        var files = BookFiles(root: root)
        files.meanwhile = { writeFile(root, "sub/a.md", $0 == .swap ? "meu" : "meu 2") }
        var kept: [String] = []
        #expect(throws: BookFiles.Problem.changed) { try files.write(Data("novo".utf8), to: "sub/a.md", over: Data("velho".utf8), kept: { kept.append($0) }) }
        #expect(kept == ["sub/a (3).md"])
        #expect(said(root, "sub/a.md") == "meu" && said(root, "sub/a (3).md") == "meu 2" && said(root, "sub/a (2).md") == "outra nota")
        #expect(try names(root.appendingPathComponent("sub")) == ["a (2).md", "a (3).md", "a.md"])
    }

    @Test("temporary names: only lumi's own say a place", arguments: [
        (".lumi-a.md.0123abcd.tmp", "a.md"), (".lumi-0123abcd.tmp", nil), (".lumi-a.md.tmp", nil),
        ("a.md.0123abcd.tmp", nil), (".lumi-.x.0123abcd.tmp", nil), (".lumi-a.md.0123abcg.tmp", nil),
    ] as [(String, String?)])
    func places(temp: String, place: String?) { #expect(BookFiles.place(ofTemp: temp) == place) }
}
