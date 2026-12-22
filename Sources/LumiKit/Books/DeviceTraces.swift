import Foundation

/// What this device remembers about where a person was in a book: layouts
/// and last notes to restore, recents, calendar and project tabs. They
/// name notes, so they leave with the book or the account that read them
/// (LGPD). Unsent text is not one of them: `UnsentCenter.leave` offers it.
public struct DeviceTraces {
    /// `UserDefaults` keys that end with a book id, or have it before `:`.
    static let perBook = ["lumi.calendarPanes.", "lumi.projectTabs."]
    static let perView = "lumi:display:"

    let layouts: PaneLayoutStore
    let memory: BookMemoryStore
    let recents: InicioRecentsStore
    let defaults: UserDefaults

    public init(layouts: PaneLayoutStore, memory: BookMemoryStore, recents: InicioRecentsStore, defaults: UserDefaults) {
        self.layouts = layouts
        self.memory = memory
        self.recents = recents
        self.defaults = defaults
    }

    /// These books are gone from this device, or their account is.
    public func forget(_ books: Set<String>) { forget { books.contains($0) } }

    /// Start: books that left while the app was closed. Only from a list
    /// that was read whole; a failed read must not cost anyone their place.
    public func sweep(listed: Set<String>) { forget { !listed.contains($0) } }

    private func forget(_ gone: (String) -> Bool) {
        layouts.forget(gone)
        memory.forget(books: gone)
        recents.forget(books: gone)
        for k in defaults.dictionaryRepresentation().keys {
            if let p = Self.perBook.first(where: k.hasPrefix) {
                if gone(String(k.dropFirst(p.count))) { defaults.removeObject(forKey: k) }
            } else if k.hasPrefix(Self.perView) {
                if gone(String(k.dropFirst(Self.perView.count).prefix { $0 != ":" })) { defaults.removeObject(forKey: k) }
            }
        }
    }
}
