import Foundation
import Testing
@testable import LumiKit

/// Writing `.lumi/book.yaml` while the terminal, an editor or a sync
/// program may write it too, and the lines an edit may touch.
@Suite("book.yaml: two writers, and entries written in other ways")
struct BookSettingsWriteTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-bw-\(UUID().uuidString)")
    var file: URL { BookSettingsFile.url(root: root) }

    init() throws { try FileManager.default.createDirectory(at: root.appendingPathComponent(".lumi"), withIntermediateDirectories: true) }
    func put(_ s: String) throws { try Data(s.utf8).write(to: file) }
    func got() throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }
    func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".lumi").path).sorted() }
    func mode() throws -> Int { try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) }

    // MARK: two writers

    @Test("L-f: changed by another program right before the rename: read again, both changes stay")
    func changedMeanwhile() throws {
        try put("a: 1\n")
        var once = true
        let r = try BookSettingsFile.change(root: root, beforeRename: { if once { once = false; try? put("a: 1\nother: x\n") } }) { $0 + "mine: y\n" }
        #expect(try got() == "a: 1\nother: x\nmine: y\n" && r.changed && files() == ["book.yaml"])
    }

    @Test("L-f: a file that appears, or goes away, right before the rename is not replaced")
    func appeared() throws {
        var once = true
        try BookSettingsFile.change(root: root, beforeRename: { if once { once = false; try? put("theirs: x\n") } }) { $0 + "mine: y\n" }
        #expect(try got() == "theirs: x\nmine: y\n")
        once = true
        try BookSettingsFile.change(root: root, beforeRename: { if once { once = false; try? FileManager.default.removeItem(at: file) } }) { $0 + "z: 1\n" }
        #expect(try got() == "z: 1\n")
    }

    @Test("L-f: one that always changes ends in the busy error, with nothing written and no file left behind")
    func alwaysChanging() throws {
        try put("n: 0\n")
        var n = 0
        #expect(throws: BookSettingsFileError.busy) {
            try BookSettingsFile.change(root: root, beforeRename: { n += 1; try? put("n: \(n)\n") }) { $0 + "mine: y\n" }
        }
        #expect(try n == 5 && got() == "n: 5\n" && files() == ["book.yaml"])
    }

    @Test("L-f: the terminal holds the lock: wait, then say it is busy; it goes once the lock is free")
    func locked() throws {
        try put("a: 1\n")
        let fd = open(root.appendingPathComponent(".lumi").path, O_RDONLY | O_DIRECTORY)
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: BookSettingsFileError.busy) { try BookSettingsFile.change(root: root, wait: 0.1) { $0 + "b: 2\n" } }
        #expect(try got() == "a: 1\n")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { close(fd) }
        try BookSettingsFile.change(root: root, wait: 5) { $0 + "b: 2\n" }
        #expect(try got() == "a: 1\nb: 2\n")
    }

    @Test("L-f: many writers in this app lose nothing")
    func manyWriters() async throws {
        try put("n: 0\n")
        let root = root
        try await withThrowingTaskGroup(of: Void.self) { g in
            for _ in 0..<20 {
                g.addTask { try BookSettingsFile.change(root: root, wait: 20) { "n: \(Int($0.dropFirst(3).dropLast())! + 1)\n" } }
            }
            try await g.waitForAll()
        }
        #expect(try got() == "n: 20\n")
    }

    @Test("L-f: a read-only file is refused; a written one keeps its permissions; a new one is 0644")
    func permissions() throws {
        try put("a: 1\n")
        for m in [0o600, 0o640] {
            try FileManager.default.setAttributes([.posixPermissions: m], ofItemAtPath: file.path)
            try BookSettingsFile.change(root: root) { $0 + "b: 2\n" }
            #expect(try mode() == m)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let before = try got()
        #expect(throws: BookSettingsFileError.readOnly) { try BookSettingsFile.change(root: root) { $0 + "c: 3\n" } }
        #expect(throws: Never.self) { try BookSettingsFile.change(root: root) { $0 } }
        #expect(try got() == before && mode() == 0o444 && files() == ["book.yaml"])
        try FileManager.default.removeItem(at: file)
        try BookSettingsFile.change(root: root) { _ in "a: 1\n" }
        #expect(try mode() == 0o644)
    }

    @Test("L-f: a linked book.yaml stays a link; one that leads nowhere is not written")
    func link() throws {
        let real = root.appendingPathComponent("shared.yaml")
        try Data("a: 1\n".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        try BookSettingsFile.change(root: root) { $0 + "b: 2\n" }
        #expect(try String(contentsOf: real, encoding: .utf8) == "a: 1\nb: 2\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == real.path && files() == ["book.yaml"])
        try FileManager.default.removeItem(at: real)
        #expect(throws: BookSettingsFileError.unreadable) { try BookSettingsFile.change(root: root) { $0 + "c: 3\n" } }
        #expect(!FileManager.default.fileExists(atPath: real.path))
    }

    @Test("L-f: nothing to store makes no `.lumi`; something does")
    func noFolder() throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(".lumi"))
        #expect(try !FolderStyles.followLocal(root: root, from: "A", to: "B"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".lumi").path))
        #expect(try FolderStyles.editLocal(root: root, .set(path: "A", tone: "info", icon: nil, inherit: true)))
        #expect(FolderStyles.loadLocal(root: root).map(\.path) == ["A"])
    }

    @Test("L-e: a style that cannot follow its folder is an error the app shows, not a silent no")
    @MainActor
    func followFails() throws {
        let y = "explorer:\n  folders: *shared\n"
        try put(y)
        #expect(throws: BookSettingsFileError.unsupported("explorer.folders")) { try FolderStyles.followLocal(root: root, from: "A", to: "B") }
        #expect(try got() == y)
        let src = try LeavingTests.function("followFolderMove(", in: "Shell/AppState+FolderStyles.swift")
        #expect(src.contains("Task.detached") && src.contains("folderstyle.not_followed"))
    }

    // MARK: the lines an edit touches

    /// The same edit over `\n` and `\r\n`: only the endings differ.
    func edited(_ y: String, _ e: FolderStyleEdit) throws -> String {
        let out = try FolderStyles.writingYAML(y, e)
        #expect(try FolderStyles.writingYAML(y.replacingOccurrences(of: "\n", with: "\r\n"), e) == out.replacingOccurrences(of: "\n", with: "\r\n"))
        return out
    }

    @Test("5178e03 L4: a name that changes only from decomposed to composed letters is a change, and is written")
    func composed() throws {
        let two = "Cafe\u{301}", one = "Caf\u{e9}"
        try put("a: \(two)\n")
        let r = try BookSettingsFile.change(root: root) { _ in "a: \(one)\n" }
        #expect(try r.changed && Data(contentsOf: file) == Data("a: \(one)\n".utf8))
        for entry in ["- {path: \"\(two)\", tone: info}", "- path: \"\(two)\"\n      tone: info"] {
            let y = "explorer:\n  folders:\n    \(entry)\n"
            #expect(Array(try FolderStyles.writingYAML(y, .follow(from: two, to: one)).utf8) == Array(y.replacingOccurrences(of: two, with: one, options: .literal).utf8))
        }
    }

    @Test("5178e03 L6: an entry with an alias or a merge key may be about any folder: the edit is refused", arguments: [
        "- *base", "- {<<: *base, tone: info}", "- <<: *base\n      tone: info", "- path: *p\n      tone: info", "- {path: *p, tone: info}",
    ])
    func alias(_ entry: String) throws {
        let y = "explorer:\n  folders:\n    \(entry)\n"
        for e in [FolderStyleEdit.set(path: "A", tone: "info", icon: nil, inherit: false), .follow(from: "A", to: "B"), .clear(path: "A")] {
            #expect(throws: BookSettingsFileError.self) { try FolderStyles.writingYAML(y, e) }
        }
        // with an entry of its own that reads, there is nothing to guess
        let own = y + "    - {path: A, tone: info}\n"
        #expect(try FolderStyles.writingYAML(own, .clear(path: "A")) == y)
    }

    @Test("5178e03 L6: a star or `<<` in quotes, or inside a name, is text")
    func notAlias() throws {
        let y = "explorer:\n  folders:\n    - {path: \"*x\", tone: info}\n    - {path: 'a << b', tone: info}\n    - {path: Notas *y, tone: info}\n"
        #expect(try FolderStyles.writingYAML(y, .set(path: "A", tone: "info", icon: nil, inherit: false)).hasPrefix(y))
    }

    @Test("5178e03 L7: lines between two edits keep the line ending each one had")
    func mixedEndings() {
        let t = "a\r\nb\nc\r\nd\ne\r\nf"
        #expect(TextLines(t).text(with: ["a", "B", "c", "d", "E", "f"]) == "a\r\nB\r\nc\r\nd\nE\r\nf")
        #expect(TextLines(t).text(with: ["a", "c", "d", "new", "f"]) == "a\r\nc\r\nd\nnew\r\nf")
        #expect(TextLines(t).text(with: TextLines(t).lines) == t)
    }

    @Test("5178e03 L5: two quick folder moves follow one after the other")
    @MainActor func chained() throws {
        let f = try LeavingTests.function("followFolderMove(", in: "Shell/AppState+FolderStyles.swift")
        #expect(f.contains("let before = folderFollow") && f.contains("await before?.value") && f.contains("folderFollow = Task"))
    }

    @Test("L-c: the key on the dash goes and another comes: the new one stands inside the item")
    func dashMoves() throws {
        let y = "explorer:\n  folders:\n    - tone: info\n      path: A\n    - path: B\n      tone: danger\n"
        let out = try edited(y, .set(path: "A", tone: nil, icon: "folder.code", inherit: true))
        #expect(out == "explorer:\n  folders:\n    - path: A\n      icon: folder.code\n    - path: B\n      tone: danger\n")
        // an unknown key of more than one line takes the dash
        let item = ["- tone: info", "  x:", "    y: 1", "  path: A"]
        let moved = BookYAML.editing(item, column: 2, old: [.init("tone", plain: "info"), .init("icon", plain: "")], new: [.init("tone", plain: ""), .init("icon", plain: "folder.code")])
        #expect(moved == ["- x:", "    y: 1", "  icon: folder.code", "  path: A"] || moved == ["- x:", "    y: 1", "  path: A", "  icon: folder.code"])
    }

    @Test("L-a: lines under `|` and `>` are text, `#`, `- ` and `key:` ones included", arguments: ["|", ">", "|-", ">2", "| # why"])
    func blockText(_ head: String) throws {
        let y = "explorer:\n  folders:\n    - path: A\n      note: \(head)\n        # not a comment\n\n        - path: B\n        tone: x\n      tone: info\n    - path: C\n      tone: info\n"
        let moved = try edited(y, .follow(from: "A", to: "Z"))
        #expect(FolderStyles.parseYAML(moved).map(\.path) == FolderStyles.parseYAML(y).map { $0.path == "A" ? "Z" : $0.path })
        #expect(moved.contains("Z") && moved.split(separator: "\n").dropFirst(3) == y.split(separator: "\n").dropFirst(3))
        #expect(FolderStyles.parseYAML(try edited(y, .clear(path: "A"))).map(\.path) == ["C"])
        #expect(try !edited(y, .clear(path: "A")).contains("not a comment"))
    }

    @Test("L-a: the text of a block at the end of a section is not left behind, nor taken for a comment")
    func blockAtTheEnd() throws {
        let y = "rules:\n  - folder: \"A\"\n    note: |\n      # one\n      # two\n\n# next\ntimezone: \"UTC\"\n"
        #expect(try BookDateSettings.rewriting(y, .folders) { $0.rules = [] } == "\n# next\ntimezone: \"UTC\"\n")
        #expect(try BookDateSettings.rewriting(y, .folders) { $0.rules[0].template = "T.md" }.contains("      # one\n      # two\n"))
    }

    @Test("L-b: the last entry of a one-line list goes; the comment on it stays")
    func lastInline() throws {
        let y = "timezone: \"UTC\"\nexplorer:\n  folders: [{path: A, tone: info}]  # mine\n"
        let out = try edited(y, .clear(path: "A"))
        #expect(out.contains("# mine") && !out.contains("folders") && !out.contains("explorer") && out.hasPrefix("timezone: \"UTC\"\n"))
        #expect(FolderStyles.parseYAML(try edited(out, .set(path: "B", tone: "info", icon: nil, inherit: true))).map(\.path) == ["B"])
    }

    @Test("L-d: an entry over two lines is read and changed in place; never written twice")
    func twoLines() throws {
        let y = "explorer:\n  folders:\n    - {path: \"Casa\",\n       tone: info}  # why\n    - {path: B, tone: info}\n"
        #expect(FolderStyles.parseYAML(y).map(\.path) == ["Casa", "B"])
        let out = try edited(y, .set(path: "Casa", tone: "danger", icon: nil, inherit: true))
        #expect(FolderStyles.parseYAML(out).map(\.path) == ["Casa", "B"] && FolderStyles.parseYAML(out)[0].tone == "danger")
        #expect(out.contains("# why") && out.components(separatedBy: "Casa").count == 2)
        #expect(FolderStyles.parseYAML(try edited(y, .follow(from: "Casa", to: "Lar"))).map(\.path) == ["Lar", "B"])
    }

    @Test("L-d: an entry that cannot be taken apart and names the folder refuses the edit; another folder's goes on", arguments: [
        "- {path: Casa, tone: info", "- [Casa, info]", "- &c {path: Casa}", "- path: >\n        Casa\n      tone: info",
    ])
    func opaque(_ entry: String) throws {
        let y = "explorer:\n  folders:\n    \(entry)\n"
        for e in [FolderStyleEdit.set(path: "Casa", tone: "danger", icon: nil, inherit: true), .clear(path: "Casa"), .follow(from: "Casa", to: "Lar")] {
            #expect(throws: BookSettingsFileError.unsupported("explorer.folders"), "\(e)") { try FolderStyles.writingYAML(y, e) }
        }
        #expect(try FolderStyles.writingYAML(y, .set(path: "B", tone: "info", icon: nil, inherit: true)).contains(entry))
    }

    // MARK: lines

    @Test("lines over bytes are the lines over characters")
    func textLines() {
        func slow(_ text: String) -> [String] {
            var out = [""], t = text
            if t.unicodeScalars.first == "\u{FEFF}" { t = String(t.unicodeScalars.dropFirst()) }
            for c in t { if TextLines.isBreak(c) { out.append("") } else { out[out.count - 1].append(c) } }
            return out
        }
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let bits = ["\n", "\r", "\r\n", "a", "é", "e\u{301}", "\u{301}", "👩‍👩‍👧", "\u{FEFF}", "\u{2028}", "\u{85}", "\0", " "]
        for _ in 0..<2_000 {
            let s = (0..<next(12)).map { _ in bits[next(bits.count)] }.joined()
            let t = TextLines(s)
            #expect(t.lines.map { Array($0.utf8) } == slow(s).map { Array($0.utf8) }, "\(s.debugDescription)")
            #expect(Array(t.text(with: t.lines).utf8) == Array(s.utf8), "\(s.debugDescription)")
        }
    }
}
