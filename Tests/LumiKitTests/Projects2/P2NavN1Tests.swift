import Foundation
import Testing
@testable import LumiKit

/// Wave N1 of SPEC-NAVEGACAO-PROJETOS on the Mac's view model: six views
/// switched at once, the `v` picker, landing and zone ownership, the `Esc`
/// ladder, edges, the `g`-digit machine and the history state (§1–§5).
@MainActor
@Suite("Projects v2 navigation N1 (switcher + focus)")
struct P2NavN1Tests {
    static func model(scope: String = "Projetos/lumi-apple.md") async throws -> P2ViewModel {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LumiUITests/Fixtures/p2book")
        let yaml = try String(contentsOf: dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        var texts: [String: String] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "md" else { continue }
            texts[String(u.path.dropFirst(dir.path.count + 1))] = try? String(contentsOf: u, encoding: .utf8)
        }
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: scope, config: cfg)
        await vm.reload()
        return vm
    }

    @Test("a project opens on the Quadro, the overview on Lista, with a cursor on the first item")
    func defaults() async throws {
        let vm = try await Self.model()
        #expect(vm.view == .board && vm.cursorPath != nil)
        let ov = try await Self.model(scope: "Projetos/Visão geral.md")
        #expect(ov.isOverview && ov.view == .list && ov.cursorPath != nil)
    }

    @Test("1–6 switch at once from every view; ]v / [v wrap the six; R aliases 6 with its notice")
    func digits() async throws {
        let vm = try await Self.model()
        for v in P2ViewID.allCases {
            for d in 1...6 {
                vm.setView(v)
                #expect(vm.handleKey("\(d)"))
                #expect(vm.view == P2ViewID.byDigit(d), "\(v) → \(d)")
            }
        }
        vm.setView(.reports)
        vm.handleKey("]"); vm.handleKey("v")
        #expect(vm.view == .board)
        vm.handleKey("["); vm.handleKey("v")
        #expect(vm.view == .reports)
        vm.setView(.board)
        #expect(vm.handleKey("R"))
        #expect(vm.view == .reports && vm.notice == L("projects2.notice.r_reports"))
    }

    @Test("v opens the picker: a digit picks, j / k / Enter run a row, row 7 asks for the overview, Esc closes")
    func picker() async throws {
        let vm = try await Self.model()
        var overview = 0
        vm.onOverview = { overview += 1 }
        #expect(vm.handleKey("v"))
        #expect(vm.viewPicker?.cursor == 0 && vm.viewPicker?.rows.count == 7)
        #expect(vm.handleKey("4"))
        #expect(vm.viewPicker == nil && vm.view == .cycle)
        vm.handleKey("v")
        #expect(vm.viewPicker?.cursor == 3)
        vm.handleKey("G")
        vm.handleKey("<CR>")
        #expect(overview == 1 && vm.viewPicker == nil)
        // with a query j / q are text; Esc clears it, then closes
        vm.handleKey("v")
        vm.handleKey("/")
        vm.handleKey("q", text: "q")
        vm.handleKey("x", text: "x")
        #expect(vm.viewPicker?.query == "qx" && vm.viewPicker?.rows.isEmpty == true)
        vm.handleKey("<Esc>")
        #expect(vm.viewPicker?.query == "")
        vm.handleKey("<Esc>")
        #expect(vm.viewPicker == nil)
        // typing filters the labels, case and accents folded
        vm.handleKey("v"); vm.handleKey("/")
        for c in "arvo" { vm.handleKey(String(c), text: String(c)) }
        #expect(vm.viewPicker?.rows == [.view(.tree)])
        vm.handleKey("<CR>")
        #expect(vm.view == .tree)
        // a digit picks at once, even with query text (as on the web)
        vm.handleKey("v"); vm.handleKey("/")
        vm.handleKey("l", text: "l")
        #expect(vm.handleKey("2"))
        #expect(vm.viewPicker == nil && vm.view == .list)
    }

    @Test("the cursor issue survives a view change; a view without it falls back and the next one shows it again")
    func sharedCursor() async throws {
        let vm = try await Self.model()
        vm.setView(.list)
        let rows = vm.lines.compactMap(\.row)
        let pick = try #require(rows.last).path
        vm.click(pick)
        vm.setView(.reports)        // charts, no issue items: the issue stays
        #expect(vm.cursorPath == pick && vm.lines.isEmpty && vm.columns.isEmpty)
        vm.setView(.tree)
        #expect(vm.cursorPath == pick)
        vm.setView(.board)
        #expect(vm.cursorPath == pick)
    }

    @Test("the panel owns its keys: h l H L v digits ]c ga refuse there, never reach the board")
    func panelRefuses() async throws {
        let vm = try await Self.model()
        let col = vm.boardCol, cur = vm.cursorPath
        #expect(vm.handleKey("<Tab>"))
        #expect(vm.panelOpen && vm.panelFocused)
        var shakes = vm.refusal.panel
        for keys in [["h"], ["l"], ["H"], ["L"], ["v"], ["1"], ["6"], ["]", "c"], ["g", "a"]] {
            for k in keys { #expect(vm.handleKey(k)) }
            #expect(vm.refusal.panel == shakes + 1, "\(keys)")
            shakes = vm.refusal.panel
        }
        #expect(vm.view == .board && vm.boardCol == col && vm.cursorPath == cur && vm.viewPicker == nil)
        #expect(vm.notice == L("projects2.notice.board_key"))
        // other shell `g` chords reach the shell from the panel (§3.1)
        var replayed: [[String]] = []
        vm.onReplay = { replayed.append($0) }
        vm.handleKey("g"); vm.handleKey("b")
        #expect(replayed == [["g", "b"]])
        // a click in the body takes the keyboard back
        vm.click(try #require(cur))
        #expect(!vm.panelFocused && vm.panelOpen)
    }

    @Test("an em breve body never acts on the off-screen cursor issue: x, X, t, p, >, m, d d write nothing")
    func soonWritesNothing() async throws {
        let vm = try await Self.model()
        let mem = try #require(vm.backend as? MemoryProjectBackend)
        let before = mem.texts
        // Roadmap (N4) and Ciclo (N3) are real (P2NavN4N5Tests, P2NavN3Tests): Relatórios stays calm
        for v in [P2ViewID.reports] {
            vm.setView(v)
            #expect(vm.cursorPath != nil && vm.selectedRow == nil, "\(v)")
            for keys in [["x"], ["X"], ["t"], ["p"], [">"], ["<"], ["m"], ["e"], ["d", "d"], ["H"], ["L"], ["a"]] {
                for k in keys { vm.handleKey(k) }
                #expect(vm.mode == .normal, "\(v) \(keys)")
            }
            #expect(vm.handleKey("<Tab>"))
            #expect(!vm.panelOpen)
        }
        try await Task.sleep(for: .milliseconds(200))
        // Relatórios reads (cycle.summary / cycle.report) and writes nothing
        #expect(mem.texts == before && mem.log.allSatisfy { ["cycle.summary", "cycle.report"].contains($0) })
        // back on an issue view the cursor issue is there again
        vm.setView(.board)
        #expect(vm.selectedRow != nil)
    }

    @Test("Space P c: Ciclo on a v2 book, Sprint on a v1 book (as on the web)")
    func spacePC() {
        #expect(LeaderCommand.projectCycle.projectOpen(model: 2)?.view == "cycle")
        #expect(LeaderCommand.projectCycle.projectOpen(model: 1)?.view == "sprint")
        #expect(LeaderCommand.projectCycleSplit.projectOpen(model: 1) == ProjectOpen(view: "sprint", split: true))
    }

    @Test("Esc ladder: the selection, then the panel, then nothing (consumed, no shake)")
    func escLadder() async throws {
        let vm = try await Self.model()
        vm.handleKey("<Tab>")
        vm.handleKey("<Tab>")                 // back to the body, panel open
        #expect(vm.panelOpen && !vm.panelFocused)
        vm.handleKey("V")
        #expect(vm.selecting)
        #expect(vm.handleKey("<Esc>"))
        #expect(!vm.selecting && vm.panelOpen)
        #expect(vm.handleKey("<Esc>"))
        #expect(!vm.panelOpen)
        vm.query = "type:bug"
        let shakes = vm.refusal
        #expect(vm.handleKey("<Esc>"))        // nothing: consumed silently
        #expect(vm.query == "type:bug" && vm.refusal == shakes && vm.notice == nil)
    }

    @Test("edges refuse with a notice: the Quadro's first / last column, Lista's top level; Tab in Relatórios")
    func edges() async throws {
        let vm = try await Self.model()
        for _ in 0..<12 { vm.handleKey("h") }
        #expect(vm.notice == L("projects2.edge.first_column"))
        let body = vm.refusal.body
        vm.handleKey("h")
        #expect(vm.refusal.body == body + 1)
        for _ in 0..<12 { vm.handleKey("l") }
        #expect(vm.notice == L("projects2.edge.last_column"))
        vm.setView(.list)
        // N5: the first `h` folds the group, the folded header is the top level
        vm.handleKey("h")
        vm.handleKey("h")
        #expect(vm.notice == L("projects2.edge.top_level"))
        vm.setView(.reports)
        #expect(vm.handleKey("<Tab>"))
        #expect(!vm.panelOpen && vm.notice == L("projects2.notice.no_issue"))
    }

    @Test("g digits: pending g42, Enter opens Ciclo, Esc drops, another key is handled alone, digits never pick a view")
    func gotoDigits() async throws {
        let vm = try await Self.model()
        vm.setView(.list)
        vm.handleKey("g"); vm.handleKey("4"); vm.handleKey("2")
        #expect(vm.pendingChord == "g42" && vm.view == .list)
        await vm.loadCycles()
        vm.handleKey("<CR>")
        // no cycle 42: the notice, and the view stays put (§6.3)
        #expect(vm.view == .list && vm.pendingChord.isEmpty)
        #expect(vm.notice?.contains("42") == true)
        // g a opens Ciclo on the active cycle (N3)
        vm.handleKey("g"); vm.handleKey("a")
        #expect(vm.view == .cycle && vm.cyc.viewed != nil)
        vm.setView(.list)
        let first = vm.cursorPath
        vm.handleKey("g"); vm.handleKey("4"); vm.handleKey("j")
        #expect(vm.view == .list && vm.cursorPath != first)
        vm.handleKey("g"); vm.handleKey("4"); vm.handleKey("<Esc>")
        #expect(vm.pendingChord.isEmpty && vm.view == .list)
    }

    @Test("Space is never the view's; a missed key after a shell chord prefix is not replayed; g b goes whole to the shell")
    func prefixes() async throws {
        let vm = try await Self.model()
        var replayed: [[String]] = []
        vm.onReplay = { replayed.append($0) }
        #expect(!vm.handleKey("<Space>"))
        #expect(vm.pendingChord.isEmpty)
        #expect(vm.handleKey("g"))
        #expect(vm.handleKey("b"))
        #expect(replayed == [["g", "b"]])
        // the palette's fresh query reaches the view's own leader chords only
        #expect(!vm.leader("Pk"))
        #expect(!vm.leader("e"))
    }

    @Test("s g groups Lista only and never forces the Quadro to Lista")
    func grouping() async throws {
        let vm = try await Self.model()
        vm.handleKey("s"); vm.handleKey("g")
        #expect(vm.view == .board && vm.notice == L("projects2.notice.group_list_only"))
        vm.setView(.list)
        let g = vm.group
        // N5: `s g` opens the grouping picker (§7)
        vm.handleKey("s"); vm.handleKey("g")
        #expect(vm.groupPicker != nil)
        vm.handleKey("j"); vm.handleKey("<CR>")
        #expect(vm.group != g)
    }

    @Test("history state: view, filter, grouping and cursor round-trip; the panel is not part of it")
    func navState() async throws {
        let vm = try await Self.model()
        vm.setView(.list)
        vm.query = "type:bug"
        vm.rebuild()
        let cur = try #require(vm.lines.compactMap(\.row).first).path
        vm.click(cur)
        vm.handleKey("<Tab>")
        let s = vm.navState
        #expect(s.view == "list" && s.filter == "type:bug" && s.cursor == cur)
        let other = try await Self.model()
        other.restore(s)
        #expect(other.view == .list && other.query == "type:bug" && other.cursorPath == cur && !other.panelOpen)
    }

    @Test("the remembered view: one store per project and device, any of the six; legacy values keep their meaning")
    func memory() async throws {
        let d = try #require(UserDefaults(suiteName: "p2nav-n1-\(UUID().uuidString)"))
        let m = ProjectDisplayMemory(book: "b", project: "Projetos/x.md", defaults: d)
        #expect(m.load() == nil)
        m.save(.cycle)
        #expect(m.load() == .cycle)
        d.set("roadmap", forKey: m.key)
        #expect(m.load() == .roadmap)
        d.set("issues", forKey: m.key)
        #expect(m.load() == .list)
    }
}
