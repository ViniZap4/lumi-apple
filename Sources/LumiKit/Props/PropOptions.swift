import Foundation

// Suggestions of typed properties (SPEC-PROPRIEDADES §3): what each
// editor lists, from the book's sources. Pure; the views draw it.

/// A note the note picker offers.
public struct PropNoteItem: Equatable, Sendable {
    public var path: String
    public var title: String
    /// The note's `lumi:` kind (issue, project, cycle, release…), "" for a note.
    public var kind: String

    public init(path: String, title: String = "", kind: String = "") {
        self.path = path
        self.title = title.isEmpty ? PropRows.noteName(path) : title
        self.kind = kind
    }
}

/// Where suggestions come from (one book; what the session can already read).
public struct PropSources {
    public var today: String
    public var notes: [PropNoteItem]
    /// Member usernames (no `@`).
    public var members: [String]
    /// Tag → notes using it (the tags index).
    public var tags: [String: Int]
    /// Frontmatter key → notes using it (the `a` key box).
    public var bookKeys: [String: Int]
    /// The book settings' `properties:`.
    public var schema: JV?
    /// The book's issue registry (statuses and types), when it has one.
    public var registry: P2Registry?
    /// The values already used for a key in the book, most used first.
    public var valuesUsed: (String) -> [String]

    public init(today: String, notes: [PropNoteItem] = [], members: [String] = [], tags: [String: Int] = [:],
                bookKeys: [String: Int] = [:], schema: JV? = nil, registry: P2Registry? = nil,
                valuesUsed: @escaping (String) -> [String] = { _ in [] }) {
        self.today = today
        self.notes = notes
        self.members = members
        self.tags = tags
        self.bookKeys = bookKeys
        self.schema = schema
        self.registry = registry
        self.valuesUsed = valuesUsed
    }

    public var notePaths: [String] { notes.map(\.path) }
}

/// One suggestion.
public struct PropOption: Equatable, Identifiable, Sendable {
    /// What is written.
    public var value: String
    /// What shows (the registry's name, the note's title, `@user`, `#tag`).
    public var label: String
    public var detail: String = ""
    /// A theme tone name (never hex), "" for none.
    public var tone: String = ""
    /// A status icon token / a kind, "" for none.
    public var icon: String = ""
    public var id: String { value }

    public init(value: String, label: String, detail: String = "", tone: String = "", icon: String = "") {
        self.value = value
        self.label = label
        self.detail = detail
        self.tone = tone
        self.icon = icon
    }
}

public enum PropOptions {
    /// At most this many suggestions show.
    public static let limit = 50

    /// Priority tones (§7).
    public static func priorityTone(_ p: String) -> String {
        switch p {
        case "p0": return "danger"
        case "p1": return "warning"
        case "p2": return "info"
        default: return "muted"
        }
    }

    /// A status's stage tone (P2ViewModel.stageTone, nonisolated).
    public static func stageTone(_ s: P2Status) -> String {
        let t = s.tone.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty, !t.hasPrefix("#"), KindStyle.validTone(t) { return t }
        switch s.category {
        case P2Category.active: return "accent"
        case P2Category.done: return "success"
        default: return "muted"
        }
    }

    /// The kinds a note field narrows to (§3).
    static func kinds(_ key: String, builtin: Bool) -> Set<String>? {
        guard builtin else { return nil }
        switch key {
        case "parent", "epic": return ["issue"]
        case "cycle": return ["cycle"]
        case "release": return ["release"]
        case "projects": return ["project"]
        default: return nil
        }
    }

    /// Every suggestion for a row (unfiltered, in order).
    public static func all(_ row: PropRow, _ s: PropSources) -> [PropOption] {
        let d = row.desc
        switch d.registry {
        case "issue_statuses":
            return (s.registry?.statuses ?? P2Registry.defaultStatuses).map {
                PropOption(value: $0.id, label: $0.name, tone: stageTone($0), icon: $0.icon.isEmpty ? $0.category : $0.icon)
            }
        case "issue_types":
            return (s.registry?.types ?? []).map { PropOption(value: $0.id, label: $0.name, tone: $0.tone.isEmpty ? "muted" : $0.tone, icon: $0.icon) }
        case "priority":
            return ["p0", "p1", "p2", "p3"].map { PropOption(value: $0, label: $0, tone: priorityTone($0)) }
        default: break
        }
        switch d.type {
        case .tags:
            return s.tags.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { PropOption(value: $0.key, label: "#" + $0.key, detail: String($0.value)) }
        case .person:
            return s.members.map { PropOption(value: $0, label: "@" + $0) }
        case .note:
            // issue fields narrow to their kind when the book has notes of it
            var pool = s.notes
            if let want = kinds(row.key, builtin: row.builtin) {
                let narrowed = pool.filter { want.contains($0.kind) }
                if !narrowed.isEmpty { pool = narrowed }
            }
            return pool
                .map { PropOption(value: $0.path, label: $0.title, detail: $0.path, icon: $0.kind) }
        case .list, .select, .multiselect, .text:
            var seen = Set<String>()
            var out: [PropOption] = []
            for v in d.options + s.valuesUsed(row.key) where seen.insert(v).inserted {
                out.append(PropOption(value: v, label: v))
            }
            return out
        default:
            return []
        }
    }

    /// The suggestions for a filter (the shared fuzzy matcher, accent- and
    /// case-insensitive), at most `limit`; chosen values of a multi value
    /// drop out.
    public static func filtered(_ row: PropRow, _ s: PropSources, query: String, chosen: [String] = []) -> [PropOption] {
        let taken = Set(chosen.map { $0.lowercased() })
        let items = all(row, s).filter { !taken.contains($0.value.lowercased()) }
        let q = query.trimmingCharacters(in: .whitespaces)
        let ranked = q.isEmpty ? items : FuzzyMatch.rank(items, query: q) { $0.label + " " + $0.detail }
        return Array(ranked.prefix(limit))
    }

    /// Whether a typed value not among the options may be written: a
    /// registry field or a schema select / multiselect accepts only its
    /// options; a person or note needs a match.
    public static func acceptsFree(_ row: PropRow) -> Bool {
        let d = row.desc
        if d.registry != nil { return false }
        switch d.type {
        case .select, .multiselect: return d.options.isEmpty
        case .note: return false
        default: return true
        }
    }
}
