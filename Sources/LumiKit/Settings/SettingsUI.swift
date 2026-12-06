import Foundation

/// The S2 screen contract (SPEC-SETTINGS §7.1 search, §7.8 deep links),
/// ported from `spec/go/settings/ui.go` and held to
/// `vectors/settings/{search,deeplink}.cases.json`.
public enum SettingsUI {
    /// Taxonomy labels (SPEC-SETTINGS §2): section id -> language -> label.
    public static let sectionLabels: [String: [String: String]] = [
        "general": ["pt-BR": "Geral", "en": "General"],
        "appearance": ["pt-BR": "Aparência", "en": "Appearance"],
        "editor": ["pt-BR": "Editor", "en": "Editor"],
        "keyboard": ["pt-BR": "Teclado", "en": "Keyboard"],
        "books": ["pt-BR": "Livros", "en": "Books"],
        "accounts": ["pt-BR": "Contas e servidores", "en": "Accounts & servers"],
        "ai": ["pt-BR": "IA", "en": "AI"],
        "sync": ["pt-BR": "Sincronização", "en": "Sync"],
        "privacy": ["pt-BR": "Privacidade", "en": "Privacy"],
        "about": ["pt-BR": "Sobre", "en": "About"],
    ]

    public static func sectionLabel(_ id: String, lang: String) -> String {
        sectionLabels[id]?[lang] ?? id
    }

    private static let foldMap: [Character: Character] = {
        var m: [Character: Character] = [:]
        let pairs: [(String, Character)] = [
            ("áàâãä", "a"), ("éèêë", "e"), ("íìîï", "i"), ("óòôõö", "o"), ("úùûü", "u"), ("ç", "c"), ("ñ", "n"),
        ]
        for (from, to) in pairs { for c in from { m[c] = to } }
        return m
    }()

    /// Lower case, the Latin accents of pt-BR/es/en removed, whitespace runs
    /// collapsed, ends trimmed.
    public static func fold(_ s: String) -> String {
        // Work on unicode scalars so a decomposed accent folds the same way.
        let composed = s.precomposedStringWithCanonicalMapping.lowercased()
        let mapped = String(composed.map { foldMap[$0] ?? $0 })
        return mapped.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Whether a row shows up for `platform`: on it, and not `hidden`.
    public static func onPlatform(_ row: SettingRow, _ platform: String) -> Bool {
        !row.hidden && (platform.isEmpty || row.platforms.isEmpty || row.platforms.contains(platform))
    }

    // MARK: Search (§7.1)

    /// Matching ids in display order: section (taxonomy order), tier,
    /// registry order. An empty query returns every row of the platform.
    public static func search(_ reg: SettingsRegistry, query: String, lang: String, platform: String) -> [String] {
        let q = fold(query)
        let words = q.split(separator: " ").map(String.init)
        struct Hit { var id: String; var sec: Int; var tier: Int; var idx: Int }
        var hits: [Hit] = []
        for (i, row) in reg.rows.enumerated() where onPlatform(row, platform) {
            let label = fold(row.label[lang] ?? "")
            let id = fold(row.id)
            let help = fold(row.help[lang] ?? "")
            var tier = 0
            if !q.isEmpty {
                let head = label + " " + id
                if label.contains(q) || id.contains(q) { tier = 0 }
                else if words.allSatisfy({ head.contains($0) }) { tier = 1 }
                else if words.allSatisfy({ (head + " " + help).contains($0) }) { tier = 2 }
                else { continue }
            }
            hits.append(Hit(id: row.id, sec: reg.sectionIndex(row.section), tier: tier, idx: i))
        }
        hits.sort { a, b in
            if a.sec != b.sec { return a.sec < b.sec }
            if a.tier != b.tier { return a.tier < b.tier }
            return a.idx < b.idx
        }
        return hits.map(\.id)
    }

    // MARK: Deep links (§7.8)

    public struct Link: Equatable, Sendable {
        public enum Target: String, Sendable { case root, section, row, invalid }
        public var target: Target
        public var section: String?
        public var id: String?
        public var notice: String?
        public init(_ target: Target, section: String? = nil, id: String? = nil, notice: String? = nil) {
            self.target = target; self.section = section; self.id = id; self.notice = notice
        }
    }

    private static let argChars: CharacterSet = {
        var cs = CharacterSet.letters
        cs.formUnion(.decimalDigits)
        cs.insert(charactersIn: " .-")
        return cs
    }()

    /// Resolves `:settings [arg]`, `lumi://settings[/arg]` or `#/settings[/arg]`.
    /// Pure and strict: anything unexpected is `.invalid` (nothing opens).
    public static func resolveLink(_ reg: SettingsRegistry, input: String, platform: String) -> Link {
        let arg: String
        if input.hasPrefix(":settings"), input.count == 9 || input[input.index(input.startIndex, offsetBy: 9)] == " " {
            arg = String(input.dropFirst(9)).trimmingCharacters(in: .whitespaces)
        } else if input.hasPrefix("lumi://") {
            guard !input.contains("#"), !input.contains("?") else { return Link(.invalid) }
            let rest = input.dropFirst("lumi://".count)
            let host = rest.prefix { $0 != "/" }
            guard host == "settings" else { return Link(.invalid) }
            let rawPath = String(rest.dropFirst(host.count))
            guard let path = rawPath.removingPercentEncoding else { return Link(.invalid) }
            let p = path.hasPrefix("/") ? String(path.dropFirst()) : path
            guard !p.contains("/") else { return Link(.invalid) }
            arg = p
        } else if input == "#/settings" || input.hasPrefix("#/settings/") {
            let raw = String(input.dropFirst("#/settings".count))
            let p = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
            guard !p.contains("/"), let dec = p.removingPercentEncoding else { return Link(.invalid) }
            arg = dec
        } else {
            return Link(.invalid)
        }
        if arg.isEmpty { return Link(.root) }
        guard arg.count <= 64, arg.unicodeScalars.allSatisfy({ argChars.contains($0) }) else { return Link(.invalid) }
        let a = fold(arg)
        // 1. exact row id
        if let row = reg.byID[a], onPlatform(row, platform) { return Link(.row, section: row.section, id: row.id) }
        // 2. section id or label (either language)
        for sec in reg.sections {
            let l = sectionLabels[sec] ?? [:]
            if a == sec || a == fold(l["pt-BR"] ?? "") || a == fold(l["en"] ?? "") {
                return reg.sectionVisible(sec, platform) ? Link(.section, section: sec) : Link(.root, notice: "unknown-setting")
            }
        }
        // 3. unique id suffix
        let hits = reg.rows.filter { onPlatform($0, platform) && $0.id.hasSuffix("." + a) }
        if hits.count == 1, let row = hits.first { return Link(.row, section: row.section, id: row.id) }
        // 4. unknown: the section named by the prefix, else the root
        if let dot = a.firstIndex(of: "."), dot != a.startIndex {
            let prefix = String(a[..<dot])
            if sectionLabels[prefix] != nil, reg.sectionVisible(prefix, platform) {
                return Link(.section, section: prefix, notice: "unknown-setting")
            }
        }
        return Link(.root, notice: "unknown-setting")
    }
}

extension SettingsRegistry {
    func sectionIndex(_ sec: String) -> Int { sections.firstIndex(of: sec) ?? sections.count }

    func sectionVisible(_ sec: String, _ platform: String) -> Bool {
        rows.contains { $0.section == sec && SettingsUI.onPlatform($0, platform) }
    }
}
