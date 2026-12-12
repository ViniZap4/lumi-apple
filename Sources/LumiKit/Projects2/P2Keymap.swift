import Foundation

// Keys of the `projects2` context (SPEC-KEYMAP §4.9, SPEC-PROJECTS-V2 §6):
// a pure state machine, no UI. A port of web `projects2/keys.ts`; held to
// the `projects2` cases of spec/vectors/keymap by P2KeymapVectorTests,
// which feed them through P2ViewModel. The table lists the shell commands
// too (palette, panes, `Space …`, books) so it is complete; the view runs
// only the ones it owns (`viewCommands`) and leaves the rest to the shell.

public enum P2ViewID: String, Sendable, CaseIterable {
    case list, board, tree, roadmap
}

public struct P2KeyResult: Equatable, Sendable {
    public var command: String
    public var args: [String: P2Arg]
    /// The legend text of an unfinished chord (command `pending`).
    public var pending: String

    public init(_ command: String, _ args: [String: P2Arg] = [:], pending: String = "") {
        self.command = command
        self.args = args
        self.pending = pending
    }
}

public enum P2Arg: Equatable, Sendable {
    case str(String)
    case int(Int)
    case bool(Bool)
}

public final class P2Keymap {
    struct Binding {
        var seq: [String]
        var command: String
        var args: [String: P2Arg]
        var tabs: [P2ViewID]?
        /// Only while the floating panel is open (true) / closed (false).
        var panel: Bool?
        /// Only while the keyboard is in the panel (SPEC-NAVEGACAO §4.1).
        var inPanel: Bool?
        /// Only on these panel row kinds (`field|task|comment`, SPEC-QUADRO-VIVO §11, E18).
        var row: [String]? = nil
        /// Only while the comment composer has the keys.
        var composer: Bool? = nil
    }

    public static let chordTimeoutMs = 800
    /// A binding that holds a key unbound where a broader one would match.
    static let unbound = ""

    public static let maxCount = 9999

    static let lb: [P2ViewID] = [.list, .board]
    static let anyButRoadmap: [P2ViewID] = [.list, .board, .tree]
    static let rm: [P2ViewID] = [.roadmap]

    static func b(_ keys: String, _ command: String, _ args: [String: P2Arg] = [:], _ tabs: [P2ViewID]? = nil,
                  panel: Bool? = nil, inPanel: Bool? = nil, row: [String]? = nil, composer: Bool? = nil) -> Binding {
        Binding(seq: keys.split(separator: " ").map(String.init), command: command, args: args, tabs: tabs, panel: panel,
                inPanel: inPanel, row: row, composer: composer)
    }

