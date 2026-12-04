import Foundation
import Observation
import Synchronization

/// The "Idioma / Language" setting (i18n, owner 2026-12-04). Same values
/// as the TUI's `config.yaml` key `language: auto|pt-BR|en`.
public enum LumiLanguage: String, CaseIterable, Identifiable, Sendable {
    /// Follows the system: `pt*` gives pt-BR, anything else English.
    case auto
    case ptBR = "pt-BR"
    case en

    public var id: String { rawValue }

    /// Parse the persisted value; unknown or empty → `.auto`.
    public static func parse(_ raw: String?) -> LumiLanguage {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return .auto }
        switch raw.lowercased() {
        case "pt-br", "pt_br", "pt": return .ptBR
        case "en": return .en
        default: return .auto
        }
    }

    /// The setting's row label. The two languages are always named in
    /// their own language; "Automático" follows the UI language.
    public var label: String {
        switch self {
        case .auto: return L("settings.language.auto")
        case .ptBR: return "Português (Brasil)"
        case .en: return "English"
        }
    }
}

/// A concrete UI language (what `.auto` resolves to).
public enum ResolvedLanguage: String, Sendable, CaseIterable {
    case ptBR = "pt-BR"
    case en

    /// The `.lproj` folder name inside the catalog bundle.
    public var lproj: String { rawValue }
}

/// lumi's string lookup. Copy lives in String Catalogs (`.xcstrings`) in
/// LumiKit's resources, one table per area; the table is the key's first
/// dotted segment (`settings.language.title` → `settings.xcstrings`).
/// Lookup goes straight to the chosen language's `.lproj`, so the app's
/// own setting overrides the system language and switches live.
///
/// Tests: `.auto` resolves to pt-BR inside a test runner, so existing
/// assertions and render snapshots stay pt-BR; English tests bind
/// `L10n.$override` (task-local, safe under parallel tests).
public enum L10n {
    /// Per-task language pin (tests, previews, offscreen renders).
    @TaskLocal public static var override: ResolvedLanguage?

    /// The user's setting. `LumiPreferences` sets it at launch and on
    /// change. Reading it (every `L(...)` does) registers an Observation
    /// dependency, so SwiftUI bodies that show copy re-render live when
    /// the language changes, without resetting view state.
    public static var preference: LumiLanguage {
        get { LanguageSetting.shared.value }
        set { LanguageSetting.shared.value = newValue }
    }

    /// The language the UI shows now.
    public static var current: ResolvedLanguage {
        if let o = override { return o }
        return resolve(preference)
    }

    /// `.auto` → the system's first preferred language (`pt*` → pt-BR,
    /// else English); test runners resolve `.auto` to pt-BR.
    public static func resolve(_ pref: LumiLanguage,
                               preferredLanguages: [String] = Locale.preferredLanguages,
                               runningTests: Bool = isRunningTests) -> ResolvedLanguage {
        switch pref {
        case .ptBR: return .ptBR
        case .en: return .en
        case .auto:
            if runningTests { return .ptBR }
            let first = preferredLanguages.first?.lowercased() ?? ""
            return first.hasPrefix("pt") ? .ptBR : .en
        }
    }

    /// The locale dates, relative times, numbers and plurals use. Keeps
    /// the system's region when it speaks the same language.
    public static var locale: Locale { locale(for: current) }

    public static func locale(for lang: ResolvedLanguage) -> Locale {
        let sys = Locale.current
        switch lang {
        case .ptBR:
            return sys.language.languageCode?.identifier == "pt" ? sys : Locale(identifier: "pt_BR")
        case .en:
            return sys.language.languageCode?.identifier == "en" ? sys : Locale(identifier: "en_US")
        }
    }

    /// Look up `key` (in the table its prefix names) and format the
    /// arguments with the language's locale. Plural keys take an Int
    /// argument (`%lld`) and use the catalog's plural variations.
    public static func tr(_ key: String, _ args: [any CVarArg] = [], language: ResolvedLanguage? = nil) -> String {
        let lang = language ?? current
        let format = lookup(key, lang) ?? lookup(key, .ptBR) ?? key
        guard !args.isEmpty else { return format }
        return String(format: format, locale: locale(for: lang), arguments: args)
    }

    /// Whether `key` exists in `lang` (tests).
    public static func has(_ key: String, in lang: ResolvedLanguage) -> Bool {
        lookup(key, lang) != nil
    }

    static func table(for key: String) -> String {
        key.split(separator: ".", maxSplits: 1).first.map(String.init) ?? key
    }

    private static let sentinel = "\u{1}missing\u{1}"

    private static func lookup(_ key: String, _ lang: ResolvedLanguage) -> String? {
        guard let bundle = bundles[lang] ?? nil else { return nil }
        let s = bundle.localizedString(forKey: key, value: sentinel, table: table(for: key))
        return s == sentinel ? nil : s
    }

    private static let bundles: [ResolvedLanguage: Bundle?] = {
        var out: [ResolvedLanguage: Bundle?] = [:]
        for lang in ResolvedLanguage.allCases {
            out[lang] = Bundle.module.path(forResource: lang.lproj, ofType: "lproj").flatMap(Bundle.init(path:))
        }
        return out
    }()

    /// The catalog bundle (tests read the `.lproj` list from it).
    public static var catalogBundle: Bundle { Bundle.module }

    public static let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil || env["SWIFT_TESTING_ENABLED"] != nil { return true }
        let name = ProcessInfo.processInfo.processName.lowercased()
        return name == "xctest" || name.contains("swiftpm-testing-helper") || name.hasSuffix("packagetests")
    }()

    // MARK: Dates (follow the UI language)

    /// "há 2 min" / "2 min ago".
    public static func relative(_ date: Date, to now: Date = Date()) -> String {
        date.formatted(Date.RelativeFormatStyle(presentation: .named, locale: locale))
    }

    /// `Date.formatted(date:time:)` in the UI language.
    public static func date(_ date: Date, date d: Date.FormatStyle.DateStyle = .abbreviated,
                            time t: Date.FormatStyle.TimeStyle = .omitted) -> String {
        date.formatted(Date.FormatStyle(date: d, time: t, locale: locale))
    }
}

/// Thread-safe, observable holder of the language setting.
final class LanguageSetting: Observable, Sendable {
    static let shared = LanguageSetting()
    private let registrar = ObservationRegistrar()
    private let storage = Mutex<LumiLanguage>(.auto)

    var value: LumiLanguage {
        get {
            registrar.access(self, keyPath: \.value)
            return storage.withLock { $0 }
        }
        set {
            guard storage.withLock({ $0 }) != newValue else { return }
            registrar.withMutation(of: self, keyPath: \.value) {
                storage.withLock { $0 = newValue }
            }
        }
    }
}

/// Shorthand: `L("settings.language.title")`; plural keys take the count (`L(key, n)`).
public func L(_ key: String, _ args: any CVarArg...) -> String {
    L10n.tr(key, args)
}
