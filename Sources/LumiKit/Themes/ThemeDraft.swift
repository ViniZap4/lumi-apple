import Foundation

/// What a chosen file holds, before the person decides to keep it
/// (docs/SPEC-THEMES.md §8.1, §9): its themes, or why it has none.
public struct ThemeDraft: Equatable, Sendable, Identifiable {
    /// One theme to add. The text is kept as it came; only its id may change.
    public struct Theme: Equatable, Sendable {
        public var theme: ThemeInfo
        public var warnings: [ThemeDiag] = []
        /// Where each colour came from, for a file of another tool.
        public var from: [ThemeSlot: String] = [:]
        var text: Data
        var idLine: Int?
        /// lumi's own text of another tool's theme: free to rewrite.
        var converted: ThemeFile?
    }

    public let id = UUID()
    /// The chosen file's name, fit to show.
    public var file: String
    public var format: ThemeImport.Format?
    public var themes: [Theme] = []
    public var errors: [String] = []

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Reads a file the person chose. Nothing is saved.
    public static func read(_ url: URL, _ lang: ResolvedLanguage = L10n.current) -> ThemeDraft {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = ThemeFolder.read(url.path, limit: ThemeImport.maxBytes) else {
            return ThemeDraft(file: ThemeText.clip(url.lastPathComponent), errors: [ThemeDiag("unreadable").message(.error, lang)])
        }
        return read(data, filename: url.lastPathComponent, lang)
    }

    public static func read(_ data: Data, filename: String, _ lang: ResolvedLanguage = L10n.current) -> ThemeDraft {
        var out = ThemeDraft(file: ThemeText.clip(filename))
        let stem = ThemeImport.stem(filename)
        func own() -> [ThemeDiag] {
            let r = ThemeReader.read(data, stem: stem), t = ThemeResolver.load(r)
            if let theme = t.theme { out.themes = [Theme(theme: theme, warnings: t.warnings, text: data, idLine: r.idLine)] }
            return t.errors
        }
        guard data.count <= ThemeImport.maxBytes else {
            out.errors = [ThemeDiag("import_too_large").message(.import, lang)]
            return out
        }
        out.format = ThemeImport.detect(data)
        if out.format == .lumi {
            out.errors = own().map { $0.message(.error, lang) }
            return out
        }
        let r = ThemeImport.read(data, filename: filename)
        out.format = r.format
        for t in r.themes {
            let text = Data(t.file.text().utf8), l = ThemeResolver.load(text, stem: t.file.id)
            if let theme = l.theme {
                out.themes.append(Theme(theme: theme, warnings: l.warnings, from: t.from, text: text, converted: t.file))
            } else {
                out.errors += l.errors.map { $0.message(.error, lang) }
            }
        }
        if let e = r.error {
            // Maybe a terminal theme from before the format (§7).
            if r.format == nil {
                // Read whole, so that a theme over the limit is told so.
                let older = ThemeReader.read(data, stem: stem, limit: ThemeImport.maxBytes)
                if !older.errors.contains(where: { $0.code == "missing_key" || $0.code == "not_text" }) {
                    out.errors = own().map { $0.message(.error, lang) }
                    return out
                }
            }
            out.errors = [e.message(.import, format: r.format?.label ?? "", lang)]
        }
        return out
    }
}

extension ThemeDraft.Theme {
    /// The file to save under `id`, or why it cannot hold that id.
    /// `renamed`: the new ids of the themes added with this one.
    func data(id: String, renamed: [String: String]) throws(ThemeLibrary.AddError) -> Data {
        let out: Data
        if var f = converted {
            f.id = id
            f.pair = f.pair.map { renamed[$0] ?? $0 }
            out = Data(f.text().utf8)
        } else {
            out = rewritten(id)
        }
        // A longer id in a file that was at the limit.
        guard out.count <= ThemeFile.maxBytes else { throw .tooLarge }
        guard let saved = ThemeResolver.load(out, stem: ThemeFolder.fileStem(id)).theme?.id, ThemeFiles.same(saved, id) else { throw .failed }
        return out
    }

    /// The text as it came, with `id` in place of its own.
    private func rewritten(_ id: String) -> Data {
        // The name of the file gives the id when the text does not.
        if ThemeFiles.same(id, theme.id), idLine != nil || ThemeFolder.fileStem(id) == id { return text }
        var lines = [UInt8](text).split(separator: 0x0A, omittingEmptySubsequences: false).map(Array.init)
        func line(_ s: String, like i: Int) -> [UInt8] { Array(s.utf8) + (lines[i].last == 0x0D ? [0x0D] : []) }
        if let n = idLine {
            let isLegacy = ThemeReader.normalized(text).map { !ThemeReader.isLumiTheme($0) } ?? false
            let bom = n == 1 && lines[0].starts(with: [0xEF, 0xBB, 0xBF]) ? Array(lines[0].prefix(3)) : []
            lines[n - 1] = bom + line((isLegacy ? "name: " : "id: ") + id, like: n - 1)
        } else if let i = lines.firstIndex(where: { ThemeReader.isLumiTheme($0.starts(with: [0xEF, 0xBB, 0xBF]) ? Array($0.dropFirst(3)) : $0) }) {
            // The last line may have no end to copy.
            if i == lines.count - 1 { lines.append([]) }
            lines.insert(line("id: " + id, like: i), at: i + 1)
        }
        return Data(lines.joined(separator: [0x0A]))
    }
}
