import Foundation

/// How a server note becomes a file on the Mac, byte for byte what the TUI
/// writes (`filesystem.RenderFrontmatter` + `MarkdownBytes`): the server's
/// frontmatter map between `---` fences (lumi's own keys first, the rest
/// sorted, timestamps plain), a blank line, the body with one trailing
/// newline. A canvas, or a note without frontmatter, is the bare body. A note
/// whose properties have no `id` gets none: bringing a note down, or showing
/// it, is no reason to write an id in it.
public enum LinkServerText {
    static let keyOrder = ["id", "title", "created_at", "updated_at", "tags"]

    public static func render(_ c: RemoteNoteContent) -> String {
        render(path: c.path, frontmatter: c.frontmatter, body: c.body)
    }

    public static func render(path: String, frontmatter: AuditJSONValue?, body: String) -> String {
        guard !path.lowercased().hasSuffix(".canvas"),
              case .object(let map)? = frontmatter, !map.isEmpty else { return body }
        return markdown(yamlLines(map), body: body)
    }

    static func markdown(_ fm: String, body: String) -> String {
        var b = body
        while b.hasSuffix("\n") { b.removeLast() }
        return (fm.isEmpty ? "" : "---\n" + fm + "\n---\n\n") + b + "\n"
    }

    static func yamlLines(_ map: [String: AuditJSONValue]) -> String {
        var out: [String] = []
        for k in sortedKeys(map) { emit(key: k, value: map[k]!, indent: 0, into: &out) }
        return out.joined(separator: "\n")
    }

    private static func sortedKeys(_ m: [String: AuditJSONValue], top: Bool = true) -> [String] {
        func rank(_ k: String) -> Int { top ? (keyOrder.firstIndex(of: k) ?? keyOrder.count) : 0 }
        return m.keys.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0 < $1 }
    }

    private static func emit(key: String, value: AuditJSONValue, indent: Int, into out: inout [String]) {
        let pad = String(repeating: " ", count: indent)
        let k = scalar(key)
        switch value {
        case .object(let m):
            if m.isEmpty { out.append("\(pad)\(k): {}"); return }
            out.append("\(pad)\(k):")
            for sub in sortedKeys(m, top: false) { emit(key: sub, value: m[sub]!, indent: indent + 2, into: &out) }
        case .array(let a):
            if a.isEmpty { out.append("\(pad)\(k): []"); return }
            out.append("\(pad)\(k):")
            for e in a { emitItem(e, indent: indent + 2, into: &out) }
        default:
            out.append("\(pad)\(k): \(inline(value))")
        }
    }

    private static func emitItem(_ v: AuditJSONValue, indent: Int, into out: inout [String]) {
        let pad = String(repeating: " ", count: indent)
        switch v {
        case .object(let m) where !m.isEmpty:
            var lines: [String] = []
            for sub in sortedKeys(m, top: false) { emit(key: sub, value: m[sub]!, indent: indent + 2, into: &lines) }
            lines[0] = pad + "- " + lines[0].dropFirst(indent + 2)
            out.append(contentsOf: lines)
        case .array(let a) where !a.isEmpty:
            out.append("\(pad)-")
            for e in a { emitItem(e, indent: indent + 2, into: &out) }
        default:
            out.append("\(pad)- \(inline(v))")
        }
    }

    static func number(_ d: Double) -> String { d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d) }

    private static func inline(_ v: AuditJSONValue) -> String {
        switch v {
        case .string(let s): return scalar(s, dates: true)
        case .number(let d): return number(d)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array: return "[]"
        case .object: return "{}"
        }
    }

    private static let timestamp = try! NSRegularExpression(
        pattern: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$"#)
    private static let yamlWords: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~", "y", "n"]

    /// A string as YAML: plain when YAML reads it back as the same string
    /// (timestamps stay plain, a midnight-UTC one becomes a date, like the
    /// server's parser reads them), double-quoted otherwise.
    static func scalar(_ s: String, dates: Bool = false) -> String {
        if dates, s.range(of: timestamp.pattern, options: .regularExpression) != nil {
            return s.hasSuffix("T00:00:00Z") ? String(s.prefix(10)) : s
        }
        if needsQuotes(s) {
            var q = "\""
            for u in s.unicodeScalars {
                switch u {
                case "\"": q += "\\\""
                case "\\": q += "\\\\"
                case "\n": q += "\\n"
                case "\r": q += "\\r"
                case "\t": q += "\\t"
                default:
                    if u.value < 0x20 || u.value == 0x7f { q += String(format: "\\x%02x", u.value) } else { q.unicodeScalars.append(u) }
                }
            }
            return q + "\""
        }
        return s
    }

    private static func needsQuotes(_ s: String) -> Bool {
        if s.isEmpty { return true }
        if yamlWords.contains(s.lowercased()) { return true }
        if let f = s.unicodeScalars.first, "-?:,[]{}#&*!|>'\"%@` \t".unicodeScalars.contains(f) { return true }
        if let l = s.unicodeScalars.last, l == " " || l == "\t" || l == ":" { return true }
        if s.contains(": ") || s.contains(" #") { return true }
        if s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return true }
        if Double(s) != nil || s.hasPrefix("0x") || s.hasPrefix("0o") || s.hasPrefix(".") && Double("0" + s) != nil { return true }
        if s.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil { return true }
        return false
    }
}

