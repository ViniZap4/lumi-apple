import Foundation

/// How a server note becomes a file on the Mac, byte for byte what the TUI
/// writes (`filesystem.RenderFrontmatter` + `MarkdownBytes`): the server's
/// frontmatter map between `---` fences (lumi's own keys first, the rest
/// sorted, timestamps plain), a blank line, the body with one trailing
/// newline. A canvas, or a note without frontmatter, is the bare body.
public enum LinkServerText {
    static let keyOrder = ["id", "title", "created_at", "updated_at", "tags"]

    public static func render(_ c: RemoteNoteContent) -> String {
        render(path: c.path, id: c.id, frontmatter: c.frontmatter, body: c.body)
    }

    public static func render(path: String, id: String, frontmatter: AuditJSONValue?, body: String) -> String {
        guard !path.lowercased().hasSuffix(".canvas"),
              case .object(var map)? = frontmatter, !map.isEmpty else { return body }
        if map["id"] == nil, !id.isEmpty { map["id"] = .string(id) }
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

    private static func inline(_ v: AuditJSONValue) -> String {
        switch v {
        case .string(let s): return scalar(s, dates: true)
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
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
        let fm = frontmatterBlock(content)
        let ns = content as NSString
        let lineRE = try! NSRegularExpression(pattern: #"^id:[^\r\n]*"#, options: .anchorsMatchLines)
        if !fm.isEmpty {
            let start = ns.range(of: "\n").location + 1
            let block = NSRange(location: start, length: (fm as NSString).length)
            if let m = lineRE.firstMatch(in: content, range: block) {
                return ns.replacingCharacters(in: m.range, with: "id: " + id)
            }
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
        guard safe(e.path), safe(e.serverPath), !e.serverID.isEmpty else { return false }
        let fm = FileManager.default
        let src = root.appendingPathComponent(e.path)
        let dest = root.appendingPathComponent(e.serverPath)
        if (try? dest.checkResourceIsReachable()) == true || (try? fm.destinationOfSymbolicLink(atPath: dest.path)) != nil { return false }
        guard let data = try? Data(contentsOf: src), var text = String(data: data, encoding: .utf8) else { return false }
        guard let remote = await serverText(e.serverID) else { return false }
        if !e.path.lowercased().hasSuffix(".canvas") { text = LinkScan.setID(text, id: e.serverID) }
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: dest, options: .atomic)
        } catch { return false }
        let mine = FrontmatterParser.split(text).body
        let theirs = FrontmatterParser.split(remote).body
        if mine.trimmingCharacters(in: .whitespacesAndNewlines) != theirs.trimmingCharacters(in: .whitespacesAndNewlines) {
            try? fm.removeItem(at: dest) // the original is untouched
            return false
        }
        do { try fm.removeItem(at: src) } catch { try? fm.removeItem(at: dest); return false }
        if let c = e.conflict, !c.otherNoteID.isEmpty, safe(c.otherPath),
           let other = await serverText(c.otherNoteID) {
            let t = root.appendingPathComponent(c.otherPath)
            if (try? t.checkResourceIsReachable()) != true {
                try? fm.createDirectory(at: t.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(other.utf8).write(to: t, options: .atomic)
            }
        }
        return true
    }

    static func safe(_ p: String) -> Bool {
        !p.isEmpty && !p.hasPrefix("/") && !p.split(separator: "/").contains("..")
    }
}
