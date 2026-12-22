#if os(macOS)
import Foundation
import Testing
@testable import LumiKit

/// exFAT refuses `RENAME_EXCL` and `RENAME_SWAP`, as some network disks do.
@Suite("BookFiles on a disk without exclusive renames", .serialized)
struct BookFilesDiskTests {
    private static func hdiutil(_ args: [String]) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        (p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// `body` on a small exFAT image of its own, never shown in the Finder.
    private func onExFAT(_ body: (URL) async throws -> Void) async throws {
        let dir = makeTempDir("exfat"), image = dir.appendingPathComponent("d.dmg"), at = dir.appendingPathComponent("disk")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
        try #require(try Self.hdiutil(["create", "-quiet", "-size", "8m", "-fs", "ExFAT", "-volname", "LUMITEST", image.path]))
        try #require(try Self.hdiutil(["attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", at.path, image.path]))
        var failure: (any Error)?
        do { try await body(at) } catch { failure = error }
        let gone = try Self.hdiutil(["detach", "-quiet", "-force", at.path])
        #expect(gone)
        if let failure { throw failure }
    }

    private func said(_ files: BookFiles, _ path: String) -> String? { (try? files.read(path)).map { String(decoding: $0, as: UTF8.self) } }

    @Test("a new note is written, moved, changed and deleted; a taken name is never written over")
    func exfat() async throws {
        try await onExFAT { root in
            let files = BookFiles(root: root), one = Data("um".utf8), two = Data("dois".utf8)
            try files.write(one, to: "sub/a.md", over: nil)
            #expect(said(files, "sub/a.md") == "um")
            #expect(throws: BookFiles.Problem.changed) { try files.write(two, to: "sub/a.md", over: nil) }
            try files.write(two, to: "sub/a.md", over: one)
            try files.write(one, to: "b.md", over: nil)
            #expect(throws: BookFiles.Problem.failed) { try files.move("b.md", to: "sub/a.md", saying: one) }
            #expect(said(files, "sub/a.md") == "dois" && said(files, "b.md") == "um")
            try files.move("b.md", to: "c.md", saying: one)
            #expect(throws: BookFiles.Problem.changed) { try files.remove("c.md", saying: two) }
            #expect(said(files, "c.md") == "um")
            try files.remove("c.md", saying: one)
            let left = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".tmp") || $0 == "c.md" || $0 == "b.md" }
            #expect(left.isEmpty)
        }
    }

    @Test("the mirror brings new notes down on it")
    func mirror() async throws {
        try await onExFAT { root in
            let s = FakeMirrorServer(), box = FolderMirrorTests.Box()
            await s.put("a", "sub/a.md", "a\n")
            let st = try await FolderMirrorTests.pass(root, s, box)
            #expect(st.written == 1)
            #expect(FolderMirrorTests.read(root, "sub/a.md") == "---\nid: a\n---\n\na\n")
            #expect(box.cache.stuck == nil)
        }
    }
}
#endif
