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
        let body = FolderStyles.patchBody(l).description
        #expect(body.contains("\"inherit\":false"))
        #expect(body.hasPrefix("{\"explorer\":{\"folders\":["))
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

    @Test("book.yaml: only explorer.folders changes")
    func writeYAML() {
        let y = "# livro\ntimezone: \"UTC\"\nexplorer:\n  show: true   # keep\n  folders:\n    - {path: Old, tone: info}\nrules:\n  - folder: \"A\"\n"
        let l = [E(path: "Projetos", tone: "primary", icon: "folder.star"), E(path: "Diário", tone: "info", inherit: false)]
        let out = FolderStyles.writingYAML(y, l)
        #expect(out == "# livro\ntimezone: \"UTC\"\nexplorer:\n  show: true   # keep\n  folders:\n    - {path: \"Projetos\", tone: primary, icon: folder.star}\n    - {path: \"Diário\", tone: info, inherit: false}\nrules:\n  - folder: \"A\"\n")
        #expect(FolderStyles.parseYAML(out) == l)
        // Removing the last entry keeps the other explorer keys.
        let cleared = FolderStyles.writingYAML(out, [])
        #expect(cleared == "# livro\ntimezone: \"UTC\"\nexplorer:\n  show: true   # keep\nrules:\n  - folder: \"A\"\n")
        // A section with nothing else goes away; a missing one is appended.
        let only = FolderStyles.writingYAML("timezone: \"UTC\"\n", l)
        #expect(only.hasPrefix("timezone: \"UTC\"\nexplorer:\n  folders:\n    - {path: \"Projetos\""))
        #expect(FolderStyles.writingYAML(only, []) == "timezone: \"UTC\"\n")
        // Insert into an explorer section without folders.
        let ins = FolderStyles.writingYAML("explorer:\n  show: true\n\nrules: []\n", [E(path: "A", tone: "info")])
        #expect(ins == "explorer:\n  show: true\n  folders:\n    - {path: \"A\", tone: info}\n\nrules: []\n")
        // The other sections survive a BookDateSettings rewrite.
        var s = BookDateSettings.parseYAML(out)
        s.timezone = "America/Sao_Paulo"
        #expect(FolderStyles.parseYAML(s.yaml) == l)
    }

    @Test("local save and follow round-trip on disk")
    func local() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-fs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FolderStyles.saveLocal(root: root, [E(path: "A", tone: "info"), E(path: "A/B", icon: "folder.media")])
        #expect(FolderStyles.loadLocal(root: root).count == 2)
        #expect(FolderStyles.followLocal(root: root, from: "A", to: "Z"))
        #expect(FolderStyles.loadLocal(root: root).map(\.path) == ["Z", "Z/B"])
        #expect(FolderStyles.followLocal(root: root, from: "Z/B", to: nil))
        #expect(FolderStyles.loadLocal(root: root).map(\.path) == ["Z"])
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
