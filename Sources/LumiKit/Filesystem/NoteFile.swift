import Foundation

/// Single-file load + write for notes. Mirrors the behavior of VaultScanner
/// for one path, but exposes the header and on-disk mtime so the editor can
/// detect external changes and keep the header's bytes.
public enum NoteFile {
    public struct Loaded: Sendable {
        public let note: Note
        /// `note.content` comes after it.
        public let header: NoteHeader
        public let mtime: Date
    }

    public static func load(at url: URL, vaultRoot: URL) throws -> Loaded {
        let (header, body) = NoteHeader.split(try bytes(at: url))
        let frontmatter = FrontmatterParser.parse(header)

        let mtime = (try? attribute(.modificationDate, at: url)) ?? Date()
        let ctime = (try? attribute(.creationDate, at: url)) ?? mtime

        let fileName = url.deletingPathExtension().lastPathComponent
        let resolvedTitle = frontmatter.title ?? fileName
        let resolvedID = frontmatter.id ?? Note.slug(from: resolvedTitle)
        let relativePath = url.path
            .replacingOccurrences(of: vaultRoot.path, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let note = Note(
            id: resolvedID,
            title: resolvedTitle,
            createdAt: frontmatter.createdAt ?? ctime,
            updatedAt: frontmatter.updatedAt ?? mtime,
            tags: frontmatter.tags,
            path: relativePath,
            content: body
        )
        return Loaded(note: note, header: header, mtime: mtime)
    }

    /// The file as it is, its byte order mark too.
    private static func bytes(at url: URL) throws -> String {
        let data = try Data(contentsOf: url), text = String(decoding: data, as: UTF8.self)
        // Bytes that are not text would not come back.
        guard text.utf8.elementsEqual(data) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text
    }

    /// The file's text, as edits are planned on it: without the mark.
    public static func text(at url: URL) throws -> String { NoteHeader.unmarked(try bytes(at: url)) }

    /// Puts `new` in a file that still says `old`; its mark stays. False:
    /// it says something else, or could not be written.
    public static func replace(_ old: String, with new: String, at url: URL) -> Bool {
        guard let now = try? bytes(at: url) else { return false }
        let text = NoteHeader.unmarked(now)
        guard text.utf8.elementsEqual(old.utf8) else { return false }
        return (try? Data(((text.utf8.count == now.utf8.count ? "" : "\u{FEFF}") + new).utf8).write(to: url, options: .atomic)) != nil
    }

    /// Atomic write of the header as it is, and the body. Returns the new
    /// on-disk mtime so the caller can update its conflict-detection baseline.
    @discardableResult
    public static func write(header: NoteHeader, body: String, to url: URL) throws -> Date {
        try Data(header.file(body).utf8).write(to: url, options: .atomic)
        return (try? attribute(.modificationDate, at: url)) ?? Date()
    }

    /// True when the on-disk mtime is newer than the loaded baseline (with a
    /// small tolerance for filesystem clock skew). Use before writing to flag
    /// conflicts.
    public static func hasChangedExternally(
        at url: URL,
        sinceLoadedAt loadedMTime: Date,
        tolerance: TimeInterval = 0.5
    ) -> Bool {
        guard let current = try? attribute(.modificationDate, at: url) else {
            return false
        }
        return current > loadedMTime.addingTimeInterval(tolerance)
    }

    private static func attribute(_ key: FileAttributeKey, at url: URL) throws -> Date {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attrs[key] as? Date else {
            throw LumiError.ioFailure(underlying: "missing \(key.rawValue) attribute")
        }
        return date
    }
}
