import Foundation

/// The person's theme choice (`appearance.theme-mode`, `theme-dark`,
/// `theme-light`): one theme for dark, one for light, and which one is on.
public struct ThemeChoice: Equatable, Sendable {
    public typealias Appearance = ThemeInfo.Appearance

    public var mode: LumiPreferences.ThemeMode
    /// nil: never chose, the registry's default applies.
    public var dark: String?
    public var light: String?

    public init(mode: LumiPreferences.ThemeMode = .auto, dark: String? = nil, light: String? = nil) {
        self.mode = mode
        self.dark = dark
        self.light = light
    }

    public func id(_ a: Appearance) -> String? { a == .dark ? dark : light }

    /// Which of the two themes is on.
    public func active(systemIsDark: Bool) -> Appearance {
        switch mode {
        case .auto: return systemIsDark ? .dark : .light
        case .dark: return .dark
        case .light: return .light
        }
    }

    /// The theme one setting names (docs/SPEC-THEMES.md §8.2): as named,
    /// else the default of the same setting, never the other appearance's.
    /// `missing` is the id this device does not have.
    public func theme(_ a: Appearance, default fallbackID: String? = nil,
                      lookup: (String) -> ThemeInfo? = ThemeCatalog.theme) -> (theme: ThemeInfo, missing: String?) {
        let fallback = { ThemeCatalog.theme(fallbackID ?? ThemeCatalog.defaultID(a))! }
        guard let id = id(a), !id.isEmpty else { return (fallback(), nil) }
        if let t = lookup(id) { return (t, nil) }
        return (fallback(), id)
    }

    /// Choose `t`: it takes the setting of its own appearance. A pinned
    /// mode follows it; "follow the system" stays on.
    public mutating func pick(_ t: ThemeInfo) {
        if t.appearance == .dark { dark = t.id } else { light = t.id }
        if mode != .auto { mode = t.appearance == .dark ? .dark : .light }
    }
}

public extension ThemeInfo {
    /// Whether a filter keeps this theme: every word typed is somewhere in
    /// its names, id, family or search words (case and accents ignored).
    func matches(_ query: String) -> Bool {
        let words = Self.fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let fam = isPersonal ? .personal : ThemeCatalog.families.first { $0.id == family }
        let hay = Self.fold(([searchText] + ResolvedLanguage.allCases.compactMap { fam?.name($0) }).joined(separator: " "))
        return words.allSatisfy { hay.contains($0) }
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}