    // Roadmap rows first: a view-scoped binding wins over the general one.
    static let table: [Binding] = [
        b("-", "project.zoom", ["dir": .str("out")], rm),
        b("+", "project.zoom", ["dir": .str("in")], rm),
        b("t", "project.today", [:], rm),
        b("h", "project.date.shift", ["edge": .str("both"), "n": .int(-1)], rm),
        b("l", "project.date.shift", ["edge": .str("both"), "n": .int(1)], rm),
        b("H", "project.date.shift", ["edge": .str("end"), "n": .int(-1)], rm),
        b("L", "project.date.shift", ["edge": .str("end"), "n": .int(1)], rm),
        // the comment composer swallows every key but send (SPEC-QUADRO-VIVO §12)
        b("<D-CR>", "comment.send", [:], nil, panel: true, composer: true),
        // the body row reads first (SPEC-KEYMAP §4.13, PANELREAD): `e` /
        // `Enter` edit in Normal, `i` / `a` in Insert; `x` means nothing here
        b("e", "project.item.edit", [:], nil, panel: true, inPanel: true, row: ["body"]),
        b("<CR>", "project.item.edit", [:], nil, panel: true, inPanel: true, row: ["body"]),
        b("i", "project.item.edit", ["mode": .str("insert")], nil, panel: true, inPanel: true, row: ["body"]),
        b("a", "project.item.edit", ["mode": .str("append")], nil, panel: true, inPanel: true, row: ["body"]),
        b("x", P2Keymap.unbound, [:], nil, panel: true, inPanel: true, row: ["body"]),
        // panel rows (E18): x / X / r / Enter act on the row under the cursor
        b("x", "task.cycle", [:], nil, panel: true, inPanel: true, row: ["task"]),
        b("x", "comment.resolve.toggle", [:], nil, panel: true, inPanel: true, row: ["comment"]),
        b("x", "project.item.toggle", [:], nil, panel: true, inPanel: true, row: ["field"]),
        // typed properties (SPEC-PROPRIEDADES §9): on a property row
        // Enter / e open its editor, a adds a property, d d removes it
        b("<CR>", "prop.edit", [:], nil, panel: true, inPanel: true, row: ["field"]),
        b("e", "prop.edit", [:], nil, panel: true, inPanel: true, row: ["field"]),
        b("a", "prop.add", [:], nil, panel: true, inPanel: true, row: ["field"]),
        b("d d", "prop.remove", [:], nil, panel: true, inPanel: true, row: ["field"]),
        b("X", "task.cancel", [:], nil, panel: true, inPanel: true, row: ["task"]),
        // `Space t c` / `t r` where a task is focused (SPEC-KEYMAP §3):
        // only on a panel task row, so Space stays the shell's leader.
        b("<Space> t c", "task.cancel", [:], nil, panel: true, inPanel: true, row: ["task"]),
        b("<Space> t r", "task.recurrence.edit", [:], nil, panel: true, inPanel: true, row: ["task"]),
        // the quiet note (SPEC-KEYMAP §4.12): `Space v p` opens / closes
        // the properties grid, `Space v c` the conversation sheet
        b("<Space> v p", "issue.props.toggle", [:], nil, panel: true, inPanel: true),
        b("<Space> v c", "comment.sheet.toggle", [:], nil, panel: true, inPanel: true),
        b("r", "comment.reply", [:], nil, panel: true, inPanel: true, row: ["comment"]),
        // the panel is the note (§11): `x` / `Enter` on a flow row move
        // there; `c` comments from any row but a property (where it stays
        // issue.cycle); `i` edits like `e`
        b("x", "panel.flow.go", [:], nil, panel: true, inPanel: true, row: ["flow"]),
        b("<CR>", "panel.flow.go", [:], nil, panel: true, inPanel: true, row: ["flow"]),
        b("c", "comment.new", [:], nil, panel: true, inPanel: true, row: ["task", "flow", "comment"]),
        b("i", "project.item.edit", [:], nil, panel: true, inPanel: true),
        b("<CR>", "comment.expand", [:], nil, panel: true, inPanel: true, row: ["comment"]),
        // the shell
        b("<Space> <Space>", "palette.open"),
        b("<D-k>", "palette.open"),
        b("<Space> ;", "cmdline.open"),
        b(":", "cmdline.open"),
        b("?", "help.open"),
        b(",", "settings.open"),
        b("-", "explorer.open"),
        b("<Space> e", "explorer.open"),
        b("g b", "books.open"),
        b("g s", "sync.details"),
        b("<Space> z", "zen.toggle"),
        b("<C-D-z>", "zen.toggle"),
        b("f", "hints.start"),
        b("F", "hints.start", ["split": .bool(true)]),
        // navigation (SPEC-NAVEGACAO §1, §5, §7): the shell owns them
        b("<C-o>", "nav.back"),
        b("<C-i>", "nav.forward"),
        b("<Space> [", "nav.back"),
        b("<Space> ]", "nav.forward"),
        b("<D-[>", "nav.back"),
        b("<D-]>", "nav.forward"),
        b("<C-w> N", "window.new"),
        b("<Space> w N", "window.new"),
        b("<D-S-n>", "window.new"),
        b("<D-o>", "file.open"),
        // the floating panel (SPEC-NAVEGACAO §4)
        b("<Tab>", "panel.toggle", [:], nil, panel: false),
        b("<Tab>", "panel.focus", [:], nil, panel: true),
        b("<Esc>", "panel.close", [:], nil, panel: true, inPanel: true),
        b("q", "panel.close", [:], nil, panel: true, inPanel: true),
        // inside the panel `J` / `K` hop between the properties and the body
        // (j past the last property enters the body as well)
        b("J", "panel.body", [:], nil, panel: true, inPanel: true),
        b("K", "panel.fields", [:], nil, panel: true, inPanel: true),
        b("<C-w> P", "panel.toggle"),
        // §11 full screen: the vim "zoom this window" key, on the panel
        b("<C-w> z", "panel.zoom", [:], nil, panel: true, inPanel: true),
        b("<C-w> L", "panel.dock", ["side": .str("right")], nil, panel: true),
        b("<C-w> H", "panel.dock", ["side": .str("left")], nil, panel: true),
        b("<C-w> v", "pane.split", ["dir": .str("vertical")]),
        b("<C-w> s", "pane.split", ["dir": .str("horizontal")]),
        b("<C-w> q", "pane.close"),
        b("<C-w> o", "pane.only"),
        b("<C-w> =", "pane.equalize"),
        b("<C-w> z", "pane.zoom"),
        b("<C-w> w", "pane.next"),
        b("<C-w> p", "pane.prev"),
        b("<C-w> h", "pane.focus", ["dir": .str("left")]),
        b("<C-w> l", "pane.focus", ["dir": .str("right")]),
        b("<C-h>", "pane.focus", ["dir": .str("left")]),
        b("<C-j>", "pane.focus", ["dir": .str("down")]),
        b("<C-k>", "pane.focus", ["dir": .str("up")]),
        b("<C-l>", "pane.focus", ["dir": .str("right")]),
        b("<Space> d a", "agenda.open"),
        b("<Space> d c", "calendar.open"),
        b("<Space> d h", "daily.today"),
        b("<Space> n d", "daily.today"),
        b("<Space> n t", "template.new"),
        b("<Space> g h", "home.open"),
        b("<Space> n p", "project.new"),
        b("<Space> n s", "sprint.new"),
        b("<Space> n m", "milestone.new"),
        b("<Space> n e", "epic.new"),
        b("<Space> n i", "issue.new"),
        // motion
        b("j", "cursor.down", ["n": .int(1)]),
        b("k", "cursor.up", ["n": .int(1)]),
        b("g g", "cursor.top"),
        b("G", "cursor.bottom"),
        b("<C-d>", "scroll.half", ["n": .int(1)]),
        b("<C-u>", "scroll.half", ["n": .int(-1)]),
        b("h", "cursor.left"),
        b("l", "cursor.right"),
        b("/", "explorer.filter"),
        b("n", "explorer.match.next"),
        b("N", "explorer.match.prev"),
        // views
        b("1", "project.tab", ["view": .str("list")]),
        b("2", "project.tab", ["view": .str("board")]),
        b("3", "project.tab", ["view": .str("tree")]),
        b("4", "project.tab", ["view": .str("roadmap")]),
        b("v", "project.display", ["mode": .str("next")], anyButRoadmap),
        b("] v", "project.tab.next"),
        b("[ v", "project.tab.prev"),
        b("<Space> P p", "project.open", ["pick": .bool(true)]),
        b("<Space> P l", "project.open", ["view": .str("list")]),
        b("<Space> P o l", "project.open", ["view": .str("list"), "split": .str("vertical")]),
        b("<Space> P b", "project.open", ["view": .str("list"), "lens": .str("backlog")]),
        b("<Space> P o b", "project.open", ["view": .str("list"), "lens": .str("backlog"), "split": .str("vertical")]),
        b("<Space> P k", "project.open", ["view": .str("board")]),
        b("<Space> P o k", "project.open", ["view": .str("board"), "split": .str("vertical")]),
        b("<Space> P t", "project.open", ["view": .str("tree")]),
        b("<Space> P o t", "project.open", ["view": .str("tree"), "split": .str("vertical")]),
        b("<Space> P r", "project.open", ["view": .str("roadmap")]),
        b("<Space> P o r", "project.open", ["view": .str("roadmap"), "split": .str("vertical")]),
        b("<Space> P v", "project.open", ["view": .str("list"), "scope": .str("all")]),
        b("<Space> P o v", "project.open", ["view": .str("list"), "scope": .str("all"), "split": .str("vertical")]),
        b("s b", "project.lens", ["lens": .str("backlog")]),
        b("s c", "project.lens", ["lens": .str("cycle")]),
        b("s m", "project.lens", ["lens": .str("mine")]),
        b("s o", "project.lens", ["lens": .str("open")]),
        b("s n", "project.lens", ["lens": .str("none")]),
        b("s a", "project.lens", ["lens": .str("all")]),
        b("s g", "project.group", ["by": .str("next")]),
        // hands
        b("H", "board.card.move", ["dir": .str("left")], lb),
        b("L", "board.card.move", ["dir": .str("right")], lb),
        b("J", "board.card.move", ["dir": .str("down")], lb),
        b("K", "board.card.move", ["dir": .str("up")], lb),
        b("<CR>", "project.item.open", ["split": .str("none")]),
        b("o", "project.item.open", ["split": .str("vertical")]),
        // E16: on cards x / gt advance the next task (tree keeps concluir)
        b("x", "card.advance", [:], lb),
        b("g t", "card.advance", [:], lb),
        b("x", "project.item.toggle"),
        b("X", "task.cancel"),
        // a card focuses its next task (list/board only: Space stays the
        // shell's leader elsewhere)
        b("<Space> t c", "task.cancel", [:], lb),
        b("<Space> t r", "task.recurrence.edit", [:], lb),
        b("C", "comment.new"),
        b("m", "task.status.pick"),
        b("g S", "task.status.pick"),
        b("t", "issue.type", [:], anyButRoadmap),
        b("p", "issue.projects"),
        b(">", "issue.parent", ["action": .str("set")]),
        b("<", "issue.parent", ["action": .str("clear")]),
        b("c", "issue.cycle"),
        b("r", "issue.release"),
        b("V", "project.select"),
        b("d d", "project.item.delete"),
        b("y y", "project.item.yank"),
        b("e", "project.item.edit"),
        b("a", "project.item.add"),
        b("A", "project.item.add", ["child": .bool(true)]),
        b("R", "project.reports"),
        b("z o", "project.fold", ["op": .str("open")], anyButRoadmap),
        b("z c", "project.fold", ["op": .str("close")], anyButRoadmap),
        b("z a", "project.fold", ["op": .str("toggle")], anyButRoadmap),
        b("J", "cursor.down", ["n": .int(1)], rm),
        b("K", "cursor.up", ["n": .int(1)], rm),
        b("u", "history.undo"),
        b("<C-r>", "history.redo"),
    ]

