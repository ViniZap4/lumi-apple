import Foundation
import Observation

// The projects v2 screen model (SPEC-PROJECTS-V2 §6): Lista, Quadro and
// Árvore over one P2Book, a filter bar, the quick capture line, pickers,
// visual selection and undo. Keys come from P2Keymap (the `projects2`
// context); every write is one op batch through the ProjectBackend (local
// planners on a local book, the executor on a bound one), so one gesture
// is one changeset and one "Desfazer".

public enum P2Group: String, CaseIterable, Sendable {
    case status, project, type, cycle, none

    var next: P2Group {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// A line of the Lista or Árvore.
public struct P2Line: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case header(title: String, count: Int)
        case row
        case ghost
    }

    public var id: String
    public var kind: Kind
    public var row: P2Row?
    public var depth = 0
    /// A shared issue shown under another project's group (⧉).
    public var shared = false
    public var folded = false
    public var selectable: Bool { kind == .row }
}

/// A column of the Quadro.
public struct P2Column: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var category: String
    public var rows: [P2Row]
    public var collapsed: Bool
    public var other = false
    /// Backlog columns start collapsed and fold back from their header
    /// or their strip (web parity, LUMI-166).
    public var collapsible: Bool { category == P2Category.backlog && !other }
}

public struct P2PickItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var detail = ""
    public var on = false
}

public struct P2Picker: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case status, type, projects, parent, cycle, release }
    public var kind: Kind
    public var title: String
    public var items: [P2PickItem]
    public var cursor = 0
    public var multi = false
    public var filter = ""
    public var filtering = false
    /// The rows the pick applies to.
    public var targets: [String]

    public var visible: [P2PickItem] {
        guard !filter.isEmpty else { return items }
        let f = p2Fold(filter)
        return items.filter { p2Fold($0.label + " " + $0.detail).contains(f) }
    }
}

public enum P2Mode: Equatable, Sendable {
    case normal
    case filter
    case capture(child: Bool)
    case picker
    case confirmCancel(String)
}

/// The last command a key resolved to (tests, the legend).
public struct P2LastCommand: Equatable, Sendable {
    public var id: String?
    public var args: [String: P2Arg] = [:]
    public var pending = ""
}

@MainActor
@Observable
public final class P2ViewModel {
    // MARK: wiring

    public typealias Loader = @MainActor () async throws -> P2Book
    @ObservationIgnored let backend: ProjectBackend
    @ObservationIgnored let loader: Loader
    @ObservationIgnored let keymap = P2Keymap()

    /// Open an issue note (`split`: beside).
    @ObservationIgnored public var onOpen: ((String, Bool) -> Void)?
    /// A toast: text, warning, undo token.
    @ObservationIgnored public var onFlash: ((String, Bool, String?) -> Void)?
    @ObservationIgnored public var onCopyLink: ((String) -> Void)?
    /// Keys a failed chord prefix held back (the shell wants them).
    @ObservationIgnored public var onReplay: (([String]) -> Void)?
    /// Called after a write landed (the host refreshes other panes).
    @ObservationIgnored public var onWrote: (() -> Void)?
    /// The view changed / the grouping changed (the host remembers them).
    @ObservationIgnored public var onStateChange: (() -> Void)?
    @ObservationIgnored public var bypass = false

    // MARK: state

    public private(set) var book: P2Book?
    public private(set) var loading = false
    public private(set) var loadError: String?
    /// The project note this view is on ("" = the overview / all).
    public private(set) var scope: String
    public var view: P2ViewID = .list
    public var group: P2Group = .status
    public var query = ""
    /// The filter bar's text while typing (committed on Enter).
    public var draft = ""
    public var capture = ""
    public private(set) var mode: P2Mode = .normal
    public var picker: P2Picker?
    public private(set) var lines: [P2Line] = []
    public private(set) var columns: [P2Column] = []
    public private(set) var cursorPath: String?
    public private(set) var boardCol = 0
    public private(set) var selected: Set<String> = []
    public private(set) var selecting = false
    public private(set) var folded: Set<String> = []
    public private(set) var collapsedGroups: Set<String> = []
    public private(set) var lastCommand = P2LastCommand()
    public private(set) var flashPath: String?
    public private(set) var showReports = false
    public var canWrite: Bool { backend.canWrite }

    // MARK: panel (SPEC-NAVEGACAO §4)

    /// The floating issue panel is open.
    public internal(set) var panelOpen = false
    /// The keyboard is in the panel (`Tab` toggles it back to the list).
    public internal(set) var panelFocused = false
    public var panelDock: PanelDock = .right
    /// The issue the panel shows (it follows the cursor while the board has focus).
    public internal(set) var panelPath: String?
    public internal(set) var panelBody = ""
    /// The highlighted property row inside the panel (`j`/`k`).
    public internal(set) var panelField = 0
    /// The keyboard is in the panel's body (j/k/Ctrl-d/Ctrl-u scroll it);
    /// false = on the property rows. `J`/`K` hop, `j` past the last row enters.
    public internal(set) var panelInBody = false
    /// Set by the panel view: scrolls the rendered body.
    @ObservationIgnored public var panelScroller: ((P2PanelScroll) -> Void)?
    /// The panel body's scroll view (an `NSScrollView`), for hint targets.
    @ObservationIgnored public weak var panelScrollView: AnyObject?
    @ObservationIgnored public var onDockChange: ((PanelDock) -> Void)?
    /// `Enter` / `o` / `e` in the panel: open the issue note fullscreen.
    @ObservationIgnored var panelLoad: Task<Void, Never>?

