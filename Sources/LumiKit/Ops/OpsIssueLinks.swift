import Foundation

// issuelinks.go: external links on issues (docs/SPEC-PROJECTS.md §3.4,
// registry 1.12.0, LUMI-345). The issue frontmatter key `links` is a flat
// list of strings, each one https URL, written bare or as a markdown link
// with a title:
//
//	links:
//	  - "https://forge.example/acme/app/pull/12"
//	  - "[Build log](https://ci.example/runs/981)"
//
// The kind (commit, pr, repo, url), the repository and the short ref are
// derived from the URL's path shape (`IssueLinks.of`), never stored and
// never fetched. `issue.link.add` / `issue.link.remove` are the only
// writers; readers validate every item again, so a hand-written item that
// fails the rules is inert text. Vectors: ops/vectors/issue-links.json.

/// The display view of one stored item (`{url, kind, host, repo?, ref?, title?, label}`).
public struct IssueLink: Equatable, Sendable {
    public enum Kind: String, Sendable { case commit, pr, repo, url }

    /// The canonical URL (the only thing ever opened).
    public var url: String
    public var kind: Kind
    public var host: String
    public var repo: String = ""
    public var ref: String = ""
    public var title: String = ""
    /// The title, else `repo@ref`, `repo#n`, `repo` or `host/path`.
    public var label: String = ""

    /// The registry icon id (SPEC-CORES-TIPOS §4): `link.commit`,
    /// `link.pr`, `link.repo`, `link.external` for any other page.
    public var iconID: String {
        switch kind {
        case .commit: return "link.commit"
        case .pr: return "link.pr"
        case .repo: return "link.repo"
        case .url: return "link.external"
        }
    }

    /// Wire form (empty optional fields omitted, as Go's `omitempty`).
    public var jv: JV {
        var pairs: [(GS, JV)] = [("url", .str(url)), ("kind", .str(kind.rawValue)), ("host", .str(host))]
        if !repo.isEmpty { pairs.append(("repo", .str(repo))) }
        if !ref.isEmpty { pairs.append(("ref", .str(ref))) }
        if !title.isEmpty { pairs.append(("title", .str(title))) }
        pairs.append(("label", .str(label)))
        return .obj(pairs: pairs)
    }
}

/// One stored item as a reader shows it: a link, or inert text.
public struct IssueLinkItem: Equatable, Sendable {
    /// The item as written (trimmed).
    public var raw: String
    /// nil: the item breaks a rule (shown as inert text in `ink3`, never opened).
    public var link: IssueLink?
}

public enum IssueLinks {
    /// The issue frontmatter key holding the links.
    public static let key = "links"
    /// The most links one issue holds.
    public static let maxLinks = 32
    /// The longest URL (bytes; a valid URL is ASCII).
    public static let urlMax = 1024
    /// The longest title (UTF-16 code units).
    public static let titleMax = 120

    /// Refusal reasons (`details.reason` of `invalid_args`).
    public enum Reason: String, Sendable, CaseIterable {
        case scheme = "url_scheme"
        case credentials = "url_credentials"
        case malformed = "url_malformed"
        case tooLong = "url_too_long"
        case title = "title_invalid"
        case tooMany = "too_many"
        case tooLarge = "too_large"
        case notIssue = "not_issue"
        case unreadable = "links_unreadable"
        case metaSet = "issue_links_op"

        /// One line for people (pt-BR / English), shown under the paste box.
        public var message: String { L("links.issue.reason." + rawValue) }
    }

    static let secretParams: Set<String> = [
        "access_token", "token", "private_token", "id_token", "refresh_token",
        "password", "passwd", "pwd", "secret", "client_secret",
        "api_key", "apikey", "auth", "sig", "signature",
        "x-amz-signature", "x-amz-credential", "x-goog-signature", "x-goog-credential",
    ]
    static let commitSegs: Set<String> = ["commit", "commits"]
    static let prSegs: Set<String> = ["pull", "pulls", "merge_requests", "pull-requests"]
    static let reToken = GoRegexp(#"lp[acks]_[A-Za-z0-9_-]{16,}"#)

    // MARK: ASCII helpers (a URL that got this far is printable ASCII)

    static func isAlpha(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    static func isHex(_ c: UInt8) -> Bool { isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) }
    static func lowerASCII(_ s: [UInt8]) -> [UInt8] { s.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 } }
    static func str(_ b: some Sequence<UInt8>) -> String { String(decoding: Array(b), as: UTF8.self) }

