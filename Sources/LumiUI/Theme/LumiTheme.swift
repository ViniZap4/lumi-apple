import SwiftUI
import LumiKit

/// A theme as the Mac draws it: the catalogue entry and its colours. The
/// themes come from spec/themes/catalog.json (`ThemeCatalog`); nothing
/// here is typed by hand.
public struct LumiTheme: Identifiable, Sendable, Hashable, CustomStringConvertible {
    public let info: ThemeInfo
    public let tokens: ThemeTokens

    public init(_ info: ThemeInfo) {
        self.info = info
        tokens = ThemeTokens(name: info.id, colors: info.colors)
    }

    /// What settings store.
    public var id: String { info.id }
    public var rawValue: String { info.id }
    public var description: String { info.id }
    /// What people see, in the UI language.
    public var name: String { info.name() }

    public static func == (a: LumiTheme, b: LumiTheme) -> Bool { a.id == b.id && a.info.colors == b.info.colors }
    public func hash(into h: inout Hasher) { h.combine(info.id) }

    /// The built-ins, in picker order.
    public static let allCases: [LumiTheme] = ThemeCatalog.all.map(LumiTheme.init)
    public static var darkThemes: [LumiTheme] { allCases.filter { $0.info.appearance == .dark } }
    public static var lightThemes: [LumiTheme] { allCases.filter { $0.info.appearance == .light } }

    /// A built-in by id (or by an id it had before).
    public static func builtin(_ id: String) -> LumiTheme? { ThemeCatalog.theme(id).map(LumiTheme.init) }
    private static func known(_ id: String) -> LumiTheme { builtin(id)! }

    public static let defaultDark = known(ThemeCatalog.defaultID(.dark))
    public static let defaultLight = known(ThemeCatalog.defaultID(.light))

    // Named for tests, renders and previews.
    public static let tokyoNight = known("tokyo-night")
    public static let tokyoDay = known("tokyo-day")
    public static let catppuccinMocha = known("catppuccin-mocha")
    public static let catppuccinLatte = known("catppuccin-latte")
    public static let dracula = known("dracula")
    public static let obsidian = known("obsidian")
}
