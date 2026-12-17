import Foundation
import Testing
@testable import LumiKit

/// Waves N4 and N5 of SPEC-NAVEGACAO-PROJETOS on the Mac's view model: the
/// Roadmap over `roadmap.read` with the shared cursor (§2, §2.1, §4), and
/// the polish of §7 / §8 (grouping picker, `s s`, Lista folds, the `v`
/// notice once per device).
@MainActor
@Suite("Projects v2 navigation N4 (Roadmap) and N5 (polish)")
struct P2NavN4N5Tests {
    static let epic = "Issues/LUMI-11 Projetos v2.md"
    static let child = "Issues/LUMI-84 P3 Mac.md"

    /// The p2book fixture, with dates on the epic LUMI-11 (and on the open bug LUMI-94).
    static func model(scope: String = "Projetos/lumi-apple.md") async throws -> (P2ViewModel, MemoryProjectBackend) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LumiUITests/Fixtures/p2book")
        let yaml = try String(contentsOf: dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        var texts: [String: String] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "md" else { continue }
            texts[String(u.path.dropFirst(dir.path.count + 1))] = try? String(contentsOf: u, encoding: .utf8)
        }
        texts[epic] = texts[epic]!.replacingOccurrences(of: "rank: \"n\"\n", with: "rank: \"n\"\nstart: 2026-12-02\ndue: 2026-12-20\n")
        let bug = "Issues/LUMI-94 swift test completo estoura o tempo nas suítes de render.md"
        texts[bug] = texts[bug]!.replacingOccurrences(of: "lumi: issue\n", with: "lumi: issue\ndue: 2026-12-10\n")
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: scope, config: cfg)
        vm.onceStore = nil
        await vm.reload()
        return (vm, mem)
    }

    // MARK: N4

    @Test("roadmap.read plans locally on a model-2 book and parses as v2")
    func read() async throws {
        let (_, mem) = try await Self.model()
        let r = try await mem.runMulti("roadmap.read", args: .obj(["project": .str("Projetos/lumi-apple.md")]))
        let data = try #require(P2RoadmapData.from(r))
        #expect(data.project == "Projetos/lumi-apple.md" && data.today == "2026-12-06")
        #expect(data.issues.map(\.path).contains(Self.epic))
        #expect(data.issues.first { $0.path == Self.epic }?.start == "2026-12-02")
        #expect(data.cycles.contains { $0.status == "active" })
        #expect(!data.spanStart.isEmpty && data.spanStart <= "2026-12-02")
    }

    @Test("5 shows the bars with a visible cursor; the shared cursor falls back to the epic and comes back")
    func sharedCursor() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.list)
        vm.click(Self.child)
        #expect(vm.cursorPath == Self.child)
        vm.setView(.roadmap)
        await vm.loadRoadmap()
        #expect(!vm.roadBars.isEmpty && !vm.soonBody)
        // LUMI-84 has no dates: the nearest ancestor with a bar (§2.1)
        #expect(vm.cursorPath == Self.epic)
        #expect(vm.roadBar?.kind == .issue)
        vm.setView(.list)
        #expect(vm.cursorPath == Self.child, "the next view that has it shows it again")
    }

    @Test("j / k walk the bars, edges shake; + / - zoom; t asks for today")
    func moves() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.roadmap)
        await vm.loadRoadmap()
        let ids = vm.roadBars.map(\.path)
        #expect(ids.count >= 2)
        #expect(vm.cursorPath == ids.first)
        let shake = vm.refusal.body
        vm.handleKey("k")
        #expect(vm.refusal.body == shake + 1 && vm.cursorPath == ids.first)
        vm.handleKey("j")
        #expect(vm.cursorPath == ids[1])
        vm.handleKey("G")
        #expect(vm.cursorPath == ids.last)
        vm.handleKey("-")
        #expect(vm.roadZoom == .months)
        vm.handleKey("+")
        #expect(vm.roadZoom == .weeks)
        let t = vm.roadToday
        vm.handleKey("t")
        #expect(vm.roadToday == t + 1)
    }

    @Test("l moves the bar's dates by a day in one write, u undoes it; H moves only the end")
    func dates() async throws {
        let (vm, mem) = try await Self.model()
        vm.setView(.roadmap)
        await vm.loadRoadmap()
        vm.click(Self.epic)
        #expect(vm.handleKey("l"))
        await vm.lastWrite?.value
        #expect(mem.texts[Self.epic]?.contains("start: 2026-12-03") == true)
        #expect(mem.texts[Self.epic]?.contains("due: 2026-12-21") == true)
        #expect(vm.roadmap?.issues.first { $0.path == Self.epic }?.due == "2026-12-21")
        #expect(vm.cursorPath == Self.epic)
        vm.handleKey("u")
        for _ in 0..<50 where mem.texts[Self.epic]?.contains("due: 2026-12-20") != true { try await Task.sleep(for: .milliseconds(20)) }
        #expect(mem.texts[Self.epic]?.contains("due: 2026-12-20") == true)
        vm.click(Self.epic)
        vm.handleKey("H")
        await vm.lastWrite?.value
        #expect(mem.texts[Self.epic]?.contains("start: 2026-12-02") == true)
        #expect(mem.texts[Self.epic]?.contains("due: 2026-12-19") == true)
    }

    @Test("Tab opens the panel on an issue bar; a read-only book refuses the dates")
    func panelAndReadOnly() async throws {
        let (vm, mem) = try await Self.model()
        vm.setView(.roadmap)
        await vm.loadRoadmap()
        vm.click(Self.epic)
        #expect(vm.handleKey("<Tab>"))
        #expect(vm.panelOpen && vm.panelPath == Self.epic)
        vm.handleKey("<Esc>")
        #expect(!vm.panelOpen)
        mem.canWrite = false
        let before = mem.texts[Self.epic]
        vm.handleKey("l")
        await vm.lastWrite?.value
        #expect(mem.texts[Self.epic] == before)
    }

    @Test("the roadmap bars follow the filter (§7)")
    func filter() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.roadmap)
        await vm.loadRoadmap()
        let all = vm.roadBars.filter { $0.kind == .issue }.count
        vm.query = "type:bug"
        vm.rebuild()
        let bugs = vm.roadBars.filter { $0.kind == .issue }
        #expect(bugs.count < all && !bugs.isEmpty && bugs.allSatisfy { $0.type == "bug" })
    }

    // MARK: N5

    @Test("s g opens the grouping picker on Lista (six rows, picks with Enter); the Quadro says Lista only")
    func groupingPicker() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.board)
        vm.handleKey("s"); vm.handleKey("g")
        #expect(vm.groupPicker == nil && vm.notice == L("projects2.notice.group_list_only"))
        vm.setView(.list)
        vm.handleKey("s"); vm.handleKey("g")
        let p = try #require(vm.groupPicker)
        #expect(p.rows == [.status, .none, .project, .type, .cycle, .parent] && p.cursor == 0)
        vm.handleKey("G")
        vm.handleKey("<CR>")
        #expect(vm.groupPicker == nil && vm.group == .parent)
        #expect(vm.lines.contains { if case let .header(t, _) = $0.kind { return t == "LUMI-11 Projetos v2" }; return false })
        vm.handleKey("s"); vm.handleKey("g")
        vm.handleKey("<Esc>")
        #expect(vm.groupPicker == nil && vm.group == .parent)
    }

    @Test("Lista h folds the group onto its header, h again refuses (top level), l opens it")
    func listFolds() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.list)
        let first = try #require(vm.cursorPath)
        let gid = try #require(vm.lines.first { $0.row?.path == first }?.id.split(separator: "|").first.map(String.init))
        vm.handleKey("h")
        #expect(vm.collapsedGroups.contains(gid) && vm.cursorPath == "h:" + gid)
        #expect(vm.selectedRow == nil)
        let shake = vm.refusal.body
        vm.handleKey("h")
        #expect(vm.refusal.body == shake + 1 && vm.notice == L("projects2.edge.top_level"))
        vm.handleKey("l")
        #expect(!vm.collapsedGroups.contains(gid) && vm.cursorPath == first)
        // no grouping: the root refuses
        vm.handleKey("s"); vm.handleKey("g"); vm.handleKey("j"); vm.handleKey("<CR>")
        #expect(vm.group == P2Group.none)
        let s2 = vm.refusal.body
        vm.handleKey("h")
        #expect(vm.refusal.body == s2 + 1)
    }

    @Test("a folded header is a j / k stop")
    func foldedStop() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.list)
        vm.handleKey("h")
        let header = try #require(vm.cursorPath)
        vm.handleKey("j")
        #expect(vm.cursorPath != header && vm.selectedRow != nil)
        vm.handleKey("k")
        #expect(vm.cursorPath == header)
    }

    @Test("s s saves the filter as the project's default (note.meta.set), empty clears it")
    func saveFilter() async throws {
        let (vm, mem) = try await Self.model()
        vm.setView(.list)
        vm.query = "type:bug"
        vm.handleKey("s"); vm.handleKey("s")
        await vm.lastWrite?.value
        #expect(mem.texts["Projetos/lumi-apple.md"]?.contains("filter: \"type:bug\"") == true
            || mem.texts["Projetos/lumi-apple.md"]?.contains("filter: type:bug") == true)
        vm.query = ""
        vm.handleKey("s"); vm.handleKey("s")
        await vm.lastWrite?.value
        #expect(mem.texts["Projetos/lumi-apple.md"]?.contains("filter:") == false)
    }

    @Test("v shows its one-release notice once per device")
    func vNotice() async throws {
        let (vm, _) = try await Self.model()
        let suite = "lumi.tests.pnav.\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        vm.onceStore = d
        vm.handleKey("v")
        #expect(vm.viewPicker != nil && vm.notice == L("projects2.notice.v_views"))
        vm.handleKey("<Esc>")
        vm.notice = nil
        vm.handleKey("v")
        #expect(vm.viewPicker != nil && vm.notice == nil)
    }
}
