import Foundation
import Observation

// The projects v2 screen model (SPEC-PROJECTS-V2 §6): Lista, Quadro and
// Árvore over one P2Book, a filter bar, the quick capture line, pickers,
// visual selection and undo. Keys come from P2Keymap (the `projects2`
// context); every write is one op batch through the ProjectBackend (local
// planners on a local book, the executor on a bound one), so one gesture
// is one changeset and one "Desfazer".

public enum P2Group: String, CaseIterable, Sendable {
    // the grouping picker's order (SPEC-NAVEGACAO-PROJETOS §7):
    // categoria · nenhum · projeto · tipo · ciclo · pai
    case status, none, project, type, cycle, parent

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

    /// One issue row (Ciclo's columns draw with the Lista's row).
    public init(row: P2Row) {
        id = row.path
        kind = .row
        self.row = row
    }

    init(id: String, kind: Kind, row: P2Row? = nil, depth: Int = 0, shared: Bool = false, folded: Bool = false) {
        self.id = id
        self.kind = kind
        self.row = row
        self.depth = depth
        self.shared = shared
        self.folded = folded
    }
}

/// A column of the Quadro.
public struct P2Column: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var category: String
    public var rows: [P2Row]
    public var collapsed: Bool
    public var other = false
    /// The stage's tone (registry `tone`, else the category default; §2.3).
    public var tone = "muted"
    /// The status icon token (registry `icon`; "" = the category default).
    public var icon = ""
    /// The step (column of the flow board) this stage sits in.
    public var step = 0
    /// More than one stage shares the step (stacked sections).
    public var stacked = false
    /// Backlog columns start collapsed and fold back from their header
    /// or their strip (web parity, LUMI-166).
    public var collapsible: Bool { category == P2Category.backlog && !other && !stacked }
}

/// A step of the flow board (SPEC-QUADRO-VIVO §3): one column of stacked stages.
public struct P2FlowStep: Identifiable, Equatable, Sendable {
    public var id: String
    /// Indices into `P2ViewModel.columns`, top to bottom.
    public var stages: [Int]

    /// A stage with its column, by value (the view never indexes the live
    /// columns from a ForEach body, which may run after they changed).
    public struct StageRef: Equatable, Sendable {
        public let index: Int
        public let column: P2Column
    }

    /// The step's stages that `columns` still holds, each with its column;
    /// a stage naming a column that is gone (a mid-change render) drops.
    public func resolved(in columns: [P2Column]) -> [StageRef] {
        stages.compactMap { columns.indices.contains($0) ? StageRef(index: $0, column: columns[$0]) : nil }
    }
}

public struct P2PickItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var detail = ""
    public var on = false
}

