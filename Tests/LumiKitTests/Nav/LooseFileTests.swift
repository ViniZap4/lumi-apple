import Foundation
import Testing
@testable import LumiKit

@Suite struct LooseFileTests {
    private func tmp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("loose-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func extensionAndSizePolicy() throws {
        let d = try tmp(); defer { try? FileManager.default.removeItem(at: d) }
        let md = d.appendingPathComponent("a.md"); try "x".write(to: md, atomically: true, encoding: .utf8)
        #expect((try? LooseFile.vet(md)) != nil)
        let bin = d.appendingPathComponent("a.pdf"); try "x".write(to: bin, atomically: true, encoding: .utf8)
        #expect(throws: LooseFile.Refusal.self) { try LooseFile.vet(bin) }
        let big = d.appendingPathComponent("big.md")
        try Data(count: LooseFile.maxBytes + 1).write(to: big)
        #expect(throws: LooseFile.Refusal.self) { try LooseFile.vet(big) }
        #expect(throws: LooseFile.Refusal.self) { try LooseFile.vet(d) }
    }

    @Test func symlinkIsResolved() throws {
        let d = try tmp(); defer { try? FileManager.default.removeItem(at: d) }
        let real = d.appendingPathComponent("real.md"); try "x".write(to: real, atomically: true, encoding: .utf8)
        let link = d.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let info = try LooseFile.vet(link)
        #expect(info.url.lastPathComponent == "real.md")
        // A symlink to a disallowed type is refused on the real path.
        let sec = d.appendingPathComponent("secret.pem"); try "k".write(to: sec, atomically: true, encoding: .utf8)
        let sneaky = d.appendingPathComponent("sneaky.md")
        try FileManager.default.createSymbolicLink(at: sneaky, withDestinationURL: sec)
        #expect(throws: LooseFile.Refusal.self) { try LooseFile.vet(sneaky) }
    }

    @Test func bomAndCRLFSurviveASave() throws {
        let d = try tmp(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("n.md")
        var raw = Data([0xEF, 0xBB, 0xBF]); raw.append(Data("a\r\nb\r\n".utf8))
        try raw.write(to: url)
        let (text, fmt) = try #require(LooseFile.decode(raw))
        #expect(text == "a\nb\n" && fmt.bom && fmt.crlf)
        try LooseFile.write(text + "c\n", format: fmt, to: url)
        #expect(try Data(contentsOf: url) == raw + Data("c\r\n".utf8))
        // No frontmatter or timestamps are ever added.
        #expect(!(String(data: try Data(contentsOf: url), encoding: .utf8) ?? "").contains("updated_at"))
    }

    @Test func linksStayInTheFolderTree() throws {
        let d = try tmp(); defer { try? FileManager.default.removeItem(at: d) }
        let file = d.appendingPathComponent("a.md")
        #expect(LooseFile.follow(href: "b.md", from: file) != nil)
        #expect(LooseFile.follow(href: "../b.md", from: file) == nil)
        #expect(LooseFile.follow(href: "/etc/passwd.md", from: file) == nil)
        #expect(LooseFile.follow(href: "[[nota]]", from: file) == nil)
        #expect(LooseFile.follow(href: "x.pdf", from: file) == nil)
    }

    @Test func folderIdAndBookMatch() throws {
        let d = try tmp(); defer { try? FileManager.default.removeItem(at: d) }
        #expect(LooseFile.folderBookID(d).hasPrefix("local:"))
        #expect(LooseFile.folderBookID(d) == LooseFile.folderBookID(d))
        let f = d.appendingPathComponent("sub/x.md")
        let m = LooseFile.bookMatch(for: f, books: [(id: "bk", root: d.path)])
        #expect(m?.book == "bk" && m?.relative == "sub/x.md")
        #expect(LooseFile.skipsDirectory(".git") && !LooseFile.skipsDirectory("docs"))
    }

    @Test func openURLFileAndDirAlwaysConfirm() throws {
        let f = try LumiOpenURL.parse(URL(string: "lumi://open?file=/Users/a/x.md")!)
        #expect(f == .file(path: "/Users/a/x.md") && f.needsConfirmation)
        let d = try LumiOpenURL.parse(URL(string: "lumi://open?dir=/Users/a")!)
        #expect(d.needsConfirmation)
        #expect(throws: (any Error).self) { try LumiOpenURL.parse(URL(string: "lumi://open?file=rel.md")!) }
        #expect(throws: (any Error).self) { try LumiOpenURL.parse(URL(string: "lumi://open?file=/a.md&vault=x")!) }
    }
}
