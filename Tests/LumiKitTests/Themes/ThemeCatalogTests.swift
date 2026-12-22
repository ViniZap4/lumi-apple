import Foundation
import Testing
@testable import LumiKit

@Suite("Theme catalogue (spec/themes)")
struct ThemeCatalogTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let spec = repo.deletingLastPathComponent().appendingPathComponent("spec")

    /// The 12 ids people already have in their settings.
    static let known = ["tokyo-night", "tokyo-day", "catppuccin-mocha", "catppuccin-latte", "dracula", "lgbt-dark", "lgbt-light",
                        "trans-dark", "trans-light", "transfem", "transmasc", "obsidian"]

    static func json(_ path: String) throws -> [String: Any]? {
        let url = spec.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    }

    @Test("73 themes in 4 families; the ids people have still resolve")
    func shape() {
        #expect(ThemeCatalog.all.count == 73)
        #expect(ThemeCatalog.families.map(\.id) == ["lumi", "access", "pride", "classic"])
        #expect(ThemeCatalog.grouped().map(\.themes.count) == [13, 4, 26, 30])
        #expect(Set(ThemeCatalog.all.map(\.id)).count == 73)
        for id in Self.known { #expect(ThemeCatalog.theme(id)?.id == id) }
        #expect(ThemeCatalog.theme("nope") == nil)
        for t in ThemeCatalog.all {
            #expect(t.colors.isDark == (t.appearance == .dark), "\(t.id)")
            if let p = t.pair { #expect(ThemeCatalog.theme(p).map { $0.appearance != t.appearance } == true, "\(t.id)") }
            for l in ResolvedLanguage.allCases { #expect(!t.name(l).isEmpty && t.name(l) != t.id) }
            #expect(!t.credit.isEmpty && !t.license.isEmpty)
        }
        #expect(ThemeCatalogData.defaultDark == "lumi-noite" && ThemeCatalogData.defaultLight == "lumi-dia")
        // What a client uses is the registry's default, whatever its version.
        for (a, id) in [(ThemeInfo.Appearance.dark, "appearance.theme-dark"), (.light, "appearance.theme-light")] {
            #expect(ThemeCatalog.defaultID(a) == SettingsRegistry.shared.byID[id]?.defaultValue.stringValue)
            #expect(ThemeCatalog.theme(ThemeCatalog.defaultID(a))?.appearance == a)
        }
        #expect(ThemeCatalog.theme("lumi-dia")?.name(.en) == "Lumi Day")
        #expect(ThemeCatalog.families[0].name(.ptBR) == "Luzes do lumi")
    }

    @Test("the generated table is the spec's catalogue")
    func drift() throws {
        guard let doc = try Self.json("themes/catalog.json") else { return }
        let themes = try #require(doc["themes"] as? [[String: Any]])
        #expect(themes.compactMap { $0["id"] as? String } == ThemeCatalog.all.map(\.id), "run scripts/gen-themes.py")
        for (j, t) in zip(themes, ThemeCatalog.all) {
            let c = try #require(j["colors"] as? [String: Any]), n = try #require(j["name"] as? [String: String])
            for s in ThemeSlot.allCases { #expect(c[s.rawValue] as? String == t.colors[s].hex, "\(t.id) \(s.rawValue)") }
            #expect(c["logo"] as? [String] == t.colors.logo.map(\.hex), "\(t.id)")
            #expect(n["pt-BR"] == t.name(.ptBR) && n["en"] == t.name(.en))
            #expect(j["family"] as? String == t.family && j["appearance"] as? String == t.appearance.rawValue && j["pair"] as? String == t.pair)
            #expect(j["search"] as? [String] == t.search && j["credit"] as? String == t.credit && j["license"] as? String == t.license)
            #expect((j["flag"] as? [String: Any])?["stripes"] as? [String] ?? [] == t.flag.map(\.hex))
            let tones = j["tones"] as? [String: String] ?? [:]
            #expect(tones.count == t.colors.strongOverrides.count)
            for (k, v) in t.colors.strongOverrides { #expect(tones[k.rawValue + "-strong"] == v.hex) }
        }
        for (name, bundled) in [("CREDITS", ThemeCatalog.credits), ("LICENSES", ThemeCatalog.licenses)] {
            let text = try String(contentsOf: Self.spec.appendingPathComponent("themes/\(name).md"), encoding: .utf8)
            #expect(bundled == text, "\(name): run scripts/gen-themes.py")
        }
    }

    static func near(_ a: ThemeColor, _ b: String) -> Bool {
        guard let b = ThemeColor(hex: b) else { return false }
        return abs(a.r - b.r) <= 1 && abs(a.g - b.g) <= 1 && abs(a.b - b.b) <= 1
    }

    @Test("tones and ink-4 match spec/vectors/themes/builtin.json")
    func vectors() throws {
        guard let doc = try Self.json("vectors/themes/builtin.json") else { return }
        let themes = try #require(doc["themes"] as? [[String: Any]])
        #expect(themes.count == 73)
        for j in themes {
            let id = try #require(j["id"] as? String), t = try #require(ThemeCatalog.theme(id))
            #expect(Self.near(t.colors.ink4, j["ink-4"] as? String ?? ""), "\(id) ink-4")
            for (name, v) in try #require(j["tones"] as? [String: [String: String]]) {
                let tone = t.colors.tone(try #require(ThemeTone(rawValue: name)))
                for (k, c) in [("icon", tone.icon), ("text", tone.text), ("soft", tone.soft), ("strong", tone.strong), ("on-strong", tone.onStrong), ("on", tone.on)] {
                    #expect(Self.near(c, v[k] ?? ""), "\(id) \(name) \(k): \(c.hex) for \(v[k] ?? "-")")
                }
            }
        }
    }

    @Test("every built-in holds the floors of SPEC-THEMES §5 with no correction")
    func contrast() {
        for t in ThemeCatalog.all {
            let c = t.colors, page = c[.background], over = c[.overlay], row = c[.selected]
            func least(_ s: ThemeSlot, _ on: [ThemeColor]) -> Double { on.map { ThemeColor.contrast(c[s], $0) }.min()! }
            #expect(least(.text, [page, over, row]) >= 4.5, "\(t.id) text")
            #expect(least(.textDim, [page, over]) >= 4.5 && least(.muted, [page, over]) >= 4.5, "\(t.id) quiet text")
            #expect(least(.border, [page]) >= 1.3, "\(t.id) border")
            for tone in ThemeTone.allCases {
                #expect(least(tone.slot, [page, over, row]) >= 3, "\(t.id) \(tone)")
                #expect(ThemeColor.contrast(c.tone(tone).onStrong, c.tone(tone).strong) >= 4.5, "\(t.id) \(tone) label")
            }
            for l in c.logo { #expect(ThemeColor.contrast(l, page) >= 3, "\(t.id) palette") }
            #expect(ThemeColor.contrast(c.ink4, page) >= 2.2, "\(t.id) ink-4")
            #expect(ThemeColor.distance(c.tone(.danger).strong, c[.error]) >= 0.08, "\(t.id) hotfix against bug")
            if t.family == "access", t.id.hasPrefix("contraste") { #expect(least(.text, [page]) >= 7) }
        }
    }

    @Test("success is told apart from primary, but for the themes whose own palette joins them")
    func successAgainstPrimary() {
        // Published palettes that use one green for both.
        let joined: Set = ["aro-dark", "aro-light", "everforest-dark", "everforest-light"]
        let same = Set(ThemeCatalog.all.filter { ThemeColor.distance($0.colors[.success], $0.colors[.primary]) < 0.03 }.map(\.id))
        #expect(same == joined)
    }

    @Test("colours parse strictly")
    func hex() {
        #expect(ThemeColor(hex: "#Ff7a6B")?.hex == "#ff7a6b" && ThemeColor(hex: "000001")?.hex == "#000001")
        for bad in ["", "#", "#fff", "#ff7a6", "#ff7a6bb", "red", "##ff7a6", "#ff7a6g", " ff7a6b", "+f7a6b"] { #expect(ThemeColor(hex: bad) == nil, "\(bad)") }
    }

    @Test("a filter finds themes by either name, id, family and search words")
    func filter() {
        func ids(_ q: String) -> [String] { ThemeCatalog.all.filter { $0.matches(q) }.map(\.id) }
        #expect(ids("").count == 73)
        #expect(ids("obsidian") == ["obsidian"] && ids("ultravioleta") == ["obsidian"] && ids("Oil lamp") == ["lumi-lamparina"])
        #expect(ids("daltonismo").contains("cores-seguras-noite"))
        #expect(ids("orgulho noite").count == 13 && ids("nao binario").contains("nonbinary-dark"))
        #expect(ids("zzz").isEmpty)
    }

    @Test("reading the catalogue is cheap")
    func cost() {
        let clock = ContinuousClock()
        let t = clock.measure { _ = ThemeCatalog.parseAll() }
        print("theme catalogue parse: \(t)")
        #expect(t < .milliseconds(100))
    }
}

@Suite("Theme choice", .serialized)
@MainActor
struct ThemeChoiceTests {
    let dark = ThemeCatalog.defaultID(.dark), light = ThemeCatalog.defaultID(.light)

    @Test("never chose: the registry's defaults; follows the system")
    func defaults() {
        let c = ThemeChoice()
        #expect(c.active(systemIsDark: true) == .dark && c.active(systemIsDark: false) == .light)
        #expect(c.theme(.dark).theme.id == dark && c.theme(.light).theme.id == light)
        #expect(ThemeChoice(mode: .light).active(systemIsDark: true) == .light && ThemeChoice(mode: .dark).active(systemIsDark: false) == .dark)
    }

    @Test("an id this device does not have falls back to its own setting's default and is named")
    func missing() {
        let c = ThemeChoice(dark: "minha-noite", light: "outra")
        #expect(c.theme(.dark).theme.id == dark && c.theme(.dark).missing == "minha-noite")
        #expect(c.theme(.light).theme.id == light && c.theme(.light).missing == "outra")
        // As named, even when it is of the other appearance.
        #expect(ThemeChoice(dark: "tokyo-day").theme(.dark).theme.id == "tokyo-day")
    }

    @Test("a pick takes the setting of its appearance; a pinned mode follows, auto stays")
    func pick() throws {
        let nord = try #require(ThemeCatalog.theme("nord")), dawn = try #require(ThemeCatalog.theme("rose-pine-dawn"))
        var c = ThemeChoice(dark: "dracula")
        c.pick(dawn)
        #expect(c == ThemeChoice(mode: .auto, dark: "dracula", light: "rose-pine-dawn"))
        c.mode = .light
        c.pick(nord)
        #expect(c == ThemeChoice(mode: .dark, dark: "nord", light: "rose-pine-dawn"))
    }

    func tmp() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-theme-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test("the choice lasts: written under the registry's ids, read back, shared with the terminal")
    func persists() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), settings = dir.appendingPathComponent("settings.yaml")
        let p = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(p.themeChoice == ThemeChoice())
        #expect((try? String(contentsOf: settings, encoding: .utf8))?.contains("theme-dark") != true, "a default is not written")
        p.themeChoice = ThemeChoice(mode: .light, dark: "lumi-farol", light: "gruvbox-light")
        let text = try String(contentsOf: settings, encoding: .utf8)
        #expect(text.contains("appearance.theme-dark: lumi-farol") && text.contains("appearance.theme-light: gruvbox-light") && text.contains("appearance.theme-mode: light"))
        #expect(LumiPreferences(store: PreferencesStore(fileURL: apple)).themeChoice == p.themeChoice)
        // Another process (the terminal) writes the file.
        SettingsStore(fileURL: settings).set("appearance.theme-light", .string("tokyo-day"))
        p.reloadFromStore()
        #expect(p.themeLight == "tokyo-day" && p.themeDark == "lumi-farol")
        // The registry's old default, chosen on purpose, is a choice too.
        p.themeDark = "tokyo-night"
        #expect(LumiPreferences(store: PreferencesStore(fileURL: apple)).themeDark == "tokyo-night")
        // Back to the default: the id leaves the file.
        p.themeDark = nil
        let cleared = try String(contentsOf: settings, encoding: .utf8)
        #expect(!cleared.contains("theme-dark"))
        #expect(p.themeChoice.theme(.dark).theme.id == dark)
    }

    @Test("undoing a theme puts back what was there, \"never chose\" included; not over a later choice")
    func undo() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), settings = dir.appendingPathComponent("settings.yaml")
        let p = LumiPreferences(store: PreferencesStore(fileURL: apple)), never = p.themeChoice
        func pick(_ id: String) throws -> ThemeChoice {
            var c = p.themeChoice
            c.pick(try #require(ThemeCatalog.theme(id)))
            p.themeChoice = c
            return c
        }
        let first = try pick("lumi-farol")
        #expect(p.undoTheme(from: first, to: never) && p.themeChoice == never)
        #expect((try? String(contentsOf: settings, encoding: .utf8))?.contains("theme-dark") != true, "the row is out of the file again")
        #expect(!p.undoTheme(from: first, to: never), "once")
        // a pinned mode follows the pick, and comes back with it
        p.themeMode = .dark
        let before = p.themeChoice, light = try pick("gruvbox-light")
        #expect(light.mode == .light && p.undoTheme(from: light, to: before))
        #expect(LumiPreferences(store: PreferencesStore(fileURL: apple)).themeChoice == before && before.mode == .dark)
        // an older toast, after another pick
        let one = try pick("lumi-farol"), two = try pick("gruvbox-light")
        #expect(!p.undoTheme(from: one, to: before) && p.themeChoice == two)
    }

    @Test("a theme row is written only by a pick or a reset; a reset takes it out")
    func explicitOnly() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), settings = dir.appendingPathComponent("settings.yaml")
        let store = PreferencesStore(fileURL: apple), p = LumiPreferences(store: store)
        let access = PreferencesSettingsAccess(prefs: p, store: store)
        func text() -> String { (try? String(contentsOf: settings, encoding: .utf8)) ?? "" }
        // Other settings, the mode, a reload and drawing add no row.
        p.themeMode = .dark
        access.set("editor.vim", .bool(false))
        p.reloadFromStore()
        _ = p.themeChoice.theme(.dark)
        #expect(!text().contains("theme-dark") && !text().contains("theme-light"))
        // Choosing the default itself is a choice.
        let row = try #require(SettingsRegistry.shared.byID["appearance.theme-dark"])
        #expect(!access.isChanged(row))
        p.themeDark = dark
        #expect(text().contains("appearance.theme-dark: \(dark)") && access.isChanged(row))
        // Adopting a row the terminal removed does not write it back.
        SettingsStore(fileURL: settings).unset("appearance.theme-dark")
        p.reloadFromStore()
        #expect(p.themeDark == nil && !text().contains("theme-dark"))
        // The settings screen's reset removes the row; undo brings it back.
        p.themeDark = "nord"
        #expect(access.set("appearance.theme-dark", .null))
        #expect(p.themeDark == nil && !text().contains("theme-dark"))
        #expect(access.set("appearance.theme-dark", .string("nord")) && p.themeDark == "nord")
        #expect(!access.set("editor.vim", .null))
    }

    @Test("a pick that does not reach settings.yaml is told, and tried again")
    func pickNotSaved() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), settings = dir.appendingPathComponent("settings.yaml")
        let p = LumiPreferences(store: PreferencesStore(fileURL: apple))
        p.themeDark = "nord"
        #expect(!p.takeThemeSaveFailed())
        let good = try Data(contentsOf: settings)
        // Someone leaves the file in a state lumi must not write over.
        try Data("version: 1\nsettings:\n  editor.vim: [oops\n".utf8).write(to: settings)
        p.themeDark = "lumi-farol"
        #expect(p.themeDark == "lumi-farol" && p.takeThemeSaveFailed())
        #expect(!p.takeThemeSaveFailed(), "told once")
        p.themeMode = p.themeMode == .dark ? .light : .dark
        #expect(p.takeThemeSaveFailed())
        // Mended: the same pick is written now.
        try good.write(to: settings)
        p.themeDark = "gruvbox-dark"
        #expect(!p.takeThemeSaveFailed())
        #expect(try String(contentsOf: settings, encoding: .utf8).contains("theme-dark: gruvbox-dark"))
    }

    @Test("a theme id this build does not know is kept in the settings")
    func unknownKept() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), settings = dir.appendingPathComponent("settings.yaml")
        SettingsStore(fileURL: settings).set("appearance.theme-dark", .string("Meu Tema"))
        let p = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(p.themeDark == "Meu Tema" && p.themeChoice.theme(.dark).missing == "Meu Tema")
        p.themeMode = .dark
        #expect(SettingsStore(fileURL: settings).value("appearance.theme-dark") == .string("Meu Tema"))
    }
}