    /// `^[A-Za-z][A-Za-z0-9+.-]*$`
    static func validScheme(_ s: ArraySlice<UInt8>) -> Bool {
        guard let f = s.first, isAlpha(f) else { return false }
        return s.allSatisfy { isAlpha($0) || isDigit($0) || $0 == ch("+") || $0 == ch(".") || $0 == ch("-") }
    }

    /// `^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$`
    static func validLabel(_ l: [UInt8]) -> Bool {
        guard (1...63).contains(l.count) else { return false }
        let ok = { (c: UInt8) in (c >= 0x61 && c <= 0x7A) || isDigit(c) }
        guard ok(l.first!), ok(l.last!) else { return false }
        return l.allSatisfy { ok($0) || $0 == ch("-") }
    }

    /// `^\[[0-9a-f:.]+\]$`
    static func validIPv6(_ h: [UInt8]) -> Bool {
        guard h.count >= 3, h.first == ch("["), h.last == ch("]") else { return false }
        return h.dropFirst().dropLast().allSatisfy { isDigit($0) || ($0 >= 0x61 && $0 <= 0x66) || $0 == ch(":") || $0 == ch(".") }
    }

    // MARK: CanonicalLinkURL

    /// CanonicalLinkURL: the canonical form of `s`, or the refusal reason
    /// (rules 1–9 of §3.4, checked in order). Canonical = `https://` +
    /// lowercased host + port (`:443` dropped) + the rest as written, `/`
    /// the path of a bare host.
    public static func canonical(_ input: String) -> (url: String, reason: Reason?) {
        let t = GoStr.trimSpace(GS(input)).b
        if t.isEmpty { return ("", .malformed) }
        if t.count > urlMax { return ("", .tooLong) }
        for c in t where c <= 0x20 || c >= 0x7F || Array("\"<>\\^`{|}".utf8).contains(c) { return ("", .malformed) }
        guard let colon = t.firstIndex(of: ch(":")), colon > 0, validScheme(t[..<colon]) else { return ("", .malformed) }
        if lowerASCII(Array(t[..<colon])) != Array("https".utf8) { return ("", .scheme) }
        var rest = Array(t[(colon + 1)...])
        guard rest.count >= 2, rest[0] == ch("/"), rest[1] == ch("/") else { return ("", .malformed) }
        rest.removeFirst(2)
        let end = rest.firstIndex { $0 == ch("/") || $0 == ch("?") || $0 == ch("#") } ?? rest.count
        let auth = Array(rest[..<end])
        var tail = Array(rest[end...])
        if auth.contains(ch("@")) { return ("", .credentials) }
        var host = lowerASCII(auth)
        var port: [UInt8] = []
        if host.first == ch("[") {
            if let i = host.firstIndex(of: ch("]")), i > 0, i + 1 < host.count {
                if host[i + 1] != ch(":") { return ("", .malformed) }
                port = Array(host[(i + 2)...])
                host = Array(host[...i])
            }
            if !validIPv6(host) { return ("", .malformed) }
        } else {
            if let i = host.lastIndex(of: ch(":")) {
                port = Array(host[(i + 1)...])
                host = Array(host[..<i])
            }
            if host.isEmpty { return ("", .malformed) }
            for l in host.split(separator: ch("."), omittingEmptySubsequences: false) where !validLabel(Array(l)) {
                return ("", .malformed)
            }
        }
        var portOut = ""
        if !port.isEmpty || auth.last == ch(":") {
            guard (1...5).contains(port.count), port.allSatisfy(isDigit), let n = Int(str(port)), n >= 1, n <= 65535 else {
                return ("", .malformed)
            }
            portOut = n == 443 ? "" : String(n)
        }
        // every `%` followed by two hex digits
        var i = 0
        while i < tail.count {
            if tail[i] == ch("%") {
                guard i + 2 < tail.count, isHex(tail[i + 1]), isHex(tail[i + 2]) else { return ("", .malformed) }
                i += 3
                continue
            }
            i += 1
        }
        if tail.first != ch("/") { tail.insert(ch("/"), at: 0) }
        let norm = tail
        var q: [UInt8] = [], frag: [UInt8] = []
        if let h = tail.firstIndex(of: ch("#")) {
            frag = Array(tail[(h + 1)...])
            tail = Array(tail[..<h])
        }
        if let qi = tail.firstIndex(of: ch("?")) { q = Array(tail[(qi + 1)...]) }
        if hasSecret(q) || hasSecret(frag) || reToken.matches(GS(bytes: t)) { return ("", .credentials) }
        var out = "https://" + str(host)
        if !portOut.isEmpty { out += ":" + portOut }
        return (out + str(norm), nil)
    }