    /// Where the Issues display is remembered (per project, per device;
    /// SPEC-NAVEGACAO §2). nil = not remembered (tests).
    @ObservationIgnored public var displayMemory: ProjectDisplayMemory?

    @ObservationIgnored private var undoStack: [(token: String, calls: [ProjectVerbCall])] = []
    @ObservationIgnored private var redoStack: [[ProjectVerbCall]] = []
    @ObservationIgnored private var matchRows: [String] = []

    public init(backend: ProjectBackend, scope: String, loader: @escaping Loader) {
        self.backend = backend
        self.scope = scope
        self.loader = loader
    }

    /// A model over an in-memory book (tests, offscreen renders).
    public convenience init(memory: MemoryProjectBackend, scope: String, config: P2Config) {
        self.init(backend: memory, scope: scope) { [weak memory] in
            guard let memory else { throw ProjectError("closed") }
            return P2Book(notes: P2Local.notes(memory.texts), paths: Array(memory.texts.keys), config: config, today: memory.today,
                          me: "vinizap")
        }
    }

    // MARK: derived

    public var registry: P2Registry { book?.registry ?? P2Registry() }
    public var isOverview: Bool { scope.isEmpty || book?.projects.first { $0.path == scope }?.overview == true }
    public var project: P2Entity? { book?.projects.first { $0.path == scope } }
    public var title: String { isOverview ? (project?.title ?? "") : (project?.title ?? NoteStem.of(scope)) }

    public var openCount: Int {
        guard let book else { return 0 }
        return book.list(query: "", project: scope).count
    }

    public var currentCycleTitle: String? {
        guard let book else { return nil }
        let c = book.currentCycles().current
        return c.isEmpty ? nil : book.cycles.first { $0.path == c }?.title
    }

    /// Entities by path, for chips.
    public func projectTitle(_ path: String) -> String { book?.projects.first { $0.path == path }?.title ?? NoteStem.of(path) }
    public func cycleTitle(_ path: String) -> String { book?.cycles.first { $0.path == path }?.title ?? NoteStem.of(path) }
    public func releaseTitle(_ path: String) -> String { book?.releases.first { $0.path == path }?.title ?? NoteStem.of(path) }

    public func status(of r: P2Row) -> P2Status? { registry.status(r.status) }

    public var selectedRow: P2Row? {
        guard let p = cursorPath else { return nil }
        return row(p)
    }

    public func row(_ path: String) -> P2Row? {
        for l in lines where l.row?.path == path { return l.row }
        for c in columns { if let r = c.rows.first(where: { $0.path == path }) { return r } }
        return nil
    }

    /// Rows the next hand applies to: the selection, else the cursor's row.
    var targets: [P2Row] {
        if selecting, !selected.isEmpty { return orderedRows.filter { selected.contains($0.path) } }
        return selectedRow.map { [$0] } ?? []
    }

    var orderedRows: [P2Row] {
        view == .board ? columns.flatMap(\.rows) : lines.compactMap { $0.kind == .row ? $0.row : nil }
    }

    // MARK: loading

    public func reload(keepCursor: Bool = true) async {
        loading = book == nil
        do {
            book = try await loader()
            loadError = nil
        } catch {
            loadError = ProjectError.message(error, fallback: L("projects2.error.load"))
        }
        loading = false
        rebuild()
    }

    public func setScope(_ s: String) {
        scope = s
        cursorPath = nil
        rebuild()
    }

    // MARK: building the lines

    var effectiveQuery: String { query }

    func boardQuery() -> String {
        P2Query.parse(query).hasField("status") ? query : (query.isEmpty ? "status:all" : query + " status:all")
    }

    public func rebuild() {
        guard let book else {
            lines = []
            columns = []
            return
        }
        switch view {
        case .list, .roadmap:
            let rows = book.list(query: query, project: scope)
            lines = buildList(rows, book)
            columns = []
        case .tree:
            let rows = book.list(query: query, tree: true, project: scope)
            lines = buildTree(rows)
            columns = []
        case .board:
            let rows = book.list(query: boardQuery(), project: scope)
            columns = buildColumns(rows)
            lines = []
        }
        matchRows = orderedRows.map(\.path)
        settleCursor()
    }

