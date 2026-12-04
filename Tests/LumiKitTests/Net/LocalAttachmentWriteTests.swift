import Foundation
import Testing
@testable import LumiKit

@Suite("Local attachment uploads land in the note's own book")
struct LocalAttachmentWriteTests {
    @Test("a paste writes into the given book's attachments/, deduped, never the other book's folder")
    func writesIntoGivenBook() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-att-\(UUID().uuidString)")
        let open = base.appendingPathComponent("livro-aberto"), pane = base.appendingPathComponent("livro-do-painel")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pane, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let a = try LocalAttachments.write(name: "foto.png", data: Data([1, 2, 3]), root: pane)
        let b = try LocalAttachments.write(name: "foto.png", data: Data([4]), root: pane)
        #expect(a == "attachments/foto.png")
        #expect(b != a && b.hasPrefix("attachments/foto") && b.hasSuffix(".png"))
        #expect(LocalAttachments.files(in: pane).sorted() == [a, b].sorted())
        #expect(LocalAttachments.files(in: open).isEmpty)
        #expect(try Data(contentsOf: pane.appendingPathComponent(a)) == Data([1, 2, 3]))
    }

    @Test("unsupported types and oversize files are refused before anything is written")
    func refuses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-att-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: AttachmentError.unsupportedType) { try LocalAttachments.write(name: "x.exe", data: Data([1]), root: root) }
        #expect(throws: AttachmentError.tooLarge(maxBytes: 2)) { try LocalAttachments.write(name: "x.png", data: Data([1, 2, 3]), root: root, maxBytes: 2) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("attachments").path))
    }
}
