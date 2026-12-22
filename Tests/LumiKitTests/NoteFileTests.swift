import Testing
import Foundation
@testable import LumiKit

@Suite("NoteFile load + write")
struct NoteFileTests {
    @Test("a file is read as text and replaced only while it says what was read; its byte order mark stays")
    func replace() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("n.md")
        for mark in ["", "\u{FEFF}"] {
            try Data((mark + "---\nid: a\n---\nx\n").utf8).write(to: url)
            let text = try NoteFile.text(at: url)
            #expect(text == "---\nid: a\n---\nx\n")
            #expect(!NoteFile.replace("outro", with: "y", at: url))
            #expect(NoteFile.replace(text, with: "y\n", at: url))
            #expect(try Data(contentsOf: url) == Data((mark + "y\n").utf8))
        }
        // Not text: it would not come back the same.
        try Data([0x61, 0xFF, 0x62]).write(to: url)
        #expect(throws: (any Error).self) { try NoteFile.load(at: url, vaultRoot: dir) }
        #expect(!NoteFile.replace("a\u{FFFD}b", with: "y", at: url))
    }

    @Test("hasChangedExternally returns true after writing later")
    func conflictDetection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("conflict.md")
        try "first".write(to: url, atomically: true, encoding: .utf8)
        let firstMTime = try FileManager.default
            .attributesOfItem(atPath: url.path)[.modificationDate] as? Date ?? Date()

        // Force a different mtime via Thread.sleep — short, but enough to
        // exceed the half-second tolerance.
        Thread.sleep(forTimeInterval: 1.1)
        try "second".write(to: url, atomically: true, encoding: .utf8)

        #expect(NoteFile.hasChangedExternally(at: url, sinceLoadedAt: firstMTime))
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumi-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
