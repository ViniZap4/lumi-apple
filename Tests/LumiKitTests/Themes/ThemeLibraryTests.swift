import Foundation
import Testing
@testable import LumiKit

/// The person's themes folder (docs/SPEC-THEMES.md §8, §10, §11), always in a
/// temporary home.
@Suite("Themes by file: the folder", .serialized)
@MainActor
final class ThemeLibraryTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-themes-\(UUID().uuidString)")
    var config: URL { home.appendingPathComponent(".config/lumi") }
    var dir: URL { config.appendingPathComponent("themes") }

    init() throws { try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: home) }

    static func text(_ name: String, id: String? = nil, primary: String = "#5fd7ff", extra: String = "") -> String {
        "lumi-theme: 1\n" + (id.map { "id: \($0)\n" } ?? "") + "name: \(name)\ncolors:\n  background: \"#101418\"\n  text: \"#e8ecf0\"\n  primary: \"\(primary)\"\n" + extra
    }

    func put(_ file: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent(file)) // in place, as many editors do
    }

    /// The app's start, once every file was read.
    func library() async -> ThemeLibrary {
        let l = ThemeLibrary(folder: ThemeFolder(dir))
        l.start()
        await l.settle()
        return l
    }

    func draft(_ text: String, _ file: String = "tema.yaml") -> ThemeDraft { ThemeDraft.read(Data(text.utf8), filename: file) }

    func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

    // MARK: Loading

    @Test("an invalid file does not stop the start, nor the other files")
    func invalidAtStart() async throws {
        try put("a-quebrado.yaml", "lumi-theme: 1\nname: X\ncolors:\n  background: red\n")
        try put("b-lixo.yaml", "\u{0}\u{1}")
        try put("c-bom.yaml", Self.text("Mar", id: "mar"))
        let l = await library()
        #expect(l.theme("mar")?.name() == "Mar")
        #expect(l.entries.map(\.file) == ["a-quebrado.yaml", "b-lixo.yaml", "c-bom.yaml"])
        #expect(l.entries[0].theme == nil && l.entries[0].errors.contains { $0.code == "bad_color" })
        #expect(l.entries[1].errors.map(\.code) == ["not_text"])
        // A setting that names a broken theme gets the default of the same setting.
        let picked = ThemeChoice(light: "a-quebrado").theme(.light, lookup: l.theme)
        #expect(picked.theme.id == ThemeCatalog.defaultID(.light) && picked.missing == "a-quebrado")
    }

    @Test("reading creates nothing; without a folder there are only the built-ins")
    func noFolder() async {
        let l = await library()
        #expect(l.entries.isEmpty && l.themes.count == ThemeCatalog.all.count && l.theme("nord")?.isPersonal == false)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("a file wins over a built-in with its id; of two files, the last")
    func precedence() async throws {
        try put("a.yaml", Self.text("Um", id: "nord"))
        try put("b.yaml", Self.text("Dois", id: "nord"))
        let l = await library()
        #expect(l.theme("nord")?.name() == "Dois")
        #expect(l.entries.map(\.shadowedBy) == ["b.yaml", nil] && l.entries[1].replaces)
        #expect(l.themes.filter { $0.id == "nord" }.map { $0.name() } == ["Dois"])
        #expect(l.entries[0].notes(.en) == ["b.yaml has the same id and is used instead."])
        #expect(l.entries[1].notes(.ptBR) == ["Substitui o \(ThemeCatalog.theme("nord")!.name(.ptBR)) do lumi."])
    }

    @Test("a file broken while open keeps its last good version, with its errors")
    func brokenWhileOpen() async throws {
        try put("mar.yaml", Self.text("Mar"))
        let l = await library()
        let good = try #require(l.theme("mar"))
        for text in ["lumi-theme: 1\nname: Mar\ncolors:\n  text: nada\n", "ainda quebrado"] {
            try put("mar.yaml", text)
            l.refresh()
            await l.settle()
            #expect(l.theme("mar") == good && l.entries[0].isStale && !l.entries[0].errors.isEmpty)
        }
        try put("mar.yaml", Self.text("Mar", primary: "#ffd75f"))
        l.refresh()
        await l.settle()
        #expect(l.theme("mar")?.colors[.primary].hex == "#ffd75f" && !l.entries[0].isStale && l.entries[0].errors.isEmpty)
        // A new start has no version to keep.
        try put("mar.yaml", "lumi-theme: 1\nname: Mar\n")
        let fresh = await library()
        #expect(fresh.theme("mar") == nil)
        // A file that is gone is gone; its setting falls back.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("mar.yaml"))
        l.refresh()
        await l.settle()
        #expect(l.theme("mar") == nil && l.entries.isEmpty)
    }

    @Test("success follows the theme's file")
    func success() async throws {
        try put("a.yaml", Self.text("A", extra: "  success: \"#ff87d7\"\n"))
        try put("b.yaml", Self.text("B"))
        let l = await library()
        #expect(l.theme("a")?.colors[.success].hex == "#ff87d7")
        let derived = try #require(l.theme("b")?.colors)
        #expect(derived[.success] != derived[.primary])
    }

    @Test("ids are compared by their bytes: two spellings of one word are two themes")
    func exactIDs() async throws {
        func old(_ name: String, _ primary: String) -> String { "name: \(name)\nbackground: \"#101418\"\ntext: \"#e8ecf0\"\nprimary: \"\(primary)\"\n" }
        let one = "Caf\u{E9}", two = "Cafe\u{301}"
        try put("a.yaml", old(one, "#5fd7ff"))
        try put("b.yaml", old(two, "#ffd75f"))
        let l = await library()
        #expect(l.entries.map(\.shadowedBy) == [nil, nil] && l.themes.count == ThemeCatalog.all.count + 2)
        #expect(l.theme(one)?.colors[.primary].hex == "#5fd7ff" && l.theme(two)?.colors[.primary].hex == "#ffd75f")
        // A new theme takes neither.
        #expect(ThemeFiles.isTaken(one, entries: [], named: [two]))
        let prefs = LumiPreferences(store: PreferencesStore(fileURL: config.appendingPathComponent("apple.yaml")))
        prefs.themeDark = one
        prefs.themeDark = two
        let saved = try String(contentsOf: config.appendingPathComponent("settings.yaml"), encoding: .utf8)
        #expect(saved.utf8.contains(0xCC)) // the combining accent of the second
    }

    // MARK: The first frame

    @Test("before the first frame only the themes in use are read, within the budget; the rest comes after it")
    func firstFrame() async throws {
        for i in 0..<199 { try put(String(format: "t%03d.yaml", i), Self.text("T\(i)")) }
        try put("mar.yaml", Self.text("Mar"))
        _ = ThemeCatalog.theme("nord")
        var best = Duration.seconds(9)
        for _ in 0..<5 {
            let l = ThemeLibrary(folder: ThemeFolder(dir)), start = ContinuousClock.now
            l.start(using: ["mar", "nord"])
            let theme = l.theme("mar")
            best = min(best, ContinuousClock.now - start)
            #expect(theme != nil && l.entries.map(\.file) == ["mar.yaml"])
            await l.settle()
            #expect(l.entries.count == 200 && l.theme("t198") != nil)
        }
        print("themes in use read in", best)
        #expect(best < .milliseconds(20))
    }

    @Test("the theme in use is found in a file of another name, and through a link")
    func firstFrameByID() async throws {
        let far = home.appendingPathComponent("dotfiles.txt")
        try Data(Self.text("Mar", id: "mar").utf8).write(to: far)
        try put("a.yaml", Self.text("A"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("meu.yaml"), withDestinationURL: far)
        #expect(ThemeFolder(dir).read(using: ["mar"]).map(\.name) == ["meu.yaml"])
        // A file with the right name and another id is not it.
        try put("mar.yaml", Self.text("Outro", id: "outro"))
        #expect(ThemeFolder(dir).read(using: ["mar"]).map(\.name) == ["meu.yaml"])
        #expect(ThemeFolder(dir).read(using: ["nord", "sumido"]).isEmpty)
    }

    @Test("a slow disk holds the first frame no longer than its limit; the theme comes later")
    func slowDisk() async throws {
        try put("mar.yaml", Self.text("Mar"))
        let l = ThemeLibrary(folder: ThemeFolder(dir)), start = ContinuousClock.now
        l.start(using: ["mar"]) { folder, ids in
            Thread.sleep(forTimeInterval: 1)
            return folder.read(using: ids)
        }
        #expect(ContinuousClock.now - start < .milliseconds(300))
        #expect(l.theme("mar") == nil)
        await l.settle()
        #expect(l.theme("mar") != nil)
    }

    // MARK: Hostile folders

    @Test("a pipe, a device, a folder and a dead link never block; links are followed; the size is bounded")
    func hostile() async throws {
        try put("bom.yaml", Self.text("Bom"))
        let real = home.appendingPathComponent("dotfiles.txt")
        try Data(Self.text("Ligado", id: "ligado").utf8).write(to: real)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: dir.appendingPathComponent("link.yaml"), withDestinationURL: real)
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("morto.yaml").path, withDestinationPath: "/nada/aqui")
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("zero.yaml").path, withDestinationPath: "/dev/zero")
        #expect(mkfifo(dir.appendingPathComponent("cano.yaml").path, 0o600) == 0)
        try fm.createDirectory(at: dir.appendingPathComponent("pasta.yaml"), withIntermediateDirectories: true)
        let base = Self.text("Limite")
        try put("8192.yaml", base + String(repeating: "#", count: 8192 - base.utf8.count))
        try put("8193.yaml", base + String(repeating: "#", count: 8193 - base.utf8.count))
        try put("enorme.yaml", String(repeating: "#", count: 1 << 20))
        try put(".oculto.yaml", base)
        try put("notas.txt", base)
        let start = ContinuousClock.now
        let l = await library()
        let codes = Dictionary(uniqueKeysWithValues: l.entries.map { ($0.file, $0.errors.map(\.code)) })
        #expect(codes == ["bom.yaml": [], "link.yaml": [], "morto.yaml": ["unreadable"], "zero.yaml": ["unreadable"], "cano.yaml": ["unreadable"],
                          "8192.yaml": [], "8193.yaml": ["too_large"], "enorme.yaml": ["too_large"]])
        #expect(l.theme("ligado") != nil)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(ThemeFolder.read(dir.appendingPathComponent("enorme.yaml").path, limit: 8192)?.count == 8193)
    }

    @Test("at most 200 files, in byte order")
    func limit() async throws {
        for i in 0..<205 { try put(String(format: "t%03d.yaml", i), Self.text("T\(i)")) }
        let start = ContinuousClock.now
        let l = await library()
        #expect(l.theme("t199") != nil && l.theme("t200") == nil)
        print("200 theme files read in", ContinuousClock.now - start)
        #expect(l.entries.count == 200)
        print("and resolved in", ContinuousClock.now - start)
        await #expect(throws: ThemeLibrary.AddError.full) { try await l.add(self.draft(Self.text("Mais")), named: []) }
        #expect(names().count == 205)
    }

    // MARK: Adding

    @Test("adding never replaces: a built-in, a file, a file of another name")
    func addingNeverReplaces() async throws {
        try put("mar.yaml", Self.text("Meu Mar"))
        try put("lago.yaml", "quebrado") // no theme, but the name is in use
        let l = await library()
        for (text, id) in [(Self.text("Nord meu", id: "nord"), "nord-2"), (Self.text("Mar", id: "mar"), "mar-2"),
                           (Self.text("Mar", id: "mar"), "mar-3"), (Self.text("Lago", id: "lago"), "lago-2")] {
            let d = draft(text)
            #expect(l.ids(for: d, named: []) == [id])
            #expect(try await l.add(d, named: []).map(\.id) == [id])
            #expect(l.theme(id)?.isPersonal == true)
        }
        #expect(l.theme("nord")?.isPersonal == false && l.theme("mar")?.name() == "Meu Mar")
        #expect(try String(contentsOf: dir.appendingPathComponent("lago.yaml"), encoding: .utf8) == "quebrado")
        #expect(names() == ["lago-2.yaml", "lago.yaml", "mar-2.yaml", "mar-3.yaml", "mar.yaml", "nord-2.yaml"])
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("nord-2.yaml").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("adding never activates: an id a setting names is taken, even when no theme here has it")
    func addingNeverActivates() async throws {
        let prefs = LumiPreferences(store: PreferencesStore(fileURL: config.appendingPathComponent("apple.yaml")))
        prefs.themeDark = "sumido"
        // The terminal writes the shared file; this app did not read it yet.
        let other = SettingsStore(fileURL: config.appendingPathComponent("settings.yaml"))
        #expect(other.set("appearance.theme-light", .string("de-fora")))
        #expect(prefs.namedThemes == ["sumido", "de-fora"])
        let l = await library(), before = prefs.themeChoice
        for id in ["sumido", "de-fora"] {
            #expect(try await l.add(draft(Self.text("Outro", id: id)), named: prefs.namedThemes).map(\.id) == [id + "-2"])
        }
        #expect(prefs.themeChoice == before)
        let now = prefs.themeChoice.theme(.dark, lookup: l.theme)
        #expect(now.missing == "sumido" && now.theme.id == ThemeCatalog.defaultID(.dark))
        #expect(!FileManager.default.fileExists(atPath: config.appendingPathComponent("apple.yaml").path)
            || (try? String(contentsOf: config.appendingPathComponent("apple.yaml"), encoding: .utf8))?.contains("sumido-2") != true)
    }

    @Test("a file is kept as it came; only the id line changes")
    func textKept() async throws {
        let l = await library()
        let own = "# de um amigo\r\nlumi-theme: 1\r\nid: mar\r\nname: Mar # azul\r\ncolors:\r\n  background: '#101418'\r\n  text: \"#e8ecf0\"\r\n  primary: \"#5fd7ff\"\r\n"
        #expect(try await l.add(draft(own), named: []).map(\.id) == ["mar"])
        #expect(try await l.add(draft(own), named: []).map(\.id) == ["mar-2"])
        func saved(_ f: String) throws -> String { String(decoding: try Data(contentsOf: dir.appendingPathComponent(f)), as: UTF8.self) }
        #expect(try saved("mar.yaml") == own)
        #expect(try saved("mar-2.yaml") == own.replacingOccurrences(of: "id: mar\r\n", with: "id: mar-2\r\n"))
        // With no id, the file's name gives it: written only when it must change.
        let bare = Self.text("Rio")
        #expect(try await l.add(draft(bare, "Rio.yaml"), named: []).map(\.id) == ["rio"])
        #expect(try saved("rio.yaml") == bare)
        #expect(try await l.add(draft(bare, "rio.yml"), named: []).map(\.id) == ["rio-2"])
        #expect(try saved("rio-2.yaml") == bare.replacingOccurrences(of: "lumi-theme: 1\n", with: "lumi-theme: 1\nid: rio-2\n"))
        // The terminal's older format: its name is its id.
        let old = "name: \"Meu Terminal\"\nis_dark: true\nbackground: \"#101418\"\ntext: \"#e8ecf0\"\nprimary: \"#5fd7ff\"\n"
        #expect(try await l.add(draft(old, "t.yaml"), named: []).map(\.id) == ["Meu Terminal"])
        #expect(try saved("meu-terminal.yaml") == old)
        #expect(try await l.add(draft(old, "t.yaml"), named: []).map(\.id) == ["Meu Terminal-2"])
        #expect(try saved("meu-terminal-2.yaml") == old.replacingOccurrences(of: "\"Meu Terminal\"", with: "Meu Terminal-2"))
    }

    @Test("a file over the size says so: at its limit with a longer id, and in the older format")
    func sizes() async throws {
        let l = await library(), base = Self.text("Mar", id: "mar")
        try put("mar.yaml", base)
        l.refresh()
        await l.settle()
        let full = base + String(repeating: "#", count: ThemeFile.maxBytes - base.utf8.count)
        #expect(draft(full).themes.count == 1)
        await #expect(throws: ThemeLibrary.AddError.tooLarge) { try await l.add(self.draft(full), named: []) }
        #expect(names() == ["mar.yaml"])
        let old = "name: Velho\nbackground: \"#101418\"\n" + String(repeating: "# nada\n", count: 2000)
        #expect(ThemeDraft.read(Data(old.utf8), filename: "v.yaml", .en).errors == ["The file is larger than 8 KB."])
        #expect(ThemeDraft.read(Data(repeating: 0x23, count: ThemeImport.maxBytes + 1), filename: "v", .en).errors == ["The file is larger than 1 MB."])
        #expect(ThemeDraft.read(Data(String(repeating: "oi\n", count: 5000).utf8), filename: "v", .en).errors == ["lumi does not recognise this theme file."])
    }

    @Test("a long key is cut in a message, and a list shows the first errors only")
    func longKeys() throws {
        let key = String(repeating: "a", count: 4000)
        let d = draft("lumi-theme: 1\nname: X\n\(key): 1\ncolors:\n  background: \"#101418\"\n  text: \"#e8ecf0\"\n  primary: \"#5fd7ff\"\n")
        let w = try #require(d.themes.first?.warnings.first)
        #expect(w.code == "unknown_key" && w.message(.warning, .en).count < 200)
        let e = ThemeFiles.entry("x.yaml", Data(("lumi-theme: 1\n" + String(repeating: "?\n", count: 3000)).utf8))
        #expect(e.errors.count > 2000 && e.notes().count == 3)
    }

    @Test("a file name comes only from a checked id; Windows' device names get a suffix")
    func fileNames() async throws {
        #expect(draft(Self.text("Fora", id: "../../fora")).themes.isEmpty)
        let l = await library()
        let old = "name: ../../../fora\nbackground: \"#101418\"\ntext: \"#e8ecf0\"\nprimary: \"#5fd7ff\"\n"
        #expect(try await l.add(draft(old), named: []).count == 1)
        #expect(try await l.add(draft(Self.text("Con", id: "con")), named: []).map(\.id) == ["con"])
        #expect(try await l.add(draft(Self.text("Con"), "con.yaml"), named: []).map(\.id) == ["con-2"])
        #expect(names() == ["con-2.yaml", "con-theme.yaml", "fora.yaml"])
        #expect(ThemeFolder.fileStem("lpt1") == "lpt1-theme" && ThemeFolder.fileStem("lptx") == "lptx" && ThemeFolder.fileStem("日本") == "theme")
    }

    @Test("a file of another tool becomes a lumi theme, with where its colours came from")
    func imported() async throws {
        let l = await library()
        var base = "scheme: \"Praia\"\nauthor: \"Ana\"\n"
        for (i, c) in ["101418", "181c20", "202428", "606870", "808890", "e8ecf0", "f0f4f8", "ffffff", "ff5f5f", "ffaf5f", "ffd75f", "87d787", "5fd7d7",
                       "5fafff", "d787ff", "af875f"].enumerated() { base += "base0\(String(i, radix: 16).uppercased()): \"\(c)\"\n" }
        let d = draft(base, "praia.yaml")
        #expect(d.format == .base16 && d.errors.isEmpty && d.themes.first?.from[.primary] == "base0D")
        let t = try #require(try await l.add(d, named: []).first)
        #expect(t.id == "praia" && t.credit == "Ana" && t.colors[.primary].hex == "#5fafff")
        #expect(try String(contentsOf: dir.appendingPathComponent("praia.yaml"), encoding: .utf8).hasPrefix("lumi-theme: 1\nid: praia\n"))
        // Refused files say why and give nothing to add.
        for (text, says) in [("oi", "lumi does not recognise this theme file."), ("{\"include\": \"./outro.json\"}", "./outro.json"),
                             (Self.text("X", primary: "red"), "\"red\" is not a colour")] {
            let bad = ThemeDraft.read(Data(text.utf8), filename: "x.json", .en)
            #expect(bad.themes.isEmpty && bad.errors.contains { $0.contains(says) }, "\(bad.errors)")
        }
        #expect(ThemeDraft.read(home.appendingPathComponent("nada"), .en).errors == ["The file could not be read."])
    }

    @Test("two themes of one file are added together and still name each other")
    func pair() async throws {
        func colours(_ s: String, _ bg: String, _ fg: String) -> String {
            func c(_ k: String, _ v: String) -> String { "<key>\(k) Color (\(s))</key><dict><key>Red Component</key><real>\(v)</real><key>Green Component</key><real>\(v)</real><key>Blue Component</key><real>\(v)</real></dict>" }
            return c("Background", bg) + c("Foreground", fg)
        }
        let d = draft("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>" + colours("Dark", "0.05", "0.95") + colours("Light", "0.98", "0.1") + "</dict></plist>",
                      "Areia.itermcolors")
        #expect(d.themes.map(\.theme.id) == ["areia-dark", "areia-light"])
        try put("x.yaml", Self.text("Outra", id: "areia-light"))
        let added = try await library().add(d, named: [])
        #expect(added.map(\.id) == ["areia-dark", "areia-light-2"] && added.map(\.pair) == ["areia-light-2", "areia-dark"])
    }

    @Test("taking back a file just saved never removes another that took its name")
    func takesBackOwn() throws {
        let folder = ThemeFolder(dir)
        let inode = try folder.save(Data(Self.text("A").utf8), id: "a")
        try put("other", Self.text("B"))
        #expect(rename(dir.appendingPathComponent("other").path, dir.appendingPathComponent("a.yaml").path) == 0)
        folder.remove("a", inode: inode)
        #expect(names() == ["a.yaml"])
        let own = try folder.save(Data(Self.text("C").utf8), id: "c")
        folder.remove("c", inode: own)
        #expect(names() == ["a.yaml"])
    }

    @Test("a disk that cannot refuse a taken name: looked at first, and nothing is written over", arguments: [ENOTSUP, EINVAL])
    func noExclusiveRename(code: Int32) throws {
        func file(_ name: String) -> String { dir.appendingPathComponent(name).path }
        func place(_ from: String, _ to: String, _ answer: Int32) -> [Int32] {
            let r = ThemeFolder.place(file(from), at: file(to), exclusive: { _, _ in answer })
            return [r.code, r.looked ? 1 : 0]
        }
        try put("novo", "novo")
        #expect(place("novo", "a.yaml", code) == [0, 1])
        #expect(names() == ["a.yaml"])
        try put("outro", "outro")
        #expect(place("outro", "a.yaml", code) == [EEXIST, 1])
        #expect(symlink("nada", file("solto.yaml")) == 0)
        #expect(place("outro", "solto.yaml", code) == [EEXIST, 1])
        #expect(place("outro", "b.yaml", EACCES) == [EACCES, 0])
        #expect(try String(contentsOfFile: file("a.yaml"), encoding: .utf8) == "novo")
        #expect(names() == ["a.yaml", "outro", "solto.yaml"])
    }

    @Test("a folder that cannot be written says so and leaves nothing behind")
    func notWritable() async throws {
        try put("a.yaml", Self.text("A"))
        chmod(dir.path, 0o500)
        defer { chmod(dir.path, 0o700) }
        let l = await library()
        await #expect(throws: ThemeLibrary.AddError.failed) { try await l.add(self.draft(Self.text("B", id: "b")), named: []) }
        #expect(names() == ["a.yaml"])
    }

    @Test("a theme with another's name is told apart by its id")
    func label() async throws {
        try put("dracula-meu.yaml", Self.text("  DRACULA "))
        try put("b.yaml", Self.text("Só meu"))
        let l = await library(), t = try #require(l.theme("dracula-meu"))
        #expect(ThemeFiles.label(t, among: l.names).hasSuffix("(dracula-meu)"))
        #expect(ThemeFiles.label(try #require(l.theme("b")), among: l.names) == "Só meu")
        #expect(ThemeFiles.label(ThemeCatalog.theme("dracula")!, among: l.names) == ThemeCatalog.theme("dracula")!.name())
    }

    @Test("200 files with names to compare: every label of the list within a time limit, and new names after a change")
    func manyLabels() async throws {
        for i in 0..<200 { try put(String(format: "t%03d.yaml", i), Self.text(i < 2 ? "Igual" : "T\(i)")) }
        let l = await library(), start = ContinuousClock.now
        for _ in 0..<10 {
            let names = l.names, labels = l.themes.map { ThemeFiles.label($0, among: names) }
            #expect(labels.count == 200 + ThemeCatalog.all.count && labels[0] == "Igual (t000)" && labels[1] == "Igual (t001)" && labels[2] == "T2")
        }
        #expect(ContinuousClock.now - start < .seconds(2))
        try put("t001.yaml", Self.text("Outro nome"))
        l.refresh()
        await l.settle()
        #expect(ThemeFiles.label(try #require(l.theme("t000")), among: l.names) == "Igual")
    }

    // MARK: Live

    #if os(macOS)
    /// Waits for `done`, one second at most.
    private func soon(_ done: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < end {
            if done() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return done()
    }

    @Test("a saved change shows within one second: a folder that did not exist, in place, by rename, through a link")
    func live() async throws {
        let l = await library()
        try await Task.sleep(for: .milliseconds(300))
        try put("mar.yaml", Self.text("Mar"))
        #expect(try await soon { l.theme("mar") != nil })
        try await Task.sleep(for: .milliseconds(300))
        try put("mar.yaml", Self.text("Mar", primary: "#ffd75f"))
        #expect(try await soon { l.theme("mar")?.colors[.primary].hex == "#ffd75f" })
        try Data(Self.text("Mar", primary: "#87d787").utf8).write(to: dir.appendingPathComponent("mar.yaml"), options: .atomic)
        #expect(try await soon { l.theme("mar")?.colors[.primary].hex == "#87d787" })
        let far = home.appendingPathComponent("dotfiles")
        try FileManager.default.createDirectory(at: far, withIntermediateDirectories: true)
        try Data(Self.text("Longe").utf8).write(to: far.appendingPathComponent("longe.txt"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("longe.yaml"), withDestinationURL: far.appendingPathComponent("longe.txt"))
        #expect(try await soon { l.theme("longe") != nil })
        try await Task.sleep(for: .milliseconds(400))
        try Data(Self.text("Longe", primary: "#ffd75f").utf8).write(to: far.appendingPathComponent("longe.txt"))
        #expect(try await soon { l.theme("longe")?.colors[.primary].hex == "#ffd75f" })
        // Another file takes the target's place, twice: it is followed by its path.
        for hex in ["#87d787", "#ff87d7"] {
            try await Task.sleep(for: .milliseconds(300))
            try Data(Self.text("Longe", primary: hex).utf8).write(to: far.appendingPathComponent("longe.txt"), options: .atomic)
            #expect(try await soon { l.theme("longe")?.colors[.primary].hex == hex })
        }
    }
    #endif

    @Test("what lumi writes for itself in the same folder is not a change of the themes")
    func quiet() throws {
        try put("a.yaml", Self.text("A"))
        let w = ThemeFolder(dir).watched(), root = try #require(w.prefix.first)
        #expect(w.concerns([root + "/a.yaml"]) && w.concerns([root]))
        #expect(!w.concerns([(root as NSString).deletingLastPathComponent + "/settings.yaml", root + "-velho/a.yaml"]))
    }

    @Test("a link to a file in the home folder does not follow the whole home")
    func linkIntoHome() throws {
        let far = home.appendingPathComponent("tema.txt")
        try Data(Self.text("Longe").utf8).write(to: far)
        try put("a.yaml", Self.text("A"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("longe.yaml"), withDestinationURL: far)
        let w = ThemeFolder(dir).watched(), config = try #require(w.prefix.first.map { ($0 as NSString).deletingLastPathComponent })
        let target = try #require(w.files.first)
        #expect(w.paths == [config, target].sorted() && target.hasSuffix("/tema.txt"))
        #expect(w.concerns([target]) && !w.concerns([(target as NSString).deletingLastPathComponent + "/outro.txt"]))
    }

    @Test("no theme id, name or content goes to a log")
    func noLogs() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Sources").standardizedFileURL
        let kit = src.appendingPathComponent("LumiKit/Themes"), ui = src.appendingPathComponent("LumiUI/Settings")
        let files = try FileManager.default.contentsOfDirectory(at: kit, includingPropertiesForKeys: nil)
            + ["ThemeAddView.swift", "ThemeListView.swift"].map(ui.appendingPathComponent)
        #expect(files.count > 10)
        for f in files where f.pathExtension == "swift" {
            let s = try String(contentsOf: f, encoding: .utf8)
            for call in ["Logger", "NSLog", "os_log", "print("] { #expect(!s.contains(call), "\(f.lastPathComponent): \(call)") }
        }
    }
}