    /// Commands the view runs itself; the rest belong to the shell.
    public static let viewCommands: Set<String> = [
        "cursor.down", "cursor.up", "cursor.top", "cursor.bottom", "scroll.half", "cursor.left", "cursor.right",
        "explorer.filter", "explorer.match.next", "explorer.match.prev",
        "project.display", "panel.toggle", "panel.focus", "panel.dock", "panel.close", "panel.body", "panel.fields",
        "project.tab", "project.tab.next", "project.tab.prev", "project.lens", "project.group",
        "board.card.move", "project.item.open", "project.item.toggle", "task.status.pick", "issue.type", "issue.projects",
        "issue.parent", "issue.cycle", "issue.release", "project.select", "project.item.delete", "project.item.yank",
        "project.item.edit", "project.item.add", "project.reports", "project.fold", "history.undo", "history.redo",
        "project.zoom", "project.today", "project.date.shift",
        "card.advance", "task.cancel", "task.cycle", "task.recurrence.edit", "comment.new", "comment.reply",
        "comment.resolve.toggle", "comment.expand", "comment.send", "panel.flow.go", "panel.zoom", "issue.props.toggle", "comment.sheet.toggle",
        "prop.edit", "prop.add", "prop.remove", unbound,
    ]

    private var buf: [String] = []
    private var row = ""
    private var composer = false
    private var at = 0
    private var count = ""
    private let now: () -> Int