    func buildList(_ rows: [P2Row], _ book: P2Book) -> [P2Line] {
        struct G { var id: String; var title: String; var rows: [(P2Row, Bool)] }
        var groups: [G] = []
        var index: [String: Int] = [:]
        func put(_ id: String, _ title: String, _ r: P2Row, shared: Bool = false) {
            if let i = index[id] { groups[i].rows.append((r, shared)); return }
            index[id] = groups.count
            groups.append(G(id: id, title: title, rows: [(r, shared)]))
        }
        let reg = registry
        switch group {
        case .none:
            return rows.map { P2Line(id: $0.path, kind: .row, row: $0) }
        case .status:
            for s in reg.statuses { index[s.id] = groups.count; groups.append(G(id: s.id, title: s.name, rows: [])) }
            for r in rows {
                if let s = reg.status(r.status) { groups[index[s.id]!].rows.append((r, false)) } else { put("~other", L("projects2.group.other"), r) }
            }
        case .type:
            for t in reg.types.sorted(by: { $0.level < $1.level }) { index[t.id] = groups.count; groups.append(G(id: t.id, title: t.name, rows: [])) }
            for r in rows {
                if let t = reg.type(r.type) { groups[index[t.id]!].rows.append((r, false)) } else { put("~other", L("projects2.group.other"), r) }
            }
        case .project:
            for r in rows {
                if r.projects.isEmpty { put("~none", L("projects2.group.no_project"), r) }
                for (i, p) in r.projects.enumerated() { put(p, projectTitle(p), r, shared: r.projects.count > 1 && i > 0 ? true : r.projects.count > 1) }
            }
        case .cycle:
            for r in rows {
                if let c = r.cycle { put(c, cycleTitle(c), r) } else { put("~none", L("projects2.group.no_cycle"), r) }
            }
        }
        var out: [P2Line] = []
        for g in groups where !g.rows.isEmpty {
            out.append(P2Line(id: "h:" + g.id, kind: .header(title: g.title, count: g.rows.count), folded: collapsedGroups.contains(g.id)))
            if collapsedGroups.contains(g.id) { continue }
            for (r, shared) in g.rows { out.append(P2Line(id: g.id + "|" + r.path, kind: .row, row: r, shared: shared)) }
        }
        return out
    }

    func buildTree(_ rows: [P2Row]) -> [P2Line] {
        var out: [P2Line] = []
        var hideBelow: Int?
        for r in rows {
            if let h = hideBelow {
                if r.depth > h { continue }
                hideBelow = nil
            }
            let isFolded = folded.contains(r.path) && r.hasChildren
            out.append(P2Line(id: r.path, kind: r.ghost ? .ghost : .row, row: r, depth: r.depth, folded: isFolded))
            if isFolded { hideBelow = r.depth }
        }
        return out
    }

    func buildColumns(_ rows: [P2Row]) -> [P2Column] {
        let reg = registry
        var cols = reg.statuses.filter { $0.category != P2Category.canceled }.map {
            P2Column(id: $0.id, label: $0.name, category: $0.category, rows: [], collapsed: $0.category == P2Category.backlog && !expandedBacklog)
        }
        var other = P2Column(id: "~other", label: L("projects2.group.other"), category: P2Category.todo, rows: [], collapsed: false, other: true)
        for r in rows {
            let s = reg.status(r.status)
            if s?.category == P2Category.canceled { continue }
            if let s, let i = cols.firstIndex(where: { $0.id == s.id }) { cols[i].rows.append(r) } else { other.rows.append(r) }
        }
        if !other.rows.isEmpty { cols.append(other) }
        // A `/` filter must find backlog issues too: a collapsed column
        // with matches opens while the filter lasts (LUMI-166).
        if !query.isEmpty {
            for i in cols.indices where cols[i].collapsed && !cols[i].rows.isEmpty { cols[i].collapsed = false }
        }
        return cols
    }

    /// Per-column focus memory (column id -> card path), for the board
    /// view's lifetime: h/l return to the card last focused in a visited
    /// column, else land on the same index, clamped (LUMI-221).
    @ObservationIgnored var columnMemory: [String: String] = [:]

    /// Where h/l land: the remembered card if it is still in the column,
    /// else the card at the current index, clamped.
    static func landingPath(remembered: String?, rows: [P2Row], fromIndex: Int) -> String? {
        if let r = remembered, rows.contains(where: { $0.path == r }) { return r }
        guard !rows.isEmpty else { return nil }
        return rows[max(0, min(fromIndex, rows.count - 1))].path
    }

    private func remember() {
        if view == .board, let p = cursorPath, let (c, _) = locate(p) { columnMemory[columns[c].id] = p }
    }

    @ObservationIgnored var expandedBacklog = false

    /// Keep the cursor on its issue, else the first selectable one.
    func settleCursor() {
        if view == .board {
            if boardCol >= columns.count { boardCol = max(0, columns.count - 1) }
            // A card in a column that just folded is hidden: move on.
            if let p = cursorPath, let (c, _) = locate(p), !columns[c].collapsed {
                boardCol = c
                // The focused card may have changed column (H/L moved its
                // status, a reload): it is that column's last focused card.
                remember()
                return
            }
            // first non-empty column from the current one
            if columns.indices.contains(boardCol), let r = columns[boardCol].rows.first, !columns[boardCol].collapsed { cursorPath = r.path; return }
            cursorPath = columns.first(where: { !$0.rows.isEmpty && !$0.collapsed })?.rows.first?.path
            if let p = cursorPath, let (c, _) = locate(p) { boardCol = c }
            return
        }
        if let p = cursorPath, lines.contains(where: { $0.selectable && $0.row?.path == p }) { return }
        cursorPath = lines.first(where: \.selectable)?.row?.path
    }

