import Foundation

// Obsidian "shortest path" link resolution — one resolver for every
// surface (reader, Live, previews, hover card, transclusion, gf/Enter,
// ⌘-click, Kanban cards, canvas nodes, attachments). Port of the web's
// `link-resolve.ts`, held to the shared vectors `spec/vectors/links`.

extension LinkRouting {
    /// `a/./b/../c` → `a/c`; `..` above the root is clamped; `\` → `/`.
    static func joinPath(_ dir: String, _ rel: String) -> String {
        var parts = dir.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for seg in rel.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            if seg == "." { continue }
            if seg == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(String(seg))
        }
        return parts.joined(separator: "/")
    }

    static func nfc(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }

    /// The target as written, cleaned: no `<>`, no alias, no fragment
    /// (`#` is cut before decoding, so an encoded `%23` stays in the name).
    public static func linkTargetPath(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("<") { t.removeFirst() }
        if t.hasSuffix(">") { t.removeLast() }
        if let bar = t.firstIndex(of: "|") { t = String(t[..<bar]) }
        if let hash = t.firstIndex(of: "#") { t = String(t[..<hash]) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Percent-decode once when the text holds a valid `%XX`; else as is.
    public static func decodeTarget(_ s: String) -> String {
        guard s.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil else { return s }
        return s.removingPercentEncoding ?? s
    }

    /// Resolve a link target written in the file at `fromPath` over the
    /// book's `paths`:
    ///
    ///  1. relative to the file's folder, 2. from the book root — both
    ///  case-sensitive, then both case-insensitive; 3. a path suffix
    ///  anywhere (`Nota` → `pasta/Nota.md`), case-sensitive then not.
    ///
    /// `extensions` (no dot) are tried when the last segment has none
    /// (`Nota` → `Nota.md`, `Nota.canvas`); with one, the name as written
    /// first. `[]` for attachments. The target is decoded first, then
    /// tried as written. `./x`, `../x` and `a/../b` are explicitly
    /// relative (stage 1 only); `/x` is rooted (stages 1–2). Several
    /// suffix matches: the earlier extension, then the most leading
    /// folders shared with the linking file, then the fewest segments,
    /// then code-point order. Compared on NFC; returns the path as listed.
    public static func resolveLinkPath(_ rawTarget: String, from fromPath: String, paths: [String],
                                       extensions: [String] = ["md", "canvas"]) -> String? {
        let raw = linkTargetPath(rawTarget)
        let dec = decodeTarget(raw)
        let index = PathIndex(paths)
        let exts = extensions.map { $0.hasPrefix(".") ? $0 : "." + $0 }
        if let hit = resolveOne(index, fromPath, dec, exts) { return hit }
        return dec != raw ? resolveOne(index, fromPath, raw, exts) : nil
    }

    struct PathIndex {
        var exact: [String: String] = [:]
        var lower: [String: String] = [:]
        var all: [(path: String, clean: String, lower: String)] = []

        init(_ paths: [String]) {
            for p in paths {
                let clean = LinkRouting.nfc(LinkRouting.joinPath("", p))
                guard !clean.isEmpty else { continue }
                let low = clean.lowercased()
                if exact[clean] == nil { exact[clean] = p }
                if lower[low] == nil { lower[low] = p }
                all.append((p, clean, low))
            }
        }
    }

    static func resolveOne(_ index: PathIndex, _ fromPath: String, _ t: String, _ exts: [String]) -> String? {
        guard !t.isEmpty, !t.hasPrefix("//"),
              t.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) == nil,
              !t.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let rooted = t.hasPrefix("/")
        let explicit = t.range(of: #"^\.\.?(/|$)"#, options: .regularExpression) != nil
            || t.range(of: #"(^|/)\.\.(/|$)"#, options: .regularExpression) != nil
        let last = t.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? t
        let hasExt = last.range(of: #"\.[A-Za-z0-9]{1,8}$"#, options: .regularExpression) != nil
        func names(_ p: String) -> [String] { hasExt ? [p] + exts.map { p + $0 } : exts.map { p + $0 } }
        let fromClean = nfc(joinPath("", fromPath))
        let fromDir = fromClean.contains("/") ? NoteTree.dirOf(fromClean) : ""
        let rel = rooted ? nil : nfc(joinPath(fromDir, t))
        let root = nfc(joinPath("", t))
        guard !root.isEmpty else { return nil }
        for ci in [false, true] {
            func get(_ p: String) -> String? { ci ? index.lower[p.lowercased()] : index.exact[p] }
            if let rel, !rel.isEmpty { for p in names(rel) { if let hit = get(p) { return hit } } }
            if !explicit { for p in names(root) { if let hit = get(p) { return hit } } }
        }
        if rooted || explicit { return nil }
        for ci in [false, true] {
            let want = names(root).map { ci ? $0.lowercased() : $0 }
            var found: [(path: String, clean: String)] = []
            for e in index.all {
                let p = ci ? e.lower : e.clean
                if want.contains(where: { p == $0 || p.hasSuffix("/" + $0) }) { found.append((e.path, e.clean)) }
            }
            if found.count == 1 { return found[0].path }
            if found.count > 1 { return pickAmbiguous(found, fromDir: fromDir, want: want, ci: ci) }
        }
        return nil
    }

    static func pickAmbiguous(_ found: [(path: String, clean: String)], fromDir: String, want: [String], ci: Bool) -> String {
        func extRank(_ p: String) -> Int {
            let q = ci ? p.lowercased() : p
            return want.firstIndex { q == $0 || q.hasSuffix("/" + $0) } ?? want.count
        }
        let from = fromDir.split(separator: "/").map(String.init)
        func near(_ p: String) -> Int {
            let d = p.split(separator: "/").dropLast().map(String.init)
            var k = 0
            while k < d.count, k < from.count, d[k] == from[k] { k += 1 }
            return -k
        }
        func segs(_ p: String) -> Int { p.split(separator: "/").count }
        let sorted = found.sorted { a, b in
            let (ea, eb) = (extRank(a.clean), extRank(b.clean))
            if ea != eb { return ea < eb }
            let (na, nb) = (near(a.clean), near(b.clean))
            if na != nb { return na < nb }
            let (sa, sb) = (segs(a.clean), segs(b.clean))
            if sa != sb { return sa < sb }
            return Array(a.clean.utf16).lexicographicallyPrecedes(Array(b.clean.utf16))
        }
        return sorted[0].path
    }
}
