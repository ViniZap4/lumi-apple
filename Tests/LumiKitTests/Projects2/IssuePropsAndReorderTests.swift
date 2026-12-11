import Foundation
import Testing
@testable import LumiKit

/// v0.4.2 gaps on the Mac: `Space v p` everywhere an issue shows its
/// properties, the per-device placement (rail | top), and the Quadro's
/// drag reorder inside a stage (the keyboard's rank move, one undo).
@MainActor
@Suite("Issue properties placement and Quadro drag reorder")
struct IssuePropsAndReorderTests {
    // MARK: placement (SPEC-QUADRO-VIVO §11)

    @Test("rail by default, top when stored; only a whole note (a pane >= 1100 pt, a full-screen panel) gets the rail")
    func placement() {
        #expect(IssuePropsPlacement(stored: nil) == .rail)
        #expect(IssuePropsPlacement(stored: "rail") == .rail)
        #expect(IssuePropsPlacement(stored: "junk") == .rail)
        #expect(IssuePropsPlacement(stored: "top") == .top)
        #expect(IssuePropsPlacement.rail.effective(width: 1400) == .rail)
        #expect(IssuePropsPlacement.rail.effective(width: 1100) == .rail)
        #expect(IssuePropsPlacement.rail.effective(width: 1099) == .top)
        #expect(IssuePropsPlacement.rail.effective(width: 800) == .top)
        #expect(IssuePropsPlacement.top.effective(width: 1400) == .top)
        #expect(IssuePropsPlacement.rail.next == .top && IssuePropsPlacement.top.next == .rail)
    }

    @Test("the issue panel is always the top line; full screen is a whole note")
    func panelContext() {
        typealias P = IssuePropsPlacement
        // docked / floating: never a second side column, however wide
        #expect(P.context(inPanel: true, zoomed: false, width: 2000) == .panel)
        #expect(P.rail.effective(P.context(inPanel: true, zoomed: false, width: 2000)) == .top)
        // full screen (Ctrl-w z): the preference applies
        #expect(P.context(inPanel: true, zoomed: true, width: 900) == .full)
        #expect(P.rail.effective(P.context(inPanel: true, zoomed: true, width: 900)) == .rail)
        #expect(P.top.effective(P.context(inPanel: true, zoomed: true, width: 900)) == .top)
        // a tiny window keeps the top line even in full screen
        #expect(P.context(inPanel: true, zoomed: true, width: 719) == .panel)
        // panes
        #expect(P.context(inPanel: false, zoomed: false, width: 1100) == .full)
        #expect(P.context(inPanel: false, zoomed: false, width: 1099) == .panel)
    }

    @Test("the settings row's labels ship in pt-BR and English")
    func labels() {
        L10n.$override.withValue(.ptBR) {
            #expect(L("settings.issue_props") == "Propriedades da issue")
            #expect(IssuePropsPlacement.rail.label == "Lateral (padrão)")
            #expect(IssuePropsPlacement.top.label == "Topo")
        }
        L10n.$override.withValue(.en) {
            #expect(L("settings.issue_props") == "Issue properties")
            #expect(IssuePropsPlacement.rail.label == "Side (default)")
            #expect(IssuePropsPlacement.top.label == "Top")
        }
    }