    /// What the Quadro must scroll into view for the focused card: its
    /// column (horizontal) and the card (vertical). Nil off the board.
    public var boardScrollTarget: (column: String, path: String)? {
        guard view == .board, let p = cursorPath, let (c, _) = locate(p) else { return nil }
        return (columns[c].id, p)
    }

    func locate(_ path: String) -> (col: Int, row: Int)? {
        for (ci, c) in columns.enumerated() {
            if let ri = c.rows.firstIndex(where: { $0.path == path }) { return (ci, ri) }
        }
        return nil
    }

    // MARK: cursor

    func selectableRows() -> [P2Row] { lines.compactMap { $0.selectable ? $0.row : nil } }

    public func moveCursor(_ n: Int) {
        if view == .board {
            guard columns.indices.contains(boardCol) else { return }
            let col = columns[boardCol]
            guard !col.rows.isEmpty, !col.collapsed else { return }
            let i = cursorPath.flatMap { p in col.rows.firstIndex { $0.path == p } } ?? 0
            let j = min(max(0, i + n), col.rows.count - 1)
            cursorPath = col.rows[j].path
            remember()
            return
        }
        let rows = selectableRows()
        guard !rows.isEmpty else { return }
        let i = cursorPath.flatMap { p in rows.firstIndex { $0.path == p } } ?? 0
        cursorPath = rows[min(max(0, i + n), rows.count - 1)].path
        if selecting, let p = cursorPath { selected.insert(p) }
    }

    func cursorTo(top: Bool) {
        if view == .board {
            guard columns.indices.contains(boardCol) else { return }
            let rows = columns[boardCol].rows
            cursorPath = (top ? rows.first : rows.last)?.path ?? cursorPath
            remember()
            return
        }
        let rows = selectableRows()
        cursorPath = (top ? rows.first : rows.last)?.path ?? cursorPath
    }

    func moveColumn(_ d: Int) {
        guard view == .board, !columns.isEmpty else { return }
        var c = boardCol
        remember()
        let fromIndex = cursorPath.flatMap { locate($0)?.row } ?? 0
        for _ in 0..<columns.count {
            c = min(max(0, c + d), columns.count - 1)
            if c == boardCol { break }
            if columns[c].collapsed {
                // the backlog column opens on arrival
                expandedBacklog = true
                rebuild()
            }
            if !columns[c].rows.isEmpty { break }
            if c == 0 || c == columns.count - 1 { break }
        }
        boardCol = c
        let rows = columns[c].rows
        cursorPath = Self.landingPath(remembered: columnMemory[columns[c].id], rows: rows, fromIndex: fromIndex)
        remember()
    }

    // MARK: keys

    /// Resolve one key token through the full `projects2` table (the
    /// keymap vectors run this) and remember it as the last command.
    @discardableResult
    public func resolve(_ tok: String) -> P2KeyResult? {
        let r = keymap.feed(tok, tab: view, panel: panelOpen, inPanel: panelFocused)
        lastCommand = P2LastCommand(id: r?.command, args: r?.args ?? [:], pending: r?.pending ?? "")
        return r
    }

    public func resetKeys() { keymap.reset() }

    public var pendingChord: String { keymap.pending.isEmpty ? keymap.typedCount : keymap.pending }

    /// A key from the host. True = consumed here (the shell must not see
    /// it). Shell commands (palette, panes, `Space …`, books) are never
    /// consumed: they return false.
    @discardableResult
    public func handleKey(_ tok: String, text: String? = nil) -> Bool {
        if bypass { return false }
        switch mode {
        case .filter, .capture: return false   // a text field owns the keys
        case .picker: return pickerKey(tok, text: text)
        case let .confirmCancel(path):
            if tok == "y" || tok == "<CR>" { runCancel(path) }
            mode = .normal
            return true
        case .normal: break
        }
        if showReports {
            if tok == "<Esc>" || tok == "R" || tok == "q" { showReports = false }
            return true
        }
        let held = keymap.held
        let res = keymap.feed(tok, tab: view, ownedOnly: true, panel: panelOpen, inPanel: panelFocused)
        lastCommand = P2LastCommand(id: res?.command, args: res?.args ?? [:], pending: res?.pending ?? "")
        guard let res else {
            if tok == "<Esc>" { return clearTransient() }
            if !held.isEmpty { onReplay?(held + [tok]); return true }
            return false
        }
        if res.command == "pending" { return true }
        let handled = run(res)
        syncPanel()   // an open panel follows the cursor
        return handled
    }

    func clearTransient() -> Bool {
        if selecting {
            selecting = false
            selected = []
            return true
        }
        if !query.isEmpty {
            query = ""
            rebuild()
            return true
        }
        return false
    }

    func argStr(_ r: P2KeyResult, _ k: String) -> String { if case let .str(s)? = r.args[k] { return s }; return "" }
    func argInt(_ r: P2KeyResult, _ k: String) -> Int { if case let .int(n)? = r.args[k] { return n }; return 0 }

