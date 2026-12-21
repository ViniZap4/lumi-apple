import Foundation
import Testing
@testable import LumiKit

/// The `projects2` context of `spec/vectors/keymap/keymap.cases.json`
/// (SPEC-KEYMAP §4.9) run against `P2ViewModel.resolve`, the same table
/// the view's key sink feeds (restricted to the view's own commands).
@MainActor
@Suite("Projects v2: keymap vectors (context projects2)", .enabled(if: SettingsSpecDir.url != nil))
struct P2KeymapVectorTests {
    /// The N1 cases Apple satisfies (SPEC-NAVEGACAO-PROJETOS §10 "N1
    /// vectors"): they always gate here, whatever `changes_for` says. Other
    /// `change: PNAV` cases that still list apple in `changes_for` are
    /// report-only until their wave (N2–N5).
    static let appleGatesN1: Set<String> = {
        let p2 = ["1", "2", "3", "4", "5", "6", "3.board", "2j", "4j", "7j", "71j", "99999j", "board.7l", "R",
                  "v.tablist", "v.tabboard", "v.tabtree", "v.tabcycle", "v.tabroadmap", "v.tabreports", "_5d_v.cycle",
                  "_Space_Pb", "_Space_Pc", "_Space_Pg", "_Space_Pob", "_Space_Poc", "_Space_Pog", "_3cSpace3e_vs",
                  "_3cEsc3e_.selection", "_3cEsc3e_.selectionPanel", "_3cEsc3e_.panel", "_3cEsc3e_.nothing", "_3cTab3e_.reports",
                  "ga", "ga.board", "g42", "g42_3cCR3e_", "g42_3cCR3e_.board", "g1_3cCR3e_", "g4_3cEsc3e_j", "g4j", "g_3cCR3e_", "g0",
                  "_5d_", "_5d_c.board"].map { "km.projects2." + $0 }
        let panel = ["h", "l", "H", "L", "v", "1", "6", "_5d_c", "ga.comment"].map { "km.panel." + $0 }
        let picker = ["j.empty", "j.query", "q.query", "_3cC2dj3e_.query", "_3cC2dn3e_.query", "_3cUp3e_.query", "G.empty", "l.empty",
                      "h.empty", "_3cCR3e_.group", "_3cCR3e_", "_3cEsc3e_.query", "_3cEsc3e_.empty", "_3cBS3e_.query", "q.empty"]
            .map { "km.picker." + $0 }
        let reader = ["Pp", "Pk", "Pl", "Pt", "Pc", "Pr", "Pg", "Pb", "Pv", "Pok", "Pol", "Pot", "Poc", "Por", "Pog", "Pob", "Pov"]
            .map { "km.reader._3cSpace3e_\($0).v2" }
        let shell = ["km.editor.normal._3cSpace3e_Pc.v2", "km.editor.normal._3cSpace3e_Pb.v2", "km.home._3cSpace3e_Pk.v2",
                     "km.explorer._3cSpace3e_Pg.v2", "km.calendar._3cSpace3e_Pl.v2", "km.board.read._3cSpace3e_Poc.v2",
                     "km.reader._3cSpace3e_Pb.v1"]
        return Set(p2 + panel + picker + reader + shell)
    }()

    /// The N2 cases (§10 "N2 adds"): the panel as a window, `S-Tab`, the
    /// full-screen refusal and the panel editor's spatial `Ctrl-w`.
    static let appleGatesN2: Set<String> = {
        let p2 = ["_3cS2dTab3e_.panelFalse", "_3cS2dTab3e_.panelTrue", "_3cC2dw3e_l.dockRight", "_3cC2dl3e_.dockRight",
                  "_3cC2dw3e_h.dockRight", "_3cC2dw3e_h.dockLeft", "_3cC2dw3e_l.dockLeft", "_3cC2dw3e_j.dockBottom",
                  "_3cC2dw3e_l.panelFalse"].map { "km.projects2." + $0 }
        let panel = ["_3cS2dTab3e_", "_3cC2dw3e_h.dockRight", "_3cC2dh3e_.dockRight", "_3cC2dw3e_l.dockRight", "_3cC2dw3e_l.dockLeft",
                     "_3cC2dw3e_k.dockBottom", "_3cC2dw3e_j.dockRight", "_3cC2dw3e_h.zoom", "_3cC2dw3e_l.zoom",
                     "_3cC2dw3e_l.dockRight.twoPanes"].map { "km.panel." + $0 }
        let editor = ["h.inPanel.dockRight", "l.inPanel.dockRight", "j.inPanel.dockRight", "l.inPanel.dockLeft"]
            .map { "km.editor.normal._3cC2dw3e_" + $0 }
        return Set(p2 + panel + editor)
    }()