    public init(now: @escaping () -> Int = { Int(ProcessInfo.processInfo.systemUptime * 1000) }) {
        self.now = now
    }

    public func reset() {
        buf = []
        count = ""
    }

    /// The unfinished chord as the legend shows it ("" = none).
    public var pending: String { buf.isEmpty ? "" : Self.pendingText(buf) }
    public var typedCount: String { count }

    static func pendingText(_ seq: [String]) -> String { seq.map { $0 == "<Space>" ? "Space" : $0 }.joined(separator: " ") }

    private func candidates(_ tab: P2ViewID, ownedOnly: Bool, panel: Bool, inPanel: Bool, row: String = "", composer: Bool = false) -> [Binding] {
        Self.table.filter { x in
            if composer { return x.composer == true }
            return x.composer == nil
                && (x.tabs == nil || x.tabs!.contains(tab)) && (x.panel == nil || x.panel == panel) && (x.inPanel == nil || x.inPanel == inPanel)
                && (x.row == nil || x.row!.contains(row))
                && (!ownedOnly || Self.viewCommands.contains(x.command))
        }
    }

    /// Feed one key token (`j`, `J`, `<Space>`, `<CR>`, `<C-w>`, `<D-k>`).
    /// nil = unbound (the key passes through). `ownedOnly` restricts the
    /// table to the view's own commands (what the host routes).
    public func feed(_ tok: String, tab: P2ViewID = .list, ownedOnly: Bool = false, panel: Bool = false,
                     inPanel: Bool = false, row: String = "", composer: Bool = false) -> P2KeyResult? {
        self.row = row
        self.composer = composer
        let t = now()
        if !buf.isEmpty, t - at >= Self.chordTimeoutMs { buf = [] }
        if ["Shift", "Control", "Alt", "Meta"].contains(tok) { return nil }
        // counts: 5-9 start one (1-4 are views), then any digit; j/k take it
        let lone = tabDigit
        tabDigit = ""
        let isDigit = tok.count == 1 && tok.first!.isASCII && tok.first!.isNumber
        if buf.isEmpty, isDigit, !composer {
            if !count.isEmpty || ("5"..."9").contains(tok) {
                count = String((count + tok).prefix(String(Self.maxCount).count))
                return P2KeyResult("pending", pending: count)
            }
            // On the board 1-4 also start one, resolved by the next key (`3l`).
            if tab == .board, ("1"..."4").contains(tok) {
                count = tok
                tabDigit = tok
                at = now()
                return P2KeyResult("pending", pending: tok)
            }
        }
        let n = count.isEmpty ? 1 : min(Self.maxCount, Int(count) ?? 1)
        let res = step(tok, tab, ownedOnly, panel, inPanel)
        let counted = ["cursor.down", "cursor.up", "cursor.left", "cursor.right"]
        if let res, res.command != "pending" {
            count = ""
            if counted.contains(res.command), n > 1 || !lone.isEmpty { return P2KeyResult(res.command, ["n": .int(n)]) }
            if !lone.isEmpty { return Self.tabResult(lone) }
        } else if res == nil {
            count = ""
            if !lone.isEmpty { return Self.tabResult(lone) }
        }
        return res
    }