extension LinkScan {
    /// `withID` that replaces an existing frontmatter `id:` line (TUI `SetID`),
    /// everything else byte for byte.
    public static func setID(_ content: String, id: String) -> String {
        var (h, body) = NoteHeader.split(content)
        if h.entry("id") != nil {
            h.set("id", id, insert: false)
            return h.file(body)
        }
        return withID(content, id: id)
    }
}

/// The folder side of `keep_both` (SPEC-LIVROS-SERVIDORES §2.5), as the TUI's
/// `settleKeepBoth`: the server kept its own note at the conflicting path and
/// holds the local text as a new note at `<stem> (importado).md`. The local
/// file moves there (never deleted, content intact) and takes that note's id;
/// the server's original is pulled into the freed path. When the copy's path
/// is taken locally, or anything does not check out, nothing is moved.
public enum LinkSettle {
    /// `serverText(noteID)`: the note as a file (`LinkServerText.render`).
    /// Returns true when the folder now mirrors the server.
    @discardableResult
    public static func keepBoth(root: URL, entry e: LinkEntry,
                                serverText: @Sendable (String) async -> String?) async -> Bool {
        let files = BookFiles(root: root), canvas = e.path.lowercased().hasSuffix(".canvas")
        guard safe(e.path), safe(e.serverPath), !e.serverID.isEmpty, (try? files.exists(e.serverPath)) == false,
              let data = try? files.read(e.path), let local = String(data: data, encoding: .utf8),
              let remote = await serverText(e.serverID) else { return false }
        let text = Data((canvas ? local : LinkScan.setID(local, id: e.serverID)).utf8)
        guard FolderMirror.bodyHash(FrontmatterParser.split(local).body) == FolderMirror.bodyHash(FrontmatterParser.split(remote).body) else { return false }
        do {
            try files.write(text, to: e.serverPath, over: nil)
        } catch { return false }
        // Saved while the server answered, the original stays as it is.
        do { try files.remove(e.path, saying: data) } catch {
            try? files.remove(e.serverPath, saying: text)
            return false
        }
        if let c = e.conflict, !c.otherNoteID.isEmpty, safe(c.otherPath), let other = await serverText(c.otherNoteID) {
            try? files.write(Data(other.utf8), to: c.otherPath, over: nil)
        }
        return true
    }

    /// A note's place in the book, by its name alone.
    static func safe(_ p: String) -> Bool {
        FolderMirror.safeRel(p) == p
    }
}