    func run(_ r: P2KeyResult) -> Bool {
        switch r.command {
        case "cursor.down": if panelFocused { panelMove(max(1, argInt(r, "n"))) } else { moveCursor(max(1, argInt(r, "n"))) }
        case "cursor.up": if panelFocused { panelMove(-max(1, argInt(r, "n"))) } else { moveCursor(-max(1, argInt(r, "n"))) }
        case "cursor.top": if panelFocused { panelEdge(top: true) } else { cursorTo(top: true) }
        case "cursor.bottom": if panelFocused { panelEdge(top: false) } else { cursorTo(top: false) }
        case "scroll.half": if panelFocused { panelScroller?(.half(argInt(r, "n"))) } else { moveCursor(argInt(r, "n") * 10) }
        case "panel.body": panelInBody = true
        case "panel.fields": panelInBody = false
        case "cursor.left": left()
        case "cursor.right": right()
        case "explorer.filter": beginFilter()
        case "explorer.match.next": moveCursor(1)
        case "explorer.match.prev": moveCursor(-1)
        case "project.tab":
            switch argStr(r, "view") {
            case "list": setView(.list)
            case "board": setView(.board)
            case "tree": setView(.tree)
            default: onFlash?(L("projects2.toast.roadmap_soon"), false, nil)
            }
        case "project.display": cycleView(1)
        case "panel.toggle": togglePanel()
        case "panel.focus": panelOpen ? (panelFocused.toggle()) : togglePanel()
        case "panel.close": closePanel()
        case "panel.dock": setDock(argStr(r, "side") == "left" ? .left : .right)
        case "project.tab.next": cycleView(1)
        case "project.tab.prev": cycleView(-1)
        case "project.lens": lens(argStr(r, "lens"))
        case "project.group": cycleGroup()
        case "board.card.move": cardMove(argStr(r, "dir"))
        case "project.item.open": openRow(split: argStr(r, "split") != "none")
        case "project.item.toggle": toggleDone()
        case "task.status.pick": openPicker(.status)
        case "issue.type": openPicker(.type)
        case "issue.projects": openPicker(.projects)
        case "issue.parent":
            if argStr(r, "action") == "clear" { clearParent() } else { openPicker(.parent) }
        case "issue.cycle": openPicker(.cycle)
        case "issue.release": openPicker(.release)
        case "project.select": toggleSelecting()
        case "project.item.delete": askCancel()
        case "project.item.yank": if let p = cursorPath { onCopyLink?(p) }
        case "project.item.edit": openRow(split: false)
        case "project.item.add":
            if case .bool(true)? = r.args["child"] { beginCapture(child: true) } else { beginCapture(child: false) }
        case "project.reports": showReports.toggle()
        case "project.fold": fold(argStr(r, "op"))
        case "history.undo": Task { await undo() }
        case "history.redo": Task { await redo() }
        case "project.zoom", "project.today", "project.date.shift": break
        default: return false   // the shell owns it
        }
        return true
    }

    // MARK: view state

    public func setView(_ v: P2ViewID) {
        guard v != view else { return }
        view = v
        rebuild()
        if v != .roadmap { displayMemory?.save(v) }
        onStateChange?()
    }

    /// The remembered display for this project (Lista by default).
    public func restoreDisplay() {
        guard let saved = displayMemory?.load(), saved != view else { return }
        view = saved
        rebuild()
    }

    func cycleView(_ d: Int) {
        let order: [P2ViewID] = [.list, .board, .tree]
        let i = order.firstIndex(of: view) ?? 0
        setView(order[(i + d + order.count) % order.count])
    }

    func cycleGroup() {
        group = group.next
        collapsedGroups = []
        view = view == .board ? .list : view
        rebuild()
        onStateChange?()
        onFlash?(L("projects2.toast.group", L("projects2.group." + group.rawValue)), false, nil)
    }

    func lens(_ name: String) {
        switch name {
        case "backlog": query = "status:backlog"
        case "cycle": query = "cycle:current"
        case "mine": query = "assignee:me"
        case "none": query = "project:none status:all"
        case "all": query = "status:all"
        default: query = ""
        }
        cursorPath = nil
        rebuild()
        onStateChange?()
    }

    func left() {
        if view == .board { moveColumn(-1); return }
        if view == .tree, let r = selectedRow {
            if r.hasChildren, !folded.contains(r.path) {
                folded.insert(r.path)
            } else if let p = r.parent, lines.contains(where: { $0.row?.path == p && $0.selectable }) {
                cursorPath = p
            }
            rebuild()
        }
    }

    func right() {
        if view == .board { moveColumn(1); return }
        if view == .tree, let r = selectedRow, folded.contains(r.path) {
            folded.remove(r.path)
            rebuild()
        }
    }

    func fold(_ op: String) {
        guard view == .tree, let r = selectedRow, r.hasChildren else { return }
        switch op {
        case "open": folded.remove(r.path)
        case "close": folded.insert(r.path)
        default: if folded.contains(r.path) { folded.remove(r.path) } else { folded.insert(r.path) }
        }
        rebuild()
    }

    func toggleSelecting() {
        selecting.toggle()
        selected = []
        if selecting, let p = cursorPath { selected.insert(p) }
    }

