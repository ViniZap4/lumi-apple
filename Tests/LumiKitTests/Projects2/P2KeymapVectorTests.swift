import Foundation
import Testing
@testable import LumiKit

/// The `projects2` context of `spec/vectors/keymap/keymap.cases.json`
/// (SPEC-KEYMAP §4.9) run against `P2ViewModel.resolve`, the same table
/// the view's key sink feeds (restricted to the view's own commands).
@MainActor
@Suite("Projects v2: keymap vectors (context projects2)", .enabled(if: SettingsSpecDir.url != nil))
struct P2KeymapVectorTests {
    static func argValue(_ v: JV) -> P2Arg? {
        if v.isStr { return .str(v.s.str) }
        if v.isNum { return .int(Int(v.n)) }
        if v.kind == .bool { return .bool(v.b) }
        return nil
    }

    @Test("every projects2 case resolves to its command")
    func cases() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        let cases = (doc["cases"]?.arr ?? []).filter { ["projects2", "panel"].contains($0["context"]?.strOr("").str ?? "") }
        #expect(cases.count >= 100)
        var ran = 0
        for c in cases {
            let clients = (c["clients"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            if !clients.isEmpty, !clients.contains("apple") { continue }
            // Project-navigation cases (SPEC-NAVEGACAO-PROJETOS, `change: PNAV`) that
            // still list apple in `changes_for` are report-only until Apple's N1–N5.
            let changesFor = (c["changes_for"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            if c["change"]?.strOr("").str == "PNAV", changesFor.contains("apple") { continue }
            let id = c["id"]?.strOr("?").str ?? "?"
            let memory = MemoryProjectBackend(texts: [:], today: "2026-12-08")
            let vm = P2ViewModel(memory: memory, scope: "", config: P2Config())
            vm.view = P2ViewID(rawValue: c["state"]?["tab"]?.strOr("list").str ?? "list") ?? .list
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            let state = c["state"]
            let inPanel = c["context"]?.strOr("").str == "panel"
            vm.panelOpen = inPanel || (state?["panel"]?.kind == .bool && state?["panel"]?.b == true)
            vm.panelFocused = inPanel
            if let row = state?["row"], row.isStr { vm.keyRowOverride = row.s.str }
            if state?["composer"]?.b == true { vm.conversation.canComment = true; vm.conversation.open(compose: true) }
            var got: P2KeyResult?
            for k in keys { got = vm.resolve(k) }
            let want = c["expect"]
            let wantCmd = want?["command"]?.isStr == true ? want?["command"]?.s.str : nil
            #expect(got?.command == wantCmd, "\(id): \(got?.command ?? "nil") want \(wantCmd ?? "nil")")
            if let args = want?["args"], args.isObj {
                for kv in args.obj {
                    #expect(got?.args[kv.k.str] == Self.argValue(kv.v), "\(id): arg \(kv.k.str)")
                }
            }
            if wantCmd == "pending" { #expect(got?.pending == want?["pending"]?.strOr("").str, "\(id): pending") }
            ran += 1
        }
        #expect(ran >= 100)
    }

    /// The quiet note's cases (`change: NOTA`, SPEC-QUADRO-VIVO §10.5,
    /// §11.1) outside the panel: the sheet's own context `comments`
    /// (`ConvKeys`), the reader / preview (`C` and the Space palette's
    /// quick sequences) and the editor's normal mode (the builtin maps).
    @Test("every quiet-note case of the comments, reader, preview and editor contexts")
    func notaCases() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        let leader: [LeaderCommand: String] = [.comments: "comment.sheet.toggle", .issueProps: "issue.props.toggle"]
        var ran = 0
        // the quiet note's cases, by what they are: the `comments` context,
        // and the comment / props / `.nota` cases of reader, preview, editor
        func isNota(_ c: JV) -> Bool {
            let ctx = c["context"]?.strOr("").str ?? ""
            if ctx == "comments" { return true }
            guard ["reader", "preview", "editor.normal"].contains(ctx) else { return false }
            let cmd = c["expect"]?["command"].flatMap { $0.isStr ? $0.s.str : nil } ?? ""
            let id = c["id"]?.strOr("").str ?? ""
            return cmd.hasPrefix("comment.") || cmd == "issue.props.toggle" || id.hasSuffix(".nota")
        }
        for c in doc["cases"]?.arr ?? [] where isNota(c) {
            let clients = (c["clients"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            if !clients.isEmpty, !clients.contains("apple") { continue }
            let id = c["id"]?.strOr("?").str ?? "?"
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            let want = c["expect"]?["command"].flatMap { $0.isStr ? $0.s.str : nil }
            var got: String?
            switch c["context"]?.strOr("").str ?? "" {
            case "comments":
                var k = ConvKeys()
                let composer = c["state"]?["composer"]?.b == true
                for t in keys { got = k.feed(t, composer: composer) }
            case "reader", "preview":
                if keys.first == "<Space>" {
                    var km = ShellKeymap()
                    #expect(km.feed(KeyStroke(" "), context: .reader, now: 0) == .palette, "\(id): Space opens the palette")
                    got = LeaderCommand.forPaletteQuery(keys.dropFirst().joined()).flatMap { leader[$0] }
                } else {
                    var km = ShellKeymap()
                    got = km.feed(KeyStroke(keys.joined()), context: .reader, now: 0) == .commentNew ? "comment.new" : nil
                }
            case "editor.normal":
                let lhs: String = keys.joined()
                let maps: [VimrcMap] = VimState.defaultLeaderMaps.filter { m in m.mode == .normal && m.lhs == lhs }
                if let r = maps.first?.rhs, let cmd = LeaderCommand(rawValue: String(r.dropFirst(6).dropLast(4))) { got = leader[cmd] }
            case "panel": continue   // the panel runner above
            default: Issue.record("\(id): unknown context")
            }
            #expect(got == want, "\(id): \(got ?? "nil") want \(want ?? "nil")")
            ran += 1
        }
        #expect(ran >= 28)
    }
}
