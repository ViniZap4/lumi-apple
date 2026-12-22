import Foundation

/// A theme people can choose: a built-in of the shared catalogue, or one
/// of the person's own files.
public struct ThemeInfo: Hashable, Sendable, Identifiable {
    public enum Appearance: String, Sendable, CaseIterable { case dark, light }

    /// What settings store. Never shown for a built-in.
    public let id: String
    public var aliases: [String] = []
    /// By language; a file has one name for both.
    let names: [ResolvedLanguage: String]
    let descriptions: [ResolvedLanguage: String]
    public var family: String
    public var appearance: Appearance
    /// The id of its light or dark counterpart.
    public var pair: String?
    public var search: [String] = []
    public var colors: ThemeColors
    /// The flag's own colours (pride themes), for swatches only.
    public var flag: [ThemeColor] = []
    public var credit: String = ""
    public var license: String = ""

    /// One of the person's own files: its text, not lumi's, names it.
    init(file f: ThemeFile, appearance: Appearance, colors: ThemeColors) {
        self.init(id: f.id, names: [.ptBR: f.name, .en: f.name], descriptions: [:], family: ThemeFamily.personal.id, appearance: appearance,
                  pair: f.pair, colors: colors, credit: f.author ?? "")
    }

    init(id: String, aliases: [String] = [], names: [ResolvedLanguage: String], descriptions: [ResolvedLanguage: String], family: String,
         appearance: Appearance, pair: String? = nil, search: [String] = [], colors: ThemeColors, flag: [ThemeColor] = [], credit: String = "",
         license: String = "") {
        self.id = id
        self.aliases = aliases
        self.names = names
        self.descriptions = descriptions
        self.family = family
        self.appearance = appearance
        self.pair = pair
        self.search = search
        self.colors = colors
        self.flag = flag
        self.credit = credit
        self.license = license
    }

    /// From the person's folder, not from lumi's catalogue.
    public var isPersonal: Bool { family == ThemeFamily.personal.id }

    public func name(_ lang: ResolvedLanguage = L10n.current) -> String { names[lang] ?? names[.ptBR] ?? id }
    public func summary(_ lang: ResolvedLanguage = L10n.current) -> String { descriptions[lang] ?? "" }

    /// What a filter matches: both names, the id and the extra words.
    public var searchText: String { ([id] + names.values.sorted() + aliases + search).joined(separator: " ") }
}

public struct ThemeFamily: Hashable, Sendable, Identifiable {
    public let id: String
    let names: [ResolvedLanguage: String]
    public func name(_ lang: ResolvedLanguage = L10n.current) -> String { names[lang] ?? id }

    /// The themes a person added; never a family of the catalogue.
    public static let personal = ThemeFamily(id: "_personal", names: Dictionary(uniqueKeysWithValues: ResolvedLanguage.allCases.map {
        ($0, L10n.tr("settings.theme.personal", language: $0))
    }))
}

/// The built-in themes (spec/themes/catalog.json), in picker order. Read
/// once, on first use.
public enum ThemeCatalog {
    public static let families: [ThemeFamily] = ThemeCatalogData.families.split(separator: "\n").map {
        let f = $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return ThemeFamily(id: f[0], names: [.ptBR: f[1], .en: f[2]])
    }

    public static let all: [ThemeInfo] = parseAll()

    static func parseAll() -> [ThemeInfo] { ThemeCatalogData.themes.split(separator: "\n").map(parse) }

    /// The credits and licences of the palettes lumi ships
    /// (spec/themes/CREDITS.md and LICENSES.md).
    public static var credits: String { notice("THEME-CREDITS") }
    public static var licenses: String { notice("THEME-LICENSES") }

    /// One line of the credits: which themes, whose colours, under what.
    public struct Credit: Equatable, Sendable {
        public var themes, author, license: String
        public var source: URL?
    }

    /// The tables of `credits`, in order.
    public static let creditRows: [Credit] = credits.split(whereSeparator: \.isNewline).compactMap { line in
        guard line.hasPrefix("| ") else { return nil }
        let c = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard c.count == 4, c[0] != "themes" else { return nil }
        return Credit(themes: c[0], author: c[1], license: c[2], source: c[3].hasPrefix("https://") ? URL(string: c[3]) : nil)
    }

    private static func notice(_ name: String) -> String {
        Bundle.module.url(forResource: name, withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    private static let byID: [String: ThemeInfo] = {
        var m: [String: ThemeInfo] = [:]
        for t in all { for a in t.aliases { m[a] = t } }
        for t in all { m[t.id] = t }
        return m
    }()

    /// A built-in by its id, or by an id it had before.
    public static func theme(_ id: String) -> ThemeInfo? { byID[id] }

    /// The setting that names the theme of one appearance.
    public static func settingID(_ a: ThemeInfo.Appearance) -> String {
        a == .dark ? "appearance.theme-dark" : "appearance.theme-light"
    }

    /// The theme of someone who never chose: the settings registry's
    /// default, the same on every client (SPEC-THEMES §8.0). The
    /// catalogue's own pair becomes it with registry version 5; until then
    /// it only covers a registry that names a theme lumi does not have.
    public static func defaultID(_ a: ThemeInfo.Appearance, registry: SettingsRegistry = .shared) -> String {
        if let id = registry.byID[settingID(a)]?.defaultValue.stringValue, theme(id) != nil { return id }
        return a == .dark ? ThemeCatalogData.defaultDark : ThemeCatalogData.defaultLight
    }

    /// The themes of each family, in picker order.
    public static func grouped(_ themes: [ThemeInfo] = all) -> [(family: ThemeFamily, themes: [ThemeInfo])] {
        ([.personal] + families).compactMap { f in
            let l = themes.filter { $0.family == f.id }
            return l.isEmpty ? nil : (f, l)
        }
    }

    /// One line of the generated table (its generator checks the shape).
    private static func parse(_ line: Substring) -> ThemeInfo {
        let f = line.split(separator: "|", omittingEmptySubsequences: false)
        func words(_ s: Substring) -> [String] { s.split(separator: ";").map(String.init) }
        let c = colors(f[10])
        var strong: [ThemeTone: ThemeColor] = [:]
        for t in f[11].split(separator: ";") {
            let kv = t.split(separator: "=")
            if let tone = ThemeTone(rawValue: kv[0].replacingOccurrences(of: "-strong", with: "")) { strong[tone] = ThemeColor(hex: kv[1]) }
        }
        let n = ThemeSlot.allCases.count
        return ThemeInfo(id: String(f[0]), aliases: words(f[1]), names: [.ptBR: String(f[2]), .en: String(f[3])],
                         descriptions: f[8].isEmpty ? [:] : [.ptBR: String(f[8]), .en: String(f[9])],
                         family: String(f[4]), appearance: f[5] == "d" ? .dark : .light, pair: f[6].isEmpty ? nil : String(f[6]),
                         search: words(f[7]), colors: ThemeColors(slots: Array(c[..<n]), logo: Array(c[n...]), strong: strong),
                         flag: colors(f[12]), credit: String(f[13]), license: String(f[14]))
    }

    private static func colors(_ s: Substring) -> [ThemeColor] {
        var out: [ThemeColor] = []
        var v: UInt32 = 0
        for (i, c) in s.utf8.enumerated() {
            v = v << 4 | UInt32(c >= 0x61 ? c - 0x61 + 10 : c - 0x30)
            if i % 6 == 5 { out.append(ThemeColor(v)); v = 0 }
        }
        return out
    }
}
