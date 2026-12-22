import Foundation
import Testing
@testable import LumiKit

/// Folder styles (SPEC-CORES-TIPOS §7): the list edits, the §7.4 follow,
/// the read rule, the `.lumi/book.yaml` minimal edit and the picker keys.
@Suite("Folder styles")
struct FolderStylesTests {
    typealias E = KindStyle.FolderEntry

    @Test("set adds, replaces and removes; inherit only with a tone")
    func set() throws {
        var l = try FolderStyles.set([], path: "Projetos", tone: "primary", icon: "folder.star")
        #expect(l == [E(path: "Projetos", tone: "primary", icon: "folder.star")])
        l = try FolderStyles.set(l, path: "Arquivo", tone: nil, icon: "folder.archive", inherit: false)
        #expect(l.last == E(path: "Arquivo", icon: "folder.archive"))
        l = try FolderStyles.set(l, path: "Projetos/", tone: "info", icon: "folder", inherit: false)
        #expect(l.first == E(path: "Projetos", tone: "info", inherit: false))
        l = try FolderStyles.set(l, path: "Projetos", tone: "", icon: "folder")
        #expect(l == [E(path: "Arquivo", icon: "folder.archive")])
        #expect(throws: FolderStyleError.self) { try FolderStyles.set([], path: ".lumi", tone: "info", icon: nil) }
        #expect(throws: FolderStyleError.self) { try FolderStyles.set([], path: "A", tone: "#ff0000", icon: nil) }
    }

    @Test("follow renames prefixes, drops on delete and collisions")
    func follow() {
        let l = [E(path: "A", tone: "info"), E(path: "A/B", icon: "folder.code"), E(path: "AB", tone: "danger"), E(path: "C", tone: "accent")]
        let mv = FolderStyles.follow(l, from: "A", to: "X/A")
        #expect(mv.changed)
        #expect(mv.list.map(\.path) == ["X/A", "X/A/B", "AB", "C"])
        let del = FolderStyles.follow(l, from: "A", to: nil)
        #expect(del.list.map(\.path) == ["AB", "C"])
        let clash = FolderStyles.follow(l, from: "A", to: "C")
        #expect(clash.list.map(\.path) == ["C/B", "AB", "C"])
        #expect(!FolderStyles.follow(l, from: "Z", to: "Y").changed)
    }

    @Test("reads drop invalid entries one by one")
    func readRule() throws {
        let json = try JV.parse("""
        {"explorer":{"folders":[{"path":"Projetos","tone":"primary","icon":"folder.star"},
          {"path":"Bad","tone":"#fff"},{"path":"Arquivo","icon":"folder.archive"},
          {"path":"Diário","tone":"info","inherit":false},{"path":"Projetos","tone":"danger"},{"path":"x/"}]}}
        """)
        let l = FolderStyles.from(json: json)
        #expect(l.map(\.path) == ["Projetos", "Arquivo", "Diário"])
        #expect(l[2].inherit == false)
        #expect(BookDateSettings.from(json: json).kindBook.folders == l)
    }

