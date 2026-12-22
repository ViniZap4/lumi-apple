import Foundation

// Writing a book's settings without losing what was there: a save starts
// from what is on disk, replaces only the sections the form edits, and is
// refused when the file (or the section) could not be read. A form may
// save only what it read, for the book it read it from.

/// The parts of a book's settings one form edits.
public enum BookSettingsPart: Sendable {
    /// `timezone` and `daily` (Calendário).
    case dates
    /// `templates` and `rules` (Pastas).
    case folders
    /// `task_statuses` (Tarefas).
    case statuses

    var yamlKeys: [String] {
        switch self {
        case .dates: return ["timezone", "daily"]
        case .folders: return ["templates", "rules"]
        case .statuses: return ["task_statuses"]
        }
    }
}

public enum BookSettingsFileError: Error, Equatable, LocalizedError {
    /// The file exists and could not be read as UTF-8 text.
    case unreadable
    /// A section uses YAML lumi does not read; saving would erase it.
    case unsupported(String)
    /// The answer belongs to a book that is no longer the open one.
    case otherBook
    /// The part was changed elsewhere since the form read it.
    case changed

    public var errorDescription: String? {
        switch self {
        case .unreadable: return L("settings.book.file.unreadable")
        case let .unsupported(key): return L("settings.book.file.unsupported", key)
        case .otherBook: return L("settings.book.file.other_book")
        case .changed: return L("settings.book.file.changed")
        }
    }
}

public enum BookSettingsFile {
    public static func url(root: URL) -> URL { root.appendingPathComponent(".lumi/book.yaml") }

    /// The file's text, nil when there is none. Any other failure throws:
    /// "not read" must never look like "empty".
    public static func text(root: URL) throws -> String? {
        let data: Data
        do {
            data = try Data(contentsOf: url(root: root))
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            // A link to a file that is not there now is not a missing file.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url(root: root).path)) == nil else {
                throw BookSettingsFileError.unreadable
            }
            return nil
        } catch {
            throw BookSettingsFileError.unreadable
        }
        guard let t = String(validating: data, as: UTF8.self) else { throw BookSettingsFileError.unreadable }
        return t
    }

    static func write(_ text: String, root: URL) throws {
        // The book's folder must be there: a disk unmounted meanwhile is
        // not an empty book to create.
        guard FileManager.default.fileExists(atPath: root.path) else { throw BookSettingsFileError.unreadable }
        let u = url(root: root)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        // An atomic write replaces what the path names: follow a link, so
        // the link stays and the file it points at gets the text.
        try Data(text.utf8).write(to: u.resolvingSymlinksInPath(), options: .atomic)
    }
}

public extension BookDateSettings {
    /// `load(root:)` for forms: throws when the file exists and was not read.
    static func read(root: URL) throws -> BookDateSettings {
        guard let t = try BookSettingsFile.text(root: root) else { return BookDateSettings() }
        return parseYAML(t)
    }

    /// Save the `part` a form edited. Only the lines of the values that
    /// changed are written. `loaded` is what the form read: when that part
    /// is different now, nothing is written and `.changed` is thrown.
    /// `origins`: see `BookSettingsEdit`.
    @discardableResult
    static func writeLocal(root: URL, _ part: BookSettingsPart, loaded: BookDateSettings? = nil, origins: [Int?]? = nil,
                           _ edit: (inout BookDateSettings) -> Void) throws -> BookDateSettings {
        let before = try BookSettingsFile.text(root: root) ?? ""
        if let loaded, !parseYAML(before).sameValues(part, as: loaded) { throw BookSettingsFileError.changed }
        let after = try rewriting(before, part, origins: origins, edit)
        if after != before { try BookSettingsFile.write(after, root: root) }
        return parseYAML(after)
    }

