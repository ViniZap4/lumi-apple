import Foundation
import Testing
@testable import LumiKit

/// Issue links (SPEC-PROJECTS §3.4, registry 1.12.0): the URL rules that
/// keep secrets and non-https schemes out of issue frontmatter, the
/// kinds, the stored form and the limits. A port of lumi-spec
/// go/ops/issuelinks_test.go; the planners' edits are held to
/// ops/vectors/issue-links.json by OpsVectorTests.
@Suite("Ops: issue links (security, kinds, limits)")
struct IssueLinksTests {
    @Test("CanonicalLinkURL refuses secrets, other schemes and malformed URLs")
    func canonicalSecurity() {
        let cases: [(String, String, IssueLinks.Reason?)] = [
            ("https://forge.example/acme/app", "https://forge.example/acme/app", nil),
            ("  HTTPS://Forge.Example:443/acme/App  ", "https://forge.example/acme/App", nil),
            ("https://forge.example", "https://forge.example/", nil),
            ("https://forge.example?x=1#y", "https://forge.example/?x=1#y", nil),
            ("https://forge.example:8443/a", "https://forge.example:8443/a", nil),
            ("https://[2001:DB8::1]:8443/a", "https://[2001:db8::1]:8443/a", nil),
            ("https://intranet/a%20b", "https://intranet/a%20b", nil),
            ("http://forge.example/a", "", .scheme),
            ("javascript:alert(1)", "", .scheme),
            ("data:text/html,x", "", .scheme),
            ("file:///etc/passwd", "", .scheme),
            ("https://user:pw@forge.example/a", "", .credentials),
            ("https://user@forge.example/a", "", .credentials),
            ("https://forge.example/a?private_token=abc", "", .credentials),
            ("https://forge.example/a?x=1&Access_Token=abc", "", .credentials),
            ("https://cdn.example/f?X-Amz-Signature=ab", "", .credentials),
            ("https://app.example/cb#access_token=abc", "", .credentials),
            ("https://lumi.example/api/calendars/lpc_0123456789abcdefXYZ.ics", "", .credentials),
            ("https://forge.example/a b", "", .malformed),
            ("https://forge.example/ação", "", .malformed),
            ("https://forge.example/a%zz", "", .malformed),
            ("https://forge.example/a%2", "", .malformed),
            ("https://-bad.example/", "", .malformed),
            ("https://forge.example:0/", "", .malformed),
            ("https://forge.example:99999/", "", .malformed),
            ("https:/forge.example/a", "", .malformed),
            ("https://", "", .malformed),
            ("forge.example/a", "", .malformed),
            ("https://forge.example/<script>", "", .malformed),
            ("", "", .malformed),
            ("https://forge.example/" + String(repeating: "a", count: IssueLinks.urlMax), "", .tooLong),
        ]
        for (input, want, reason) in cases {
            let got = IssueLinks.canonical(input)
            #expect(got.url == want && got.reason == reason, "\(input): got \(got)")
        }
    }

