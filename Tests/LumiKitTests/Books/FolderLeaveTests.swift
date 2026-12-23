import Foundation
import Testing
@testable import LumiKit

/// Notes that left the account's sight (SPEC-ENTERPRISE §8.8, T24): what is
/// in the folder of a bound book never goes back up by itself.
@Suite("Bound folder: notes that left", .serialized)
struct FolderLeaveTests {
    typealias M = FolderMirrorTests

    enum Way: String, CaseIterable, Sendable { case hidden, deleted, gone }

    static func file(_ id: String, _ body: String) -> String { "---\nid: \(id)\n---\n\n\(body)\n" }

    /// A book with `s.md`, edited here or not, that then leaves.
    private func leave(_ way: Way, edited: Bool) async throws -> (URL, FakeMirrorServer, M.Box, FolderMirrorStats) {
        let root = makeTempDir("leave"), s = FakeMirrorServer(), box = M.Box()
        await s.put("s", "s.md", "segredo\n")
        await s.put("a", "a.md", "a\n")
        try await M.pass(root, s, box)
        if edited { writeFile(root, "s.md", Self.file("s", "segredo e mais")) }
        switch way {
        case .hidden: await s.delete("s", reason: "hidden")
        case .deleted: await s.delete("s", reason: "deleted")
        case .gone: await s.forget("s")
        }
        return (root, s, box, try await M.pass(root, s, box))
    }

    private func check(_ way: Way, _ st: FolderMirrorStats, _ path: String, _ note: Comment) {
        #expect(st.sent == 0, note)
        #expect(st.asking == (way == .deleted ? [path: "s"] : [:]), note)
        #expect(st.unsynced == (way == .deleted ? [] : [path]), note)
    }

    @Test("edited here, then hidden, deleted, or not there after a 410: it stays, is told, and is never sent", arguments: Way.allCases)
    func dirty(way: Way) async throws {
        let (root, s, box, st) = try await leave(way, edited: true)
        defer { try? FileManager.default.removeItem(at: root) }
        check(way, st, "s.md", "the same pass")
        // The next ones, from the disk, and after more edits.
        for n in 0..<2 {
            box.cache = try JSONDecoder().decode(FolderMirrorCache.self, from: JSONEncoder().encode(box.cache))
            check(way, try await M.pass(root, s, box), "s.md", "pass \(n)")
            writeFile(root, "s.md", Self.file("s", "segredo e mais \(n)"))
        }
        #expect(await s.imports.isEmpty)
        #expect(M.read(root, "s.md") == Self.file("s", "segredo e mais 1"))
        #expect(String(decoding: try JSONEncoder().encode(box.cache), as: UTF8.self).contains("segredo") == false, "only hashes are kept")
    }

    @Test("a clean file: deleted goes, hidden and not there stay; restored from a backup it is not sent", arguments: Way.allCases)
    func restored(way: Way) async throws {
        let (root, s, box, st) = try await leave(way, edited: false)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect((M.read(root, "s.md") == nil) == (way == .deleted) && st.deleted == (way == .deleted ? 1 : 0))
        try? FileManager.default.removeItem(at: root.appendingPathComponent("s.md"))
        try await M.pass(root, s, box)
        // As it was; without its id at its place; its text under any name.
        for (path, text) in [("s.md", Self.file("s", "segredo")), ("s.md", "outra versão\n"), ("velho/s.md", Self.file("s", "de antes")),
                             ("copia.md", "segredo\n"), ("copia.md", Self.file("nova", "segredo"))] {
            writeFile(root, path, text)
            check(way, try await M.pass(root, s, box), path, "\(path): \(text)")
            try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        }
        #expect(await s.imports.isEmpty)
        // A note of its own goes, at that place too.
        writeFile(root, "s.md", Self.file("minha", "nada a ver"))
        #expect(try await M.pass(root, s, box).sent == 1)
        #expect(box.cache.left?["s"] != nil, "another note at the path clears nothing")
    }