    /// `text` with only the changed values of `part` replaced.
    static func rewriting(_ text: String, _ part: BookSettingsPart, origins: [Int?]? = nil,
                          _ edit: (inout BookDateSettings) -> Void) throws -> String {
        let doc = BookYAML.parse(text)
        for key in part.yamlKeys where !doc.understands(key) { throw BookSettingsFileError.unsupported(key) }
        let old = parseYAML(text)
        var new = old
        edit(&new)
        guard !new.sameValues(part, as: old) else { return text }
        let fresh = BookYAML.parse(new.yaml)
        var sections = doc.sections
        var added: [String] = []
        for key in part.yamlKeys where !new.sameValue(key, as: old) {
            guard let i = sections.lastIndex(where: { $0.key == key }) else {
                added += Self.trimmed(fresh.sections.last { $0.key == key }?.lines ?? [])
                continue
            }
            let lines = sections[i].lines
            switch key {
            case "timezone": sections[i].lines[0] = BookYAML.replacingValue(lines[0], with: BookYAML.quote(new.timezone))
            case "daily": sections[i].lines = BookYAML.editingMap(lines, old: old.dailyValues, new: new.dailyValues)
            case "templates": sections[i].lines = BookYAML.editingMap(lines, old: old.templatesValues, new: new.templatesValues)
            case "rules":
                let (a, b) = (old.rules.map(\.yamlValues), new.rules.map(\.yamlValues))
                sections[i].lines = BookYAML.editingList(lines, old: a, new: b, origins: BookSettingsEdit.origins(origins, old: a, new: b))
            default:
                let (a, b) = (old.taskStatuses.map(\.yamlValues), (new.taskStatusesCustom ? new.taskStatuses : []).map(\.yamlValues))
                sections[i].lines = BookYAML.editingList(lines, old: a, new: b, origins: BookSettingsEdit.origins(origins, old: a, new: b))
            }
        }
        var out = doc.preamble + sections.flatMap(\.lines)
        if !added.isEmpty { out = Self.trimmed(out) + added }
        if let last = out.last, !last.isEmpty { out.append("") }
        let after = TextLines(text).text(with: out)
        // What was asked for must read back, or nothing is written.
        guard parseYAML(after).sameValues(part, as: new) else { throw BookSettingsFileError.unsupported(part.yamlKeys[0]) }
        return after
    }

    private static func trimmed(_ lines: [String]) -> [String] {
        var l = lines
        while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
        return l
    }

    private var dailyValues: [BookYAML.Value] {
        [.init("folder", daily.folder.str, always: true), .init("format", Self.format(daily), always: true), .init("template", daily.template.str)]
    }

    private var templatesValues: [BookYAML.Value] { [.init("folder", templatesFolder)] }

    private static func format(_ d: DailyConfig) -> String { d.format.isEmpty ? DailyConfig.default.format.str : d.format.str }

    /// Whether one key of a part has the same value in both.
    private func sameValue(_ key: String, as o: BookDateSettings) -> Bool {
        switch key {
        case "timezone": return timezone == o.timezone
        case "daily": return daily.folder == o.daily.folder && Self.format(daily) == Self.format(o.daily) && daily.template == o.daily.template
        case "templates": return effectiveTemplatesFolder == o.effectiveTemplatesFolder
        case "rules": return rules == o.rules
        default: return (taskStatusesCustom ? taskStatuses : []) == (o.taskStatusesCustom ? o.taskStatuses : [])
        }
    }

    /// Whether a form that edits `part` would show the same in both.
    func sameValues(_ part: BookSettingsPart, as o: BookDateSettings) -> Bool {
        part.yamlKeys.allSatisfy { sameValue($0, as: o) }
    }

    /// The PATCH body: only the keys whose value changed. `raw` is the
    /// server's document now; what it holds that lumi does not know goes
    /// back as it came.
    func patchBody(_ part: BookSettingsPart, from old: BookDateSettings, raw: JV, origins: [Int?]? = nil) -> JV {
        let body = JV.emptyObj()
        func over(_ base: JV?, _ mine: JV, known: [GS]) -> JV {
            let out = JV.emptyObj()
            if let base, base.isObj { for kv in base.obj where !known.contains(kv.k) { out.set(kv.k, kv.v) } }
            for kv in mine.obj { out.set(kv.k, kv.v) }
            return out
        }
        func list(_ key: GS, _ mine: [JV], _ origins: [Int?], known: [GS]) -> JV {
            let base = raw[key]?.isArr == true ? raw[key]!.arr : []
            return .arr(zip(mine, origins).map { m, o in over(o.flatMap { base.indices.contains($0) ? base[$0] : nil }, m, known: known) })
        }
        for key in part.yamlKeys where !sameValue(key, as: old) {
            switch key {
            case "timezone": body.set("timezone", .str(GS(timezone)))
            case "daily": body.set("daily", over(raw["daily"], daily.jv, known: ["folder", "format", "template"]))
            case "templates": body.set("templates", over(raw["templates"], .obj(["folder": .str(GS(effectiveTemplatesFolder))]), known: ["folder"]))
            case "rules":
                let o = BookSettingsEdit.origins(origins, old: old.rules.map(\.yamlValues), new: rules.map(\.yamlValues))
                body.set("rules", list("rules", rules.map(\.jv), o, known: ["folder", "template", "name", "kind", "promote_target"]))
            default:
                // `[]` restores the defaults.
                let mine = taskStatusesCustom ? taskStatuses : []
                let o = BookSettingsEdit.origins(old.taskStatusesCustom ? origins : mine.map { _ in nil }, old: old.taskStatuses.map(\.yamlValues), new: mine.map(\.yamlValues))
                body.set("task_statuses", list("task_statuses", mine.map(\.jv), o, known: ["symbol", "name", "type", "next", "icon", "tone"]))
            }
        }
        return body
    }
}