    @Test("kinds come from the path shape, never the host")
    func classify() {
        let cases: [(String, IssueLink.Kind, String, String, String)] = [
            ("https://forge.example/acme/app/commit/0123456789ABCDEF0123456789abcdef01234567", .commit, "acme/app", "0123456", "acme/app@0123456"),
            ("https://git.example/grp/sub/app/-/commit/abcdef1", .commit, "grp/sub/app", "abcdef1", "grp/sub/app@abcdef1"),
            ("https://forge.example/acme/app/commits/abcdef12", .commit, "acme/app", "abcdef1", "acme/app@abcdef1"),
            ("https://forge.example/acme/app/pull/12", .pr, "acme/app", "#12", "acme/app#12"),
            ("https://forge.example/acme/app/pull/12/files", .pr, "acme/app", "#12", "acme/app#12"),
            ("https://git.example/grp/app/-/merge_requests/7", .pr, "grp/app", "#7", "grp/app#7"),
            ("https://code.example/acme/app/pulls/3", .pr, "acme/app", "#3", "acme/app#3"),
            ("https://code.example/projects/acme/repos/app/pull-requests/4", .pr, "projects/acme/repos/app", "#4", "projects/acme/repos/app#4"),
            ("https://forge.example/acme/app.git", .repo, "acme/app", "", "acme/app"),
            ("https://forge.example/acme/app", .url, "", "", "forge.example/acme/app"),
            ("https://forge.example/acme/app/", .url, "", "", "forge.example/acme/app"),
            ("https://forge.example/app.git", .url, "", "", "forge.example/app.git"),
            ("https://git.example/grp/sub/app.git", .repo, "grp/sub/app", "", "grp/sub/app"),
            ("https://forge.example/acme/pull/12", .url, "", "", "forge.example/acme/pull/12"),
            ("https://forge.example/acme/app/commit/xyz", .url, "", "", "forge.example/acme/app/commit/xyz"),
            ("https://docs.example/", .url, "", "", "docs.example"),
            ("https://docs.example/guide/a/b?x=1#h", .url, "", "", "docs.example/guide/a/b"),
            ("[Build log](https://ci.example/runs/981)", .url, "", "", "Build log"),
            (#"[Fix \[x\] (b)](https://forge.example/acme/app/pull/12)"#, .pr, "acme/app", "#12", "Fix [x] (b)"),
        ]
        for (item, kind, repo, ref, label) in cases {
            let l = IssueLinks.of(item)
            #expect(l?.kind == kind && l?.repo == repo && l?.ref == ref && l?.label == label, "\(item): \(String(describing: l))")
        }
        for bad in ["", "[](https://a.example/)", "[t](http://a.example/)", "[t]https://a.example/", "[a[b](https://a.example/)",
                    "ftp://a.example/", "javascript:alert(1)"] {
            #expect(IssueLinks.of(bad) == nil, "\(bad) read as a link")
        }
        #expect(IssueLinks.of("https://forge.example/acme/app/pull/1")?.iconID == "link.pr")
        #expect(IssueLinks.of("https://docs.example/")?.iconID == "link.external")
    }

    @Test("a titled item round-trips through its stored form")
    func roundTrip() {
        for title in ["plain", #"a\b"#, "[x]", "ação 🚀", "]("] {
            let item = IssueLinks.render("https://a.example/x", title: title)
            let l = IssueLinks.of(item)
            #expect(l?.title == title && l?.url == "https://a.example/x", "\(title) → \(item)")
        }
    }

    @Test("titles: no control or separator characters, at most 120 UTF-16 units")
    func titles() {
        #expect(IssueLinks.titleReason("ok") == nil)
        #expect(IssueLinks.titleReason("a\u{0007}b") == .title)
        #expect(IssueLinks.titleReason("a\u{2028}b") == .title)
        #expect(IssueLinks.titleReason("a\u{FFFD}") == .title)
        #expect(IssueLinks.titleReason(" padded") == .title)
        #expect(IssueLinks.titleReason(String(repeating: "é", count: 120)) == nil)
        #expect(IssueLinks.titleReason(String(repeating: "🚀", count: 61)) == .title)
    }

    static func reason(_ e: Error) -> String? { IssueLinks.reason(of: e)?.rawValue }

    @Test("limits: 32 links, 4 KB, and refusals carry details.reason")
    func limits() throws {
        let items = (0..<IssueLinks.maxLinks).map { i in
            JV.str("https://a.example/xxx" + String(UnicodeScalar(UInt8(97 + i % 26))) + String(UnicodeScalar(UInt8(97 + i / 26))))
        }
        var meta = JV.obj(["lumi": .str("issue"), "links": .arr(items)])
        #expect(throws: (any Error).self) { try Ops.run("issue.link.add", GS(), .obj(["url": .str("https://b.example/")]), OpCtx(kind: "markdown", meta: meta)) }
        do {
            _ = try Ops.run("issue.link.add", GS(), .obj(["url": .str("https://b.example/")]), OpCtx(kind: "markdown", meta: meta))
        } catch { #expect(Self.reason(error) == "too_many") }
        // already there: idempotent at the cap, nothing written
        let out = try Ops.run("issue.link.add", GS(), .obj(["url": items[0]]), OpCtx(kind: "markdown", meta: meta))
        #expect(out.meta == nil)
        #expect(out.result?["outcome"]?.s == "unchanged")

        let long = (0..<5).map { i in JV.str("https://a.example/" + String(repeating: String(UnicodeScalar(UInt8(97 + i))), count: 900)) }
        meta = JV.obj(["lumi": .str("issue"), "links": .arr(long)])
        do {
            _ = try Ops.run("issue.link.add", GS(), .obj(["url": .str("https://a.example/" + String(repeating: "z", count: 900))]),
                            OpCtx(kind: "markdown", meta: meta))
            Issue.record("over 4 KB accepted")
        } catch { #expect(Self.reason(error) == "too_large") }

        let issue = JV.obj(["lumi": .str("issue")])
        let refusals: [(JV, OpCtx, String)] = [
            (.obj(["url": .str("https://a.example/"), "title": .str(String(repeating: "é", count: 121))]), OpCtx(kind: "markdown", meta: issue), "title_invalid"),
            (.obj(["url": .str("http://a.example/")]), OpCtx(kind: "markdown", meta: issue), "url_scheme"),
            (.obj(["url": .str("https://a.example/?token=x")]), OpCtx(kind: "markdown", meta: issue), "url_credentials"),
            (.obj(["url": .str("https://a.example/")]), OpCtx(kind: "markdown", meta: .obj(["title": .str("x")])), "not_issue"),
            (.obj(["url": .str("https://a.example/")]), OpCtx(kind: "markdown", meta: .obj(["lumi": .str("issue"), "links": .obj(["a": .str("b")])])), "links_unreadable"),
        ]
        for (args, ctx, want) in refusals {
            do {
                _ = try Ops.run("issue.link.add", GS(), args, ctx)
                Issue.record("\(want): accepted")
            } catch { #expect(Self.reason(error) == want, "\(error)") }
        }
        do {
            _ = try Ops.run("issue.link.add", GS(), .obj(["url": .str("https://a.example/")]), OpCtx(kind: "board", meta: issue))
            Issue.record("board accepted")
        } catch { #expect((error as? OpError)?.code == "wrong_kind") }
    }

    @Test("note.meta.set never sets an issue's links (it may unset them)")
    func metaSetGuard() throws {
        let issue = JV.obj(["lumi": .str("issue"), "links": .strs(["https://a.example/"])])
        do {
            _ = try Ops.run("note.meta.set", GS(), .obj(["set": .obj(["links": .strs(["javascript:alert(1)"])])]), OpCtx(kind: "markdown", meta: issue))
            Issue.record("set accepted")
        } catch { #expect(Self.reason(error) == "issue_links_op") }
        let out = try Ops.run("note.meta.set", GS(), .obj(["unset": .strs(["links"])]), OpCtx(kind: "markdown", meta: issue))
        #expect(out.meta?.unset == ["links"])
        // on any other note `links` stays a user property
        let plain = try Ops.run("note.meta.set", GS(), .obj(["set": .obj(["links": .strs(["x"])])]), OpCtx(kind: "markdown", meta: .obj(["title": .str("n")])))
        #expect(plain.meta?.sets.has("links") == true)
    }

    @Test("remove takes a hand-written invalid item by its exact URL; the last unsets the key")
    func removeInvalid() throws {
        let meta = JV.obj(["lumi": .str("issue"), "links": .strs(["javascript:alert(1)", "[Doc](https://docs.example/a)"])])
        let items = IssueLinks.read(meta["links"])
        #expect(items.count == 2 && items[0].link == nil && items[1].link?.label == "Doc")
        let call = IssueLinks.removeCall(path: "i.md", item: items[0])
        let out = try Ops.run("issue.link.remove", GS(), call.args, OpCtx(kind: "markdown", meta: meta))
        #expect(out.result?["removed"]?.n == 1)
        #expect(out.meta?.sets["links"]?.arr.count == 1)
        let one = JV.obj(["lumi": .str("issue"), "links": .str("https://docs.example/a")])
        let last = try Ops.run("issue.link.remove", GS(), .obj(["url": .str("HTTPS://DOCS.example/a")]), OpCtx(kind: "markdown", meta: one))
        #expect(last.meta?.unset == ["links"])
    }

    @Test("links is the issue's own row type and route")
    func propRoute() {
        #expect(Props.route("links", issue: true) == .issueLink)
        #expect(Props.route("links", issue: false) == .metaSet)
        let rows = PropRows.rows(.obj(["lumi": .str("issue"), "links": .strs(["https://a.example/"])]), ctx: PropCtx(issue: true))
        #expect(!rows.contains { $0.key == "links" })
    }
}