    private func step(_ tok: String, _ tab: P2ViewID, _ ownedOnly: Bool, _ panel: Bool, _ inPanel: Bool) -> P2KeyResult? {
        let cs = candidates(tab, ownedOnly: ownedOnly, panel: panel, inPanel: inPanel, row: row, composer: composer)
        let seq = buf + [tok]
        if let hit = cs.first(where: { $0.seq == seq }) {
            buf = []
            return hit.command == Self.unbound ? nil : P2KeyResult(hit.command, hit.args)
        }
        if cs.contains(where: { $0.seq.count > seq.count && Array($0.seq.prefix(seq.count)) == seq }) {
            buf = seq
            at = now()
            return P2KeyResult("pending", pending: Self.pendingText(seq))
        }
        let hadPrefix = !buf.isEmpty
        buf = []
        return hadPrefix ? step(tok, tab, ownedOnly, panel, inPanel) : nil
    }

    /// A lone board digit waiting for a motion (`3l`); "" = none.
    public private(set) var tabDigit = ""

    static func tabResult(_ d: String) -> P2KeyResult {
        P2KeyResult("project.tab", ["view": .str(["1": "list", "2": "board", "3": "tree", "4": "roadmap"][d] ?? "list")])
    }

    /// The tab a lone board digit names once its wait expired (nil: none).
    public func takeTab() -> P2KeyResult? {
        let d = tabDigit
        guard !d.isEmpty else { return nil }
        tabDigit = ""
        count = ""
        return Self.tabResult(d)
    }

    /// The keys of a chord that was held back and then broke (so a host can
    /// replay them to the shell): the buffer before a miss.
    public var held: [String] { buf }
}
