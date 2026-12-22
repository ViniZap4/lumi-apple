import Foundation

// links.go: link resolution and generation for the planners (SPEC-LFM
// §3.7, §3.16; the links contract of 2026-12-02), byte-for-byte with the
// Go reference so links.convert / note.move / card.promote hold to the
// shared vectors. Wikilinks resolve by Obsidian's shortest path
// (`resolve`); markdown links are EXACT (`resolveMarkdown`).

extension Ops {
    static let linkStyleMarkdown: GS = "markdown"
    static let linkStyleWiki: GS = "wiki"
    static let defaultLinkExts: [GS] = [".md", ".canvas"]

    /// The canonical decomposition (NFD): canonically equivalent strings
    /// share a key (macOS file names are NFD, typed text NFC).
    static func nfdKey(_ s: GS) -> GS {
        if !s.b.contains(where: { $0 >= 0x80 }) { return s }
        return GS(s.str.decomposedStringWithCanonicalMapping)
    }

    /// `dir` + `rel`: `.` dropped, `..` pops (clamped), `\` is `/`.
    static func joinLinkPath(_ dir: GS, _ rel: GS) -> GS {
        var parts: [GS] = []
        if !dir.isEmpty { for s in GoStr.split(dir, "/") where !s.isEmpty { parts.append(s) } }
        for seg in GoStr.split(GoStr.replaceAll(rel, "\\", "/"), "/") {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(seg)
        }
        return GoStr.join(parts, "/")
    }

    static func linkDirOf(_ p: GS) -> GS {
        let i = GoStr.lastIndexByte(p, ch("/"))
        return i >= 0 ? p.upTo(i) : ""
    }

