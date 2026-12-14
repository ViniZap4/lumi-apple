import Foundation

// Keys of the `projects2` context (SPEC-KEYMAP §4.9, SPEC-PROJECTS-V2 §6):
// a pure state machine, no UI. A port of web `projects2/keys.ts`; held to
// the `projects2` cases of spec/vectors/keymap by P2KeymapVectorTests,
// which feed them through P2ViewModel. The table lists the shell commands
// too (palette, panes, `Space …`, books) so it is complete; the view runs
// only the ones it owns (`viewCommands`) and leaves the rest to the shell.
// Project navigation (SPEC-NAVEGACAO-PROJETOS N1, SPEC-KEYMAP §4.11):
// `1`–`6` switch views at once, counts start with `7`–`9`, `g` digits
// `Enter` jump to a cycle, the panel refuses the body's keys, and a view
// never owns `Space`: an unknown key after the leader does nothing.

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
        /// Only while a visual selection is on (true) / off (false).
        var selection: Bool? = nil
    }

    public static let chordTimeoutMs = 800
    /// A binding that holds a key unbound where a broader one would match.
    static let unbound = ""

    public static let maxCount = 9999

    static let lb: [P2ViewID] = [.list, .board]
    static let issueViews: [P2ViewID] = [.list, .board, .tree]
    static let rm: [P2ViewID] = [.roadmap]

    static func b(_ keys: String, _ command: String, _ args: [String: P2Arg] = [:], _ tabs: [P2ViewID]? = nil,
                  panel: Bool? = nil, inPanel: Bool? = nil, row: [String]? = nil, composer: Bool? = nil, selection: Bool? = nil) -> Binding {
        Binding(seq: keys.split(separator: " ").map(String.init), command: command, args: args, tabs: tabs, panel: panel,
                inPanel: inPanel, row: row, composer: composer, selection: selection)
    }

    /// `Space P …` in a v2 book (§2): k l t c r g = the six views, b = Ciclo.
    static let projectLetters: [(String, P2ViewID)] = [("k", .board), ("l", .list), ("t", .tree), ("c", .cycle), ("r", .roadmap),
                                                       ("g", .reports), ("b", .cycle)]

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
        // Relatórios has no issue to show (§4)
        b("<Tab>", "refuse", [:], [.reports], panel: false),
        b("<Tab>", "panel.toggle", [:], nil, panel: false),
        b("<Tab>", "panel.focus", [:], nil, panel: true),
        b("<Esc>", "panel.close", [:], nil, panel: true, inPanel: true),
        // the body's Esc ladder (§3.3): selection, then the panel, then nothing
        b("<Esc>", "mode.escape", [:], nil, selection: true),
        b("<Esc>", "panel.close", [:], nil, panel: true),
        b("<Esc>", "noop"),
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
        // views (§2): `1`–`6` are digit rows of their own (see `feed`)
        b("v", "project.views"),
        b("R", "project.tab", ["view": .str("reports")]),
        b("] v", "project.tab.next"),
        b("[ v", "project.tab.prev"),
        // cycles (§6.2; outside Ciclo they open it)
        b("[ c", "cycle.prev", ["n": .int(1)]),
        b("] c", "cycle.next", ["n": .int(1)]),
        b("[ C", "cycle.prev", ["n": .int(6)]),
        b("] C", "cycle.next", ["n": .int(6)]),
        b("g a", "cycle.active"),
        b("<Space> P p", "project.open", ["pick": .bool(true)]),
        b("<Space> P v", "project.open", ["view": .str("list"), "scope": .str("all")]),
        b("<Space> P o v", "project.open", ["view": .str("list"), "scope": .str("all"), "split": .str("vertical")]),
    ] + projectLetters.flatMap { k, v in
        [b("<Space> P " + k, "project.open", ["view": .str(v.rawValue)]),
         b("<Space> P o " + k, "project.open", ["view": .str(v.rawValue), "split": .str("vertical")])]
    } + [
        b("<Space> v s", "project.note"),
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
        // a card focuses its next task (list / board); the shell's palette
        // hands these to the view (`leader`), Space stays the shell's
        b("<Space> t c", "task.cancel", [:], lb),
        b("<Space> t r", "task.recurrence.edit", [:], lb),
        b("C", "comment.new"),
        b("m", "task.status.pick"),
        b("g S", "task.status.pick"),
        b("t", "issue.type", [:], issueViews),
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
        b("z o", "project.fold", ["op": .str("open")], issueViews),
        b("z c", "project.fold", ["op": .str("close")], issueViews),
        b("z a", "project.fold", ["op": .str("toggle")], issueViews),
        b("J", "cursor.down", ["n": .int(1)], rm),
        b("K", "cursor.up", ["n": .int(1)], rm),
        b("u", "history.undo"),
        b("<C-r>", "history.redo"),
    ]

    /// Commands the view runs itself; the rest belong to the shell.
    public static let viewCommands: Set<String> = [
        "cursor.down", "cursor.up", "cursor.top", "cursor.bottom", "scroll.half", "cursor.left", "cursor.right",
        "explorer.filter", "explorer.match.next", "explorer.match.prev",
        "panel.toggle", "panel.focus", "panel.dock", "panel.close", "panel.body", "panel.fields",
        "project.tab", "project.tab.next", "project.tab.prev", "project.views", "project.lens", "project.group",
        "board.card.move", "project.item.open", "project.item.toggle", "task.status.pick", "issue.type", "issue.projects",
        "issue.parent", "issue.cycle", "issue.release", "project.select", "project.item.delete", "project.item.yank",
        "project.item.edit", "project.item.add", "project.fold", "history.undo", "history.redo",
        "project.zoom", "project.today", "project.date.shift",
        "card.advance", "task.cancel", "task.cycle", "task.recurrence.edit", "comment.new", "comment.reply",
        "comment.resolve.toggle", "comment.expand", "comment.send", "panel.flow.go", "panel.zoom", "issue.props.toggle", "comment.sheet.toggle",
        "prop.edit", "prop.add", "prop.remove", "mode.escape", "noop", "refuse",
        "cycle.prev", "cycle.next", "cycle.active", "cycle.goto", unbound,
    ]

    /// The body's own keys: with the keyboard in the panel they are refused
    /// there, never passed to the board behind it (§3.1).
    static let bodyOnly: Set<String> = [
        "cursor.left", "cursor.right", "board.card.move", "card.advance", "project.tab", "project.tab.next", "project.tab.prev",
        "project.views", "project.lens", "project.group", "project.fold", "project.select",
        "cycle.prev", "cycle.next", "cycle.active", "cycle.goto",
    ]

    /// Commands a count multiplies (`7j`, `7l`, `7]c`).
    static let counted: Set<String> = ["cursor.down", "cursor.up", "cursor.left", "cursor.right", "cycle.prev", "cycle.next"]

    private var buf: [String] = []
    private var row = ""
    private var composer = false
    private var selection = false
    private var at = 0
    private var count = ""
    /// The number after `g` while a `g42⏎` jump is typed (nil: none).
    /// The `g`-digits sequence so far (§6.3), read by `ProjNavGoto`.
    private var gotoKeys: [String]?
    private var gotoText = ""
    private let now: () -> Int

    public init(now: @escaping () -> Int = { Int(ProcessInfo.processInfo.systemUptime * 1000) }) {
        self.now = now
    }

    public func reset() {
        buf = []
        count = ""
        gotoKeys = nil
    }

    /// The unfinished chord as the legend shows it ("" = none).
    public var pending: String { gotoKeys != nil ? gotoText : buf.isEmpty ? "" : Self.pendingText(buf) }
    public var typedCount: String { count }
    /// A shell chord the view held and that the shell must run whole
    /// (`g b`, `<C-w> =`), set with the result `shell`.
    public private(set) var shellChord: [String] = []

    static func pendingText(_ seq: [String]) -> String { seq.map { $0 == "<Space>" ? "Space" : $0 }.joined(separator: " ") }

    private func candidates(_ tab: P2ViewID, ownedOnly: Bool, panel: Bool, inPanel: Bool) -> [Binding] {
        Self.table.filter { x in
            if composer { return x.composer == true }
            return x.composer == nil
                && (x.tabs == nil || x.tabs!.contains(tab)) && (x.panel == nil || x.panel == panel) && (x.inPanel == nil || x.inPanel == inPanel)
                && (x.row == nil || x.row!.contains(row)) && (x.selection == nil || x.selection == selection)
                && (!ownedOnly || Self.viewCommands.contains(x.command))
        }
    }

    /// Feed one key token (`j`, `J`, `<Space>`, `<CR>`, `<C-w>`, `<D-k>`).
    /// nil = unbound (the key passes through); `refuse` = consumed with a
    /// shake, `noop` = consumed silently, `shell` = run `shellChord` in
    /// the shell. `ownedOnly` restricts the table to the view's own
    /// commands (what the host routes).
    public func feed(_ tok: String, tab: P2ViewID = .board, ownedOnly: Bool = false, panel: Bool = false,
                     inPanel: Bool = false, row: String = "", composer: Bool = false, selection: Bool = false) -> P2KeyResult? {
        self.row = row
        self.composer = composer
        self.selection = selection
        shellChord = []
        if !buf.isEmpty, now() - at >= Self.chordTimeoutMs { buf = [] }
        if ["Shift", "Control", "Alt", "Meta"].contains(tok) { return nil }
        let res = resolveKey(tok, tab, ownedOnly, panel, inPanel)
        if inPanel, !composer, let r = res, Self.bodyOnly.contains(r.command) { return P2KeyResult("refuse") }
        return res
    }

    private func resolveKey(_ tok: String, _ tab: P2ViewID, _ ownedOnly: Bool, _ panel: Bool, _ inPanel: Bool) -> P2KeyResult? {
        let digit = tok.count == 1 && tok.first!.isASCII ? tok.first!.wholeNumberValue : nil
        // `g` digits `Enter` (§6.3): digits after `g` never pick a view
        if let g = gotoKeys {
            gotoKeys = nil
            switch ProjNavGoto.keys(g + [tok]) {
            case let .pending(text):
                gotoKeys = g + [tok]
                gotoText = text
                return P2KeyResult("pending", pending: text)
            case let .goto(n, _): return P2KeyResult("cycle.goto", ["n": .int(n)])
            case .cancel: return P2KeyResult("noop")
            case .drop, .other: break   // handled alone (`g4j` = `j`)
            }
        }
        if composer { return step(tok, tab, ownedOnly, panel, inPanel) }
        if buf == ["g"], case let .pending(text) = ProjNavGoto.keys(["g", tok]) {
            buf = []
            count = ""
            gotoKeys = ["g", tok]
            gotoText = text
            return P2KeyResult("pending", pending: text)
        }
        // Esc drops an unfinished prefix or count and nothing else
        if tok == "<Esc>", !buf.isEmpty || !count.isEmpty {
            reset()
            return P2KeyResult("noop")
        }
        // counts start with 7–9 (1–6 are the views), later digits extend them
        if buf.isEmpty, let d = digit, !count.isEmpty || d >= 7 {
            count = String((count + tok).prefix(String(Self.maxCount).count))
            return P2KeyResult("pending", pending: count)
        }
        if buf.isEmpty, count.isEmpty, let d = digit, let v = P2ViewID.byDigit(d) {
            return P2KeyResult("project.tab", ["view": .str(v.rawValue)])
        }
        let n = count.isEmpty ? 1 : min(Self.maxCount, Int(count) ?? 1)
        guard let res = step(tok, tab, ownedOnly, panel, inPanel) else {
            count = ""
            return nil
        }
        guard res.command != "pending" else { return res }
        count = ""
        if Self.counted.contains(res.command), n > 1 { return P2KeyResult(res.command, res.args.merging(["n": .int(n)]) { $1 }) }
        return res
    }

    private func step(_ tok: String, _ tab: P2ViewID, _ ownedOnly: Bool, _ panel: Bool, _ inPanel: Bool) -> P2KeyResult? {
        let cs = candidates(tab, ownedOnly: ownedOnly, panel: panel, inPanel: inPanel)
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
        let prefix = buf
        buf = []
        guard !prefix.isEmpty else { return nil }
        // A whole shell chord the view held (`g b`): the shell runs it.
        if ownedOnly, candidates(tab, ownedOnly: false, panel: panel, inPanel: inPanel).contains(where: { $0.seq == seq }) {
            shellChord = seq
            return P2KeyResult("shell")
        }
        // An unknown second key drops the prefix and is handled alone
        // (`g j` = `j`); after the leader it does nothing (SPEC-KEYMAP §3).
        return prefix.first == "<Space>" ? nil : step(tok, tab, ownedOnly, panel, inPanel)
    }
}
