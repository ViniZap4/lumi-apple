import Foundation
import Testing
@testable import LumiKit

// Local books edited outside the app (TUI, $EDITOR, a file sync): the
// folder watch that refreshes the project chips and tabs.

@Suite("Local book watcher")
struct BookFolderWatcherTests {
    @Test("only notes under the root, outside hidden folders")
    func relevant() {
        let root = URL(fileURLWithPath: "/tmp/livro")
        let got = BookFolderWatcher.relevant([
            "/tmp/livro/proj/issues/APP-1.md", "/private/tmp/livro/proj/board.md", "/tmp/livro/mapa.canvas",
            "/tmp/livro/.git/index", "/tmp/livro/.lumi/book.yaml", "/tmp/livro/proj/.APP-1.md.swp",
            "/tmp/livro/img.png", "/tmp/outro/x.md", "/tmp/livro",
        ], root: root)
        #expect(got == ["proj/issues/APP-1.md", "proj/board.md", "mapa.canvas"])
    }

    @Test("a change touches the projects whose folder holds it")
    func touched() {
        let projects = ["app/project.md", "site/project.md", "app/sub/project.md"]
        #expect(BookFolderWatcher.projectsTouched(by: ["app/issues/APP-3.md"], projects: projects) == ["app/project.md"])
        #expect(BookFolderWatcher.projectsTouched(by: ["app/sub/x.md"], projects: projects) == ["app/project.md", "app/sub/project.md"])
        #expect(BookFolderWatcher.projectsTouched(by: ["solta.md"], projects: projects).isEmpty)
        #expect(BookFolderWatcher.projectsTouched(by: ["solta.md"], projects: ["project.md"]) == ["project.md"])
    }

    @Test("FSEvents: an outside write arrives once, debounced, as book paths")
    @MainActor
    func live() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("proj/issues"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Batches()
        let w = BookFolderWatcher(root: dir, debounce: 0.2) { box.add($0) }
        #expect(w.start())
        defer { w.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try "a".write(to: dir.appendingPathComponent("proj/issues/APP-1.md"), atomically: true, encoding: .utf8)
        try "b".write(to: dir.appendingPathComponent("proj/issues/APP-1.md"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("proj/ignored.txt"), atomically: true, encoding: .utf8)
        for _ in 0..<100 where box.all.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(box.all.count == 1)
        #expect(box.all.first == ["proj/issues/APP-1.md"])
    }

    @MainActor
    final class Batches {
        var all: [Set<String>] = []
        func add(_ s: Set<String>) { all.append(s) }
    }
}