    // MARK: filter bar

    public func beginFilter() {
        draft = query
        mode = .filter
    }

    public func commitFilter() {
        query = draft
        mode = .normal
        cursorPath = nil
        rebuild()
        onStateChange?()
    }

    public func cancelFilter() {
        mode = .normal
    }

    public func clearFilter() {
        query = ""
        rebuild()
        onStateChange?()
    }

    /// The parsed filter (chips of the bar).
    public var parsedQuery: P2Query { P2Query.parse(query) }

    // MARK: capture

    public func beginCapture(child: Bool) {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        capture = ""
        mode = .capture(child: child)
    }

    public func cancelCapture() { mode = .normal }

    /// The capture line parsed (live preview under the field).
    public var capturePreview: P2Capture { P2Capture.parse(capture, types: registry.types) }

    public func submitCapture() {
        guard case let .capture(child) = mode else { return }
        let c = capturePreview
        let line = capture
        mode = .normal
        capture = ""
        if c.title.isEmpty { return }
        var args: [String: JV] = ["title": .str(c.title)]
        if !c.type.isEmpty { args["type"] = .str(c.type) }
        if !c.priority.isEmpty { args["priority"] = .str(c.priority) }
        if !c.assignee.isEmpty { args["assignee"] = .str(c.assignee) }
        if !c.labels.isEmpty { args["labels"] = .arr(c.labels.map { .str($0) }) }
        if let e = c.est { args["est"] = .num(e) }
        var projects = c.projects
        if projects.isEmpty, !isOverview { projects = [scope] }
        if projects.isEmpty {
            onFlash?(L("projects2.toast.capture_project"), true, nil)
            capture = line
            mode = .capture(child: child)
            return
        }
        args["projects"] = .arr(projects.map { .str($0) })
        if !c.parent.isEmpty { args["parent"] = .str(c.parent) } else if child, let r = selectedRow { args["parent"] = .str(r.key.isEmpty ? r.path : r.key) }
        if let r = selectedRow, c.parent.isEmpty, !child { args["after"] = .str(r.path) }
        let call = ProjectVerbCall(op: "issue.create", args: .obj(pairs: args.sorted { $0.key < $1.key }.map { (GS($0.key), $0.value) }))
        Task { await write([call], L("projects2.toast.created", c.title), select: nil, created: true) }
    }

    // MARK: writes

    func write(_ calls: [ProjectVerbCall], _ text: String, select: String? = nil, created: Bool = false, record: Bool = true) async {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        do {
            let results = try await backend.batch(calls)
            let token = backend.undoToken()
            if record, let token {
                undoStack.append((token, calls))
                redoStack = []
            }
            if created, let r = results.last ?? nil, let p = r["path"]?.s.str { cursorPath = p; flashPath = p }
            if let s = select { cursorPath = s }
            await reload()
            onWrote?()
            onFlash?(text, false, token)
        } catch {
            onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            await reload()
        }
    }

    func call(_ op: String, _ pairs: [(String, JV)]) -> ProjectVerbCall {
        ProjectVerbCall(op: op, args: .obj(pairs: pairs.map { (GS($0.0), $0.1) }))
    }

    func setCalls(_ rows: [P2Row], field: String, value: JV) -> [ProjectVerbCall] {
        rows.map { call("issue.set", [("issue", .str(GS($0.path))), ("field", .str(GS(field))), ("value", value)]) }
    }

    func moveStatusCalls(_ rows: [P2Row], status: String) -> [ProjectVerbCall] {
        rows.map { call("issue.move", [("issue", .str(GS($0.path))), ("status", .str(GS(status)))]) }
    }

    func finishSelection() {
        if selecting {
            selecting = false
            selected = []
        }
    }

    func toggleDone() {
        let rows = targets
        guard !rows.isEmpty else { return }
        let reg = registry
        var calls: [ProjectVerbCall] = []
        for r in rows {
            let to = P2Category.isClosed(r.category) ? reg.first(of: P2Category.todo) : reg.first(of: P2Category.done)
            if let to { calls += moveStatusCalls([r], status: to.id) }
        }
        finishSelection()
        let closing = rows.first.map { !P2Category.isClosed($0.category) } ?? true
        Task { await write(calls, L(closing ? "projects2.toast.done" : "projects2.toast.reopened", rows.count == 1 ? rows[0].key : "\(rows.count)")) }
    }