public struct P2Picker: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case status, type, projects, parent, cycle, release }
    /// The flow-aware move picker (§4.3): `1`–`9` pick at once.
    public var flow = false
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
    /// The flow policy `confirm` (§4.1): "A → B não está no fluxo. Mover? y/n".
    case confirmFlow(path: String, to: String)
    /// The panel body's in-place editor owns the keys (§11, LUMI-245).
    case bodyEdit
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
    /// "Visão geral", the view picker's seventh row: the host opens the
    /// overview (a history push).
    @ObservationIgnored public var onOverview: (() -> Void)?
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
    /// The view (§2): Quadro by default, Lista for the overview, else
    /// what this device remembers for the project.
    public var view: P2ViewID = .board
    public var group: P2Group = .status
    public var query = ""
    /// The filter bar's text while typing (committed on Enter).
    public var draft = ""
    public var capture = ""
    public internal(set) var mode: P2Mode = .normal
    public var picker: P2Picker?
    public private(set) var lines: [P2Line] = []
    public private(set) var columns: [P2Column] = [] {
        // Steps index into columns: emptied columns empty the steps too,
        // so the board never renders a step naming a column that is gone.
        didSet { if columns.isEmpty && !steps.isEmpty { steps = [] } }
    }
    /// The flow board's steps (Quadro), each over `columns` indices.
    public private(set) var steps: [P2FlowStep] = []
    /// A return just happened in flow: the board runs its pulse once (§13).
    public internal(set) var returnPulse: P2ReturnPulse?
    public internal(set) var cursorPath: String?
    public internal(set) var boardCol = 0
    public internal(set) var selected: Set<String> = []
    public private(set) var selecting = false
    public private(set) var folded: Set<String> = []
    public internal(set) var collapsedGroups: Set<String> = []
    public internal(set) var lastCommand = P2LastCommand()
    public private(set) var flashPath: String?
    /// The view picker (`v`, §2) is open; its query and cursor row.
    public internal(set) var viewPicker: P2ViewPicker?
    /// A refused key (§3.1): bumped once per refusal; the zone shakes.
    public internal(set) var refusal = P2Refusal()
    /// The 1.2 s margin notice of a refusal or an edge (nil: none).
    public internal(set) var notice: String?
    @ObservationIgnored var noticeTask: Task<Void, Never>?
    /// The pane's cursor issue while a view shows a fallback (§2.1): the
    /// next view that has it shows it again.
    @ObservationIgnored var sharedCursor: (shown: String?, issue: String)?
    /// Issues by path while the body shows no rows (Ciclo, Roadmap,
    /// Relatórios): the panel keeps the cursor issue, Roadmap's bars find
    /// their issue here.
    @ObservationIgnored var offBody: [String: P2Row] = [:]
    /// The view came from somewhere explicit (history, a key, the
    /// device's memory): the first load does not apply the default.
    @ObservationIgnored var viewChosen = false
    public var canWrite: Bool { backend.canWrite }

    // MARK: Roadmap (SPEC-NAVEGACAO-PROJETOS §2, N4)

    /// The last `roadmap.read` (nil: not read yet).
    public internal(set) var roadmap: P2RoadmapData?
    /// The Roadmap's selectable bars (releases, then dated issues).
    public internal(set) var roadBars: [P2RoadBar] = []
    public internal(set) var roadZoom: RoadmapZoom = .weeks
    /// Bumped by `t`: the view scrolls today into view.
    public internal(set) var roadToday = 0
    /// One-time notices (`v`, §8) remember here that they fired.
    @ObservationIgnored public var onceStore: UserDefaults? = .standard
    /// The last keyed write in flight (Roadmap dates, `s s`); tests await it.
    @ObservationIgnored var lastWrite: Task<Void, Never>?
    /// The grouping picker (`s g`, §7) is open.
    public internal(set) var groupPicker: P2GroupPicker?
    /// Ciclo and Relatórios (N3): the cycles, the viewed one, its report,
    /// the cycle picker and the carry prompt (`P2ViewModel+Cycle`).
    public internal(set) var cyc = P2CycleState()
    /// The cursor's row index in its Ciclo column before the viewed cycle
    /// moved (§6.2: same row index, clamped).
    @ObservationIgnored var cycleRowMemory: Int?

    // MARK: panel (SPEC-NAVEGACAO §4)

    /// The floating issue panel is open.
    public internal(set) var panelOpen = false
    /// The keyboard is in the panel (`Tab` toggles it back to the list).
    public internal(set) var panelFocused = false
    public var panelDock: PanelDock = .right
    /// The pane is narrow and the panel is a bottom sheet (the view sets
    /// it from its width, `PanelLayout.placement`).
    public var panelSheet = false
    /// Where the panel sits for window moves (§3.2 keymap state `dock`).
    public var panelSide: P2DockSide { panelSheet ? .bottom : panelDock == .left ? .left : .right }
    /// The panel fills the window as the note (`Ctrl-w z`, §11 full screen).
    public internal(set) var panelZoomed = false
    /// The body's in-place editor: its draft (nil = not editing).
    public var bodyDraft: String?
    /// The host mounts the note's live editor as the panel body (§11: the
    /// body IS the note). The tasks then live in the editor: the panel's
    /// rows are properties → the body → flow targets → comments.
    public var panelLiveBody = false
    /// The note's live editor has the keyboard (`e` / `i` / `Enter` on the
    /// body row, a click in it); `Esc` in normal mode hands it back.
    public internal(set) var panelEditing = false
    /// Bumped to move the keyboard into the body's editor.
    public internal(set) var panelEditorFocus = 0
    /// What the live body shows (PANELREAD): the note rendered until an
    /// explicit `i` / `e` / `Enter` on the body row / a double-click; `Esc`
    /// in the editor's idle normal mode reads again. Every panel opens,
    /// and every new note shows, in Reading.
    public internal(set) var panelBodyMode: PanelBodyMode = .reading
    /// Where the editor puts its caret (and which vim mode it enters) when
    /// it next takes the keyboard; nil = as it is.
    public internal(set) var panelCaretRequest: PanelCaretRequest?
    /// The caret the panel's editor last had for this note (UTF-16 in the
    /// editable window), kept while the panel stays on the note.
    @ObservationIgnored var panelCaret: Int?
    /// A link clicked in the panel (the host routes it from the issue note).
    @ObservationIgnored public var onLink: ((URL, String) -> Bool)?
    /// The issue the panel shows (it follows the cursor while the board has focus).
    public internal(set) var panelPath: String?
    public internal(set) var panelBody = ""
    /// The highlighted property row inside the panel (`j`/`k`).
    public internal(set) var panelField = 0
    /// The panel issue's frontmatter (typed properties, SPEC-PROPRIEDADES).
    public internal(set) var panelMeta: JV?
    /// The open property editor (`Enter` / `e` / `a` on a property row).
    public internal(set) var propEdit: P2PropEdit?
    /// The open links box (`a` / `e` on a "Vínculos" row, SPEC-PROJECTS §3.4).
    public var linkBox: IssueLinkBox?
    /// Open an issue link in the system browser (the user's explicit act only).
    @ObservationIgnored public var onOpenExternal: ((URL) -> Void)?
    /// Copy text to the clipboard (`y` on a link).
    @ObservationIgnored public var onCopyText: ((String) -> Void)?
    /// The host's suggestion sources (members, tags, schema, values used);
    /// nil = the notes and registry the view model knows.
    @ObservationIgnored public var propSources: (() -> PropSources)?
    /// The keyboard is in the panel's body (j/k/Ctrl-d/Ctrl-u scroll it);
    /// false = on the property rows. `J`/`K` hop, `j` past the last row enters.
    public internal(set) var panelInBody = false
    /// The panel's whole note text (tasks, comments) and what it derives.
    public internal(set) var panelText = ""
    @ObservationIgnored var panelReadingCache: PanelReadingMemo?
    public internal(set) var panelInfo = P2PanelInfo()
    /// The properties grid is open in place of the line (§11.1; the
    /// host restores it per device with `onPropsOpen`).
    public var panelPropsOpen = false
    @ObservationIgnored public var onPropsOpen: ((Bool) -> Void)?
    /// The panel note's conversations (the line, the sheet, the composer).
    public let conversation = NoteConversation()
    /// Where a note's draft and read marker live on this device (nil: not kept).
    @ObservationIgnored public var noteStateKey: ((String) -> NoteStateKey?)?
    /// The device's queue (bound books): a captured issue is on disk before
    /// it is sent and leaves only when the server took it (§6.1).
    public var unsent: UnsentCenter? { didSet { conversation.unsent = unsent } }
    /// Whose queue this book's captures are in.
    @ObservationIgnored public var unsentScope: (account: AccountKey, vault: UUID)?
    /// A captured line as the text to queue (nil: a local book).
    @ObservationIgnored public var queueIssue: ((String, ProjectVerbCall) throws -> UnsentOp?)?
    /// Captured issues of this book the server does not have yet.
    public var unsentIssues: [UnsentOp] {
        guard let s = unsentScope else { return [] }
        return unsent?.items(s.account, vault: s.vault, kind: .issue) ?? []
    }
    /// A line that failed while something else had the keyboard: the next
    /// capture starts with it.
    @ObservationIgnored var heldCapture = ""
    /// A body edit that failed after the panel moved on, by note.
    @ObservationIgnored var heldBody: [String: String] = [:]
    /// Tests: the panel row kind the keymap sees (`state.row`).
    @ObservationIgnored var keyRowOverride: String?
    /// The local comment author (local books; bound books use the session).
    @ObservationIgnored public var commentAuthor = ""
    /// Set by the panel view: scrolls the rendered body.
    @ObservationIgnored public var panelScroller: ((P2PanelScroll) -> Void)?
    /// The panel body's scroll view (an `NSScrollView`), for hint targets.
    @ObservationIgnored public weak var panelScrollView: AnyObject?
    @ObservationIgnored public var onDockChange: ((PanelDock) -> Void)?
    /// The host moves to the neighbour pane (true when it did; §3.2).
    @ObservationIgnored public var onPaneMove: ((PaneDirection) -> Bool)?
    /// `Enter` / `o` / `e` in the panel: open the issue note fullscreen.
    @ObservationIgnored var panelLoad: Task<Void, Never>?
    /// The projects index loaded (the host's kind index learns from it, LUMI-273).
    @ObservationIgnored public var onLoaded: ((P2Book) -> Void)?

    /// Where the Issues display is remembered (per project, per device;
    /// SPEC-NAVEGACAO §2). nil = not remembered (tests).
    @ObservationIgnored public var displayMemory: ProjectDisplayMemory?

    @ObservationIgnored private(set) var undoStack: [(token: String, calls: [ProjectVerbCall])] = []
    @ObservationIgnored private var redoStack: [[ProjectVerbCall]] = []
    @ObservationIgnored private var matchRows: [String] = []

    public init(backend: ProjectBackend, scope: String, loader: @escaping Loader) {
        self.backend = backend
        self.scope = scope
        self.loader = loader
        wireConversation()
    }

    /// The sheet runs its ops on the panel's note and hands the keyboard
    /// back to the conversation line's row on close.
    private func wireConversation() {
        let c = conversation
        c.run = { [weak self] path, op, args in
            guard let self else { return nil }
            return try await self.runCommentOp(path, op, args)
        }
        c.onSent = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.reload()
                if self.panelPath == path { await self.loadPanelText(path) }
                self.onWrote?()
            }
        }
        // "não verificado" (§10.5): the ledger's word, on bound books
        c.onOpen = { [weak self, weak c] in
            c?.verify { path in try? await self?.backend.runNote("comment.list", path: path, args: .obj([:])) }
        }
        // a chord the sheet held and that broke goes to the panel's keys
        c.onReplay = { [weak self] toks in for t in toks { self?.handleKey(t) } }
        c.undo = { [weak self] token in
            guard let self else { return }
            do {
                try await self.backend.revertWrite(token)
                await self.reload()
                if let p = self.panelPath { await self.loadPanelText(p) }
                self.onFlash?(L("projects2.toast.undone"), false, nil)
            } catch {
                self.onFlash?(ProjectError.message(error, fallback: L("projects2.error.undo")), true, nil)
            }
        }
        c.onFlash = { [weak self] text, warn in self?.onFlash?(text, warn, nil) }
        c.onClose = { [weak self] in
            guard let self, let i = self.panelRows.firstIndex(of: .conversation) else { return }
            self.panelFocused = self.panelOpen
            self.panelField = i
        }
    }

    /// A model over an in-memory book (tests, offscreen renders).
    public convenience init(memory: MemoryProjectBackend, scope: String, config: P2Config) {
        self.init(backend: memory, scope: scope) { [weak memory] in
            guard let memory else { throw ProjectError("closed") }
            return P2Book(notes: P2Local.notes(memory.texts, today: memory.today), paths: Array(memory.texts.keys), config: config, today: memory.today,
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

    /// Entities by path, for chips.
    public func projectTitle(_ path: String) -> String { book?.projects.first { $0.path == path }?.title ?? NoteStem.of(path) }
    public func cycleTitle(_ path: String) -> String { book?.cycles.first { $0.path == path }?.title ?? NoteStem.of(path) }
    public func releaseTitle(_ path: String) -> String { book?.releases.first { $0.path == path }?.title ?? NoteStem.of(path) }

    public func status(of r: P2Row) -> P2Status? { registry.status(r.status) }

    /// The issue the body's verbs act on: nil in an "em breve" body, which
    /// shows no issue (its cursor issue only feeds the panel, §2.1).
    public var selectedRow: P2Row? {
        guard !soonBody, let p = cursorPath else { return nil }
        return row(p)
    }

    /// Relatórios has no issue body (§2: its cursor is a chart).
    public var soonBody: Bool { view == .reports }

    /// What Relatórios runs: views, the filter, the cycle keys, the charts
    /// and the ladder; every other verb has no issue to act on.
    static let soonCommands: Set<String> = [
        "project.tab", "project.tab.next", "project.tab.prev", "project.views", "explorer.filter", "mode.escape",
        "panel.close", "panel.zoom", "cycle.prev", "cycle.next", "cycle.active", "cycle.goto",
        "project.chart.prev", "project.chart.next", "project.chart.table",
    ]

    /// A row by path, for the panel: an "em breve" body keeps the cursor
    /// issue here (`offBody`) so an open panel still shows it.
    public func row(_ path: String) -> P2Row? {
        for l in lines where l.row?.path == path { return l.row }
        for c in columns { if let r = c.rows.first(where: { $0.path == path }) { return r } }
        return offBody[path]
    }

    /// Rows the next hand applies to: the selection, else the cursor's row.
    var targets: [P2Row] {
        if selecting, !selected.isEmpty { return orderedRows.filter { selected.contains($0.path) } }
        return selectedRow.map { [$0] } ?? []
    }

    var orderedRows: [P2Row] {
        view == .board || view == .cycle ? columns.flatMap(\.rows) : lines.compactMap { $0.kind == .row ? $0.row : nil }
    }

    // MARK: loading

    public func reload(keepCursor: Bool = true) async {
        loading = book == nil
        do {
            let first = book == nil
            book = try await loader()
            loadError = nil
            if let book { onLoaded?(book) }
            // the overview opens in Lista when nothing was chosen (§2)
            if first, !viewChosen, isOverview { view = P2ViewID.defaultView(overview: true) }
        } catch {
            loadError = ProjectError.message(error, fallback: L("projects2.error.load"))
        }
        loading = false
        rebuild()
        if view == .roadmap { await loadRoadmap() }
        if view == .cycle || view == .reports { await loadCycles() }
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
        offBody = [:]
        switch view {
        case .list:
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
        case .roadmap:
            // the bars (N4): releases and dated issues; the pane's filter
            // narrows the issues (§7), the panel finds every issue
            lines = []
            columns = []
            for r in book.list(query: "status:all", project: scope) { offBody[r.path] = r }
            let keep = Set(book.list(query: query, project: scope).map(\.path))
            roadBars = roadmap.map { P2Roadmap.bars($0, keep: keep) } ?? []
            matchRows = roadBars.map(\.path)
            settleCursor()
            return
        case .cycle:
            // §6: Backlog │ the viewed cycle (N3)
            lines = []
            steps = []          // the Quadro's steps never outlive its columns
            columns = buildCycleColumns(book)
            for r in book.list(query: "status:all", project: scope) { offBody[r.path] = r }
            matchRows = columns.flatMap(\.rows).map(\.path)
            settleCycleCursor()
            return
        case .reports:
            // charts, no issue cursor; the cursor issue stays for the next view
            lines = []
            columns = []
            for r in book.list(query: "status:all", project: scope) { offBody[r.path] = r }
            matchRows = []
            return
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
        case .parent:
            for r in rows {
                if let p = r.parent { put(p, NoteStem.of(p), r) } else { put("~none", L("projects2.group.no_parent"), r) }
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
        // One column per step, stacked stages inside (SPEC-QUADRO-VIVO §2.1,
        // §3); a registry without `step` is today's one column per status.
        let flow = QVFlow.columns(reg.statuses)
        var cols: [P2Column] = []
        var stepList: [P2FlowStep] = []
        for (si, ids) in flow.enumerated() {
            var idx: [Int] = []
            for id in ids {
                guard let st = reg.statuses.first(where: { $0.id == id }) else { continue }
                var c = P2Column(id: st.id, label: st.name, category: st.category, rows: [], collapsed: false)
                c.tone = Self.stageTone(st)
                c.icon = st.icon
                c.step = si
                c.stacked = ids.count > 1
                c.collapsed = c.collapsible && !expandedBacklog
                idx.append(cols.count)
                cols.append(c)
            }
            if !idx.isEmpty { stepList.append(P2FlowStep(id: cols[idx[0]].id, stages: idx)) }
        }
        var other = P2Column(id: "~other", label: L("projects2.group.other"), category: P2Category.todo, rows: [], collapsed: false, other: true)
        for r in rows {
            let s = reg.status(r.status)
            if s?.category == P2Category.canceled { continue }
            if let s, let i = cols.firstIndex(where: { $0.id == s.id }) { cols[i].rows.append(r) } else { other.rows.append(r) }
        }
        if !other.rows.isEmpty {
            other.step = stepList.count
            stepList.append(P2FlowStep(id: other.id, stages: [cols.count]))
            cols.append(other)
        }
        // A `/` filter must find backlog issues too: a collapsed column
        // with matches opens while the filter lasts (LUMI-166).
        if !query.isEmpty {
            for i in cols.indices where cols[i].collapsed && !cols[i].rows.isEmpty { cols[i].collapsed = false }
        }
        steps = stepList
        return cols
    }

    /// A stage's tone: the registry's stored tone (never hex), else the
    /// category default (§2.3).
    public static func stageTone(_ s: P2Status) -> String {
        let t = s.tone.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty, !t.hasPrefix("#"), KindStyle.validTone(t) { return t }
        switch s.category {
        case P2Category.active: return "accent"
        case P2Category.done: return "success"
        default: return "muted"
        }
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
        if view == .board, let p = cursorPath, let (c, _) = locate(p), let st = stepIndex(ofColumn: c) { columnMemory[steps[st].id] = p }
    }

    /// The step holding column `c`.
    public func stepIndex(ofColumn c: Int) -> Int? { steps.firstIndex { $0.stages.contains(c) } }

    /// The stops of a step for j/k (§12): its cards top to bottom through
    /// the stacked stages; an empty stage is one stop (no card).
    func stops(step st: Int) -> [(col: Int, path: String?)] {
        guard steps.indices.contains(st) else { return [] }
        var out: [(Int, String?)] = []
        for c in steps[st].stages where columns.indices.contains(c) && !columns[c].collapsed {
            if columns[c].rows.isEmpty { out.append((c, nil)) } else { out += columns[c].rows.map { (c, $0.path) } }
        }
        return out
    }

    @ObservationIgnored var expandedBacklog = false

    /// Keep the cursor on its issue, else the first selectable one.
    func settleCursor() {
        if view == .cycle {
            settleCycleCursor()
            return
        }
        if view == .board {
            if boardCol >= columns.count { boardCol = max(0, columns.count - 1) }
            // A card in a column that just folded is hidden: move on.
            if cursorPath == nil, columns.indices.contains(boardCol), columns[boardCol].rows.isEmpty, !columns[boardCol].collapsed,
               columns[boardCol].stacked { return }   // resting on an empty stacked stage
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
        if view == .roadmap {
            settleRoadCursor()
            return
        }
        if view == .list, let p = cursorPath, p.hasPrefix(Self.headerPrefix), lines.contains(where: { $0.id == p }) { return }
        let c = view.cursor(shared: cursorPath ?? "", visible: lines.filter(\.selectable).compactMap { $0.row?.path })
        cursorPath = c.isEmpty ? nil : c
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
        if view == .roadmap {
            roadMove(n)
            return
        }
        if view == .cycle {
            cycleMove(n)
            return
        }
        if view == .list, listMove(n) { return }
        if view == .board {
            guard let st = stepIndex(ofColumn: boardCol) else { return }
            let all = stops(step: st)
            guard !all.isEmpty else { return }
            let i = all.firstIndex { cursorPath != nil ? $0.path == cursorPath : $0.col == boardCol } ?? 0
            let j = min(max(0, i + n), all.count - 1)
            boardCol = all[j].col
            cursorPath = all[j].path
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
        if view == .cycle {
            cycleEdge(top: top)
            return
        }
        if view == .roadmap {
            cursorPath = (top ? roadBars.first : roadBars.last)?.path ?? cursorPath
            return
        }
        if view == .list, let s = (top ? listStops.first : listStops.last) {
            cursorPath = s
            return
        }
        if view == .board {
            guard let st = stepIndex(ofColumn: boardCol) else { return }
            let all = stops(step: st)
            guard let s = top ? all.first : all.last else { return }
            boardCol = s.col
            cursorPath = s.path
            remember()
            return
        }
        let rows = selectableRows()
        cursorPath = (top ? rows.first : rows.last)?.path ?? cursorPath
    }

    /// False when the cursor is already at that end (an edge).
    @discardableResult
    func moveColumn(_ d: Int) -> Bool {
        guard view == .board, !steps.isEmpty else { return false }
        let from = stepIndex(ofColumn: boardCol) ?? 0
        remember()
        var st = from
        for _ in 0..<steps.count {
            st = min(max(0, st + d), steps.count - 1)
            if st == from { break }
            if steps[st].stages.contains(where: { columns[$0].collapsed }) {
                // the backlog column opens on arrival
                expandedBacklog = true
                rebuild()
            }
            if steps[st].stages.contains(where: { !columns[$0].rows.isEmpty }) { break }
            if st == 0 || st == steps.count - 1 { break }
        }
        guard st != from || d == 0 else { return false }
        // per-step memory by card id, else the first stage with a card, its
        // first card, else the step's first stage (an empty stop) (§12)
        let all = stops(step: st)
        if let m = columnMemory[steps[st].id], let hit = all.first(where: { $0.path == m }) {
            boardCol = hit.col; cursorPath = hit.path
        } else if let hit = all.first(where: { $0.path != nil }) ?? all.first {
            boardCol = hit.col; cursorPath = hit.path
        }
        remember()
        return true
    }

    // MARK: keys

    /// Resolve one key token through the full `projects2` table (the
    /// keymap vectors run this) and remember it as the last command.
    @discardableResult
    public func resolve(_ tok: String) -> P2KeyResult? {
        let r = keymap.feed(tok, tab: view, panel: panelOpen, inPanel: panelFocused, row: panelRowKind, composer: conversation.composing,
                            selection: selecting, dock: panelSide, zoom: panelZoomed)
        lastCommand = P2LastCommand(id: r?.command, args: r?.args ?? [:], pending: r?.pending ?? "")
        return r
    }

    public func resetKeys() { keymap.reset() }

    public var pendingChord: String { keymap.pending.isEmpty ? keymap.typedCount : keymap.pending }

    /// A key from the host. True = consumed here (the shell must not see
    /// it). Shell commands (palette, panes, `Space …`, books) are never
    /// consumed: they return false, and a shell chord the view held
    /// (`g b`) is handed back whole.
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
        case let .confirmFlow(path, to):
            mode = .normal
            if tok == "y" || tok == "<CR>" { confirmFlowMove(path, to) }
            return true
        case .bodyEdit:
            if tok == "<D-CR>" { saveBodyEdit(); return true }
            if tok == "<Esc>" { cancelBodyEdit(); return true }
            return false
        case .normal: break
        }
        // the view picker is an overlay: it owns the keys while open (§2)
        if viewPicker != nil { return viewPickerKey(tok, text: text) }
        // the cycle picker and the carry prompt too (§6.4, §6.2.1)
        if cyc.carry != nil { return carryKey(tok) }
        if cyc.picker != nil { return cyclePickerKey(tok, text: text) }
        if groupPicker != nil { return groupPickerKey(tok, text: text) }
        // the conversation sheet has the keyboard (context `comments`, §10.5)
        if panelOpen, panelFocused, conversation.isOpen { return conversation.handle(tok) }
        // Prefixes belong to the shell (§3.1): a view never owns `Space`.
        if tok == "<Space>" {
            keymap.reset()
            return false
        }
        // the editor shows but let go of the keyboard (a click elsewhere):
        // `Esc` reads again before it closes anything (PANELREAD)
        if tok == "<Esc>", panelOpen, panelFocused, panelBodyMode == .editing, !panelEditing, keymap.pending.isEmpty {
            readPanelBody()
            return true
        }
        let res = keymap.feed(tok, tab: view, ownedOnly: true, panel: panelOpen, inPanel: panelFocused, row: panelRowKind,
                              selection: selecting)
        lastCommand = P2LastCommand(id: res?.command, args: res?.args ?? [:], pending: res?.pending ?? "")
        guard let res else { return false }
        switch res.command {
        case "pending", "noop":
            return true
        case "shell":
            onReplay?(keymap.shellChord)
            return true
        case "refuse":
            if panelOpen, panelFocused { refuse(L("projects2.notice.board_key")) } else { refuse(L("projects2.notice.no_issue")) }
            return true
        default:
            break
        }
        // an "em breve" body (§2): Tab has no issue, the other verbs nothing
        // to act on — consumed, never run against an issue off screen
        if soonBody, !(panelOpen && panelFocused), !Self.soonCommands.contains(res.command) {
            if res.command == "panel.focus" || res.command == "panel.toggle" {
                if panelOpen, res.command == "panel.focus" {
                    panelFocused = true
                } else {
                    refuse(view == .reports ? L("projects2.notice.no_issue") : L("projects2.soon", L("projects2.view." + view.rawValue)))
                }
            }
            return true
        }
        if res.command == "cursor.left" || res.command == "cursor.right", argInt(res, "n") > 1, view == .board {
            moveColumn((res.command == "cursor.left" ? -1 : 1) * argInt(res, "n"))
            syncPanel()
            return true
        }
        // `R` is transitional: it still works, with its notice (§8)
        if tok == "R", res.command == "project.tab" { say(L("projects2.notice.r_reports")) }
        // Roadmap: a release bar has no issue for the panel (§4)
        if view == .roadmap, !(panelOpen && panelFocused), ["panel.toggle", "panel.focus"].contains(res.command), !panelOpen,
           selectedRow == nil {
            refuse(L("projects2.notice.no_issue"))
            return true
        }
        let handled = run(res)
        syncPanel()   // an open panel follows the cursor
        return handled
    }

    /// `Space` + `q` from the shell's palette (a fresh query): runs the
    /// view's own leader chord (the panel's `Space v p`, `Space t c`).
    /// False when the chord is not the view's: the palette goes on.
    @discardableResult
    public func leader(_ q: String) -> Bool {
        guard mode == .normal, viewPicker == nil, q.count >= 2 else { return false }
        let km = P2Keymap()
        let toks = ["<Space>"] + q.map(String.init)
        var res: P2KeyResult?
        for (i, t) in toks.enumerated() {
            res = km.feed(t, tab: view, ownedOnly: true, panel: panelOpen, inPanel: panelFocused, row: panelRowKind, selection: selecting)
            // every key but the last must keep the chord open
            if i < toks.count - 1, res?.command != "pending" { return false }
        }
        guard let res, !["pending", "noop", "shell", "refuse"].contains(res.command) else { return false }
        let handled = run(res)
        syncPanel()
        return handled
    }

    /// Refuse a key in the focused zone (§3.1): one damped shake of the
    /// zone and, when there is one, a 1.2 s margin notice.
    func refuse(_ text: String? = nil) {
        if panelOpen, panelFocused { refusal.panel &+= 1 } else { refusal.body &+= 1 }
        if let text { say(text) }
    }

    /// The margin notice, 1.2 s.
    func say(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func argStr(_ r: P2KeyResult, _ k: String) -> String { if case let .str(s)? = r.args[k] { return s }; return "" }
    func argInt(_ r: P2KeyResult, _ k: String) -> Int { if case let .int(n)? = r.args[k] { return n }; return 0 }

    func run(_ r: P2KeyResult) -> Bool {
        switch r.command {
        case "cursor.down": if panelFocused { panelMove(max(1, argInt(r, "n"))) } else { moveCursor(max(1, argInt(r, "n"))) }
        case "cursor.up": if panelFocused { panelMove(-max(1, argInt(r, "n"))) } else { moveCursor(-max(1, argInt(r, "n"))) }
        case "cursor.top": if panelFocused { panelEdge(top: true) } else { cursorTo(top: true) }
        case "cursor.bottom": if panelFocused { panelEdge(top: false) } else { cursorTo(top: false) }
        case "scroll.half": if panelFocused { panelMove(argInt(r, "n") * 5) } else { moveCursor(argInt(r, "n") * 10) }
        case "panel.body": panelJump(body: true)
        case "panel.fields": panelJump(body: false)
        // `Space v p`: open / close the properties grid (§11.1)
        case "issue.props.toggle": togglePanelGrid()
        case "comment.sheet.toggle": commentSheet()
        case "panel.flow.go": panelFlowGo()
        case "cursor.left": left()
        case "cursor.right": right()
        case "explorer.filter": beginFilter()
        case "explorer.match.next": moveCursor(1)
        case "explorer.match.prev": moveCursor(-1)
        case "project.tab": if let v = P2ViewID(rawValue: argStr(r, "view")) { setView(v) }
        case "project.views":
            openViewPicker()
            // the one-release notice, once per device (§8)
            sayOnce("pnav.v", L("projects2.notice.v_views"))
        case "mode.escape": if selecting { toggleSelecting() }
        // Ciclo (N3, §6.2): outside Ciclo the jumps open it on the cycle
        case "cycle.prev": let n = max(1, argInt(r, "n")); withCycles { $0.cycleStep(-n) }
        case "cycle.next": let n = max(1, argInt(r, "n")); withCycles { $0.cycleStep(n) }
        case "cycle.active": withCycles { $0.cycleActive() }
        case "cycle.goto":
            let n = argInt(r, "n"), name = argStr(r, "name")
            withCycles { name.isEmpty ? $0.cycleGoto(n) : $0.cycleGoto(name: name) }
        case "cycle.pick":
            if case let .int(n)? = r.args["n"] { cycleGoto(n) } else { openCyclePicker() }
        case "cycle.new": cycleNew()
        case "cycle.start": cycleStart()
        case "cycle.close": cycleCloseAsk()
        case "cycle.plan": cyclePlan(argStr(r, "dir"))
        case "project.chart.prev": chartStep(-1)
        case "project.chart.next": chartStep(1)
        case "project.chart.table": cyc.table.toggle()
        case "panel.toggle": togglePanel()
        case "panel.focus": panelOpen ? (panelFocused.toggle()) : togglePanel()
        case "panel.close": if panelZoomed { setPanelZoom(false) } else { closePanel() }
        case "panel.zoom": setPanelZoom(!panelZoomed)
        case "panel.dock": setDock(argStr(r, "side") == "left" ? .left : .right)
        case "project.tab.next": setView(view.step(by: 1))
        case "project.tab.prev": setView(view.step(by: -1))
        case "project.lens": lens(argStr(r, "lens"))
        case "project.group": openGroupPicker()
        case "project.filter.save": saveFilter()
        case "board.card.move": cardMove(argStr(r, "dir"))
        case "project.item.open": openRow(split: argStr(r, "split") != "none")
        case "project.item.toggle": toggleDone()
        case "card.advance": cardAdvance()
        case "task.cancel": if panelFocused, panelRowKind == "task" { panelTaskCancel() } else { cardCancelTask() }
        case "task.cycle": panelTaskCycle()
        case "task.recurrence.edit": onFlash?(L("projects2.flow.recurrence_soon"), false, nil)
        case "comment.new": commentNew()
        // on the conversation line every comment key opens the sheet
        case "comment.reply", "comment.resolve.toggle", "comment.expand": commentSheet()
        case "task.status.pick": openFlowPicker()
        case "issue.type": openPicker(.type)
        case "issue.projects": openPicker(.projects)
        case "issue.parent":
            if argStr(r, "action") == "clear" { clearParent() } else { openPicker(.parent) }
        case "issue.cycle": openPicker(.cycle)
        case "issue.release": openPicker(.release)
        case "project.select": toggleSelecting()
        case "project.item.delete": askCancel()
        case "project.item.yank": if let p = cursorPath { onCopyLink?(p) }
        case "project.item.edit":
            // the body row refuses with the read-only notice (PANELREAD)
            if panelOpen, panelFocused, canWrite || panelRowKind == "body" {
                beginBodyEdit(entry: PanelEntryMode(rawValue: argStr(r, "mode")) ?? .normal)
            } else {
                openRow(split: false)
            }
        case "project.item.add":
            if case .bool(true)? = r.args["child"] { beginCapture(child: true) } else { beginCapture(child: false) }
        case "project.fold": fold(argStr(r, "op"))
        case "history.undo": Task { await undo() }
        case "history.redo": Task { await redo() }
        case "prop.edit": if panelCurrentRow == .props { setPanelGrid(true) } else { beginPropEdit() }
        case "prop.add": beginPropAdd()
        case "prop.remove": removePanelProp()
        case "link.item.open": openPanelLink()
        case "link.item.copy": copyPanelLink()
        case "link.item.retitle": beginLinkRetitle()
        case "link.item.remove": removePanelLink()
        case "link.item.add": beginLinkAdd()
        case "project.zoom": roadZoomTo(argStr(r, "dir"))
        case "project.today": roadTodayJump()
        case "project.date.shift": roadShift(edge: argStr(r, "edge"), n: argInt(r, "n"))
        default: return false   // the shell owns it
        }
        return true
    }

    // MARK: view state

    public func setView(_ v: P2ViewID) {
        viewChosen = true
        guard v != view else { return }
        // the pane's cursor issue survives the switch (§2.1): a view that
        // does not show it shows a fallback, the next one shows it again
        let shared = sharedCursor.flatMap { $0.shown == cursorPath ? $0.issue : nil } ?? cursorPath
        view = v
        cursorPath = shared
        rebuild()
        sharedCursor = shared.flatMap { $0 == cursorPath ? nil : (cursorPath, $0) }
        displayMemory?.save(v)
        onStateChange?()
        refreshRoadmapIfShown()
        refreshCyclesIfShown()
    }

    /// The remembered view for this project (none: Quadro, the overview Lista).
    public func restoreDisplay() {
        guard let saved = displayMemory?.load() else { return }
        viewChosen = true
        guard saved != view else { return }
        view = saved
        rebuild()
        refreshRoadmapIfShown()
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
        if view == .cycle {
            cycleColumnMove(-1)
            return
        }
        if view == .board {
            if !moveColumn(-1) { refuse(L("projects2.edge.first_column")) }
            return
        }
        // Lista: `h` folds the group (§7); with nothing to fold it refuses
        if view == .list {
            listFold("close")
            return
        }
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
        if view == .cycle {
            cycleColumnMove(1)
            return
        }
        if view == .board {
            if !moveColumn(1) { refuse(L("projects2.edge.last_column")) }
            return
        }
        if view == .tree, let r = selectedRow, folded.contains(r.path) {
            folded.remove(r.path)
            rebuild()
        }
    }

    func fold(_ op: String) {
        if view == .list {
            listFold(op)
            return
        }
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
        capture = heldCapture
        heldCapture = ""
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
        let done = L("projects2.toast.created", c.title)
        if let queueIssue, let unsent {
            do {
                if let q = try queueIssue(line, call) {
                    try unsent.add(q)
                    lastWrite = Task { await captured(q, await unsent.submit(q), done) }
                    return
                }
            } catch {
                onFlash?(ProjectError.message(error, fallback: L("sync.unsent.not_kept")), true, nil)
                giveBack(line, child: child)
                return
            }
        }
        lastWrite = Task { if await !write([call], done, select: nil, created: true) { giveBack(line, child: child) } }
    }

    /// A text typed here that nobody saved: a captured line (no path) or
    /// a note's body.
    public struct Held: Equatable, Sendable {
        public var path: String?
        public var text: String
        public init(path: String? = nil, text: String) { (self.path, self.text) = (path, text) }
    }

    /// What closing this view would lose.
    public var held: [Held] {
        func text(_ s: String) -> Bool { !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var out: [Held] = []
        if case .capture = mode, text(capture) { out.append(Held(text: capture)) }
        if text(heldCapture) { out.append(Held(text: heldCapture)) }
        if let d = bodyDraft, let p = panelPath, d != panelEditableBody, text(d) { out.append(Held(path: p, text: d)) }
        out += heldBody.sorted { $0.key < $1.key }.filter { text($0.value) }.map { Held(path: $0.key, text: $0.value) }
        return out
    }

    /// They could not be written anywhere: the view must stay open.
    @ObservationIgnored public var heldStuck = false

    /// This one is kept elsewhere now, or goes with the access.
    public func drop(_ h: Held) {
        if let p = h.path {
            if panelPath == p, bodyDraft == h.text { cancelBodyEdit() } else if heldBody[p] == h.text { heldBody[p] = nil }
        } else if case .capture = mode, capture == h.text {
            mode = .normal
            capture = ""
        } else if heldCapture == h.text {
            heldCapture = ""
        }
    }

    public func dropHeld() {
        if case .capture = mode { mode = .normal }
        capture = ""
        heldCapture = ""
        heldBody = [:]
        heldStuck = false
        cancelBodyEdit()
    }

    /// The write failed: the line is back in the field it was typed in, or
    /// in the next one when something else has the keyboard.
    private func giveBack(_ line: String, child: Bool) {
        guard mode == .normal else { heldCapture = line; return }
        capture = line
        mode = .capture(child: child)
    }

    private func captured(_ q: UnsentOp, _ how: UnsentCenter.Outcome, _ done: String) async {
        switch how {
        case let .sent(result, changeset):
            if let changeset { undoStack.append((changeset, [q.verbCall])); redoStack = [] }
            if let p = result?["path"]?.s.str { cursorPath = p; flashPath = p }
            await reload()
            onWrote?()
            onFlash?(done, false, changeset)
        case .waiting: onFlash?(L("projects2.unsent.waiting"), true, nil)
        case let .notWritten(why): onFlash?(why, true, nil)
        case let .refused(why): onFlash?(L("projects2.unsent.refused", why), true, nil)
        case .gone: break
        }
    }

    // MARK: writes

    /// False: refused or failed (the message was shown).
    @discardableResult
    func write(_ calls: [ProjectVerbCall], _ text: String, select: String? = nil, created: Bool = false, record: Bool = true) async -> Bool {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return false }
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
            return true
        } catch {
            onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            await reload()
            return false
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
        if rows.count == 1, let r = rows.first,
           let to = P2Category.isClosed(r.category) ? reg.first(of: P2Category.todo) : reg.first(of: P2Category.done) {
            // a status change a gesture makes obeys the flow policy (§4.1)
            flowStatusChange(r, to: to.id)
            return
        }
        var calls: [ProjectVerbCall] = []
        for r in rows {
            let to = P2Category.isClosed(r.category) ? reg.first(of: P2Category.todo) : reg.first(of: P2Category.done)
            if let to { calls += moveStatusCalls([r], status: to.id) }
        }
        finishSelection()
        let closing = rows.first.map { !P2Category.isClosed($0.category) } ?? true
        Task { await write(calls, L(closing ? "projects2.toast.done" : "projects2.toast.reopened", rows.count == 1 ? rows[0].key : "\(rows.count)")) }
    }

    /// The rows next to `r` in its group (Lista) or column (Quadro).
    func siblings(of r: P2Row) -> [P2Row] {
        if view == .board || view == .cycle { return columns.first { $0.rows.contains { $0.path == r.path } }?.rows ?? [] }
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
        if p.flow, tok.count == 1, let d = Int(tok), (1...9).contains(d) {
            guard d <= n else { return true }
            p.cursor = d - 1
            picker = p
            commitPicker()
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
            if p.flow, rows.count == 1 {
                finishSelection()
                flowStatusChange(rows[0], to: s.id)
                return
            }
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

    /// A click in the body moves the keyboard to the body (§3.1).
    public func click(_ path: String) {
        panelFocused = false
        cursorPath = path
        if view == .board, let (c, _) = locate(path) { boardCol = c; remember() }
        if view == .cycle, let (c, _) = locate(path) { boardCol = c }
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