    @Test("the placement persists per device in apple.yaml (issue_props)")
    func persisted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-issueprops-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("apple.yaml")
        let a = LumiPreferences(store: PreferencesStore(fileURL: file))
        #expect(a.issueProps == "rail")
        a.issueProps = IssuePropsPlacement.rail.next.rawValue
        #expect(try String(contentsOf: file, encoding: .utf8).contains("issue_props: top"))
        let b = LumiPreferences(store: PreferencesStore(fileURL: file))
        #expect(IssuePropsPlacement(stored: b.issueProps) == .top)
    }

    // MARK: Space v p (SPEC-KEYMAP §4.10 row `Space v p`)

    static func runVim(_ notation: String) -> VimEffect? {
        var st = VimState()
        st.addDefaultLeaderMaps()
        var b = TextBuffer(text: "abc", cursor: 0)
        var last: VimEffect?
        for k in VimInput.parse(notation: notation)! {
            let r = VimEngine.handle(k, state: st, buffer: b, at: 0)
            st = r.state; b = r.buffer
            if let e = r.effect { last = e }
        }
        return last
    }

    @Test("Space v p from the issue note's editor runs issue.props.toggle (`:lumi vp`)")
    func editorLeader() {
        #expect(Self.runVim("<Space>vp") == .host("lumi vp"))
        #expect(LeaderCommand(rawValue: "vp") == .issueProps)
        #expect(LeaderCommand.forPaletteQuery("vp") == .issueProps)
        #expect(LeaderCommand.issueProps.readOnly)
    }

    // MARK: drag reorder (SPEC-QUADRO-VIVO §3)

    @Test("an insertion slot maps to the keyboard reorder's before / after anchor; its own slots move nothing")
    func anchors() {
        let o = ["a", "b", "c", "d"]
        #expect(P2ReorderSlot.anchor(order: o, moving: "b", slot: 1) == nil)
        #expect(P2ReorderSlot.anchor(order: o, moving: "b", slot: 2) == nil)
        #expect(P2ReorderSlot.anchor(order: o, moving: "b", slot: 0).map { "\($0.anchor)\($0.before)" } == "atrue")
        #expect(P2ReorderSlot.anchor(order: o, moving: "b", slot: 3).map { "\($0.anchor)\($0.before)" } == "dtrue")
        #expect(P2ReorderSlot.anchor(order: o, moving: "b", slot: 4).map { "\($0.anchor)\($0.before)" } == "dfalse")
        #expect(P2ReorderSlot.anchor(order: o, moving: "d", slot: 0).map { "\($0.anchor)\($0.before)" } == "atrue")
        #expect(P2ReorderSlot.anchor(order: o, moving: "a", slot: 99).map { "\($0.anchor)\($0.before)" } == "dfalse")
        #expect(P2ReorderSlot.anchor(order: ["a"], moving: "a", slot: 0) == nil)
        #expect(P2ReorderSlot.anchor(order: o, moving: "x", slot: 0) == nil)
    }

    @Test("the pointer's height picks the gap: past a card's middle the slot is below it")
    func slots() {
        let f: [(minY: Double, maxY: Double)] = [(0, 40), (50, 90), (100, 140)]
        #expect(P2ReorderSlot.slot(y: -10, frames: f) == 0)
        #expect(P2ReorderSlot.slot(y: 19, frames: f) == 0)
        #expect(P2ReorderSlot.slot(y: 21, frames: f) == 1)
        #expect(P2ReorderSlot.slot(y: 95, frames: f) == 2)
        #expect(P2ReorderSlot.slot(y: 300, frames: f) == 3)
        #expect(P2ReorderSlot.slot(y: 5, frames: []) == 0)
    }

    static let yaml = """
    projects:
      model: 2
    issues:
      prefix: LUMI
      seq: 10
    issue_statuses:
      - id: todo
        name: A fazer
        category: todo
        default: true
        step: 0
      - id: doing
        name: Fazendo
        category: active
        step: 1
      - id: done
        name: Feito
        category: done
        step: 2
    """

    static func issue(_ n: Int, rank: String) -> String {
        "---\nlumi: issue\nkey: LUMI-\(n)\ntitle: Issue \(n)\ntype: task\nstatus: todo\nprojects: [\"[[Projetos/mac]]\"]\nrank: \(rank)\n---\n"
    }

    static func board() async throws -> P2ViewModel {
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            "Issues/LUMI-1.md": issue(1, rank: "a"),
            "Issues/LUMI-2.md": issue(2, rank: "m"),
            "Issues/LUMI-3.md": issue(3, rank: "t"),
        ], today: "2026-12-11")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        return vm
    }

    static func order(_ vm: P2ViewModel) -> [String] {
        vm.columns.first { $0.id == "todo" }?.rows.map(\.path) ?? []
    }

    @Test("dropping a card lower in its stage moves it there with one issue.move (one undo)")
    func dropReorder() async throws {
        let vm = try await Self.board()
        #expect(Self.order(vm) == ["Issues/LUMI-1.md", "Issues/LUMI-2.md", "Issues/LUMI-3.md"])
        #expect(vm.dropVerdict("Issues/LUMI-1.md", to: "todo") == .same)
        // its own gap: nothing moves, nothing recorded
        #expect(!vm.dropReorder("Issues/LUMI-1.md", slot: 1))
        #expect(vm.undoStack.isEmpty)
        // to the end of the stage
        #expect(vm.dropReorder("Issues/LUMI-1.md", slot: 3))
        for _ in 0..<100 where Self.order(vm).last != "Issues/LUMI-1.md" { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(Self.order(vm) == ["Issues/LUMI-2.md", "Issues/LUMI-3.md", "Issues/LUMI-1.md"])
        #expect(vm.undoStack.count == 1)
        #expect(vm.undoStack.first?.calls.map(\.op) == ["issue.move"])
        #expect(vm.cursorPath == "Issues/LUMI-1.md")
        // and back to the top
        #expect(vm.dropReorder("Issues/LUMI-1.md", slot: 0))
        for _ in 0..<100 where Self.order(vm).first != "Issues/LUMI-1.md" { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(Self.order(vm).first == "Issues/LUMI-1.md")
        #expect(vm.undoStack.count == 2)
    }
}
