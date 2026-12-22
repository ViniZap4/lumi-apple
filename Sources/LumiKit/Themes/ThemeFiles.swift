import Foundation

/// One file of the person's themes folder: a theme, or its errors
/// (docs/SPEC-THEMES.md §8.1).
public struct ThemeEntry: Equatable, Sendable, Identifiable {
    /// The file's name in the folder.
    public var file: String
    public var theme: ThemeInfo?
    public var errors: [ThemeDiag] = []
    public var warnings: [ThemeDiag] = []
    /// It stands in for the built-in with this id.
    public var replaces = false
    /// Another file with the same id is used instead.
    public var shadowedBy: String?
    /// `errors` are the file's as it is now; `theme` is its last good version.
    public var isStale = false

    public var id: String { file }

    /// What a list says under the theme, most important first: a hostile
    /// file has an error in every line, and the first ones are enough.
    public func notes(_ lang: ResolvedLanguage = L10n.current) -> [String] {
        var out = errors.prefix(3).map { $0.message(.error, lang) }
        if let shadowedBy { out.append(ThemeCopy.fill("settings.theme.notice.shadowed", ["file": ThemeText.clip(shadowedBy)], lang)) }
        if replaces, shadowedBy == nil, let t = theme.flatMap({ ThemeCatalog.theme($0.id) }) {
            out.append(ThemeCopy.fill("settings.theme.notice.replaces", ["name": t.name(lang)], lang))
        }
        return Array(out.prefix(3))
    }

    /// The file's name, fit to show.
    public var shownFile: String { ThemeText.clip(file) }
}

/// Which files are themes, which theme an id names, and which ids are free.
/// Pure; held to spec/vectors/themes/choose.cases.json.
public enum ThemeFiles {
    public static let maxFiles = 200

    /// The name without its extension; nil when the file is not a theme's.
    public static func stem(_ name: String) -> String? {
        guard !name.hasPrefix("."), let e = [".yaml", ".yml"].first(where: { name.hasSuffix($0) && name.utf8.count > $0.utf8.count }) else { return nil }
        return String(name.dropLast(e.count))
    }

    /// Whether two ids are the same, byte by byte.
    public static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    /// The names read, in byte order.
    public static func names(_ all: some Sequence<String>) -> [String] {
        Array(all.filter { stem($0) != nil }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.prefix(maxFiles))
    }

    public static func entry(_ name: String, _ data: Data) -> ThemeEntry {
        entry(name, ThemeReader.read(data, stem: stem(name) ?? name))
    }

    static func entry(_ name: String, _ read: ThemeReader.Result) -> ThemeEntry {
        let r = ThemeResolver.load(read)
        return ThemeEntry(file: name, theme: r.theme, errors: r.errors, warnings: r.warnings,
                          replaces: r.theme.map { ThemeCatalog.theme($0.id)?.id == $0.id } ?? false)
    }

    /// `entries` in `names` order, with repeated ids marked: the last is used.
    public static func marked(_ entries: [ThemeEntry]) -> [ThemeEntry] {
        var used: [ExactText: String] = [:]
        for e in entries { if let t = e.theme { used[ExactText(t.id)] = e.file } }
        return entries.map { e in
            var e = e
            e.shadowedBy = e.theme.flatMap { used[ExactText($0.id)] }.flatMap { same($0, e.file) ? nil : $0 }
            return e
        }
    }

    /// The theme `id` names: a file that reads, then a built-in.
    public static func theme(_ id: String, in entries: [ThemeEntry]) -> ThemeInfo? {
        entries.last { $0.theme.map { same($0.id, id) } ?? false }?.theme ?? ThemeCatalog.theme(id)
    }

    /// A theme's name in a list: with the id when one of the person's has the
    /// same name as another theme.
    public static func label(_ t: ThemeInfo, among names: ThemeNames, _ lang: ResolvedLanguage = L10n.current) -> String {
        guard t.isPersonal, names.isShared(t.name(lang), by: t.id) else { return t.name(lang) }
        return "\(t.name(lang)) (\(ThemeText.clip(t.id)))"
    }

    /// An id a setting names and no theme here has, fit to show.
    public static func shown(id: String) -> String { ThemeText.clip(id) }

    /// Whether a theme being added may not get `id` (§8.1): a built-in or an
    /// alias has it, a file here, or a setting, even when no theme on this
    /// device does. Otherwise a file could switch itself on. Swift's `==`
    /// on purpose: an id that only looks different is taken too.
    public static func isTaken(_ id: String, entries: [ThemeEntry], named: Set<String>) -> Bool {
        ThemeCatalog.theme(id) != nil || named.contains(id) || entries.contains { $0.theme?.id == id }
    }

    /// `id`, or it with the first free number: adding never replaces.
    public static func freeID(_ id: String, taken: (String) -> Bool) -> String {
        guard taken(id) else { return id }
        var n = 2
        while true {
            let s = "-\(n)"
            // An older file's id is any text (§7): cut between characters.
            var base = id
            while base.utf8.count + s.utf8.count > 40, base.count > 1 { base.removeLast() }
            if !taken(base + s) { return base + s }
            n += 1
        }
    }
}

/// Whose each name is, as people see names: with no case, no invisible
/// characters and one form of each letter. Built once per change of the
/// themes, because every row of a list asks.
public struct ThemeNames: Sendable {
    private var ids: [String: Set<ExactText>] = [:]

    public init(_ themes: [ThemeInfo]) {
        for t in themes {
            for l in ResolvedLanguage.allCases { ids[Self.seen(t.name(l)), default: []].insert(ExactText(t.id)) }
        }
    }

    /// Of lumi's own themes only.
    public static let builtIn = ThemeNames(ThemeCatalog.all)

    /// Whether another theme than `id` has this name.
    func isShared(_ name: String, by id: String) -> Bool {
        ids[Self.seen(name)]?.contains { $0 != ExactText(id) } ?? false
    }

    private static func seen(_ s: String) -> String {
        String(String.UnicodeScalarView(s.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter { ThemeText.isVisible(String($0)) }))
    }
}