    /// A query or fragment holds a credential parameter (`&`- or
    /// `;`-separated `name=value`, name case-folded).
    static func hasSecret(_ s: [UInt8]) -> Bool {
        for p in s.split(whereSeparator: { $0 == ch("&") || $0 == ch(";") }) {
            let name = p.split(separator: ch("="), maxSplits: 1, omittingEmptySubsequences: false).first ?? []
            if secretParams.contains(str(lowerASCII(Array(name)))) { return true }
        }
        return false
    }

    // MARK: items

    /// IssueLinkOf: one stored item (a bare URL or `[title](url)`) as a
    /// link; nil when it breaks a rule.
    public static func of(_ item: String) -> IssueLink? {
        guard let (title, raw) = split(GoStr.trimSpace(GS(item)).b) else { return nil }
        if !title.isEmpty, titleReason(title) != nil { return nil }
        let (u, reason) = canonical(raw)
        if reason != nil { return nil }
        return classify(u, title: title)
    }

    /// splitLinkItem: `[title](url)` (title with `\\`, `\[`, `\]` escapes),
    /// or a bare item as the URL; nil when unreadable.
    static func split(_ s: [UInt8]) -> (title: String, url: String)? {
        guard s.first == ch("[") else { return s.isEmpty ? nil : ("", str(s)) }
        var b: [UInt8] = []
        var i = 1
        while i < s.count {
            let c = s[i]
            if c == ch("\\"), i + 1 < s.count, Array(#"\[]"#.utf8).contains(s[i + 1]) {
                b.append(s[i + 1])
                i += 2
                continue
            }
            if c == ch("[") { return nil }
            if c == ch("]") {
                guard i + 1 < s.count, s[i + 1] == ch("("), s.last == ch(")"), i + 2 <= s.count - 1 else { return nil }
                guard !b.isEmpty else { return nil }
                return (str(b), str(s[(i + 2)..<(s.count - 1)]))
            }
            b.append(c)
            i += 1
        }
        return nil
    }

    /// linkTitleReason: trimmed, non-empty, no control or line-separator
    /// character (nor U+FFFD), at most 120 UTF-16 units.
    public static func titleReason(_ t: String) -> Reason? {
        if t.isEmpty || GoStr.trimSpace(GS(t)).str != t || t.utf16.count > titleMax { return .title }
        for u in t.unicodeScalars {
            let v = u.value
            if v < 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || v == 0xFFFD { return .title }
        }
        return nil
    }

    /// renderLinkItem: the stored form of a link.
    public static func render(_ url: String, title: String) -> String {
        guard !title.isEmpty else { return url }
        let esc = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return "[" + esc + "](" + url + ")"
    }