    /// The N5 cases (§7): the grouping picker, `s s` and the Lista folds.
    static let appleGatesN5: Set<String> = Set(["sg", "ss", "h.list", "l.list"].map { "km.projects2." + $0 })

    /// The N3 cases (§6): Ciclo's keys, the cycle jumps and Relatórios' charts.
    static let appleGatesN3: Set<String> = Set([
        "c.cycle", "91c.cycle", "7c.cycle", "4c.cycle", "7c.list", "C.cycle", "S.cycle", "X.cycle", "L.cycle", "_3e_.cycle",
        "H.cycle", "_3c_.cycle", "J.cycle", "x.cycle", "t.cycle", "_3e_.tree", "_5b_c.cycle", "_5d_c.cycle", "_5b_C.cycle",
        "_5d_C.cycle", "7_5d_c.cycle", "h.board", "t.reports", "l.reports",
    ].map { "km.projects2." + $0 })

    /// Whether a case runs here: apple is a client, and it gates for apple
    /// (no `changes_for` apple, or an N1 / N2 / N3 / N5 case of the allowlists).
    static func runs(_ c: JV) -> Bool {
        let clients = (c["clients"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
        if !clients.isEmpty, !clients.contains("apple") { return false }
        let changesFor = (c["changes_for"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
        // Web first (SPEC-KEYMAP §4.15, §4.16): the account switcher and Space b.
        if ["LUMI-362", "LUMI-363"].contains(c["change"]?.strOr("").str ?? ""), changesFor.contains("apple") { return false }
        guard c["change"]?.strOr("").str == "PNAV", changesFor.contains("apple") else { return true }
        let id = c["id"]?.strOr("").str ?? ""
        return appleGatesN1.contains(id) || appleGatesN2.contains(id) || appleGatesN3.contains(id) || appleGatesN5.contains(id)
    }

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
            guard Self.runs(c) else { continue }
            let id = c["id"]?.strOr("?").str ?? "?"
            let memory = MemoryProjectBackend(texts: [:], today: "2026-12-08")
            let vm = P2ViewModel(memory: memory, scope: "", config: P2Config())
            // no `tab`: the default view, the Quadro (§2)
            vm.view = P2ViewID(rawValue: c["state"]?["tab"]?.strOr("board").str ?? "board") ?? .board
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            let state = c["state"]
            let inPanel = c["context"]?.strOr("").str == "panel"
            vm.panelOpen = inPanel || (state?["panel"]?.kind == .bool && state?["panel"]?.b == true)
            vm.panelFocused = inPanel
            if let row = state?["row"], row.isStr { vm.keyRowOverride = row.s.str }
            switch state?["dock"]?.strOr("").str ?? "" {
            case "left": vm.panelDock = .left
            case "bottom": vm.panelSheet = true
            default: vm.panelDock = .right
            }
            vm.panelZoomed = state?["zoom"]?.b == true
            if state?["composer"]?.b == true { vm.conversation.canComment = true; vm.conversation.open(compose: true) }
            if state?["selection"]?.b == true { vm.toggleSelecting() }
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

    /// The shell's `Space P …` (every context but the project view's own)
    /// follows the book's projects model (SPEC-NAVEGACAO-PROJETOS §2): the
    /// leader opens the palette, whose fresh query names the command; in
    /// the editor the `<Space>P…` maps run `:lumi P…`.
    @Test("the shell's Space P cases resolve by projects model")
    func shellProjectCases() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        var ran = 0
        for c in doc["cases"]?.arr ?? [] {
            let ctx = c["context"]?.strOr("").str ?? ""
            guard !["projects2", "panel", "picker"].contains(ctx), c["state"]?["projects_model"]?.isNum == true, Self.runs(c) else { continue }
            let id = c["id"]?.strOr("?").str ?? "?"
            let model = Int(c["state"]?["projects_model"]?.n ?? 1)
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            guard keys.first == "<Space>" else { continue }
            let rest = keys.dropFirst().joined()
            let command: LeaderCommand?
            if ctx == "editor.normal" {
                let rhs = VimState.defaultLeaderMaps.first { $0.mode == .normal && $0.lhs == "<Space>" + rest }?.rhs
                command = rhs.flatMap { LeaderCommand(rawValue: String($0.dropFirst(6).dropLast(4))) }
                    .flatMap { LeaderCommand.forPaletteQuery($0.rawValue, projectsModel: model) }
            } else {
                if ctx == "reader" {
                    var km = ShellKeymap()
                    #expect(km.feed(KeyStroke(" "), context: .reader, now: 0) == .palette, "\(id): Space opens the palette")
                }
                command = LeaderCommand.forPaletteQuery(rest, projectsModel: model)
            }
            let open = command?.projectOpen(model: model)
            #expect(open != nil, "\(id): no project command")
            #expect(c["expect"]?["command"]?.strOr("").str == "project.open", "\(id)")
            var got: [String: P2Arg] = [:]
            if let o = open {
                if o.pick { got["pick"] = .bool(true) }
                if let v = o.view { got["view"] = .str(v) }
                if o.overview { got["scope"] = .str("all") }
                if o.split { got["split"] = .str("vertical") }
            }
            for kv in c["expect"]?["args"]?.obj ?? [] {
                #expect(got[kv.k.str] == Self.argValue(kv.v), "\(id): arg \(kv.k.str) got \(String(describing: got[kv.k.str]))")
            }
            ran += 1
        }
        #expect(ran >= 24)
    }

    /// The `picker` context (§6.4), shared by the view, cycle and grouping pickers.
    @Test("every N1 allowlist id names a case")
    func allowlistIDs() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        let ids = Set((doc["cases"]?.arr ?? []).compactMap { $0["id"]?.strOr("").str })
        #expect(Self.appleGatesN1.subtracting(ids).isEmpty, "\(Self.appleGatesN1.subtracting(ids).sorted())")
        #expect(Self.appleGatesN2.subtracting(ids).isEmpty, "\(Self.appleGatesN2.subtracting(ids).sorted())")
        #expect(Self.appleGatesN5.subtracting(ids).isEmpty, "\(Self.appleGatesN5.subtracting(ids).sorted())")
        #expect(Self.appleGatesN3.subtracting(ids).isEmpty, "\(Self.appleGatesN3.subtracting(ids).sorted())")
    }

    /// The panel editor's `Ctrl-w` (keymap `editor.normal`, state
    /// `in_panel`, §3.2): the same window rule as the panel, run through
    /// the view model the editor's hook calls.
    @Test("the panel editor's Ctrl-w leaves spatially (in_panel)")
    func editorInPanelCases() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        var ran = 0
        for c in doc["cases"]?.arr ?? [] where c["context"]?.strOr("").str == "editor.normal" && c["state"]?["in_panel"]?.b == true {
            guard Self.runs(c) else { continue }
            let id = c["id"]?.strOr("?").str ?? "?"
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            // only the window keys (`Esc` in the panel editor is PANELREAD's)
            guard let dir = P2Keymap.windowDirection(keys) else { continue }
            let vm = P2ViewModel(memory: MemoryProjectBackend(texts: [:], today: "2026-12-08"), scope: "", config: P2Config())
            vm.panelOpen = true
            vm.panelFocused = true
            vm.panelDock = c["state"]?["dock"]?.strOr("").str == "left" ? .left : .right
            vm.panelZoomed = c["state"]?["zoom"]?.b == true
            var moved: PaneDirection?
            vm.onPaneMove = { moved = $0; return true }
            let out = vm.editorWindowMove(dir)
            let want = c["expect"]?["command"]?.strOr("").str ?? ""
            #expect(vm.lastCommand.id == want, "\(id): \(vm.lastCommand.id ?? "nil") want \(want)")
            switch want {
            case "panel.focus": #expect(out == .leave && !vm.panelFocused, "\(id): back to the board")
            case "pane.focus":
                #expect(moved == dir, "\(id): the shell moves")
                #expect(c["expect"]?["args"]?["dir"]?.strOr("").str == dir.word, "\(id): dir")
            default: #expect(out == .stay, "\(id)")
            }
            ran += 1
        }
        #expect(ran >= 4)
    }

    @Test("every picker case resolves to its command")
    func pickerCases() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        var ran = 0
        for c in doc["cases"]?.arr ?? [] where c["context"]?.strOr("").str == "picker" && Self.runs(c) {
            let id = c["id"]?.strOr("?").str ?? "?"
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            let query = c["state"]?["query"]?.b == true
            let group = c["state"]?["row"]?.strOr("").str == "group"
            let tok = keys.last ?? ""
            let got = ProjNavPickerKeys.command(tok, query: query, group: group)
            let want = c["expect"]?["command"].flatMap { $0.isStr ? $0.s.str : nil }
            #expect(got == want, "\(id): \(got ?? "nil") want \(want ?? "nil")")
            if let op = c["expect"]?["args"]?["op"], op.isStr { #expect(ProjNavPickerKeys.foldOp(tok) == op.s.str, "\(id): op") }
            ran += 1
        }
        #expect(ran >= 15)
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