    func cardMove(_ dir: String) {
        guard let r = selectedRow else { return }
        let reg = registry
        switch dir {
        case "left", "right":
            // change status: the neighbouring column (Quadro) or registry status (Lista)
            let order: [P2Status]
            if view == .board { order = columns.compactMap { c in reg.statuses.first { $0.id == c.id } } } else { order = reg.statuses.filter { $0.category != P2Category.canceled } }
            guard let i = order.firstIndex(where: { $0.id == reg.status(r.status)?.id }) else { return }
            let j = dir == "left" ? i - 1 : i + 1
            guard order.indices.contains(j) else { return }
            let rows = targets
            let calls = moveStatusCalls(rows, status: order[j].id)
            finishSelection()
            Task { await write(calls, L("projects2.toast.moved", order[j].name)) }
        default:
            // reorder one place: before the previous / after the next neighbour of the same group
            let sibs = siblings(of: r)
            guard let i = sibs.firstIndex(where: { $0.path == r.path }) else { return }
            if dir == "up" {
                guard i > 0 else { return }
                let c = call("issue.move", [("issue", .str(GS(r.path))), ("before", .str(GS(sibs[i - 1].path)))])
                Task { await write([c], L("projects2.toast.reordered"), select: r.path) }
            } else {
                guard i + 1 < sibs.count else { return }
                let c = call("issue.move", [("issue", .str(GS(r.path))), ("after", .str(GS(sibs[i + 1].path)))])
                Task { await write([c], L("projects2.toast.reordered"), select: r.path) }
            }
        }
    }

    /// The rows next to `r` in its group (Lista) or column (Quadro).
    func siblings(of r: P2Row) -> [P2Row] {
        if view == .board { return columns.first { $0.rows.contains { $0.path == r.path } }?.rows ?? [] }
        guard let i = lines.firstIndex(where: { $0.row?.path == r.path && $0.selectable }) else { return [] }
        var lo = i, hi = i
        while lo > 0, lines[lo - 1].selectable, lines[lo - 1].depth == lines[i].depth { lo -= 1 }
        while hi + 1 < lines.count, lines[hi + 1].selectable, lines[hi + 1].depth == lines[i].depth { hi += 1 }
        return lines[lo...hi].compactMap(\.row)
    }

    func openRow(split: Bool) {
        guard let p = cursorPath else { return }
        onOpen?(p, split)
    }

    func askCancel() {
        guard canWrite, let r = selectedRow else { return }
        mode = .confirmCancel(r.path)
    }

    func runCancel(_ path: String) {
        guard let to = registry.first(of: P2Category.canceled), let r = row(path) else { return }
        Task { await write(moveStatusCalls([r], status: to.id), L("projects2.toast.canceled", r.key)) }
    }

    public func confirmCancel(_ yes: Bool) {
        if case let .confirmCancel(p) = mode, yes { runCancel(p) }
        mode = .normal
    }

    // MARK: undo / redo

    public func undo() async {
        guard let last = undoStack.popLast() else {
            onFlash?(L("projects2.toast.nothing_to_undo"), true, nil)
            return
        }
        do {
            try await backend.revertWrite(last.token)
            redoStack.append(last.calls)
            await reload()
            onWrote?()
            onFlash?(L("projects2.toast.undone"), false, nil)
        } catch {
            onFlash?(ProjectError.message(error, fallback: L("projects2.error.undo")), true, nil)
            await reload()
        }
    }

    public func redo() async {
        guard let calls = redoStack.popLast() else {
            onFlash?(L("projects2.toast.nothing_to_redo"), true, nil)
            return
        }
        await write(calls, L("projects2.toast.redone"), record: true)
    }

    /// Revert by the toast's token (the "Desfazer" action).
    public func undo(token: String) async {
        do {
            try await backend.revertWrite(token)
            undoStack.removeAll { $0.token == token }
            await reload()
            onWrote?()
            onFlash?(L("projects2.toast.undone"), false, nil)
        } catch {
            onFlash?(ProjectError.message(error, fallback: L("projects2.error.undo")), true, nil)
        }
    }

    // MARK: pickers

    func openPicker(_ kind: P2Picker.Kind) {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        let rows = targets
        guard let first = rows.first, let book else { return }
        var items: [P2PickItem] = []
        var title = ""
        var multi = false
        switch kind {
        case .status:
            title = L("projects2.pick.status")
            items = registry.statuses.map { P2PickItem(id: $0.id, label: $0.name, detail: $0.category, on: registry.status(first.status)?.id == $0.id) }
        case .type:
            title = L("projects2.pick.type")
            items = registry.types.map { P2PickItem(id: $0.id, label: $0.name, detail: "", on: registry.type(first.type)?.id == $0.id) }
        case .projects:
            title = L("projects2.pick.projects")
            multi = true
            items = book.projects.filter { !$0.overview && $0.status != "archived" }.map {
                P2PickItem(id: $0.path, label: $0.title, detail: "", on: first.projects.contains($0.path))
            }
        case .parent:
            title = L("projects2.pick.parent")
            let lvl = first.level
            items = book.allRows.filter { $0.level < lvl && $0.path != first.path }.map {
                P2PickItem(id: $0.path, label: $0.key + " " + $0.title, detail: $0.type, on: first.parent == $0.path)
            }
        case .cycle:
            title = L("projects2.pick.cycle")
            items = [P2PickItem(id: "", label: L("projects2.pick.none"), on: first.cycle == nil)]
                + book.cycles.map { P2PickItem(id: $0.path, label: $0.title, detail: $0.status, on: first.cycle == $0.path) }
        case .release:
            title = L("projects2.pick.release")
            items = [P2PickItem(id: "", label: L("projects2.pick.none"), on: first.release == nil)]
                + book.releases.map { P2PickItem(id: $0.path, label: $0.title, detail: $0.status, on: first.release == $0.path) }
        }
        if items.isEmpty {
            onFlash?(L("projects2.toast.nothing_to_pick"), true, nil)
            return
        }
        var p = P2Picker(kind: kind, title: title, items: items, multi: multi, targets: rows.map(\.path))
        p.cursor = items.firstIndex { $0.on } ?? 0
        picker = p
        mode = .picker
    }

