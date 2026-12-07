import Foundation

/// Row names of one explorer column: notes whose title is shared across
/// kinds get a kind suffix ("test · canvas"). Computed once per column
/// body (O(n)), never per row.
public enum ExplorerDisplayNames {
    public static func make(_ entries: [ExplorerEntry], kind: (ExplorerEntry) -> NoteKind) -> [String: String] {
        let notes = entries.filter { $0.kind == .note }
        guard !notes.isEmpty else { return [:] }
        let names = NoteKind.disambiguated(notes.map { (title: $0.name, kind: kind($0)) })
        return Dictionary(zip(notes.map(\.key), names), uniquingKeysWith: { a, _ in a })
    }
}