private extension FolderRule {
    var yamlValues: [BookYAML.Value] {
        [.init("folder", folder.str, always: true), .init("template", template.str), .init("name", name.str), .init("kind", kind.str),
         .init("promote_target", plain: promoteTarget ? "true" : "")]
    }
}

private extension TaskStatus {
    var yamlValues: [BookYAML.Value] {
        [.init("symbol", symbol.str, always: true), .init("name", name.str, always: true), .init("type", type.str, always: true),
         .init("next", next.str, always: true), .init("icon", icon.str), .init("tone", tone.str)]
    }
}

/// Which item of a list as it was read each item of the edited list came
/// from: its comments and the keys lumi does not know follow it.
enum BookSettingsEdit {
    /// `given` when it fits; else equal items, then the same first value
    /// (folder, symbol), or position when no item came or went.
    static func origins(_ given: [Int?]?, old: [[BookYAML.Value]], new: [[BookYAML.Value]]) -> [Int?] {
        if let given, given.count == new.count {
            var seen = Set<Int>()
            return given.map { o in o.flatMap { old.indices.contains($0) && seen.insert($0).inserted ? $0 : nil } }
        }
        if old.count == new.count { return Array(old.indices) }
        var free = Array(old.indices)
        var out = [Int?](repeating: nil, count: new.count)
        for same in [{ (a: [BookYAML.Value], b: [BookYAML.Value]) in a == b }, { a, b in a.first == b.first }] {
            for i in new.indices where out[i] == nil {
                guard let at = free.firstIndex(where: { same(old[$0], new[i]) }) else { continue }
                out[i] = free.remove(at: at)
            }
        }
        return out
    }
}

/// A server book's settings, as the raw documents of its two calls.
public struct BookSettingsRemote: Sendable {
    public var get: @Sendable () async throws -> JV
    public var patch: @Sendable (JV) async throws -> JV

    public init(get: @escaping @Sendable () async throws -> JV, patch: @escaping @Sendable (JV) async throws -> JV) {
        self.get = get
        self.patch = patch
    }
}

/// Where a book keeps its settings.
public enum BookSettingsPlace: Sendable {
    case local(URL)
    case remote(BookSettingsRemote)
}

public extension BookFormGate {
    /// Save one part of the settings this form read. Refused when another
    /// book is open, when the form never got a good read, and when the part
    /// changed since (`.changed`): nothing is written then.
    func save(_ part: BookSettingsPart, open: String?, in place: BookSettingsPlace, origins: [Int?]? = nil,
              _ edit: @Sendable (inout BookDateSettings) -> Void) async throws -> BookDateSettings {
        guard isReady(for: open), let loaded else { throw BookSettingsFileError.otherBook }
        switch place {
        case let .local(root):
            return try BookDateSettings.writeLocal(root: root, part, loaded: loaded, origins: origins, edit)
        case let .remote(server):
            // The PATCH replaces a whole key: start from what is there now.
            let raw = try await server.get()
            let now = try LumiAPIClient.settingsAnswer(raw)
            guard now.sameValues(part, as: loaded) else { throw BookSettingsFileError.changed }
            var next = now
            edit(&next)
            let body = next.patchBody(part, from: now, raw: raw, origins: origins)
            guard !body.obj.isEmpty else { return now }
            return try LumiAPIClient.settingsAnswer(try await server.patch(body))
        }
    }
}

/// What a book-settings form may do: edit and save only after a good read
/// of the book that is still open. Late answers of another book are dropped.
public struct BookFormGate: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case idle, loading, ready, failed }
    public private(set) var book: String?
    public private(set) var phase: Phase = .idle
    /// The settings as this form read them.
    public private(set) var loaded: BookDateSettings?

    public init() {}

    public mutating func begin(_ book: String?) {
        self.book = book
        loaded = nil
        phase = book == nil ? .idle : .loading
    }

    /// Whether an answer asked for `book` may still touch the form.
    public func accepts(_ book: String?) -> Bool { book != nil && book == self.book }

    /// Close a read (nil: it failed). False when the answer is late: leave
    /// the form alone.
    public mutating func finish(_ book: String?, _ read: BookDateSettings?) -> Bool {
        guard accepts(book) else { return false }
        phase = read == nil ? .failed : .ready
        loaded = read
        return true
    }

    /// Whether the form may be edited and saved while `open` is the open book.
    public func isReady(for open: String?) -> Bool { phase == .ready && accepts(open) }
}