    @Test("book.yaml: flow and block items parse")
    func parseYAML() {
        let y = """
        timezone: "America/Sao_Paulo"
        explorer:
          folders:
            - {path: Projetos, tone: primary, icon: folder.star}
            - path: "Arquivo, velho"
              icon: folder.archive
            - {path: "Diário", tone: info, inherit: false}
            - {path: Ruim, tone: neon}
        rules:
          - folder: "Diário"
        """
        let l = FolderStyles.parseYAML(y)
        #expect(l == [E(path: "Projetos", tone: "primary", icon: "folder.star"), E(path: "Arquivo, velho", icon: "folder.archive"),
                      E(path: "Diário", tone: "info", inherit: false)])
        #expect(BookDateSettings.parseYAML(y).folderStyles == l)
        #expect(FolderStyles.parseYAML("explorer:\n  folders: [{path: A, tone: info}, {path: B, icon: folder.code}]\n").map(\.path) == ["A", "B"])
    }

    @Test("book.yaml: only the folder's own entry changes")
    func writeYAML() throws {
        let y = "# livro\ntimezone: \"UTC\"\nexplorer:\n  show: true   # keep\n  folders:\n    - {path: Old, tone: info}\nrules:\n  - folder: \"A\"\n"
        var out = try FolderStyles.writingYAML(y, .set(path: "Projetos", tone: "primary", icon: "folder.star", inherit: true))
        out = try FolderStyles.writingYAML(out, .set(path: "Diário", tone: "info", icon: "folder", inherit: false))
        out = try FolderStyles.writingYAML(out, .clear(path: "Old"))
        #expect(out == "# livro\ntimezone: \"UTC\"\nexplorer:\n  show: true   # keep\n  folders:\n    - {path: \"Projetos\", tone: primary, icon: folder.star}\n    - {path: \"Diário\", tone: info, inherit: false}\nrules:\n  - folder: \"A\"\n")
        let l = [E(path: "Projetos", tone: "primary", icon: "folder.star"), E(path: "Diário", tone: "info", inherit: false)]
        #expect(FolderStyles.parseYAML(out) == l)
        // Removing the last entry keeps the other explorer keys.
        let cleared = try FolderStyles.writingYAML(try FolderStyles.writingYAML(out, .clear(path: "Projetos")), .clear(path: "Diário"))
        #expect(cleared == "# livro\ntimezone: \"UTC\"\nexplorer:\n  show: true   # keep\nrules:\n  - folder: \"A\"\n")
        // A section with nothing else goes away; a missing one is appended.
        let only = try FolderStyles.writingYAML("timezone: \"UTC\"\n", .set(path: "A", tone: "info", icon: nil, inherit: true))
        #expect(only == "timezone: \"UTC\"\nexplorer:\n  folders:\n    - {path: \"A\", tone: info}\n")
        #expect(try FolderStyles.writingYAML(only, .clear(path: "A")) == "timezone: \"UTC\"\n")
        #expect(try FolderStyles.writingYAML("", .set(path: "A", tone: "info", icon: nil, inherit: true)) == "explorer:\n  folders:\n    - {path: \"A\", tone: info}\n")
        // Insert into an explorer section without folders.
        let ins = try FolderStyles.writingYAML("explorer:\n  show: true\n\nrules: []\n", .set(path: "A", tone: "info", icon: nil, inherit: true))
        #expect(ins == "explorer:\n  show: true\n  folders:\n    - {path: \"A\", tone: info}\n\nrules: []\n")
        // The other sections survive a BookDateSettings rewrite.
        var s = BookDateSettings.parseYAML(out)
        s.timezone = "America/Sao_Paulo"
        #expect(FolderStyles.parseYAML(s.yaml) == l)
    }

    @Test("the last entry of a book leaves the comments around it")
    func commentsOfARemovedSection() throws {
        let y = "explorer:\n  # styles\n  folders:\n    # the first\n    - {path: A, tone: info}\n\n# the rules\nrules: []\n"
        #expect(try FolderStyles.writingYAML(y, .clear(path: "A")) == "  # styles\n    # the first\n\n# the rules\nrules: []\n")
    }

    @Test("entries with a tone, an icon or a key lumi does not know are kept as written")
    func unknownEntriesStay() throws {
        var y = """
        explorer:
          folders:
            - {path: Neon, tone: neon}   # a later version
            - path: Foguete
              icon: folder.rocket
              tags: [a, b]
            - {path: A, tone: info, icon: folder.star}   # mine
            - {path: Rótulo, tone: info, label: "x, y"}
            - {path: Longe,
               tone: info}
            - *shared
        """ + "\n"
        let set = try FolderStyles.writingYAML(y, .set(path: "A", tone: "danger", icon: "folder.star", inherit: true))
        #expect(set == y.replacingOccurrences(of: "{path: A, tone: info,", with: "{path: A, tone: danger,"))
        #expect(try FolderStyles.writingYAML(y, .clear(path: "A")) == y.replacingOccurrences(of: "    - {path: A, tone: info, icon: folder.star}   # mine\n", with: ""))
        // An alias may stand for any folder without an entry of its own:
        // there the edit is refused (BookSettingsWriteTests).
        let shared = "    - *shared\n"
        #expect(throws: BookSettingsFileError.unsupported("explorer.folders")) {
            try FolderStyles.writingYAML(y, .set(path: "B", tone: "info", icon: nil, inherit: true))
        }
        y = y.replacingOccurrences(of: shared, with: "")
        let added = try FolderStyles.writingYAML(y, .set(path: "B", tone: "info", icon: nil, inherit: true))
        #expect(added == y + "    - {path: \"B\", tone: info}\n")
        // A move follows for the unknown ones too, and changes the path only.
        let moved = try FolderStyles.writingYAML(y, .follow(from: "Foguete", to: "X/Foguete"))
        #expect(moved == y.replacingOccurrences(of: "path: Foguete", with: "path: \"X/Foguete\""))
        // Its own entry is not half written: the choice would not show.
        #expect(throws: BookSettingsFileError.unsupported("explorer.folders")) {
            try FolderStyles.writingYAML(y, .set(path: "Rótulo", tone: "danger", icon: nil, inherit: true))
        }
        // One line, same rule.
        let inline = "explorer:\n  folders: [{path: Neon, tone: neon}, {path: A, tone: info}]  # all\n"
        #expect(try FolderStyles.writingYAML(inline, .set(path: "B", tone: nil, icon: "folder.code", inherit: true))
            == "explorer:\n  folders: [{path: Neon, tone: neon}, {path: A, tone: info}, {path: \"B\", icon: folder.code}]  # all\n")
    }

    @Test("an entry written as a block: a key comes and goes in its own line")
    func blockEntry() throws {
        let y = "explorer:\n  folders:\n    - icon: folder.star\n      path: A\n      tone: info\n      inherit: false\n"
        #expect(try FolderStyles.writingYAML(y, .set(path: "A", tone: "info", icon: "folder.star", inherit: true))
            == y.replacingOccurrences(of: "      inherit: false\n", with: ""))
        #expect(try FolderStyles.writingYAML(y, .set(path: "A", tone: "danger", icon: nil, inherit: false))
            == "explorer:\n  folders:\n    - path: A\n      tone: danger\n      inherit: false\n")
        #expect(try FolderStyles.writingYAML(y, .set(path: "A", tone: nil, icon: "folder.code", inherit: true))
            == "explorer:\n  folders:\n    - icon: folder.code\n      path: A\n")
    }

    @Test("an explorer lumi cannot take apart refuses the style instead of erasing it", arguments: [
        ("explorer: {folders: [{path: A, tone: info}]}", "explorer"), ("explorer: &x\n  folders: []", "explorer"), ("explorer: some text", "explorer"),
        ("explorer:\n  - a", "explorer"), ("{explorer: {}}", "explorer"),
        ("explorer:\n  folders: *shared", "explorer.folders"), ("explorer:\n  folders: {A: info}", "explorer.folders"),
        ("explorer:\n  folders:\n    A: info", "explorer.folders"), ("explorer:\n  folders: [{path: A, tone: info},\n    {path: B, tone: info}]", "explorer.folders"),
        ("explorer:\n  folders: text", "explorer.folders"),
    ])
    func refusesForeign(_ body: String, _ key: String) throws {
        let y = "timezone: \"UTC\"\n" + body + "\n"
        let text = body.hasPrefix("{") ? body + "\n" : y
        for edit in [FolderStyleEdit.set(path: "New", tone: "info", icon: nil, inherit: true), .clear(path: "A"), .follow(from: "A", to: "B")] {
            #expect(throws: BookSettingsFileError.unsupported(key)) { try FolderStyles.writingYAML(text, edit) }
        }
    }

    @Test("empty forms of explorer and folders take a style", arguments: ["explorer:\n", "explorer: {}\n", "explorer:\n  folders:\n", "explorer:\n  folders: []\n", "\"explorer\":\n  \"folders\": ~\n"])
    func emptyForms(_ y: String) throws {
        let out = try FolderStyles.writingYAML(y, .set(path: "A", tone: "info", icon: nil, inherit: true))
        #expect(FolderStyles.parseYAML(out) == [E(path: "A", tone: "info")])
        #expect(out.hasSuffix("folders:\n    - {path: \"A\", tone: info}\n") || out.hasSuffix("\"folders\":\n    - {path: \"A\", tone: info}\n"))
    }

    @Test("local edit and follow round-trip on disk")
    func local() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-fs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FolderStyles.editLocal(root: root, .set(path: "A", tone: "info", icon: nil, inherit: true))
        try FolderStyles.editLocal(root: root, .set(path: "A/B", tone: nil, icon: "folder.media", inherit: true))
        #expect(FolderStyles.loadLocal(root: root).count == 2)
        #expect(try FolderStyles.followLocal(root: root, from: "A", to: "Z"))
        #expect(FolderStyles.loadLocal(root: root).map(\.path) == ["Z", "Z/B"])
        #expect(try FolderStyles.followLocal(root: root, from: "Z/B", to: nil))
        #expect(FolderStyles.loadLocal(root: root).map(\.path) == ["Z"])
    }

    @Test("the picker writes one entry over the list as it is now, not the list it opened with")
    func staleList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-fs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FolderStyles.editLocal(root: root, .set(path: "A", tone: "info", icon: nil, inherit: true))
        var pick = FolderStylePick(path: "A", folders: FolderStyles.loadLocal(root: root))
        // Meanwhile the terminal styles another folder.
        try FolderStyles.editLocal(root: root, .set(path: "Terminal", tone: "danger", icon: nil, inherit: true))
        _ = pick.key("j"); _ = pick.key("l")
        #expect(pick.key("enter") == .apply)
        let s = try await FolderStyles.apply(pick.edit, in: .local(root))
        #expect(s.folderStyles == [E(path: "A", tone: "info", icon: "folder.star"), E(path: "Terminal", tone: "danger")])
        let c = try await FolderStyles.apply(.clear(path: "A"), in: .local(root))
        #expect(c.folderStyles == [E(path: "Terminal", tone: "danger")])
    }

    @Test("a server book: a fresh read, then a PATCH with every other entry as it came")
    func staleServerList() async throws {
        let server = FakeSettingsServer(#"{"explorer":{"folders":[{"path":"Terminal","tone":"danger"},{"path":"Neon","tone":"neon","x":[1]},{"path":"A","tone":"info"}]}}"#)
        let s = try await FolderStyles.apply(.set(path: "A", tone: "accent", icon: nil, inherit: false), in: .remote(server.remote))
        #expect(s.folderStyles == [E(path: "Terminal", tone: "danger"), E(path: "A", tone: "accent", inherit: false)])
        #expect(server.patches == [#"{"explorer":{"folders":[{"path":"Terminal","tone":"danger"},{"path":"Neon","tone":"neon","x":[1]},{"path":"A","tone":"accent","inherit":false}]}}"#])
        _ = try await FolderStyles.apply(.clear(path: "A"), in: .remote(server.remote))
        #expect(server.patches.last == #"{"explorer":{"folders":[{"path":"Terminal","tone":"danger"},{"path":"Neon","tone":"neon","x":[1]}]}}"#)
        // Nothing to change: nothing sent.
        _ = try await FolderStyles.apply(.clear(path: "A"), in: .remote(server.remote))
        #expect(server.patches.count == 2)
    }

    @Test("crumbs: own entry or inherited tone, else text only")
    func crumbs() {
        let l = [E(path: "P", tone: "primary"), E(path: "P/Q", icon: "folder.code"), E(path: "D", tone: "info", inherit: false),
                 E(path: "N", icon: "folder.inbox")]
        #expect(FolderStyles.crumb("P", l)! == ("folder", "primary"))
        #expect(FolderStyles.crumb("P/Q", l)! == ("folder.code", "primary"))
        #expect(FolderStyles.crumb("P/R", l)! == ("folder", "primary"))
        #expect(FolderStyles.crumb("D/x", l) == nil)
        #expect(FolderStyles.crumb("N/x", l) == nil)
        #expect(FolderStyles.crumb("Z", l) == nil)
        #expect(FolderStyles.existingFolders(["a/b/c.md", "d.md"]) == ["a", "a/b"])
    }

    @Test("picker keys: h/l choose, j/k line, i inherit, x clear, Enter, Esc")
    func picker() {
        let orig = [E(path: "P", tone: "primary", icon: "folder.star")]
        var p = FolderStylePick(path: "P", folders: orig)
        #expect(p.toneID == "primary" && p.iconID == "folder.star" && p.inherit)
        #expect(p.key("enter") == .cancel)            // nothing changed
        #expect(p.key("l") == .handled)
        #expect(p.toneID == "secondary")
        #expect(p.key("j") == .handled && p.line == 1)
        _ = p.key("h")
        #expect(p.iconID == "folder")
        _ = p.key("i")
        #expect(p.list == [E(path: "P", tone: "secondary", inherit: false)])
        #expect(p.key("enter") == .apply)
        #expect(p.key("z") == .ignored)
        #expect(p.key("x") == .clear)
        #expect(p.cleared.isEmpty)
        #expect(p.key("esc") == .cancel)
        // Wraps around; read-only only closes.
        var q = FolderStylePick(path: "New", folders: [])
        _ = q.key("h")
        #expect(q.toneID == "info")
        #expect(q.key("x") == .cancel)               // nothing stored to clear
        var r = FolderStylePick(path: "P", folders: orig)
        #expect(r.key("l", readOnly: true) == .handled)
        #expect(r.toneID == "primary")
        #expect(r.key("enter", readOnly: true) == .cancel)
        // Inherited hint.
        let s = FolderStylePick(path: "P/Q", folders: orig)
        #expect(s.inheritedFrom?.path == "P" && s.inheritedFrom?.tone == "primary")
    }

    @Test("note list meta decodes into the kind index subset")
    func remoteMeta() throws {
        let json = """
        {"id":"x","vault_id":"6f1c1b52-1a3e-4a52-9f0a-1a2b3c4d5e6f","path":"Issues/LUMI-1.md","title":"x",
         "meta":{"lumi":"issue","type":"bug","overview":true}}
        """
        let n = try JSONDecoder().decode(RemoteNote.self, from: Data(json.utf8))
        #expect(n.meta == KindStyle.Meta(lumi: "issue", type: "bug", overview: true))
        let back = try JSONDecoder().decode(RemoteNote.self, from: JSONEncoder().encode(n))
        #expect(back.meta == n.meta)
        let none = try JSONDecoder().decode(RemoteNote.self, from: Data(json.replacingOccurrences(of: ",\n \"meta\":{\"lumi\":\"issue\",\"type\":\"bug\",\"overview\":true}", with: "").utf8))
        #expect(none.meta == nil)
    }
}