    func pickerKey(_ tok: String, text: String?) -> Bool {
        guard var p = picker else { mode = .normal; return true }
        let n = p.visible.count
        if p.filtering {
            switch tok {
            case "<Esc>": p.filtering = false; p.filter = ""
            case "<CR>": p.filtering = false
            case "<BS>": if !p.filter.isEmpty { p.filter.removeLast() }
            default: if let t = text, t.count == 1, !t.unicodeScalars.contains(where: { $0.value < 32 }) { p.filter += t }
            }
            p.cursor = min(p.cursor, max(0, p.visible.count - 1))
            picker = p
            return true
        }
        switch tok {
        case "j", "<Down>": p.cursor = min(max(0, n - 1), p.cursor + 1)
        case "k", "<Up>": p.cursor = max(0, p.cursor - 1)
        case "g": p.cursor = 0
        case "G": p.cursor = max(0, n - 1)
        case "/": p.filtering = true
        case "<Space>":
            if p.multi, p.visible.indices.contains(p.cursor), let i = p.items.firstIndex(where: { $0.id == p.visible[p.cursor].id }) { p.items[i].on.toggle() }
        case "<CR>":
            picker = p
            commitPicker()
            return true
        case "<Esc>", "q":
            picker = nil
            mode = .normal
            return true
        default: break
        }
        picker = p
        return true
    }

    /// Choose the pick under the cursor (`Enter`, a click).
    public func commitPicker() {
        guard let p = picker else { return }
        picker = nil
        mode = .normal
        let rows = p.targets.compactMap { row($0) }
        guard !rows.isEmpty, p.visible.indices.contains(p.cursor) || p.kind == .projects else { return }
        var calls: [ProjectVerbCall] = []
        var text = ""
        switch p.kind {
        case .status:
            let s = p.visible[p.cursor]
            calls = moveStatusCalls(rows, status: s.id)
            text = L("projects2.toast.moved", s.label)
        case .type:
            let t = p.visible[p.cursor]
            calls = setCalls(rows, field: "type", value: .str(t.id))
            text = L("projects2.toast.type", t.label)
        case .parent:
            let t = p.visible[p.cursor]
            calls = setCalls(rows, field: "parent", value: .str(t.id))
            text = L("projects2.toast.parent", t.label)
        case .cycle:
            let t = p.visible[p.cursor]
            calls = setCalls(rows, field: "cycle", value: t.id.isEmpty ? .null : .str(t.id))
            text = L("projects2.toast.cycle", t.label)
        case .release:
            let t = p.visible[p.cursor]
            calls = setCalls(rows, field: "release", value: t.id.isEmpty ? .null : .str(t.id))
            text = L("projects2.toast.release", t.label)
        case .projects:
            let chosen = Set(p.items.filter(\.on).map(\.id))
            if chosen.isEmpty {
                onFlash?(L("projects2.toast.keep_project"), true, nil)
                return
            }
            for r in rows {
                let have = Set(r.projects)
                let add = chosen.subtracting(have).sorted(), remove = have.subtracting(chosen).sorted()
                if add.isEmpty, remove.isEmpty { continue }
                calls.append(call("issue.set", [("issue", .str(GS(r.path))), ("field", .str("projects")),
                                                ("value", .obj(["add": .arr(add.map { .str($0) }), "remove": .arr(remove.map { .str($0) })]))]))
            }
            text = L("projects2.toast.projects")
        }
        finishSelection()
        if calls.isEmpty { return }
        Task { await write(calls, text) }
    }

    public func cancelPicker() {
        picker = nil
        mode = .normal
    }

    func clearParent() {
        guard canWrite else { return }
        let rows = targets.filter { $0.parent != nil }
        guard !rows.isEmpty else { return }
        finishSelection()
        Task { await write(setCalls(rows, field: "parent", value: .null), L("projects2.toast.parent_cleared")) }
    }

    // MARK: pointer

    public func click(_ path: String) {
        cursorPath = path
        if view == .board, let (c, _) = locate(path) { boardCol = c; remember() }
    }

    public func toggleGroup(_ id: String) {
        if collapsedGroups.contains(id) { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) }
        rebuild()
    }

    /// Opens a folded backlog column, folds an open one (a click on the
    /// strip or on the open column's header, like the web). While a `/`
    /// filter lasts, a backlog column with matches stays open whatever the
    /// toggle says (LUMI-166). A cursor inside the folded column moves to
    /// the first open column with cards.
    public func toggleBacklogColumn() {
        expandedBacklog.toggle()
        rebuild()
    }

    public func flashed() { flashPath = nil }
}

/// A path's file name without `.md`.
enum NoteStem {
    static func of(_ p: String) -> String {
        var s = (p as NSString).lastPathComponent
        if s.hasSuffix(".md") { s.removeLast(3) }
        return s
    }
}