    static let reLinkScheme = GoRegexp(#"^[A-Za-z][A-Za-z0-9+.-]*:"#)
    static let reLinkHasExt = GoRegexp(#"\.[A-Za-z0-9]{1,8}$"#)
    static let reLinkEscape = GoRegexp(#"%[0-9A-Fa-f]{2}"#)
    static let reLinkExplRel = GoRegexp(#"^\.\.?(/|$)|(^|/)\.\.(/|$)"#)
    static let reLinkCtl = GoRegexp(#"[\x00-\x1f\x7f]"#)

    /// The target as written: trimmed, `<…>` dropped, alias then fragment cut.
    static func linkTargetPath(_ raw: GS) -> GS {
        var t = GoStr.trimSpace(raw)
        t = GoStr.trimPrefix(t, "<")
        t = GoStr.trimSuffix(t, ">")
        let bar = GoStr.indexByte(t, ch("|"))
        if bar >= 0 { t = t.upTo(bar) }
        let hash = GoStr.indexByte(t, ch("#"))
        if hash >= 0 { t = t.upTo(hash) }
        return GoStr.trimSpace(t)
    }

    static func isHexByte(_ c: UInt8) -> Bool {
        (c >= ch("0") && c <= ch("9")) || (c >= ch("a") && c <= ch("f")) || (c >= ch("A") && c <= ch("F"))
    }

    static func unhexByte(_ c: UInt8) -> UInt8 {
        if c >= ch("0") && c <= ch("9") { return c - ch("0") }
        if c >= ch("a") && c <= ch("f") { return c - ch("a") + 10 }
        return c - ch("A") + 10
    }

    /// `%XX` decoded once; a stray `%` or invalid UTF-8 keeps the text.
    static func decodePercent(_ s: GS) -> (GS, Bool) {
        if !reLinkEscape.matches(s) { return (s, false) }
        var out: [UInt8] = []
        var i = 0
        while i < s.count {
            if s[i] == ch("%") && i + 2 < s.count && isHexByte(s[i + 1]) && isHexByte(s[i + 2]) {
                out.append(unhexByte(s[i + 1]) << 4 | unhexByte(s[i + 2]))
                i += 3
                continue
            }
            if s[i] == ch("%") { return (s, false) }
            out.append(s[i])
            i += 1
        }
        guard String(validating: out, as: UTF8.self) != nil else { return (s, false) }
        let g = GS(bytes: out)
        return (g, g != s)
    }

    // MARK: the index

    struct LinkEntry {
        var path: GS
        var key: GS
        var lower: GS
    }

    /// The book's files prepared for resolution (links.go `LinkIndex`).
    final class LinkIndex {
        var exact: [GS: GS] = [:]
        var lower: [GS: GS] = [:]
        var all: [LinkEntry] = []
        var byBase: [GS: [Int]] = [:]

        init(_ paths: [GS]) {
            for p in paths {
                let k = Ops.nfdKey(Ops.joinLinkPath("", p))
                if k.isEmpty { continue }
                let lw = GoStr.toLower(k)
                if exact[k] == nil { exact[k] = p }
                if lower[lw] == nil { lower[lw] = p }
                all.append(LinkEntry(path: p, key: k, lower: lw))
                let base = lw.from(GoStr.lastIndexByte(lw, ch("/")) + 1)
                byBase[base, default: []].append(all.count - 1)
            }
        }

        func has(_ p: GS) -> Bool { exact[Ops.nfdKey(Ops.joinLinkPath("", p))] != nil }

        /// A wikilink / embed target written in `from` → (path, ambiguous).
        func resolve(_ from: GS, _ target: GS, _ exts: [GS]?) -> (GS, Bool)? {
            let raw = Ops.linkTargetPath(target)
            let (dec, changed) = Ops.decodePercent(raw)
            if let r = resolveOne(from, dec, exts, false) { return r }
            if changed { return resolveOne(from, raw, exts, false) }
            return nil
        }

        /// A markdown destination, exactly (note folder, `/` = root).
        func resolveMarkdown(_ from: GS, _ dest: GS) -> GS? {
            var t = GoStr.trimSpace(dest)
            if GoStr.hasPrefix(t, "<") && GoStr.hasSuffix(t, ">") { t = t.s(1, t.count - 1) }
            t = Ops.unescapeMD(t)
            let i = GoStr.indexAny(t, "#?")
            if i >= 0 { t = t.upTo(i) }
            if t.isEmpty { return nil }
            let (dec, changed) = Ops.decodePercent(t)
            if let r = resolveOne(from, dec, nil, true) { return r.0 }
            if changed { return resolveOne(from, t, nil, true)?.0 }
            return nil
        }

        func resolveOne(_ from: GS, _ t: GS, _ exts0: [GS]?, _ exactMode: Bool) -> (GS, Bool)? {
            if t.isEmpty || GoStr.hasPrefix(t, "//") || Ops.reLinkScheme.matches(t) || Ops.reLinkCtl.matches(t) { return nil }
            let exts = exts0 ?? Ops.defaultLinkExts
            let rooted = GoStr.hasPrefix(t, "/")
            let explicit = exactMode || Ops.reLinkExplRel.matches(t)
            let last = t.from(GoStr.lastIndexByte(t, ch("/")) + 1)
            let hasExt = Ops.reLinkHasExt.matches(last)
            func names(_ p: GS) -> [GS] {
                var out: [GS] = []
                if hasExt { out.append(p) }
                for e in exts { out.append(p + e) }
                return out
            }
            let fromDir = Ops.linkDirOf(Ops.nfdKey(Ops.joinLinkPath("", from)))
            var rel = GS()
            if !rooted { rel = Ops.nfdKey(Ops.joinLinkPath(fromDir, t)) }
            let root = Ops.nfdKey(Ops.joinLinkPath("", t))
            if root.isEmpty { return nil }
            for ci in [false, true] {
                func get(_ p: GS) -> GS? { ci ? lower[GoStr.toLower(p)] : exact[p] }
                if !rel.isEmpty {
                    for p in names(rel) { if let hit = get(p) { return (hit, false) } }
                }
                if !explicit || (exactMode && rooted) {
                    for p in names(root) { if let hit = get(p) { return (hit, false) } }
                }
            }
            if rooted || explicit { return nil }
            for ci in [false, true] {
                var want = names(root)
                if ci { want = want.map(GoStr.toLower) }
                var seen = Set<Int>()
                var found: [Int] = []
                for w in want {
                    let base = GoStr.toLower(w.from(GoStr.lastIndexByte(w, ch("/")) + 1))
                    for i in byBase[base] ?? [] {
                        if seen.contains(i) { continue }
                        let e = all[i]
                        let p = ci ? e.lower : e.key
                        if p == w || GoStr.hasSuffix(p, "/" + w) {
                            seen.insert(i)
                            found.append(i)
                        }
                    }
                }
                if found.count == 1 { return (all[found[0]].path, false) }
                if found.count > 1 { return (pickAmbiguous(found, fromDir, want, ci), true) }
            }
            return nil
        }

        func pickAmbiguous(_ found: [Int], _ fromDir: GS, _ want: [GS], _ ci: Bool) -> GS {
            func extRank(_ e: LinkEntry) -> Int {
                let q = ci ? e.lower : e.key
                for (i, w) in want.enumerated() where q == w || GoStr.hasSuffix(q, "/" + w) { return i }
                return want.count
            }
            let from: [GS] = fromDir.isEmpty ? [] : GoStr.split(fromDir, "/")
            func near(_ e: LinkEntry) -> Int {
                var d = GoStr.split(e.key, "/")
                d.removeLast()
                var k = 0
                while k < d.count && k < from.count && d[k] == from[k] { k += 1 }
                return -k
            }
            func segs(_ e: LinkEntry) -> Int { GoStr.count(e.key, "/") + 1 }
            // sort.SliceStable
            let sorted = found.enumerated().sorted { x, y in
                let ea = all[x.element], eb = all[y.element]
                let (ra, rb) = (extRank(ea), extRank(eb))
                if ra != rb { return ra < rb }
                let (na, nb) = (near(ea), near(eb))
                if na != nb { return na < nb }
                let (sa, sb) = (segs(ea), segs(eb))
                if sa != sb { return sa < sb }
                if ea.path != eb.path { return ea.path < eb.path }
                return x.offset < y.offset
            }
            return all[sorted[0].element].path
        }

        // MARK: generation

        /// The shortest suffix of `target` (no `.md`) a wikilink written in
        /// `from` resolves to it without ambiguity; else `/path`.
        func shortestWikiTarget(_ from: GS, _ target: GS) -> GS? {
            let name = Ops.linkName(target)
            if !Ops.wikiSafe(name) { return nil }
            let segs = GoStr.split(name, "/")
            for k in stride(from: 1, through: segs.count, by: 1) {
                let cand = GoStr.join(Array(segs[(segs.count - k)...]), "/")
                if let (p, amb) = resolve(from, cand, nil), !amb, p == target { return cand }
            }
            return "/" + name
        }

        /// The book-root path without `.md` (transclusions); `/path` only
        /// when the plain path resolves elsewhere.
        func fullWikiTarget(_ from: GS, _ target: GS) -> GS? {
            let name = Ops.linkName(target)
            if !Ops.wikiSafe(name) { return nil }
            if let (p, amb) = resolve(from, name, nil), !amb, p == target { return name }
            return "/" + name
        }

        /// `[[shortest#frag|alias]]` (alias omitted when empty or equal to
        /// the written target).
        func wikiLink(_ from: GS, _ target: GS, _ alias: GS, _ frag: GS, _ hasFrag: Bool) -> GS? {
            guard let t = shortestWikiTarget(from, target) else { return nil }
            var s = t
            if hasFrag { s += "#" + frag }
            if !alias.isEmpty && alias != s {
                if GoStr.contains(alias, "|") || GoStr.contains(alias, "]]") || GoStr.containsAny(alias, "\r\n") { return nil }
                s += "|" + alias
            }
            return "[[" + s + "]]"
        }

        func noteLink(_ style: GS, _ from: GS, _ target: GS, _ label0: GS) -> GS {
            let label = label0.isEmpty ? Ops.linkStem(target) : label0
            if style == Ops.linkStyleWiki, let s = wikiLink(from, target, label, "", false) { return s }
            return Ops.markdownLink(from, target, label, "", false)
        }
    }

    static func linkName(_ p: GS) -> GS { GoStr.trimSuffix(p, ".md") }

    static func wikiSafe(_ s: GS) -> Bool { !GoStr.containsAny(s, "|#[]\r\n") }

    /// `target` relative to `from`'s folder (`../` allowed).
    static func relLinkPath(_ from: GS, _ target: GS) -> GS {
        let fd = linkDirOf(from)
        let a: [GS] = fd.isEmpty ? [] : GoStr.split(fd, "/")
        let b = GoStr.split(target, "/")
        var i = 0
        while i < a.count && i < b.count - 1 && a[i] == b[i] { i += 1 }
        var out: [GS] = []
        for _ in i..<a.count { out.append("..") }
        out += b[i...]
        return GoStr.join(out, "/")
    }

    static func markdownDest(_ from: GS, _ target: GS, _ frag: GS, _ hasFrag: Bool) -> GS {
        var d = escapeDestPath(relLinkPath(from, target), false)
        if hasFrag { d += "#" + escapeFragTicks(frag) }
        return wrapDest(d)
    }

    /// A backtick of a fragment as `%60` (a heading may hold code). `%` is
    /// escaped with it unless the fragment is encoded already.
    static func escapeFragTicks(_ f: GS) -> GS {
        if !GoStr.contains(f, "`") { return f }
        return GoStr.replaceAll(decodePercent(f).1 ? f : GoStr.replaceAll(f, "%", "%25"), "`", "%60")
    }

    /// `./` before a relative path whose first segment reads as a URL scheme
    /// (`foto:1.png`). `%3A` would not do: readers look after decoding too.
    static func notScheme(_ p: GS) -> GS { reLinkScheme.matches(p) ? "./" + p : p }

    /// A path safe to write as a destination that is otherwise not encoded
    /// (SPEC-OPS §7.8 "Escaping"): a `#` or `?` would cut it, a `%XX` would
    /// be decoded and a backtick can open a code span, so when it holds one,
    /// or the destination it replaces was encoded, every `%`, `#`, `?` and
    /// backtick is.
    static func escapeDestPath(_ p: GS, _ wasEncoded: Bool) -> GS {
        let b = Array(p.b)
        func isHex(_ i: Int) -> Bool { i < b.count && (0x30...0x39 ~= b[i] || 0x41...0x46 ~= b[i] & 0xDF) }
        let cut = GoStr.containsAny(p, "#?`") || b.indices.contains { b[$0] == ch("%") && isHex($0 + 1) && isHex($0 + 2) }
        return notScheme(wasEncoded || cut ? GoStr.replacer([("%", "%25"), ("#", "%23"), ("?", "%3F"), ("`", "%60")], p) : p)
    }

    static func wrapDest(_ d: GS) -> GS {
        if GoStr.containsAny(d, " ()<>\t") || d.isEmpty {
            return "<" + GoStr.replacer([("\\", "\\\\"), ("<", "\\<"), (">", "\\>")], d) + ">"
        }
        return GoStr.replaceAll(d, "\\", "\\\\")
    }

    static func markdownLabel(_ s: GS) -> GS {
        GoStr.replacer([("\\", "\\\\"), ("[", "\\["), ("]", "\\]"), ("`", "\\`"), ("\r", " "), ("\n", " ")], s)
    }

    static func markdownLink(_ from: GS, _ target: GS, _ label: GS, _ frag: GS, _ hasFrag: Bool) -> GS {
        "[" + markdownLabel(label) + "](" + markdownDest(from, target, frag, hasFrag) + ")"
    }

    /// The file name without `.md` / `.canvas`.
    static func linkStem(_ p: GS) -> GS {
        let b = pathBase(p)
        for e in defaultLinkExts where GoStr.hasSuffix(b, e) { return GoStr.trimSuffix(b, e) }
        return b
    }

    /// CommonMark backslash escapes removed (ASCII punctuation).
    static func unescapeMD(_ s: GS) -> GS {
        if !GoStr.contains(s, "\\") { return s }
        var out = GS()
        var i = 0
        while i < s.count {
            if s[i] == ch("\\") && i + 1 < s.count && isASCIIPunct(s[i + 1]) {
                out.append(byte: s[i + 1])
                i += 2
                continue
            }
            out.append(byte: s[i])
            i += 1
        }
        return out
    }

    static func isASCIIPunct(_ c: UInt8) -> Bool {
        (c >= ch("!") && c <= ch("/")) || (c >= ch(":") && c <= ch("@")) || (c >= ch("[") && c <= ch("`"))
            || (c >= ch("{") && c <= ch("~"))
    }

    static func checkLinkStyle(_ ctx: OpCtx) throws {
        if ctx.linkStyle.isEmpty || ctx.linkStyle == linkStyleMarkdown || ctx.linkStyle == linkStyleWiki { return }
        throw errf(errInvalidArgs, "ctx.link_style must be markdown or wiki")
    }
}

// MARK: - links_scan.go

extension Ops {
    /// One link in a text; offsets are bytes.
    struct LinkRef {
        var start = 0, end = 0
        var wiki = false
        var embed = false
        var target: GS = ""
        var frag: GS = ""
        var hasFrag = false
        var alias: GS = ""
        var hasAlias = false
        var targetStart = 0, targetEnd = 0
        var label: GS = ""
        var dest: GS = ""
        var destStart = 0, destEnd = 0
        var angle = false
    }

    /// Every wikilink, embed and inline markdown link of `text` from byte
    /// `from` (fenced code and code spans skipped; `\[` is text).
    static func scanLinks(_ text: GS, _ from: Int) -> [LinkRef] {
        var out: [LinkRef] = []
        var fence: UInt8 = 0
        var fenceLen = 0
        var pos = from
        while pos < text.count {
            var end = GoStr.indexByte(text, ch("\n"), from: pos)
            var next = text.count
            if end >= 0 { next = end + 1 } else { end = text.count }
            let line = text.s(pos, end)
            if let (c, n) = linkFenceOpen(line) {
                if fence == 0 {
                    fence = c
                    fenceLen = n
                } else if c == fence && n >= fenceLen
                            && GoStr.trimSpace(GoStr.trimLeft(GoStr.trimSpace(line), GS(bytes: [c]))).isEmpty {
                    fence = 0
                }
                pos = next
                continue
            }
            if fence == 0 { scanLinkLine(text, pos, end, &out) }
            pos = next
        }
        return out
    }

    static func linkFenceOpen(_ line: GS) -> (UInt8, Int)? {
        var i = 0
        while i < line.count && i < 3 && line[i] == ch(" ") { i += 1 }
        if i >= line.count || (line[i] != ch("`") && line[i] != ch("~")) { return nil }
        let c = line[i]
        var n = 0
        while i + n < line.count && line[i + n] == c { n += 1 }
        if n < 3 { return nil }
        if c == ch("`") && GoStr.indexByte(line.from(i + n), ch("`")) >= 0 { return nil }
        return (c, n)
    }

    static func scanLinkLine(_ t: GS, _ start: Int, _ end: Int, _ out: inout [LinkRef]) {
        var i = start
        while i < end {
            let c = t[i]
            if c == ch("\\") {
                i += 2
                continue
            }
            if c == ch("`") {
                var n = 0
                while i + n < end && t[i + n] == ch("`") { n += 1 }
                var j = i + n
                var closed = -1
                while j < end {
                    if t[j] != ch("`") { j += 1; continue }
                    var m = 0
                    while j + m < end && t[j + m] == ch("`") { m += 1 }
                    if m == n { closed = j + m; break }
                    j += m
                }
                i = closed < 0 ? i + n : closed
                continue
            }
            if c == ch("[") {
                let embed = i > start && t[i - 1] == ch("!") && !(i - 1 > start && t[i - 2] == ch("\\"))
                let s = embed ? i - 1 : i
                if i + 1 < end && t[i + 1] == ch("[") {
                    if let l = parseWikiLink(t, s, i, end, embed) {
                        out.append(l)
                        i = l.end
                        continue
                    }
                    i += 1
                    continue
                }
                if let l = parseMDLink(t, s, i, end, embed) {
                    out.append(l)
                    i = l.end
                    continue
                }
            }
            i += 1
        }
    }

    static func parseWikiLink(_ t: GS, _ s: Int, _ i: Int, _ end: Int, _ embed: Bool) -> LinkRef? {
        let inS = i + 2
        let close = GoStr.index(t.s(inS, end), "]]")
        if close < 0 { return nil }
        let inE = inS + close
        let inner = t.s(inS, inE)
        if GoStr.contains(inner, "[[") || GoStr.trimSpace(inner).isEmpty { return nil }
        var l = LinkRef(start: s, end: inE + 2, wiki: true, embed: embed)
        var tp = inner
        let bar = GoStr.indexByte(inner, ch("|"))
        if bar >= 0 {
            tp = inner.upTo(bar)
            l.alias = inner.from(bar + 1)
            l.hasAlias = true
        }
        var tEnd = tp.count
        let h = GoStr.indexByte(tp, ch("#"))
        if h >= 0 {
            l.frag = GoStr.trimSpace(tp.from(h + 1))
            l.hasFrag = true
            tEnd = h
        }
        let raw = tp.upTo(tEnd)
        var lead = raw.count - GoStr.trimLeft(raw, " \t").count
        var trail = raw.count - GoStr.trimRight(raw, " \t").count
        if lead == raw.count {
            lead = 0
            trail = 0
        }
        l.targetStart = inS + lead
        l.targetEnd = inS + tEnd - trail
        l.target = t.s(l.targetStart, l.targetEnd)
        if l.target.isEmpty && !l.hasFrag { return nil }
        return l
    }

    static func parseMDLink(_ t: GS, _ s: Int, _ i: Int, _ end: Int, _ embed: Bool) -> LinkRef? {
        var depth = 0
        var j = i
        while j < end {
            let c = t[j]
            if c == ch("\\") {
                j += 2
                continue
            }
            if c == ch("[") { depth += 1 } else if c == ch("]") { depth -= 1 }
            if depth == 0 { break }
            j += 1
        }
        if j >= end || t[j] != ch("]") || j + 1 >= end || t[j + 1] != ch("(") { return nil }
        let label = t.s(i + 1, j)
        var k = j + 2
        while k < end && (t[k] == ch(" ") || t[k] == ch("\t")) { k += 1 }
        let ds = k
        var angle = false
        if k < end && t[k] == ch("<") {
            angle = true
            k += 1
            while k < end {
                if t[k] == ch("\\") { k += 2; continue }
                if t[k] == ch("<") { return nil }
                if t[k] == ch(">") { break }
                k += 1
            }
            if k >= end { return nil }
            k += 1
        } else {
            var par = 0
            while k < end {
                let c = t[k]
                if c == ch("\\") { k += 2; continue }
                if c == ch(" ") || c == ch("\t") || c < 0x20 { break }
                if c == ch("(") { par += 1 }
                if c == ch(")") {
                    if par == 0 { break }
                    par -= 1
                }
                k += 1
            }
            if par != 0 { return nil }
            // A trailing `\` can step past the line end (Go: k == end+1).
            if k > end { k = end }
        }
        let de = k
        while k < end && (t[k] == ch(" ") || t[k] == ch("\t")) { k += 1 }
        if k < end && (t[k] == ch("\"") || t[k] == ch("'") || t[k] == ch("(")) && k > de {
            var q = t[k]
            if q == ch("(") { q = ch(")") }
            k += 1
            while k < end && t[k] != q {
                if t[k] == ch("\\") { k += 1 }
                k += 1
            }
            if k >= end { return nil }
            k += 1
            while k < end && (t[k] == ch(" ") || t[k] == ch("\t")) { k += 1 }
        }
        if k >= end || t[k] != ch(")") { return nil }
        if ds == de { return nil }
        return LinkRef(start: s, end: k + 1, embed: embed, label: label, dest: t.s(ds, de), destStart: ds, destEnd: de, angle: angle)
    }

    /// 1-based line and 1-based UTF-16 column of byte offset `i`.
    static func linkLineCol(_ t: GS, _ i: Int) -> (Int, Int) {
        let head = t.upTo(i)
        let line = GoStr.count(head, "\n") + 1
        let ls = GoStr.lastIndexByte(head, ch("\n")) + 1
        return (line, OpsEdits.utf16Len(t.s(ls, i)) + 1)
    }

    /// A markdown destination as written → (path, raw fragment, has one).
    static func mdDestParts(_ dest: GS) -> (GS, GS, Bool) {
        var d = dest
        if GoStr.hasPrefix(d, "<") && GoStr.hasSuffix(d, ">") { d = d.s(1, d.count - 1) }
        let h = GoStr.indexByte(d, ch("#"))
        if h >= 0 { return (d.upTo(h), d.from(h + 1), true) }
        return (d, "", false)
    }

    static func isInternalDest(_ dest: GS) -> Bool {
        let p = GoStr.trimSpace(unescapeMD(mdDestParts(dest).0))
        return !p.isEmpty && !GoStr.hasPrefix(p, "//") && !reLinkScheme.matches(p) && !GoStr.hasPrefix(p, "?")
    }
}
