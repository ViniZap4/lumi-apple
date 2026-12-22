import Foundation

/// The notes of a local book, as the AI may see and write them. An
/// instruction hidden in a note must not reach another file through it: only
/// notes, and only those that are inside the book once links are followed.
public struct AILocalNotes: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    private static func isNote(_ path: String) -> Bool { ["md", "canvas"].contains((path as NSString).pathExtension.lowercased()) }

    /// The path a reference is; nil: it is not a note's, or goes up.
    private static func path(_ ref: String) -> String? {
        ref.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") || !isNote(ref) ? nil : NoteTree.normalizePath(ref)
    }

    /// Where the note is on disk; nil: not one, or not of this book.
    func url(_ ref: String) -> URL? {
        guard let path = Self.path(ref), let u = try? BookPaths.file(path, in: root), Self.isNote(u.path) else { return nil }
        var s = stat()
        return stat(u.path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG ? u : nil
    }

    /// The note a reference means: a path, or a file name anywhere in the book.
    public func resolve(_ ref: String) -> String? {
        let r = NoteTree.normalizePath(ref)
        if let hit = [ref, ref + ".md"].first(where: { url($0) != nil }) { return NoteTree.normalizePath(hit) }
        let name = (r as NSString).lastPathComponent.lowercased()
        return paths().first {
            let file = ($0 as NSString).lastPathComponent
            return file.lowercased() == name || (file as NSString).deletingPathExtension.lowercased() == name
        }
    }

    public func text(_ path: String) -> String? { url(path).flatMap { try? NoteFile.text(at: $0) } }

    /// Puts `new` in the note that still says `old`.
    public func replace(_ path: String, _ old: String, with new: String) -> Bool { url(path).map { NoteFile.replace(old, with: new, at: $0) } ?? false }

    public func create(_ path: String, _ text: String) throws {
        guard let path = Self.path(path), let base = BookPaths.real(root.path), let u = try? BookPaths.place(path, in: root, new: true) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        do {
            try BookFiles(root: URL(fileURLWithPath: base)).write(Data(text.utf8), to: String(u.path.dropFirst(base.count + 1)), over: nil)
        } catch .changed, .linked { throw CocoaError(.fileWriteFileExists) } catch { throw CocoaError(.fileWriteUnknown) }
    }

    /// Every note, by its path in the book.
    public func paths() -> [String] {
        guard let base = BookPaths.real(root.path),
              let e = FileManager.default.enumerator(at: URL(fileURLWithPath: base), includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        for case let u as URL in e where Self.isNote(u.path) {
            let path = String(u.path.dropFirst(base.count + 1))
            // A link: only when it leads to a note of the book.
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true || url(path) != nil else { continue }
            out.append(path)
            if out.count >= 5_000 { break }
        }
        return out.sorted()
    }

    public func search(_ query: String, limit: Int) -> [(path: String, title: String, snippet: String)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [(String, String, String)] = []
        for p in paths() where p.hasSuffix(".md") {
            guard let t = text(p) else { continue }
            let title = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            if let r = t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
                let lo = t.index(r.lowerBound, offsetBy: -60, limitedBy: t.startIndex) ?? t.startIndex
                let hi = t.index(r.upperBound, offsetBy: 80, limitedBy: t.endIndex) ?? t.endIndex
                out.append((p, title, String(t[lo..<hi]).replacingOccurrences(of: "\n", with: " ")))
            } else if title.localizedCaseInsensitiveContains(q) {
                out.append((p, title, ""))
            }
            if out.count >= limit { break }
        }
        return out
    }
}
