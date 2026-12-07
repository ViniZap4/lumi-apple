import Foundation
import Testing
@testable import LumiKit

@MainActor
private final class FakeDoc: PoolableSession {
    var text: String
    var writes = 0
    let url: URL
    var isPoolUsable: Bool { true }
    init(url: URL) { self.url = url; text = (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    func save() { writes += 1; try? text.write(to: url, atomically: true, encoding: .utf8) }
    func destroy() {}
}

@MainActor
@Suite struct SharedLocalDocsTests {
    @Test func twoWindowsShareOneBufferAndSaveOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("n.md")
        try "base".write(to: file, atomically: true, encoding: .utf8)
        let pools = SharedSessionPools<FakeDoc>()
        pools.join(root: dir.path); pools.join(root: dir.path)   // windows A and B
        let a = pools.pool(forRoot: dir.path).acquire("n.md") { FakeDoc(url: file) }
        let b = pools.pool(forRoot: dir.path).acquire("n.md") { FakeDoc(url: file) }
        #expect(a === b)
        a.text += "+A"
        #expect(b.text == "base+A")
        b.text += "+B"
        b.save()
        #expect(try String(contentsOf: file, encoding: .utf8) == "base+A+B")
        #expect(a.writes == 1)
        // The first window to leave does not clear the other's documents.
        #expect(pools.leave(root: dir.path) == false)
        #expect(pools.pool(forRoot: dir.path).peek("n.md") === a)
        #expect(pools.leave(root: dir.path))
        // A different book root has its own pool.
        #expect(pools.pool(forRoot: dir.path + "-other").peek("n.md") == nil)
    }
}