    /// classifyLink: kind, repo and ref from a canonical URL's path shape
    /// (never from the host), and the label.
    static func classify(_ u: String, title: String) -> IssueLink {
        let rest = String(u.dropFirst("https://".count))
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        let host = String(rest[..<slash])
        var path = String(rest[slash...])
        if let i = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<i]) }
        var segs = path.split(separator: "/").map(String.init)
        var v = IssueLink(url: u, kind: .url, host: host, title: title)
        func repoOf(_ n: Int) -> String {
            var r = Array(segs[..<n])
            if r.last == "-" { r.removeLast() }
            if r.contains("-") || r.count < 2 { return "" }
            return r.joined(separator: "/")
        }
        func sha(_ s: String) -> Bool { (7...64).contains(s.utf8.count) && s.utf8.allSatisfy(isHex) }
        func number(_ s: String) -> Bool {
            let b = Array(s.utf8)
            return (1...9).contains(b.count) && b[0] != ch("0") && b.allSatisfy(isDigit)
        }
        for (i, s) in segs.enumerated() {
            if commitSegs.contains(s), i + 2 == segs.count, sha(segs[i + 1]) {
                let r = repoOf(i)
                if !r.isEmpty { v.kind = .commit; v.repo = r; v.ref = String(segs[i + 1].prefix(7)).lowercased() }
            } else if prSegs.contains(s), i + 2 == segs.count || i + 3 == segs.count, number(segs[i + 1]) {
                let r = repoOf(i)
                if !r.isEmpty { v.kind = .pr; v.repo = r; v.ref = "#" + segs[i + 1] }
            }
            if v.kind != .url { break }
        }
        if v.kind == .url, segs.count >= 2, let last = segs.last, last.hasSuffix(".git"), last.utf8.count > 4 {
            segs[segs.count - 1] = String(last.dropLast(4))
            let r = repoOf(segs.count)
            if !r.isEmpty { v.kind = .repo; v.repo = r }
        }
        switch v.kind {
        case _ where !title.isEmpty: v.label = title
        case .commit: v.label = v.repo + "@" + v.ref
        case .pr: v.label = v.repo + v.ref
        case .repo: v.label = v.repo
        case .url: v.label = host + (path.hasSuffix("/") ? String(path.dropLast()) : path)
        }
        return v
    }

    /// linkItems: the stored list (absent → empty, a lone string → one
    /// item, a list kept as it is); nil = unreadable (a map, a number).
    static func items(_ v: JV?) -> [JV]? {
        guard let v else { return [] }
        switch v.kind {
        case .null: return []
        case .str: return GoStr.trimSpace(v.s).isEmpty ? [] : [v]
        case .arr: return v.arr
        default: return nil
        }
    }

    /// Every stored item of a `links` value, in order: links and inert
    /// text (what a reader shows). Non-string list items are skipped.
    public static func read(_ v: JV?) -> [IssueLinkItem] {
        (items(v) ?? []).compactMap { it in
            guard it.isStr else { return nil }
            let raw = GoStr.trimSpace(it.s).str
            return IssueLinkItem(raw: raw, link: of(raw))
        }
    }

    /// IssueLinks: the views of the valid items, in order.
    public static func views(_ v: JV?) -> [IssueLink] { read(v).compactMap(\.link) }

    // MARK: planners

    static func refuse(_ r: Reason, _ message: String) -> OpError {
        OpError(code: Ops.errInvalidArgs.str, message: message, details: .obj(["reason": .str(r.rawValue)]))
    }

    /// linkIssueMeta: the note is a markdown issue; its stored items.
    static func issueItems(_ text: GS, _ ctx: OpCtx) throws -> [JV] {
        if !ctx.kind.isEmpty && ctx.kind != "markdown" { throw Ops.errf(Ops.errWrongKind, "issue links live on markdown issue notes") }
        let meta = Ops.currentMeta(text, ctx)
        guard let l = meta?["lumi"], l.isStr, l.s == "issue" else { throw refuse(.notIssue, "the note is not an issue (lumi: issue)") }
        guard let its = items(meta?[GS(key)]) else { throw refuse(.unreadable, "links is not a list") }
        return its
    }

    /// linkPatch: the patch writing `items` (unset when empty).
    static func patch(_ items: [JV]) throws -> MetaPatch {
        if items.isEmpty { return MetaPatch(unset: [GS(key)]) }
        let v = JV.arr(items)
        guard let s = Ops.renderMetaKey(GS(key), v, "\n"), s.count <= 4096 else { throw refuse(.tooLarge, "links exceed 4 KB") }
        let p = MetaPatch(set: .obj(pairs: [(GS(key), v)]))
        try Ops.validateMetaPatch(p)
        return p
    }

    /// `issue.link.add {url, title?}`: idempotent by the canonical URL; a
    /// link already there keeps its place (`title` retitles it, `""`
    /// clears it, absent keeps it); a new one goes last. Result
    /// `{link, index, outcome: added|unchanged|retitled, count}`.
    static func planAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["url", "title"])
        let (u, reason) = canonical(try a.str("url").str)
        if let reason { throw refuse(reason, "url refused: \(reason.rawValue)") }
        let titleArg = try a.optStr("title")
        var title = ""
        if let t = titleArg {
            title = GoStr.trimSpace(t).str
            if !title.isEmpty, let r = titleReason(title) { throw refuse(r, "title refused") }
        }
        var items = try issueItems(text, ctx)
        var idx = -1
        var cur: IssueLink?
        for (i, it) in items.enumerated() where it.isStr {
            if let l = of(it.s.str), l.url == u {
                idx = i
                cur = l
                break
            }
        }
        var outcome = "added"
        if idx >= 0, let cur, titleArg == nil || title == cur.title {
            return Plan(result: .obj(["link": cur.jv, "index": .int(idx), "outcome": .str("unchanged"), "count": .int(items.count)]))
        } else if idx >= 0 {
            outcome = "retitled"
            items[idx] = .str(render(u, title: title))
        } else {
            if items.count >= maxLinks { throw refuse(.tooMany, "an issue holds at most \(maxLinks) links") }
            idx = items.count
            items.append(.str(render(u, title: title)))
        }
        let p = try patch(items)
        let plan = Plan(result: .obj(["link": classify(u, title: title).jv, "index": .int(idx), "outcome": .str(GS(outcome)),
                                      "count": .int(items.count)]))
        Ops.withMeta(text, ctx, plan, p)
        return plan
    }

    /// `issue.link.remove {url}`: every item whose URL is the argument's
    /// canonical form, or whose URL part is the argument exactly (a
    /// hand-written item that breaks the rules can still go). Missing: no
    /// edits, `removed: 0`. The last one unsets the key. Result `{removed, count}`.
    static func planRemove(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["url"])
        let want = GoStr.trimSpace(try a.str("url"))
        if want.isEmpty || want.count > 2 * urlMax { throw refuse(.malformed, "url is required") }
        let canon = canonical(want.str).url
        let items = try issueItems(text, ctx)
        var kept: [JV] = []
        var removed = 0
        for it in items {
            if it.isStr {
                let part = split(GoStr.trimSpace(it.s).b)?.url ?? ""
                let l = of(it.s.str)
                if part == want.str || (!canon.isEmpty && l?.url == canon) {
                    removed += 1
                    continue
                }
            }
            kept.append(it)
        }
        let res = JV.obj(["removed": .int(removed), "count": .int(kept.count)])
        if removed == 0 { return Plan(result: res) }
        let p = try patch(kept)
        let plan = Plan(result: res)
        Ops.withMeta(text, ctx, plan, p)
        return plan
    }

    /// checkIssueLinks: on an issue `note.meta.set` may unset `links` but
    /// never set it (`issue_links_op`); elsewhere `links` is a user key.
    static func checkMetaSet(_ text: GS, _ ctx: OpCtx, _ p: MetaPatch) throws {
        guard p.sets.has(GS(key)) else { return }
        var lumi = Ops.currentMeta(text, ctx)?["lumi"].flatMap { $0.isStr ? $0.s : nil } ?? GS()
        if let l = p.sets["lumi"], l.isStr { lumi = l.s }
        guard lumi == "issue" else { return }
        throw refuse(.metaSet, "an issue's links are written by issue.link.add / issue.link.remove")
    }

    // MARK: client helpers

    /// The call that adds a link (`title` nil keeps a present title).
    public static func addCall(path: String, url: String, title: String?) -> ProjectVerbCall {
        var pairs: [(GS, JV)] = [("url", .str(url))]
        if let title { pairs.append(("title", .str(title))) }
        return ProjectVerbCall(op: "issue.link.add", note: path, args: .obj(pairs: pairs))
    }

    /// The call that removes a stored item: by its URL part as written,
    /// so an item that breaks the rules can go too.
    public static func removeCall(path: String, item: IssueLinkItem) -> ProjectVerbCall {
        let url = item.link?.url ?? split(Array(item.raw.utf8))?.url ?? item.raw
        return ProjectVerbCall(op: "issue.link.remove", note: path, args: .obj(["url": .str(url)]))
    }

    /// The refusal reason of a failed write (`details.reason`), when it is one of ours.
    public static func reason(of error: Error) -> Reason? {
        if let oe = error as? OpError, let r = oe.details?["reason"], r.isStr { return Reason(rawValue: r.s.str) }
        return nil
    }
}