    @Test("what was written here after it left is not sent as a copy either")
    func copiedLater() async throws {
        let (root, s, box, _) = try await leave(.hidden, edited: true)
        defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "s.md", Self.file("s", "segredo, terceira versão"))
        writeFile(root, "b.md", "segredo, terceira versão\n")
        #expect(try await M.pass(root, s, box).unsynced.sorted() == ["b.md", "s.md"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("s.md"))
        #expect(try await M.pass(root, s, box).unsynced == ["b.md"])
        #expect(await s.imports.isEmpty)
    }

    @Test("an empty note that left does not hold other empty notes")
    func empty() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("s", "s.md", "")
        try await M.pass(root, s, box)
        await s.delete("s", reason: "hidden")
        writeFile(root, "vazia.md", Self.file("vazia", ""))
        #expect(try await M.pass(root, s, box).sent == 1)
    }

    @Test("listed again: a file nobody touched follows the server, an edited one stays; both are synced", arguments: [false, true])
    func back(edited: Bool) async throws {
        let (root, s, box, _) = try await leave(.hidden, edited: edited)
        defer { try? FileManager.default.removeItem(at: root) }
        await s.put("s", "s.md", "de volta\n")
        let st = try await M.pass(root, s, box)
        #expect(box.cache.left == nil && st.unsynced.isEmpty && st.asking.isEmpty)
        #expect(M.read(root, "s.md") == Self.file("s", edited ? "segredo e mais" : "de volta"))
        #expect(st.dirty == (edited ? ["s.md"] : []))
    }

    @MainActor
    @Test("deleted and edited here: it goes up when the person says so; a hidden one never does")
    func agreed() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache")
        defer { for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        for id in ["d", "h"] { await s.put(id, id + ".md", id + "\n") }
        let hub = FolderMirrorHub(cacheDir: dir) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        hub.trigger("b"); await hub.idle()
        for id in ["d", "h"] { writeFile(root, id + ".md", Self.file(id, "meu " + id)) }
        await s.delete("d", reason: "deleted")
        await s.delete("h", reason: "hidden")
        hub.trigger("b"); await hub.idle()
        #expect(try hub.lastResult["b"]?.get().asking == ["d.md": "d"])
        #expect(await s.imports.isEmpty)
        // The hidden one is not in what may go, whoever asks.
        hub.sendAgain("b", files: try #require(try hub.lastResult["b"]?.get().left)); await hub.idle()
        #expect(await s.realImports.flatMap(\.notes).map(\.path) == ["d.md"])
        #expect(await s.notes["d"]?.body.contains("meu d") == true)
    }

    @MainActor
    @Test("not there, and nobody knows why: listed with its path and reason; it goes up when the person says so")
    func unknown() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache")
        defer { for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        await s.put("g", "sub/g.md", "g\n")
        let hub = FolderMirrorHub(cacheDir: dir) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        hub.trigger("b"); await hub.idle()
        await s.forget("g")
        hub.trigger("b"); await hub.idle()
        let left = try #require(try hub.lastResult["b"]?.get().left)
        #expect(left.map(\.path) == ["sub/g.md"] && left.map(\.reason) == [.unknown])
        #expect(await s.imports.isEmpty)
        hub.sendAgain("b", files: left); await hub.idle()
        #expect(await s.realImports.flatMap(\.notes).map(\.path) == ["sub/g.md"])
        #expect(try hub.lastResult["b"]?.get().left == [])
        for r in [FolderMirrorCache.Left.Reason.hidden, .rekeyed] { #expect(!FolderLeft(path: "a", noteID: "a", reason: r).maySend) }
    }

    @Test("M2: the file's id changed in place, and the note hidden in the same pass: its text does not go up as another note", arguments: [Way.hidden, .deleted])
    func idChanged(way: Way) async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("s", "s.md", "segredo\n")
        try await M.pass(root, s, box)
        writeFile(root, "s.md", Self.file("nova", "segredo"))
        await s.delete("s", reason: way.rawValue)
        for n in 0..<2 { check(way, try await M.pass(root, s, box), "s.md", "pass \(n)") }
        #expect(await s.imports.isEmpty)
        #expect(M.read(root, "s.md") == Self.file("nova", "segredo"))
    }

    @Test("M2: a pass that stops halfway does not forget the record either")
    func idChangedStopped() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("s", "s.md", "segredo\n")
        try await M.pass(root, s, box)
        writeFile(root, "s.md", Self.file("nova", "segredo"))
        await s.put("z", "z.md", "z\n")
        await s.answer("z", .transient("HTTP 500"))
        await #expect(throws: FolderMirrorError.self) { try await M.pass(root, s, box) }
        #expect(box.cache.replaced?["s"]?.hash.isEmpty == false)
        await s.answer("z", nil)
        await s.delete("s", reason: "hidden")
        #expect(try await M.pass(root, s, box).unsynced == ["s.md"])
        #expect(await s.imports.isEmpty)
    }

    @Test("M2: the id changed in one pass, and the note hidden in a later one, or its own id back")
    func idChangedBefore() async throws {
        for back in [false, true] {
            let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
            let s = FakeMirrorServer(), box = M.Box()
            await s.put("s", "s.md", "segredo\n")
            try await M.pass(root, s, box)
            writeFile(root, "s.md", Self.file("nova", "segredo"))
            try await M.pass(root, s, box)
            box.cache = try JSONDecoder().decode(FolderMirrorCache.self, from: JSONEncoder().encode(box.cache))
            #expect(box.cache.notes["s"] == nil && box.cache.replaced?["s"] != nil)
            if back {
                writeFile(root, "s.md", Self.file("s", "segredo"))
                await s.put("s", "s.md", "outro\n")
                #expect(try await M.pass(root, s, box).written == 1)
                #expect(box.cache.replaced == nil && M.read(root, "s.md") == Self.file("s", "outro"))
            } else {
                await s.delete("s", reason: "hidden")
                #expect(try await M.pass(root, s, box).unsynced == ["s.md"])
                #expect(box.cache.replaced == nil && box.cache.left?["s"] != nil)
            }
            #expect(await s.realImports.isEmpty)
        }
    }

    @MainActor
    @Test("agreed, and the server refuses the file: it is listed again; the text of a hidden note does not go with it")
    func agreedRefused() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache")
        defer { for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        for id in ["g", "k", "h"] { await s.put(id, id + ".md", "texto \(id)\n") }
        let hub = FolderMirrorHub(cacheDir: dir) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        hub.trigger("b"); await hub.idle()
        await s.delete("h", reason: "hidden")
        hub.trigger("b"); await hub.idle()
        for id in ["g", "k"] { await s.forget(id) }
        // `k` has the hidden text: listed as hidden, and not to be sent.
        writeFile(root, "k.md", Self.file("k", "texto h"))
        hub.trigger("b"); await hub.idle()
        func left() throws -> [FolderLeft] { try hub.lastResult["b"]?.get().left ?? [] }
        #expect(try left().first { $0.path == "k.md" }?.reason == .hidden)
        // Another note has the place now, and somebody says `k` may go.
        await s.put("outra", "g.md", "outra\n")
        let said = try left().map { FolderLeft(path: $0.path, noteID: $0.noteID, reason: .unknown, sha: $0.sha, server: $0.server, vault: $0.vault) }
        hub.sendAgain("b", files: said); await hub.idle()
        #expect(try left().first { $0.path == "g.md" }?.reason == .unknown)
        #expect(try left().first { $0.path == "k.md" }?.reason == .hidden)
        #expect(await s.realImports.isEmpty)
    }

    enum After: String, CaseIterable, Sendable { case copy, edit, server }

    /// `g.md`, whose note is not on the server and nobody knows why.
    @MainActor
    private final class Agreement {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache"), s = FakeMirrorServer()
        var server = "https://s", notSent = 0
        private(set) var hub: FolderMirrorHub!

        init() async {
            hub = FolderMirrorHub(cacheDir: dir) { [unowned self] _ in .init(root: root, api: s, vaultID: "v", serverURL: server, sendNew: true) }
            hub.onNotSent = { [unowned self] _ in notSent += 1 }
            await s.put("g", "g.md", "texto\n")
            await pass()
            await s.forget("g")
            await pass()
        }

        func pass() async { hub.trigger("b"); await hub.idle() }
        func left() throws -> [FolderLeft] { try hub.lastResult["b"]?.get().left ?? [] }
        func end() { hub.stopAll(); for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
    }

    @MainActor
    @Test("H1: a pass that failed takes the agreement with it: later ones send nothing, and all is listed again", arguments: After.allCases)
    func agreementEnds(after: After) async throws {
        let a = await Agreement(); defer { a.end() }
        let listed = try a.left()
        #expect(listed.map(\.path) == ["g.md"] && listed.first?.sha.count == 64)
        await a.s.setDown(true)
        a.hub.sendAgain("b", files: listed); await a.hub.idle()
        #expect(throws: FolderMirrorError.self) { try a.left() }
        #expect(a.notSent == 1)
        await a.s.setDown(false)
        switch after {
        case .copy: writeFile(a.root, "copia.md", "texto\n")
        case .edit: writeFile(a.root, "g.md", Self.file("g", "o que ninguém viu"))
        case .server: a.server = "https://outro"
        }
        for _ in 0..<2 { await a.pass() }
        #expect(try a.left().map(\.path).sorted() == (after == .copy ? ["copia.md", "g.md"] : ["g.md"]))
        #expect(await a.s.realImports.isEmpty)
        // What was listed then is not what is there now, or not that server's.
        if after != .copy {
            a.hub.sendAgain("b", files: listed); await a.hub.idle()
            #expect(try a.left().map(\.path) == ["g.md"] && a.notSent == 2)
            #expect(await a.s.realImports.isEmpty)
        }
    }

    @MainActor
    @Test("H1: edited between the list and the confirmation: listed again as it is now, and goes only when that is confirmed")
    func editedBeforeConfirming() async throws {
        let a = await Agreement(); defer { a.end() }
        let listed = try a.left()
        writeFile(a.root, "g.md", Self.file("g", "mudou"))
        a.hub.sendAgain("b", files: listed); await a.hub.idle()
        let now = try a.left()
        #expect(now.map(\.path) == ["g.md"] && now != listed && a.notSent == 1)
        #expect(await a.s.realImports.isEmpty)
        a.hub.sendAgain("b", files: now); await a.hub.idle()
        #expect(await a.s.realImports.flatMap(\.notes).map(\.path) == ["g.md"])
        #expect(a.notSent == 1)
    }

    @MainActor
    @Test("H1: a copy that was not listed does not go with the one that was, then or later")
    func unlistedCopy() async throws {
        let a = await Agreement(); defer { a.end() }
        let listed = try a.left()
        writeFile(a.root, "copia.md", "texto\n")
        a.hub.sendAgain("b", files: listed); await a.hub.idle()
        #expect(try a.left().map(\.path) == ["copia.md"])
        for _ in 0..<2 {
            await a.pass()
            #expect(try a.hub.lastResult["b"]?.get().holding.map(\.path) == ["copia.md"], "still listed, in the details")
        }
        #expect(await a.s.realImports.flatMap(\.notes).map(\.path) == ["g.md"])
    }

    @MainActor
    @Test("H1: with no pass coming, because the server asked for time, the agreement is over too")
    func agreementPaused() async throws {
        let a = await Agreement(); defer { a.end() }
        let listed = try a.left()
        await a.s.setWait(600)
        await a.pass()
        a.hub.sendAgain("b", files: listed)
        #expect(!a.hub.isRunning("b") && a.notSent == 1)
        await a.s.setWait(0)
        a.server = "https://outro"
        await a.pass()
        #expect(await a.s.realImports.isEmpty)
    }

    @MainActor
    @Test("L2: a temporary name too young to touch gets another pass later")
    func youngLater() async throws {
        let a = await Agreement(); defer { a.end() }
        writeFile(a.root, ".lumi-x.md.0123abcd.tmp", "meu\n")
        a.hub.laterDelay = 0.05
        var passes = 0
        a.hub.onPass = { _, _ in passes += 1 }
        await a.pass()
        for _ in 0..<200 where passes < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(passes >= 2)
    }

    @MainActor
    @Test("the server asked for time: said until when; another server is not made to wait")
    func pausedServer() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache")
        defer { for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        await s.setWait(600)
        var server = "https://s", told: [Date?] = []
        let hub = FolderMirrorHub(cacheDir: dir) { _ in .init(root: root, api: s, vaultID: "v", serverURL: server, sendNew: true) }
        hub.onPause = { _, until in told.append(until) }
        defer { hub.stopAll() }
        hub.trigger("b"); await hub.idle()
        #expect(told.count == 1 && (told.first ?? nil).map { $0.timeIntervalSinceNow > 500 } == true)
        hub.trigger("b")
        #expect(!hub.isRunning("b") && told.count == 1)
        await s.setWait(0)
        server = "https://outro"
        hub.trigger("b")
        #expect(hub.isRunning("b") && told.count == 2 && told.last == .some(nil))
        await hub.idle()
        #expect(told.count == 2)
    }

    @MainActor
    @Test("the list is owed until the cache that came of it is on disk")
    func owedUntilSaved() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache")
        defer { for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        // A folder where the cache's file goes: it cannot be written.
        let block = FolderMirrorCache.fileURL(dir: dir, bookID: "b")
        try FileManager.default.createDirectory(at: block.appendingPathComponent("x"), withIntermediateDirectories: true)
        let hub = FolderMirrorHub(cacheDir: dir) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        let owed = FolderMirrorHub.owedURL(dir, "b").path
        hub.foldersChanged("b"); await hub.idle()
        #expect(FileManager.default.fileExists(atPath: owed))
        try FileManager.default.removeItem(at: block)
        hub.trigger("b"); await hub.idle()
        #expect(!FileManager.default.fileExists(atPath: owed))
    }

    // MARK: Texts under a temporary name

    @Test("the app stopped halfway: what the server has goes; any other text gets a name, is told once and is not sent as it is")
    func leftovers() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        for id in ["a", "b", "c"] { await s.put(id, id + ".md", "um\n") }
        try await M.pass(root, s, box)
        writeFile(root, ".lumi-a.md.0123abcd.tmp", Self.file("a", "um")) // the text before a change
        writeFile(root, ".lumi-b.md.0123abcd.tmp", "---\nid: b\n---\n\ndo") // the start of the next one
        writeFile(root, ".lumi-c.md.0123abcd.tmp", Self.file("c", "meu texto"))
        writeFile(root, ".lumi-solta.md.0123abcd.tmp", "sem id\n")
        writeFile(root, ".lumi-outro.tmp", "de outro programa")
        await s.put("b", "b.md", "dois\n")
        // Another device may be writing them now.
        func temps() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") } }
        #expect(try await M.pass(root, s, box).held.isEmpty)
        #expect(try temps().count == 5)
        await s.put("a", "a.md", "dois\n") // what was the server's then still is no one's text
        #expect(try await M.pass(root, s, box).held.isEmpty)
        #expect(try temps().count == 5)
        let mirror = FolderMirror(root: root, api: s, cache: box.cache)
        // The disk's clock, behind: nothing is touched, and that is told.
        mirror.files.now = { Int(Date().timeIntervalSince1970) - 700 }
        let odd = try await mirror.run()
        #expect(odd.agelessTemps == 4 && odd.held.isEmpty && !odd.hasYoungTemps)
        #expect(try await mirror.run().agelessTemps == 0, "told once for each file")
        #expect(try temps().count == 5)
        mirror.files.now = { Int(Date().timeIntervalSince1970) + 700 }
        let st = try await mirror.run()
        box.cache = mirror.cache
        #expect(st.held.sorted() == ["c (2).md", "solta.md"])
        #expect(M.read(root, "c.md") == Self.file("c", "um") && M.read(root, "c (2).md") == Self.file("c", "meu texto"))
        #expect(M.read(root, "solta.md") == "sem id\n" && M.read(root, "b.md") == Self.file("b", "dois"))
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.filter { $0.hasPrefix(".") } == [".lumi-outro.tmp"] && !names.contains("a (2).md"))
        #expect(try await M.pass(root, s, box).held.isEmpty)
        #expect(await s.imports.isEmpty)
        writeFile(root, "solta.md", "sem id, e continuei\n")
        #expect(try await M.pass(root, s, box).sent == 1)
    }

    @Test("M2: the age of a temporary name is told by the book's own disk, and nothing stays behind for it")
    func diskAge() throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        var files = BookFiles(root: root)
        #expect(files.leftovers().isEmpty)
        writeFile(root, ".lumi-a.md.0123abcd.tmp", "a\n")
        #expect(files.leftovers().map(\.age) == [.young])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [".lumi-a.md.0123abcd.tmp"])
        for (now, age) in [(700, .old), (300, .young), (-700, .unknown)] as [(Int, BookFiles.Leftover.Age)] {
            files.now = { Int(Date().timeIntervalSince1970) + now }
            #expect(files.leftovers().map(\.age) == [age])
        }
        files.now = { nil }
        #expect(files.leftovers().map(\.age) == [.unknown])
        // Its own files from a pass that stopped go once old, and only those.
        for (name, text) in [(".lumi-0123abcd.tmp", ""), (".lumi-0123abce.tmp", "x"), (".lumi-outro.tmp", "")] { writeFile(root, name, text) }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() }
        files.now = { Int(Date().timeIntervalSince1970) + 300 }
        _ = files.leftovers()
        #expect(try names().count == 4)
        files.now = { Int(Date().timeIntervalSince1970) + 700 }
        _ = files.leftovers()
        #expect(try names() == [".lumi-0123abce.tmp", ".lumi-a.md.0123abcd.tmp", ".lumi-outro.tmp"])
    }

    @Test("a name too long for a temporary one is shortened, and the text comes back under that")
    func longLeftover() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let long = String(repeating: "ã", count: 60) + String(repeating: "b", count: 120) + ".md", short = BookFiles.short(long)
        #expect(long.utf8.count > 200 && short.utf8.count <= 200 && short.hasSuffix(".md") && BookFiles.short(short) == short && BookFiles.short("a.md") == "a.md")
        writeFile(root, ".lumi-" + short + ".0123abcd.tmp", "meu texto\n")
        let mirror = FolderMirror(root: root, api: FakeMirrorServer(), cache: M.Box().cache)
        mirror.files.now = { Int(Date().timeIntervalSince1970) + 700 }
        #expect(try await mirror.run().held == [short])
        #expect(M.read(root, short) == "meu texto\n")
    }

    @Test("saved twice while the server's text was put in place: both texts stay, and the second is told")
    func savedMeanwhile() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "um\n")
        try await M.pass(root, s, box)
        await s.put("a", "a.md", "dois\n")
        let mirror = FolderMirror(root: root, api: s, cache: box.cache)
        mirror.files.meanwhile = { m in writeFile(root, "a.md", Self.file("a", m == .swap ? "meu" : "meu, de novo")) }
        let st = try await mirror.run()
        #expect(st.dirty == ["a.md"] && st.held == ["a (2).md"])
        #expect(M.read(root, "a.md") == Self.file("a", "meu") && M.read(root, "a (2).md") == Self.file("a", "meu, de novo"))
        #expect(await s.imports.isEmpty)
    }

    @MainActor
    @Test("a folder rule with no entry in /changes: the list is read again, owed until it is")
    func rule() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache")
        defer { for u in [root, dir] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        for id in ["a", "s"] { await s.put(id, id + ".md", id + "\n") }
        let hub = FolderMirrorHub(cacheDir: dir) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        hub.trigger("b"); await hub.idle()
        await s.vanish("s")
        await s.answer("s", .transient("HTTP 500"))
        hub.foldersChanged("b"); await hub.idle()
        func cache() -> FolderMirrorCache { .load(dir: dir, bookID: "b", vaultID: "v", serverURL: "https://s") }
        #expect(cache().unsure == ["s"])
        #expect(!FileManager.default.fileExists(atPath: FolderMirrorHub.owedURL(dir, "b").path))
        await s.answer("s", nil)
        hub.trigger("b"); await hub.idle()
        #expect(cache().left?["s"] != nil && M.read(root, "s.md") != nil)
        #expect(await s.imports.isEmpty)
    }

    @Test("rekeyed: the record moves, only the id line of the file changes, and the old id never goes up")
    func rekeyed() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        for id in ["limpa", "minha"] { await s.put(id, id + ".md", "texto \(id)\n") }
        try await M.pass(root, s, box)
        writeFile(root, "minha.md", "---\nid: minha # a\ncor: azul\n---\n\neditado\n")
        await s.rekey("limpa", "n1", "Fechada/limpa.md")
        await s.rekey("minha", "n2", "Fechada/minha.md")
        let st = try await M.pass(root, s, box)
        #expect(M.read(root, "Fechada/limpa.md") == Self.file("n1", "texto limpa") && M.read(root, "limpa.md") == nil)
        let mine = try #require(M.read(root, "minha.md"))
        #expect(mine.hasPrefix("---\nid: n2") && mine.hasSuffix("\ncor: azul\n---\n\neditado\n"))
        #expect(st.dirty == ["minha.md"] && st.unsynced.isEmpty)
        #expect(Set(box.cache.notes.keys) == ["n1", "n2"])
        writeFile(root, "limpa.md", Self.file("limpa", "texto limpa"))
        #expect(try await M.pass(root, s, box).unsynced == ["limpa.md"])
        #expect(await s.imports.isEmpty)
    }

    @Test("another note put at a known place: the record lets go, and the server's note does not touch it")
    func replacedFile() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "a\n")
        try await M.pass(root, s, box)
        writeFile(root, "a.md", Self.file("outra", "outra nota"))
        await s.delete("a")
        let st = try await M.pass(root, s, box)
        #expect(st.deleted == 0 && st.sent == 1 && M.read(root, "a.md") == Self.file("outra", "outra nota"))
        #expect(box.cache.notes["a"] == nil && box.cache.notes["outra"]?.path == "a.md")
    }

    // MARK: Headers

    @Test("first contact: the same properties written another way are the same", arguments: [
        ("id: a\nmapa:\n  b: 2\n  a:\n    - y: [1, 2]\n      x: um\n", true),
        ("mapa: {a: [{x: um, y: [1, 2]}], b: 2}\n", true),
        ("mapa:\n  b: 3\n  a:\n    - y: [1, 2]\n      x: um\n", false),
        ("id: outra\nmapa:\n  b: 2\n  a:\n    - y: [1, 2]\n      x: um\n", false),
    ])
    func nested(header: String, same: Bool) {
        let c = RemoteNoteContent(id: "a", vaultID: UUID(), path: "a.md", body: "x\n", frontmatter: .object([
            "mapa": .object(["b": .number(2), "a": .array([.object(["x": .string("um"), "y": .array([.number(1), .number(2)])])])]),
        ]))
        #expect(FolderMirror.sameHeader("---\n" + header + "---\n\nx\n", c, rel: "a.md") == same)
    }

    @Test("dates: the same moment in any zone; a day is only itself", arguments: [
        ("2026-02-16T11:00:00-03:00", "2026-02-16T14:00:00Z", true), ("2026-02-16 14:00:00", "2026-02-16T14:00:00Z", true),
        ("2026-02-16T11:00:00.5-03:00", "2026-02-16T14:00:00Z", false), ("2026-02-16", "2026-02-16T00:00:00Z", true),
        ("2026-02-16", "2026-02-16", true), ("2026-02-16", "2026-02-16T03:00:00Z", false), ("\"2026-02-16\"", "2026-02-16T00:00:00Z", false),
        ("2026-02-15", "2026-02-16T00:00:00Z", false),
    ])
    func dates(mine: String, theirs: String, same: Bool) {
        let c = RemoteNoteContent(id: "a", vaultID: UUID(), path: "a.md", body: "x\n", frontmatter: .object(["id": .string("a"), "data": .string(theirs)]))
        #expect(FolderMirror.sameHeader("---\nid: a\ndata: \(mine)\n---\n\nx\n", c, rel: "a.md") == same)
    }

    @Test("numbers: only what lumi would write for the server's is the same", arguments: [
        ("3", 3.0, true), ("1.1", 1.1, true), ("-2", -2.0, true),
        ("1.10", 1.1, false), ("3.0", 3.0, false), ("9007199254740993", 9_007_199_254_740_992.0, false), ("1234567890123456", 1_234_567_890_123_456.0, false),
    ])
    func numbers(mine: String, theirs: Double, same: Bool) {
        let c = RemoteNoteContent(id: "a", vaultID: UUID(), path: "a.md", body: "x\n", frontmatter: .object(["id": .string("a"), "n": .number(theirs)]))
        #expect(FolderMirror.sameHeader("---\nid: a\nn: \(mine)\n---\n\nx\n", c, rel: "a.md") == same)
    }

    @Test("a comment is the person's: the server never has it", arguments: [
        ("cor: azul # minha\n", false), ("# minha\ncor: azul\n", false), ("cor: azul\n", true), ("cor: \"azul\"\n", true),
    ])
    func comments(header: String, same: Bool) {
        let c = RemoteNoteContent(id: "a", vaultID: UUID(), path: "a.md", body: "x\n", frontmatter: .object(["id": .string("a"), "cor": .string("azul")]))
        #expect(FolderMirror.sameHeader("---\nid: a\n" + header + "---\n\nx\n", c, rel: "a.md") == same)
    }

    @Test("files that stay changed are listed with the reason on every pass, until they are put right", arguments: [
        ("n: 1.10\n", FolderMirrorCache.HeaderFault.number), ("n: 1.1 # meu\n", .comment), ("n: 2\n", .other),
    ])
    func differs(header: String, why: FolderMirrorCache.HeaderFault) async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "a.md", "---\nid: a\n" + header + "---\n\na\n")
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "a\n", props: ["n": .number(1.1)])
        for _ in 0..<2 { #expect(try await M.pass(root, s, box).differs == [FolderDiffers(path: "a.md", why: why)]) }
        writeFile(root, "a.md", "---\nid: a\nn: 1.1\n---\n\na\n")
        try await M.pass(root, s, box)
        #expect(try await M.pass(root, s, box).differs.isEmpty)
        #expect(box.cache.notes["a"]?.head?.isEmpty == false && box.cache.unsure == nil)
    }

    @Test("sent by the mirror: a header lumi would write another way is not the server's, so a change there loses no digit", arguments: [
        ("n: 9007199254740993\n", false), ("n: [1, {a: 1.10}]\n", false), ("n: 1 # um\n", false), ("n: [1, {a: 1.1}]\n", true), ("cor: azul\n", true),
    ])
    func sentHeader(header: String, asServer: Bool) async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box(), mine = "---\nid: a\n" + header + "---\n\na\n"
        writeFile(root, "a.md", mine)
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 1 && st.differs.isEmpty == asServer)
        #expect((box.cache.notes["a"]?.head?.isEmpty == false) == asServer)
        await s.put("a", "a.md", "b\n", props: ["n": .number(9_007_199_254_740_992)])
        try await M.pass(root, s, box)
        #expect((M.read(root, "a.md") == mine) == !asServer)
    }

    @Test("first contact with other properties: told, and never overwritten")
    func firstContactTold() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "a.md", "---\nid: a\ncor: azul\n---\n\na\n")
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        #expect(try await M.pass(root, s, M.Box()).dirty == ["a.md"])
    }

    @Test("records from before headers were kept are settled before the first pass, so the second still protects them")
    func oldRecordsTwice() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        for id in ["a", "b"] { await s.put(id, id + ".md", "um\n", props: ["status": .string("todo")]) }
        try await M.pass(root, s, box)
        for id in ["a", "b"] { box.cache.notes[id]?.head = nil }
        let mine = "---\nid: b\nstatus: doing\n---\n\num\n"
        writeFile(root, "b.md", mine)
        box.cache.lastSyncedAt = Date().addingTimeInterval(-60)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90)], ofItemAtPath: root.appendingPathComponent("a.md").path)
        try await M.pass(root, s, box) // nothing new: only the time of the last pass moves
        #expect(box.cache.notes["a"]?.head?.isEmpty == false && box.cache.notes["b"]?.head == "")
        for id in ["a", "b"] { await s.put(id, id + ".md", "dois\n", props: ["status": .string("todo")]) }
        let st = try await M.pass(root, s, box)
        #expect(st.written == 1 && st.dirty == ["b.md"] && M.read(root, "b.md") == mine)
    }

    // MARK: Asking

    @Test("the server asked for time: the notes not asked about yet wait")
    func pauses() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box(), ids = (0..<8).map { "n\($0)" }
        for id in ids { await s.put(id, id + ".md", id + "\n") }
        try await M.pass(root, s, box)
        await s.resync(leavingOut: Set(ids))
        for id in ids { await s.answer(id, .transient("HTTP 429")) }
        await s.setWait(30)
        let calls = await s.contentCalls
        try await M.pass(root, s, box)
        #expect(await s.contentCalls == calls + 1 && box.cache.unsure == Set(ids))
    }

    @Test("Retry-After: seconds or a date, an hour at most")
    func retryAfter() {
        let now = Date(timeIntervalSince1970: 1_771_250_400) // Mon, 16 Feb 2026 14:00:00 GMT
        #expect(LumiAPIClient.retryAfter("120", now: now) == 120)
        #expect(LumiAPIClient.retryAfter("Mon, 16 Feb 2026 14:02:00 GMT", now: now) == 120)
        #expect(LumiAPIClient.retryAfter("999999", now: now) == 3600)
        for h in [nil, "", "0", "-5", "logo"] { #expect(LumiAPIClient.retryAfter(h, now: now) == nil) }
    }

    // MARK: Old copies of notes that moved

    static func reload(_ box: M.Box) throws { box.cache = try JSONDecoder().decode(FolderMirrorCache.self, from: JSONEncoder().encode(box.cache)) }

    @Test("id_retired: held with the server's code, asked once, and told as an old copy; another id goes up")
    func retired() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        writeFile(root, "velha.md", Self.file("velha", "texto"))
        writeFile(root, "outra.md", Self.file("outra", "texto dois"))
        await s.refuse("velha.md", with: "id_retired")
        await s.refuse("outra.md", with: "Not a code: /Users/x")
        let expected = [FolderHeld(path: "outra.md"), FolderHeld(path: "velha.md", code: "id_retired")]
        #expect(expected.map(\.isOldCopy) == [false, true])
        for _ in 0..<3 {
            #expect(try await M.pass(root, s, box).holding == expected)
            try Self.reload(box)
        }
        #expect(await s.dryImports.count == 1)
        #expect(await s.realImports.isEmpty)
        // A copy without the id, as the text on the screen says.
        writeFile(root, "minha.md", "texto\n")
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 1 && st.holding == expected)
        // The file changed: the old answer is not about it any more.
        await s.refuse("velha.md", with: nil)
        writeFile(root, "velha.md", Self.file("nova", "texto"))
        #expect(try await M.pass(root, s, box).holding == [FolderHeld(path: "outra.md")])
        #expect(box.cache.heldWhy == nil)
    }

    @Test("a whole import refused: its code is kept for each file")
    func refusedImport() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        writeFile(root, "a.md", "a\n")
        await s.answerImports(.refused(status: 403, code: "read_only"))
        #expect(try await M.pass(root, s, box).holding == [FolderHeld(path: "a.md", code: "read_only")])
    }

    @Test("id_retired for a file the person agreed to send: known as an old copy from then on, and not offered again")
    func retiredAfterAgreeing() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("g", "g.md", "g\n")
        try await M.pass(root, s, box)
        await s.forget("g")
        let listed = try await M.pass(root, s, box).left
        #expect(listed.map(\.reason) == [.unknown])
        await s.refuse("g.md", with: "id_retired")
        let (cache, result) = await FolderMirror.pass(root: root, api: s, cache: box.cache, agreed: Set(listed))
        let left = try result.get().left
        #expect(left.map(\.path) == ["g.md"] && left.map(\.reason) == [.rekeyed] && !left.contains(where: \.maySend))
        box.cache = cache
        #expect(try await M.pass(root, s, box).left.map(\.reason) == [.rekeyed])
        #expect(await s.realImports.isEmpty)
    }

    @Test("open here with unsaved text, moved into a restricted folder with a new id, then saved at the old place: never a new note", arguments: [true, false], ["a", "outro"])
    func savedAfterRekey(hasID: Bool, id: String) async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.name("a.md", id)
        writeFile(root, "a.md", hasID ? Self.file(id, "texto") : "texto\n")
        #expect(try await M.pass(root, s, box).sent == 1)
        await s.rekey(id, "n1", "Fechada/a.md")
        #expect(try await M.pass(root, s, box).moved == 1)
        for n in 0..<2 {
            writeFile(root, "a.md", hasID ? Self.file(id, "texto e mais \(n)") : "texto e mais \(n)\n")
            try Self.reload(box)
            #expect(try await M.pass(root, s, box).left.map(\.reason) == [.rekeyed])
        }
        #expect(await s.realImports.count == 1)
        #expect(M.read(root, "a.md")?.contains("texto e mais 1") == true)
    }

    @Test("the same with the id it had: held as an old copy, and after the note is hidden too", arguments: [true, false], ["a", "outro"])
    func savedAfterMove(hasID: Bool, id: String) async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.name("a.md", id)
        writeFile(root, "a.md", hasID ? Self.file(id, "texto") : "texto\n")
        #expect(try await M.pass(root, s, box).sent == 1)
        await s.put(id, "Fechada/a.md", "texto\n")
        #expect(try await M.pass(root, s, box).moved == 1)
        for n in 0..<2 {
            writeFile(root, "a.md", hasID ? Self.file(id, "texto e mais \(n)") : "texto e mais \(n)\n")
            try Self.reload(box)
            let st = try await M.pass(root, s, box)
            #expect(st.holding == [FolderHeld(path: "a.md", isOldCopy: true)] && st.sent == 0)
        }
        await s.delete(id, reason: "hidden")
        let st = try await M.pass(root, s, box)
        #expect(st.unsynced.contains("a.md") && st.sent == 0)
        #expect(await s.realImports.count == 1)
        // Another note, with an id of its own, is free to be there.
        writeFile(root, "a.md", Self.file("minha", "nada a ver"))
        #expect(try await M.pass(root, s, box).sent == 1)
    }

    @Test("M1: the server gave another id than the file says: saved again at the old place it is still that note's",
          arguments: [("007", "7", true), ("minha", "x9", true), ("minha", "x9", false)])
    func savedWithOtherName(named: String, server: String, isMissing: Bool) async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.name("a.md", server)
        writeFile(root, "a.md", Self.file(named, "texto"))
        #expect(try await M.pass(root, s, box).sent == 1)
        #expect(box.cache.notes[server]?.names?.count == 1)
        await s.put(server, "Fechada/a.md", "texto\n")
        // Moved with the note, or written new where it is now.
        if isMissing { try FileManager.default.removeItem(at: root.appendingPathComponent("a.md")) }
        try await M.pass(root, s, box)
        #expect(M.read(root, "Fechada/a.md") != nil && M.read(root, "a.md") == nil)
        for n in 0..<2 {
            writeFile(root, "a.md", Self.file(named, "texto e mais \(n)"))
            try Self.reload(box)
            let st = try await M.pass(root, s, box)
            #expect(st.holding == [FolderHeld(path: "a.md", isOldCopy: true)] && st.sent == 0)
        }
        await s.delete(server, reason: "hidden")
        let st = try await M.pass(root, s, box)
        #expect(st.unsynced.contains("a.md") && st.sent == 0)
        #expect(await s.realImports.count == 1)
        let kept = String(decoding: try JSONEncoder().encode(box.cache.vacated), as: UTF8.self)
        #expect(!kept.contains("a.md") && !kept.contains("minha"), "only hashes of the place and of the other id")
    }

    @Test("M1: hidden where it is, the file with its other id does not go up")
    func hiddenWithOtherName() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.name("a.md", "7")
        writeFile(root, "a.md", Self.file("007", "texto"))
        try await M.pass(root, s, box)
        await s.delete("7", reason: "hidden")
        for n in 0..<2 {
            let st = try await M.pass(root, s, box)
            #expect(st.unsynced == ["a.md"] && st.sent == 0)
            writeFile(root, "a.md", Self.file("007", "texto e mais \(n)"))
            try Self.reload(box)
        }
        #expect(await s.realImports.count == 1)
    }

    @Test("L3: two notes had the place in turn: a file with no id there is the hidden one's; a year later the place is free")
    func sharedPlace() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        for (id, to) in [("um", "Fechada/um.md"), ("dois", "dois.md")] {
            await s.put(id, "a.md", id + "\n")
            try await M.pass(root, s, box)
            await s.put(id, to, id + "\n")
            try await M.pass(root, s, box)
        }
        #expect(box.cache.vacated?.values.map { $0.map(\.note) } == [["um", "dois"]])
        await s.delete("um", reason: "hidden")
        writeFile(root, "a.md", "de quem?\n")
        var st = try await M.pass(root, s, box)
        #expect(st.left.first { $0.path == "a.md" }?.reason == .hidden && st.sent == 0)
        await s.put("tres", "b.md", "tres\n")
        try await M.pass(root, s, box)
        await s.put("tres", "c.md", "tres\n")
        try await M.pass(root, s, box)
        let old = Date().addingTimeInterval(-FolderMirror.placeAge - 60)
        box.cache.vacated = box.cache.vacated?.mapValues { $0.map { v in var v = v; v.since = old; return v } }
        // The file at `a.md` keeps its place known; nothing is at `b.md`.
        st = try await M.pass(root, s, box)
        #expect(st.left.contains { $0.path == "a.md" } && box.cache.vacated?.keys.sorted() == [FolderMirror.placeKey("a.md")])
        writeFile(root, "b.md", "nova\n")
        #expect(try await M.pass(root, s, box).sent == 1)
    }

    @Test("L4: the server refuses the id in the file, not the note's own: why the note left is still not known")
    func retiredOtherID() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.name("a.md", "7")
        writeFile(root, "a.md", Self.file("007", "texto"))
        try await M.pass(root, s, box)
        await s.forget("7")
        let listed = try await M.pass(root, s, box).left
        #expect(listed.map(\.reason) == [.unknown])
        await s.refuse("a.md", with: "id_retired")
        let (_, result) = await FolderMirror.pass(root: root, api: s, cache: box.cache, agreed: Set(listed))
        let left = try result.get().left
        #expect(left.map(\.reason) == [.unknown])
    }

    @Test("the book took no writes: one small file asks on each pass, and all go once it does")
    func closedThenOpen() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        writeFile(root, "a.md", "a\n")
        writeFile(root, "b.md", "um texto maior\n")
        await s.answerImports(.refused(status: 403, code: "read_only"))
        for n in 1...3 {
            #expect(try await M.pass(root, s, box).holding.map(\.path) == ["a.md", "b.md"])
            let asked = await s.imports
            #expect(asked.count == n && asked.last?.dryRun == true)
            if n > 1 { #expect(asked.last?.notes.map(\.path) == ["a.md"]) }
            try Self.reload(box)
        }
        await s.answerImports(nil)
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 2 && st.holding.isEmpty)
        #expect(box.cache.held == nil && box.cache.heldClosed == nil)
        // About the text, not the book: not asked again.
        writeFile(root, "c.md", "c\n")
        await s.answerImports(.refused(status: 413, code: "too_large"))
        try await M.pass(root, s, box)
        let before = await s.imports.count
        #expect(try await M.pass(root, s, box).holding.map(\.path) == ["c.md"])
        #expect(await s.imports.count == before)
    }

    @MainActor
    @Test("signed out: the records go, and what may not be sent stays, apart; a note hidden meanwhile is not sent as a new one; with the book all goes")
    func forgotten() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache"), mem = makeTempDir("leave-memory")
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        for id in ["a", "s", "z"] { await s.put(id, id + ".md", id + "\n") }
        let hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        func pass() async { hub.trigger("b"); await hub.idle() }
        let records = FolderMirrorCache.fileURL(dir: dir, bookID: "b"), memory = FolderMirrorCache.memoryURL(dir: mem, bookID: "b")
        await pass()
        await s.delete("s", reason: "hidden")
        await pass()
        #expect(try String(contentsOf: memory, encoding: .utf8).contains("s.md"))
        #expect(try !String(contentsOf: records, encoding: .utf8).contains("s.md"))
        #expect((try FileManager.default.attributesOfItem(atPath: memory.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        hub.forget("b", memory: false)
        #expect(!FileManager.default.fileExists(atPath: records.path))
        #expect(try !String(contentsOf: memory, encoding: .utf8).contains("z.md"), "of the others only hashes")
        await s.vanish("a")
        await pass()
        let st = try #require(try hub.lastResult["b"]?.get())
        #expect(st.sent == 0 && st.left.map(\.path) == ["s.md"])
        #expect(st.holding == [FolderHeld(path: "a.md", isOldCopy: true)], "z is listed again, and synced")
        #expect(await s.imports.isEmpty)
        // Forgotten during a pass: what it writes at the end goes too.
        hub.trigger("b")
        hub.forget("b", memory: true)
        await hub.idle()
        #expect(!FileManager.default.fileExists(atPath: records.path) && !FileManager.default.fileExists(atPath: memory.path))
        try Data("{}".utf8).write(to: FolderMirrorCache.memoryURL(dir: mem, bookID: "outro"))
        hub.sweep(listed: ["b"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: mem.path).isEmpty)
    }

    @MainActor
    @Test("changed on the server while signed out: a file nobody touched here updates, moves or goes by itself; an edited one stays")
    func signedInAgain() async throws {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache"), mem = makeTempDir("leave-memory")
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer()
        for id in ["muda", "anda", "sai", "minha", "titulo"] { await s.put(id, id + ".md", "antes\n") }
        let hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        func pass() async throws -> FolderMirrorStats {
            hub.trigger("b"); await hub.idle()
            return try #require(try hub.lastResult["b"]?.get())
        }
        _ = try await pass()
        // Both windows say it: the second time there is nothing to learn from.
        hub.forget("b", memory: false)
        hub.forget("b", memory: false)
        let kept = try String(contentsOf: FolderMirrorCache.memoryURL(dir: mem, bookID: "b"), encoding: .utf8)
        #expect(!kept.contains("antes") && !kept.contains("muda.md"), "only hashes")
        writeFile(root, "minha.md", Self.file("minha", "escrito aqui"))
        writeFile(root, "titulo.md", "---\nid: titulo\ncor: azul\n---\n\nantes\n")
        await s.put("muda", "muda.md", "depois\n")
        await s.put("anda", "outra/anda.md", "depois\n")
        await s.put("minha", "minha.md", "depois\n")
        await s.put("titulo", "titulo.md", "depois\n")
        await s.delete("sai", reason: "deleted")
        let st = try await pass()
        #expect(M.read(root, "muda.md")?.contains("depois") == true)
        #expect(M.read(root, "outra/anda.md")?.contains("depois") == true && M.read(root, "anda.md") == nil)
        #expect(M.read(root, "sai.md") == nil)
        #expect(M.read(root, "minha.md") == Self.file("minha", "escrito aqui"))
        #expect(M.read(root, "titulo.md")?.contains("cor: azul") == true, "the properties count too")
        #expect(st.dirty.sorted() == ["minha.md", "titulo.md"] && st.sent == 0 && st.holding.isEmpty && st.left.isEmpty)
        #expect(await s.imports.isEmpty)
        // The next pass goes by the records, as before.
        await s.put("muda", "muda.md", "de novo\n")
        let next = try await pass()
        #expect(M.read(root, "muda.md")?.contains("de novo") == true)
        #expect(next.sent == 0 && next.holding.isEmpty && M.read(root, "minha.md") == Self.file("minha", "escrito aqui"))
    }

    /// A book synced through a hub, whose records can be forgotten.
    @MainActor
    private final class Device {
        let root = makeTempDir("leave"), dir = makeTempDir("leave-cache"), mem = makeTempDir("leave-memory"), s = FakeMirrorServer()
        private(set) var hub: FolderMirrorHub!

        init(_ notes: [String] = ["s", "z"]) async throws {
            hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { [unowned self] _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
            for id in notes { await s.put(id, id + ".md", "segredo de \(id)\n") }
            _ = try await pass()
        }

        func pass() async throws -> FolderMirrorStats {
            hub.trigger("b"); await hub.idle()
            return try #require(try hub.lastResult["b"]?.get())
        }
        func move(_ from: String, _ to: String) throws {
            let at = root.appendingPathComponent(to)
            try FileManager.default.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: root.appendingPathComponent(from), to: at)
        }
        var records: URL { FolderMirrorCache.fileURL(dir: dir, bookID: "b") }
        var memory: URL { FolderMirrorCache.memoryURL(dir: mem, bookID: "b") }
        func end() { hub.stopAll(); for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
    }

    @MainActor
    @Test("H1: a note hidden, the account removed and added again: nothing is sent; only unlinking or removing the book forgets", arguments: [false, true])
    func accountRemoved(atStart: Bool) async throws {
        let d = try await Device(); defer { d.end() }
        await d.s.delete("s", reason: "hidden")
        _ = try await d.pass()
        let books = BooksRegistry(fileURL: d.mem.appendingPathComponent("books.yaml"), defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                  bookmarks: InMemoryBookmarkStore())
        let key = AccountKey(serverURL: "https://s", username: "ana")
        let book = try #require(books.addBound(name: "b", account: key, vaultID: UUID()))
        books.reload()
        #expect(books.isWhole && FolderMirrorHub.keepsMemory(books, book.id), "the row stays, whether or not the account is listed")
        if atStart { d.hub.sweep(listed: ["b"], signedOut: ["b"]) } else { d.hub.forget("b", memory: false) }
        #expect(!FileManager.default.fileExists(atPath: d.records.path) && FileManager.default.fileExists(atPath: d.memory.path))
        let st = try await d.pass()
        #expect(st.sent == 0 && st.left.map(\.path) == ["s.md"] && st.holding.isEmpty)
        #expect(await d.s.imports.isEmpty)
        for leave in [books.unlink, books.remove] {
            #expect(leave(book.id))
            books.reload()
            #expect(books.isWhole && !FolderMirrorHub.keepsMemory(books, book.id))
        }
    }

    @MainActor
    @Test("M1: renamed while signed out, and the note gone with no word about it: held as an old copy, by its id even when edited, or by its text",
          arguments: [(false, true), (true, true), (false, false)])
    func renamedAndGone(edited: Bool, hasID: Bool) async throws {
        let d = try await Device(hasID ? ["s", "z"] : ["z"]); defer { d.end() }
        if !hasID {
            writeFile(d.root, "s.md", "segredo de s\n")
            #expect(try await d.pass().sent == 1)
        }
        let sent = await d.s.realImports.count
        d.hub.forget("b", memory: false)
        try d.move("s.md", "novo/nome.md")
        if edited { writeFile(d.root, "novo/nome.md", Self.file("s", "segredo de s e mais")) }
        await d.s.vanish("s")
        for _ in 0..<2 {
            let st = try await d.pass()
            #expect(st.sent == 0 && st.holding == [FolderHeld(path: "novo/nome.md", isOldCopy: true)])
        }
        #expect(await d.s.realImports.count == sent)
        // A note of the person's goes, wherever it is.
        writeFile(d.root, "minha.md", Self.file("minha", "nada a ver"))
        #expect(try await d.pass().sent == 1)
    }

    @MainActor
    @Test("M1: the same for a file that says another id than the server's; listed again, it is that note's", arguments: [true, false])
    func renamedWithOtherName(isGone: Bool) async throws {
        let d = try await Device(["z"]); defer { d.end() }
        await d.s.name("a.md", "7")
        writeFile(d.root, "a.md", Self.file("007", "texto"))
        #expect(try await d.pass().sent == 1)
        d.hub.forget("b", memory: false)
        try d.move("a.md", "novo/nome.md")
        if isGone { await d.s.vanish("7") }
        let sent = await d.s.realImports.count
        for _ in 0..<2 {
            let st = try await d.pass()
            #expect(st.sent == 0 && st.holding == (isGone ? [FolderHeld(path: "novo/nome.md", isOldCopy: true)] : []))
        }
        #expect(await d.s.realImports.count == sent)
    }

    @MainActor
    @Test("signed out for more than a year: the first passes still know the places")
    func longAway() async throws {
        let d = try await Device(["z"]); defer { d.end() }
        // Known by its place alone: the server's id is not the path's.
        await d.s.put("x9", "s.md", "segredo\n")
        _ = try await d.pass()
        d.hub.forget("b", memory: false)
        await d.s.vanish("x9")
        writeFile(d.root, "s.md", "sem id, com outro texto\n")
        let old = Date().addingTimeInterval(-FolderMirror.placeAge - 86400).ISO8601Format()
        var o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: d.memory)) as? [String: Any])
        let places = try #require(o["vacated"] as? [String: [[String: Any]]])
        o["vacated"] = places.mapValues { $0.map { v in v.merging(["since": old]) { $1 } } }
        try JSONSerialization.data(withJSONObject: o).write(to: d.memory)
        for _ in 0..<2 {
            let st = try await d.pass()
            #expect(st.sent == 0 && st.holding == [FolderHeld(path: "s.md", isOldCopy: true)])
        }
        #expect(await d.s.imports.isEmpty)
    }

    @MainActor
    @Test("the memory could not be written: the records stay")
    func memoryNotWritten() async throws {
        let d = try await Device(); defer { d.end() }
        // A folder where its file goes.
        try FileManager.default.createDirectory(at: d.memory.appendingPathComponent("x"), withIntermediateDirectories: true)
        d.hub.forget("b", memory: false)
        #expect(FileManager.default.fileExists(atPath: d.records.path))
        try FileManager.default.removeItem(at: d.memory)
        d.hub.forget("b", memory: false)
        #expect(!FileManager.default.fileExists(atPath: d.records.path) && FileManager.default.fileExists(atPath: d.memory.path))
    }

    @Test("a path is kept only while the file is there; back from a backup, the file is still known by its place")
    func gonePlace() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("s", "s.md", "segredo\n")
        await s.put("t", "t.md", "outro\n")
        try await M.pass(root, s, box)
        await s.delete("s", reason: "hidden")
        try await M.pass(root, s, box)
        #expect(box.cache.left?["s"]?.path == "s.md")
        try FileManager.default.removeItem(at: root.appendingPathComponent("s.md"))
        // Another note's file where `t` was, which has none now.
        writeFile(root, "t.md", Self.file("minha", "nada a ver"))
        try await M.pass(root, s, box)
        #expect(box.cache.left?["s"]?.path == "" && box.cache.left?["s"]?.place == FolderMirror.placeKey("s.md"))
        #expect(box.cache.replaced?["t"].map { $0.path.isEmpty && $0.place == FolderMirror.placeKey("t.md") } ?? true)
        writeFile(root, "s.md", "sem id, com outro texto\n")
        let st = try await M.pass(root, s, box)
        #expect(st.unsynced == ["s.md"] && st.left.map(\.reason) == [.hidden])
        #expect(await s.realImports.allSatisfy { !$0.notes.contains { $0.path == "s.md" } })
    }

    @Test("a file the person renamed, then saved at the old place by an editor that had it open: held as an old copy")
    func renamedHere() async throws {
        let root = makeTempDir("leave"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("s", "s.md", "segredo\n")
        try await M.pass(root, s, box)
        try FileManager.default.moveItem(at: root.appendingPathComponent("s.md"), to: root.appendingPathComponent("nome.md"))
        await s.put("s", "nome.md", "segredo novo\n")
        try await M.pass(root, s, box)
        #expect(M.read(root, "nome.md")?.contains("segredo novo") == true)
        writeFile(root, "s.md", "segredo e mais\n")
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 0 && st.holding == [FolderHeld(path: "s.md", isOldCopy: true)])
    }
}
