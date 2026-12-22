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

    public var errorDescription: String? {
        switch self {
        case .unreadable: return L("settings.book.file.unreadable")
        case let .unsupported(key): return L("settings.book.file.unsupported", key)
        case .otherBook: return L("settings.book.file.other_book")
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
            return nil
        } catch {
            throw BookSettingsFileError.unreadable
        }
        guard let t = String(data: data, encoding: .utf8) else { throw BookSettingsFileError.unreadable }
        return t
    }

    static func write(_ text: String, root: URL) throws {
        // The book's folder must be there: a disk unmounted meanwhile is
        // not an empty book to create.
        guard FileManager.default.fileExists(atPath: root.path) else { throw BookSettingsFileError.unreadable }
        let u = url(root: root)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u, options: .atomic)
    }
}

public extension BookDateSettings {
    /// `load(root:)` for forms: throws when the file exists and was not read.
    static func read(root: URL) throws -> BookDateSettings {
        guard let t = try BookSettingsFile.text(root: root) else { return BookDateSettings() }
        return parseYAML(t)
    }

    /// Save the `part` a form edited, keeping every other section as it is.
    /// Returns the settings as they are on disk now.
    @discardableResult
    static func writeLocal(root: URL, _ part: BookSettingsPart, _ edit: (inout BookDateSettings) -> Void) throws -> BookDateSettings {
        let before = try BookSettingsFile.text(root: root) ?? ""
        let after = try rewriting(before, part, edit)
        if after != before { try BookSettingsFile.write(after, root: root) }
        return parseYAML(after)
    }

    /// `text` with only the sections of `part` replaced.
    static func rewriting(_ text: String, _ part: BookSettingsPart, _ edit: (inout BookDateSettings) -> Void) throws -> String {
        let doc = BookYAML.parse(text)
        for key in part.yamlKeys where !doc.understands(key) { throw BookSettingsFileError.unsupported(key) }
        var s = parseYAML(text)
        edit(&s)
        let fresh = BookYAML.parse(s.yaml)
        var pending = part.yamlKeys.compactMap { k in fresh.sections.last { $0.key == k } }
        var out: [String] = doc.preamble
        for sec in doc.sections {
            guard part.yamlKeys.contains(sec.key) else { out += sec.lines; continue }
            // Comments and blank lines after the section stay in place.
            let tail = sec.lines.dropFirst().reversed().prefix { l in
                l.hasPrefix("#") || l.trimmingCharacters(in: .whitespaces).isEmpty
            }.reversed()
            if let i = pending.firstIndex(where: { $0.key == sec.key }) {
                out += trimmed(pending.remove(at: i).lines)
            }
            out += tail
        }
        if !pending.isEmpty {
            out = trimmed(out)
            for p in pending { out += trimmed(p.lines) }
        }
        var t = out.joined(separator: "\n")
        if !t.isEmpty, !t.hasSuffix("\n") { t += "\n" }
        return t
    }

    private static func trimmed(_ lines: [String]) -> [String] {
        var l = lines
        while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
        return l
    }

    /// The PATCH body of one part.
    func patchBody(_ part: BookSettingsPart) -> JV {
        switch part {
        case .dates: return jv
        case .folders: return templatesPatch
        case .statuses: return statusesPatch
        }
    }
}

/// What a book-settings form may do: edit and save only after a good read
/// of the book that is still open. Late answers of another book are dropped.
public struct BookFormGate: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case idle, loading, ready, failed }
    public private(set) var book: String?
    public private(set) var phase: Phase = .idle

    public init() {}

    public mutating func begin(_ book: String?) {
        self.book = book
        phase = book == nil ? .idle : .loading
    }

    /// Whether an answer asked for `book` may still touch the form.
    public func accepts(_ book: String?) -> Bool { book != nil && book == self.book }

    /// Close a read. False when the answer is late: leave the form alone.
    public mutating func finish(_ book: String?, ok: Bool) -> Bool {
        guard accepts(book) else { return false }
        phase = ok ? .ready : .failed
        return true
    }

    /// Whether the form may be edited and saved while `open` is the open book.
    public func isReady(for open: String?) -> Bool { phase == .ready && accepts(open) }
}
