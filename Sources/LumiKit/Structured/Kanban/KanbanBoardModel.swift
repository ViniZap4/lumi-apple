import Foundation
import CoreGraphics
import Observation

/// View model of the kanban Board view (SPEC-PARTE2 §5) — the logic of
/// web-client `components/kanban/KanbanBoard.svelte`, UI-free.
///
/// The board is DERIVED from the text on every change (local or remote);
/// nothing is cached in a separate model. Every operation re-parses the
/// CURRENT text, finds its target by card key / sticky anchor, and
/// applies the planner's minimal ranged edits in one transaction. Focus
/// follows the focused card's key, so a remote edit elsewhere never moves
/// the cursor.
@MainActor
@Observable
public final class KanbanBoardModel {
    public struct CardVM: Identifiable, Equatable, Sendable {
        public let id: String
        public let card: KanbanCard
        /// Display metadata (title without tokens, chips, body).
        public let meta: KanbanCardMeta
        /// A project board's card: the issue note it links (its chips
        /// come from the note's frontmatter).
        public let issue: PMIssue?

        public init(id: String, card: KanbanCard, meta: KanbanCardMeta? = nil, issue: PMIssue? = nil) {
            self.id = id
            self.card = card
            self.issue = issue
            self.meta = meta ?? KanbanCardMeta.parse(ProjectBoardIssues.displayText(card.text, issue: issue))
        }
    }

    public struct LaneVM: Identifiable, Equatable, Sendable {
        public let id: String
        public let lane: KanbanLane
        public let cards: [CardVM]
        public let total: Int
        /// WIP limit (`lumi-wip`), nil when none.
        public let wip: Int?
    }

    public enum Editing: Equatable {
        case card(key: String, anchor: Int?)
        case new(lane: Int, laneStart: Int?, index: Int)
        case lane(lane: Int, laneStart: Int?)
        case newLane

        public static func == (l: Editing, r: Editing) -> Bool {
            switch (l, r) {
            case let (.card(a, _), .card(b, _)): return a == b
            case let (.new(a, _, i), .new(b, _, j)): return a == b && i == j
            case let (.lane(a, _), .lane(b, _)): return a == b
            case (.newLane, .newLane): return true
            default: return false
            }
        }
    }

    public struct Drag: Equatable, Sendable {
        public enum Kind: Sendable { case card, lane }
        public var kind: Kind
        public var key: String
        public var fromLane: Int
        public var fromIndex: Int
        /// Size of the dragged card / lane (for the ghost and placeholder).
        public var size: CGSize
        /// Pointer offset inside the dragged item.
        public var grab: CGPoint
        /// Pointer location (board coordinate space).
        public var location: CGPoint
        public var toLane: Int
        public var toIndex: Int

        public init(kind: Kind, key: String, fromLane: Int, fromIndex: Int, size: CGSize, grab: CGPoint, location: CGPoint) {
            self.kind = kind; self.key = key; self.fromLane = fromLane; self.fromIndex = fromIndex
            self.size = size; self.grab = grab; self.location = location
            self.toLane = kind == .lane ? fromLane : fromLane
            self.toIndex = fromIndex
        }
    }

    /// One slot of a lane as rendered (cards, plus the drop placeholder
    /// while dragging).
    public enum Slot: Identifiable, Equatable {
        case card(CardVM)
        case placeholder(height: Double)
        public var id: String {
            switch self {
            case let .card(c): return c.id
            case .placeholder: return "\u{0}placeholder"
            }
        }
    }

    public private(set) var doc: any LiveText
    public private(set) var text: String
    public private(set) var board: KanbanBoard
    public private(set) var lanes: [LaneVM] = []
    public var filter: String = "" { didSet { if filter != oldValue { rebuild() } } }
    public var filterOpen = false
    public private(set) var cursor = KanbanCursor(lane: 0, card: 0)
    public private(set) var focusKey: String?
    public private(set) var editing: Editing?
    /// The inline editor's text.
    public var draft: String = ""
    public private(set) var confirmKey: String?
    public private(set) var notice: String?
    public private(set) var pending: String?
    /// The drag's drop target. Changes only when the target slot
    /// changes: the per-frame pointer lives in `pointer`, so a drag frame
    /// re-renders the ghost alone, never the board (#21).
    public private(set) var drag: Drag?
    /// The live pointer of a drag (ghost position + lean), observed by the
    /// ghost view only.
    @ObservationIgnored public let pointer = KanbanDragPointer()
    /// The card whose detail panel is open (by key).
    public internal(set) var detailKey: String?
    /// The keyboard is in the card panel (`Tab` toggles it, SPEC-NAVEGACAO §4.1).
    public internal(set) var detailFocused = false
    /// The panel row under the cursor (`j`/`k`, SPEC-QUADRO-VIVO §11).
    public internal(set) var detailRow = 0
    /// Bumped by `e` / `i`: the panel's description enters its editor.
    public internal(set) var detailEditRequest = 0
    /// The panel's inline asks: "Promover a nota" preview, the note
    /// picker ("Vincular nota") and the new-note title ("Nova nota de apoio").
    public var detailAsk: CardPanelAsk?
    /// The card panel's empty properties are shown (`z a`, "+N").
    public internal(set) var detailPropsExpanded = false
    /// The card's description editor has the keyboard (§11: the body is
    /// the live editor; `Esc` in normal mode hands it back).
    public var detailEditing = false
    /// What the description shows (PANELREAD): rendered until `e` / `i` /
    /// `Enter` on the body row / a double-click; `Esc` reads again.
    public internal(set) var detailBodyMode: PanelBodyMode = .reading
    /// Where the description's editor puts its caret (and the vim mode it
    /// enters) when it next takes the keyboard; nil = as it is.
    public internal(set) var detailCaretRequest: PanelCaretRequest?
    /// The description editor's last caret (the open card, this session).
    @ObservationIgnored var detailCaret: Int?
    /// The panel can mount a link-only card's note editor (set by the view).
    public var detailLinkedLive = false
    /// The landing caret in that note's editor (set by the view).
    @ObservationIgnored public var detailLinkedLanding: Int?
    /// A half-typed panel chord (`z` of `z a`).
    @ObservationIgnored var detailChord: String?
    /// The book's notes (the supporting-notes picker; never read here).
    public var notes: [CanvasNoteRef] = []
    /// Open a note (path, in a split).
    @ObservationIgnored public var onOpenNote: ((String, Bool) -> Void)?
    /// Lane index whose delete confirmation is showing.
    public private(set) var confirmLane: Int?
    /// WIP limits from the note's frontmatter (local files carry it in
    /// the text; hosts of server notes may set it).
    public var wipLimits: [String: Int]? { didSet { if wipLimits != oldValue { rebuild() } } }
    /// The note's frontmatter when it lives outside the text (a server
    /// note: its CRDT body has none). The planners read it as their meta
    /// (`lumi-wip`, `lumi: sprint`); a meta change they return goes to
    /// `onMetaPatch` (the host writes it with `note.meta.set` semantics)
    /// and is applied here at once.
    public var externalMeta: JV? { didSet { rebuild() } }
    /// Writes a frontmatter change of an external-meta note. Without it
    /// such a note's WIP limits cannot change here.
    @ObservationIgnored public var onMetaPatch: ((MetaPatch) -> Void)?
    /// A project board (projects v2): every card is an issue note. The
    /// host moves an issue card with `issue.move` (the status follows the
    /// lane, one changeset) and opens the issue note on Enter. nil: a
    /// plain board.
    @ObservationIgnored public var project: KanbanProjectHooks? { didSet { projectRefreshed() } }
    /// The project's issues by path (the hooks' `issues`), read on
    /// `projectRefreshed`: the cards' chips come from them.
    @ObservationIgnored private var projectIssues: [String: PMIssue] = [:]
    /// Bumped when the issue notes behind the cards changed (the chips
    /// and the issue panel re-read; the view pulses).
    public private(set) var projectRev = 0
    /// The cards whose issue changed at the last refresh.
    public private(set) var pulsedKeys: Set<String> = []
    /// The card whose issue panel is open (by key; project boards).
    public private(set) var issuePanelKey: String?
    /// The issue panel's own keys (j/k/e …), set by the panel view.
    @ObservationIgnored public var issuePanelKeys: ((StructuredKey) -> Bool)?
    @ObservationIgnored private var pendingM = false
    /// The last text change came from a peer.
    public private(set) var lastChangeRemote = false
    /// Bumped when the view should move keyboard focus back to the board.
    public private(set) var focusRequest = 0

    @ObservationIgnored private var keys = KanbanKeys()
    @ObservationIgnored private var subscription: LiveTextSubscription?
    @ObservationIgnored private var editAnchor: LiveTextAnchor?
    @ObservationIgnored private var detailAnchor: LiveTextAnchor?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// Measured frames (board coordinate space), set by the view.
    @ObservationIgnored public var cardFrames: [String: CGRect] = [:]
    @ObservationIgnored public var laneFrames: [String: CGRect] = [:]
    @ObservationIgnored public var laneHeaderFrames: [String: CGRect] = [:]

    public init(doc: any LiveText) {
        self.doc = doc
        let t = doc.read()
        text = t
        board = Kanban.parse(t)
        rebuild()
        subscribe()
    }

    /// Rebind to another LiveText (REST preview → live replica).
    public func rebind(_ newDoc: any LiveText) {
        guard newDoc !== doc else { return }
        subscription?.cancel()
        doc = newDoc
        reload(remote: true)
        subscribe()
    }

    private func subscribe() {
        subscription = doc.subscribe { [weak self] remote in self?.reload(remote: remote) }
    }

    private func reload(remote: Bool) {
        let t = doc.read()
        lastChangeRemote = remote
        guard t != text else { return }
        text = t
        board = Kanban.parse(t)
        rebuild()
    }

    // MARK: - Derived

    /// Stable keys: source text + occurrence (moves keep their key).
    public static func keys(of b: KanbanBoard) -> (lanes: [String], cards: [[String]]) {
        var seen: [String: Int] = [:]
        func k(_ s: String) -> String {
            let n = (seen[s] ?? 0) + 1
            seen[s] = n
            return "\(n)\u{1}\(s)"
        }
        let lanes = b.lanes.map { k("L\u{2}" + b.slice($0.start, $0.headingEnd)) }
        let cards = b.lanes.map { l in
            l.cards.map { c -> String in
                var raw = c.raw
                if raw.hasSuffix("\r\n") { raw.removeLast(1) } else if raw.hasSuffix("\n") { raw.removeLast() }
                return k("C\u{2}" + raw)
            }
        }
        return (lanes, cards)
    }

    private func rebuild() {
        let ks = Self.keys(of: board)
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let today = dueFilter == .all ? "" : todayProvider()
        let wip = wipLimits ?? externalMeta.map(KanbanCardMeta.wipLimits(meta:))
            ?? (board.frontmatter != nil ? KanbanCardMeta.wipLimits(board.text) : [:])
        // Metadata is parsed once per distinct card text, not per render.
        var metas: [String: KanbanCardMeta] = [:]
        if !metasStale { for l in lanes { for c in l.cards { metas[c.card.text] = c.meta } } }
        metasStale = false
        let issues = projectIssues
        let boardPath = project?.boardPath ?? ""
        rebuildFlow()
        lanes = board.lanes.enumerated().map { li, lane in
            LaneVM(
                id: ks.lanes[li], lane: lane,
                cards: lane.cards.enumerated()
                    .map { ci, c in
                        let iss = issues.isEmpty ? nil : ProjectBoardIssues.issue(ofCard: c.text, board: boardPath, issues: issues)
                        return CardVM(id: ks.cards[li][ci], card: c, meta: metas[c.text], issue: iss)
                    }
                    .filter { needle.isEmpty || $0.card.text.lowercased().contains(needle) }
                    .filter { dueFilter == .all || Self.matchesDue($0, dueFilter, today) },
                total: lane.cards.count,
                wip: wip[lane.title]
            )
        }
        if let k = issuePanelKey, !lanes.contains(where: { $0.cards.contains { $0.id == k } }) {
            // The card's raw changed: keep the panel on the same issue.
            let path = issuePanelPath
            issuePanelKey = lanes.flatMap(\.cards).first { $0.issue?.path == path && path != nil }?.id
        }
        if let k = issuePanelKey { issuePanelPath = lanes.flatMap(\.cards).first { $0.id == k }?.issue?.path }
        if let k = detailKey, !lanes.contains(where: { $0.cards.contains { $0.id == k } }) {
            // The card's raw changed (edited here or by a peer): follow
            // it through the sticky anchor on its first character.
            let at = detailAnchor?.position
            detailKey = lanes.flatMap(\.cards).first { $0.card.start == at }?.id
            if detailKey == nil { detailAnchor = nil }
        }
    }

    // MARK: flow (SPEC-QUADRO-VIVO §2.2): `lumi-flow` groups lanes into steps

    /// The board's validated flow (nil: plain columns, as Obsidian shows them).
    public private(set) var flow: QVBoardFlow?
    /// "Fluxo inválido: abrindo como colunas" when the key does not validate.
    public private(set) var flowWarning = ""
    /// The lanes as flow stages (id = lane title) and the steps as lane indices.
    public private(set) var flowStages: [P2Status] = []
    public private(set) var flowSteps: [[Int]] = []
    @ObservationIgnored var progressCache: [String: QVProgress] = [:]
    /// The move picker (`m`): the card it moves, its rows, the highlight.
    public internal(set) var pickerKey: String?
    public internal(set) var pickerRows: [KanbanPickRow] = []
    public internal(set) var pickerIndex = 0
    /// A move waiting for the inline confirm (policy `confirm`).
    public internal(set) var flowConfirm: (key: String, toLane: Int)?
    /// A return just happened in flow: the board pulses that arrow once.
    public internal(set) var flowPulse: P2ReturnPulse?

    func rebuildFlow() {
        let titles = board.lanes.map(\.title)
        let (f, warn) = QVBoardFlow.read(text, lanes: titles)
        flow = f
        flowWarning = warn
        guard let f else { flowStages = []; flowSteps = []; return }
        flowStages = f.stages(lanes: titles, complete: Set(board.lanes.filter(\.complete).map(\.title)))
        flowSteps = f.columns(lanes: titles).map { col in col.compactMap { t in titles.firstIndex(of: t) } }.filter { !$0.isEmpty }
    }

    @ObservationIgnored private var metasStale = false
    @ObservationIgnored private var issuePanelPath: String?

    public var shape: [Int] { lanes.map(\.cards.count) }

    // MARK: - Project boards (projects v2 §2)

    /// The issue notes changed (or the hooks arrived): re-read them and
    /// rebuild the cards' chips.
    public func projectRefreshed() {
        let fresh = project?.issues?() ?? [:]
        guard fresh != projectIssues || lanes.isEmpty else { return }
        let before = Dictionary(lanes.flatMap(\.cards).map { ($0.id, $0.meta) }, uniquingKeysWith: { a, _ in a })
        projectIssues = fresh
        metasStale = true
        rebuild()
        // Cards whose chips changed (the view pulses them once).
        pulsedKeys = before.isEmpty ? [] : Set(lanes.flatMap(\.cards).filter { before[$0.id] != nil && before[$0.id] != $0.meta }.map(\.id))
        projectRev += 1
    }

    /// The card whose issue panel is open.
    public var issuePanelCard: CardVM? {
        guard let k = issuePanelKey else { return nil }
        return lanes.flatMap(\.cards).first { $0.id == k }
    }

    /// Click / `md` on a project card: its issue panel (an issue card),
    /// else the card detail.
    public func cardClicked(_ vm: CardVM) {
        if vm.issue != nil, project != nil {
            openIssuePanel(vm)
        } else if isEditable || linkedNote(vm) != nil {
            // a card that is only a link / embed opens its note in the
            // panel, read-only boards too (LUMI-235)
            openDetail(vm)
        }
    }

    public func openIssuePanel(_ vm: CardVM) {
        guard vm.issue != nil else { return }
        detailKey = nil
        detailAnchor = nil
        focusKey = vm.id
        issuePanelKey = vm.id
        issuePanelPath = vm.issue?.path
    }

    public func closeIssuePanel() {
        issuePanelKey = nil
        issuePanelPath = nil
        issuePanelKeys = nil
        focusRequest += 1
    }

    /// The palette's command key for "Converter cartões em issues".
    public static let convertKey = "lumi:convert-issues"

    /// Cards of this project board that are not issues yet.
    public var convertibleCount: Int {
        guard project != nil else { return 0 }
        return ProjectBoardIssues.nonIssueCards(board, path: project?.boardPath ?? "", issues: projectIssues).count
    }

    /// "Converter cartões em issues": one batch of `card.promote` (one
    /// changeset) through the host.
    public func convertCards() {
        guard let project, let run = project.promote else { return }
        guard canMoveCards else { return flash(readOnlyNotice) }
        let calls = ProjectBoardIssues.promoteCalls(text: doc.read(), board: project.boardPath, issues: projectIssues)
        guard !calls.isEmpty else { return flash(L("board.notice.all_issues")) }
        flash(L("board.notice.converting", calls.count))
        run(calls)
    }

    /// The per-board "Mostrar caixa de concluir" option: the Obsidian
    /// Kanban plugin's own `"show-checkboxes": true` in the
    /// `%% kanban:settings` block. Absent / false hides the done box on
    /// every card (done = the lane marked complete; owner decision
    /// 2026-12-03). Checked cards keep the dim + strike either way.
    public var showCheckboxes: Bool { Self.showCheckboxes(board) }

    public static func showCheckboxes(_ b: KanbanBoard) -> Bool {
        if case .bool(true)? = b.settings?.json?.objectValue?["show-checkboxes"] { return true }
        return false
    }

    /// "Vencendo": undone, due today … in two days; "Atrasados": undone,
    /// due before today.
    static func matchesDue(_ vm: CardVM, _ f: DueFilter, _ today: String) -> Bool {
        guard !vm.card.checked, let due = vm.meta.due else { return false }
        let level = KanbanCardMeta.dueLevel(due, today: today)
        return f == .overdue ? level == .overdue : level == .soon
    }

    public var isFiltering: Bool {
        !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || dueFilter != .all
    }

    /// The focused (lane, card): follows `focusKey` through any change.
    public var cur: KanbanCursor {
        if let focusKey {
            for (li, l) in lanes.enumerated() {
                if let ci = l.cards.firstIndex(where: { $0.id == focusKey }) { return KanbanCursor(lane: li, card: ci) }
            }
        }
        return clampKanbanCursor(cursor, shape)
    }

    public var focusedCard: CardVM? {
        let c = cur
        guard lanes.indices.contains(c.lane), lanes[c.lane].cards.indices.contains(c.card) else { return nil }
        return lanes[c.lane].cards[c.card]
    }

    /// Reading mode (SPEC-PARTE2 §5a): navigate, focus, follow links,
    /// move cards and toggle their checkbox (owner 2026-12-02: explicit,
    /// undoable gestures) — never a text edit, an add or a delete.
    public var readOnly = false
    public var isEditable: Bool { doc.isEditable && !readOnly }
    /// Card moves and checkbox toggles: also in Reading.
    public var canMoveCards: Bool { doc.isEditable }

    /// The board's due filter (toolbar "Vencendo" / "Atrasados").
    public enum DueFilter: String, Sendable, CaseIterable {
        case all, soon, overdue
        public var title: String {
            switch self {
            case .all: return L("board.due.all")
            case .soon: return L("board.due.soon")
            case .overdue: return L("board.due.overdue")
            }
        }
    }
    public var dueFilter: DueFilter = .all { didSet { if dueFilter != oldValue { rebuild() } } }
    /// A reminder was just set here (the host asks for notification
    /// permission the first time; SPEC-DATES reminders).
    @ObservationIgnored public var onReminderSet: (() -> Void)?
    /// The board's "Calendário" toggle: the cards on the calendar.
    public var showCalendar = false
    /// Today for the due filter (tests pin it).
    @ObservationIgnored public var todayProvider: () -> String = { KanbanCardMeta.today() }
    var readOnlyNotice: String { readOnly ? L("board.notice.reading") : L("board.notice.read_only") }

    /// Per-lane focus memory (lane id -> card id), for the board view's
    /// lifetime: h/l return to the card last focused in a visited lane,
    /// else land on the same index, clamped (LUMI-221).
    @ObservationIgnored var laneMemory: [String: String] = [:]

    /// A cursor move from the keyboard: h/l restore the remembered card.
    func keyCursor(_ c: KanbanCursor) {
        var c = c
        if c.lane != cur.lane, lanes.indices.contains(c.lane) {
            let cards = lanes[c.lane].cards
            if let id = laneMemory[lanes[c.lane].id], let i = cards.firstIndex(where: { $0.id == id }) {
                c.card = i
            } else {
                c.card = max(0, cur.card)
            }
        }
        setCursor(c)
    }

    /// The focused card is its lane's last focused card: after a move
    /// (H/L/J/K, drag) the cursor follows the card without `setCursor`.
    private func rememberFocus() {
        guard let k = focusKey, lanes.indices.contains(cursor.lane) else { return }
        laneMemory[lanes[cursor.lane].id] = k
    }

    public func setCursor(_ c: KanbanCursor) {
        let cl = clampKanbanCursor(c, shape)
        if cl.card >= 0 { laneMemory[lanes[cl.lane].id] = lanes[cl.lane].cards[cl.card].id }
        cursor = cl
        focusKey = cl.card >= 0 ? lanes[cl.lane].cards[cl.card].id : nil
        // An open detail panel follows the keyboard cursor.
        if detailKey != nil, let k = focusKey, k != detailKey, let vm = focusedCard { openDetail(vm, focus: detailFocused) }
    }

    // MARK: - Operations

    public func flash(_ msg: String) {
        notice = msg
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    /// Plan against the CURRENT text with the lumi-ops/1 planner and apply
    /// in one `lumi:op` transaction.
    @discardableResult
    func exec(reading: Bool = false, _ build: (KanbanBoard) -> KanbanOp?) -> Bool {
        guard reading ? canMoveCards : isEditable else {
            flash(readOnlyNotice)
            return false
        }
        let text = doc.read()
        let b = Kanban.parse(text)
        guard let op = build(b), let req = KanbanEdits.request(text, op) else { return false }
        // The shared planner (SPEC-OPS §11): one `lumi:op` transaction.
        do {
            let r = try applyOps([req])
            return r.changed
        } catch let e as OpError {
            flash(e.localizedMessage)
            return false
        } catch {
            return false
        }
    }

    func findByKey(_ b: KanbanBoard, _ key: String) -> KanbanCard? {
        let ks = Self.keys(of: b)
        for (li, row) in ks.cards.enumerated() {
            if let ci = row.firstIndex(of: key) { return b.lanes[li].cards[ci] }
        }
        return nil
    }

    private func keyAt(_ lane: Int, _ index: Int) -> String? {
        let ks = Self.keys(of: Kanban.parse(doc.read()))
        guard ks.cards.indices.contains(lane), ks.cards[lane].indices.contains(index) else { return nil }
        return ks.cards[lane][index]
    }

    func focusAfter(_ lane: Int, _ index: Int) {
        cursor = KanbanCursor(lane: lane, card: index)
        focusKey = keyAt(lane, index)
        rememberFocus()
    }

    private func needsNoFilter() -> Bool {
        if isFiltering { flash(L("board.notice.clear_filter")) }
        return !isFiltering
    }

    /// Move a card (by key) to (toLane, toIndex) — keys, drag and drop.
    public func moveCard(key: String, toLane: Int, toIndex: Int) {
        guard needsNoFilter() else { return }
        if let project, board.lanes.indices.contains(toLane), let c = findByKey(Kanban.parse(doc.read()), key),
           project.move(c.text, board.lanes[toLane].title, toIndex) {
            focusKey = key
            cursor = KanbanCursor(lane: toLane, card: toIndex)
            rememberFocus()
            return
        }
        exec(reading: true) { b in
            guard let c = findByKey(b, key) else { return nil }
            return .moveCard(lane: c.lane, card: c.index, toLane: toLane, toIndex: toIndex)
        }
        focusKey = key
        cursor = KanbanCursor(lane: toLane, card: toIndex)
        rememberFocus()
    }

    public func moveLane(from: Int, toIndex: Int) {
        guard needsNoFilter() else { return }
        exec { _ in .moveLane(lane: from, toIndex: toIndex) }
        cursor = KanbanCursor(lane: toIndex, card: cur.card)
    }

    public func toggle(_ vm: CardVM) {
        guard exec(reading: true, { b in
            guard let c = findByKey(b, vm.id) else { return nil }
            return .toggleCard(lane: c.lane, card: c.index)
        }) else { return }
        // The raw (and so the key) changed: refocus by position.
        focusAfter(vm.card.lane, vm.card.index)
    }

    public func requestDelete(_ vm: CardVM) {
        guard isEditable else { return flash(readOnlyNotice) }
        confirmKey = vm.id
    }

    public func confirmDelete(_ yes: Bool) {
        guard let key = confirmKey else { return }
        confirmKey = nil
        guard yes else { return }
        let pos = cur
        exec { b in
            guard let c = findByKey(b, key) else { return nil }
            return .deleteCard(lane: c.lane, card: c.index)
        }
        focusKey = nil
        cursor = pos
    }

    // MARK: - Inline editing

    public func startEdit(_ vm: CardVM) {
        guard isEditable else { return flash(readOnlyNotice) }
        editAnchor = doc.anchor(vm.card.start)
        editing = .card(key: vm.id, anchor: vm.card.start)
        draft = vm.card.text
        focusKey = vm.id
    }

    public func startNew(lane: Int, index: Int) {
        guard isEditable else { return flash(readOnlyNotice) }
        guard needsNoFilter(), board.lanes.indices.contains(lane) else { return }
        editAnchor = doc.anchor(board.lanes[lane].start)
        editing = .new(lane: lane, laneStart: board.lanes[lane].start, index: index)
        draft = ""
    }

    public func startRename(lane: Int) {
        guard isEditable else { return flash(readOnlyNotice) }
        guard board.lanes.indices.contains(lane) else { return }
        editAnchor = doc.anchor(board.lanes[lane].start)
        editing = .lane(lane: lane, laneStart: board.lanes[lane].start)
        draft = board.lanes[lane].title
    }

    public func startNewLane() {
        guard isEditable else { return flash(readOnlyNotice) }
        editAnchor = nil
        editing = .newLane
        draft = ""
    }

    private func laneByAnchor(_ b: KanbanBoard, _ fallback: Int) -> KanbanLane? {
        let at = editAnchor?.position
        return b.lanes.first { $0.start == at } ?? (b.lanes.indices.contains(fallback) ? b.lanes[fallback] : nil)
    }

    /// `keepAdding`: Enter in the quick-add field adds and keeps the
    /// field open for the next card (Esc closes it).
    public func commitEdit(keepAdding: Bool = false) {
        guard let e = editing else { return }
        editing = nil
        defer { if editing == nil { editAnchor = nil; focusRequest += 1 } }
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch e {
        case let .card(key, _):
            let at = editAnchor?.position
            var lane = -1, index = -1
            exec { b in
                guard let c = b.lanes.flatMap(\.cards).first(where: { $0.start == at }) ?? findByKey(b, key) else { return nil }
                lane = c.lane
                index = c.index
                return .editCard(lane: c.lane, card: c.index, text: text)
            }
            if lane >= 0 { focusAfter(lane, index) }
        case let .new(laneIdx, _, index):
            // A project board: the card is a new issue note (issue.create
            // with board + index, one changeset).
            if let project, let add = project.add, let l = laneByAnchor(Kanban.parse(doc.read()), laneIdx),
               add(text.trimmingCharacters(in: .whitespacesAndNewlines), l.title, index, { [weak self] in
                   // the title goes back to its field unless another one is being typed
                   guard let self, self.editing == nil || self.draft.isEmpty else { return }
                   self.editing = .new(lane: l.index, laneStart: l.start, index: index)
                   self.editAnchor = self.doc.anchor(l.start)
                   self.draft = text
               }) {
                if keepAdding {
                    editing = .new(lane: l.index, laneStart: l.start, index: index + 1)
                    editAnchor = doc.anchor(l.start)
                    draft = ""
                }
                return
            }
            var li = -1
            let anchor = editAnchor
            exec { b in
                guard let l = laneByAnchor(b, laneIdx) else { return nil }
                li = l.index
                return .addCard(lane: l.index, index: index, text: text)
            }
            if li >= 0 {
                let n = Kanban.parse(doc.read()).lanes[li].cards.count
                focusAfter(li, min(index, max(0, n - 1)))
                if keepAdding {
                    // Quick add: the field stays open for the next card.
                    let b = Kanban.parse(doc.read())
                    editAnchor = anchor ?? doc.anchor(b.lanes[li].start)
                    editing = .new(lane: li, laneStart: b.lanes[li].start, index: min(index + 1, n))
                    draft = ""
                    return
                }
            }
        case let .lane(laneIdx, _):
            exec { b in
                guard let l = laneByAnchor(b, laneIdx) else { return nil }
                return .renameLane(lane: l.index, title: text)
            }
        case .newLane:
            var at = 0
            exec { b in
                at = b.lanes.count
                return .addLane(index: b.lanes.count, title: text)
            }
            cursor = KanbanCursor(lane: at, card: -1)
            focusKey = nil
        }
    }

    public func cancelEdit() {
        editing = nil
        editAnchor = nil
        focusRequest += 1
    }

    // MARK: - Card detail (one op per field change)

    public var detailCard: CardVM? {
        guard let k = detailKey else { return nil }
        return lanes.flatMap(\.cards).first { $0.id == k }
    }

    public func openDetail(_ vm: CardVM, focus: Bool = true) {
        focusKey = vm.id
        if detailKey != vm.id {
            detailRow = 0; detailAsk = nil; detailEditing = false
            detailBodyMode = .reading; detailCaretRequest = nil; detailCaret = nil
        }
        detailFocused = focus
        detailKey = vm.id
        detailAnchor = doc.anchor(vm.card.start)
    }

    public func closeDetail() {
        detailFocused = false
        detailEditing = false
        detailBodyMode = .reading
        detailCaretRequest = nil
        detailCaret = nil
        detailAsk = nil
        detailKey = nil
        detailAnchor = nil
        focusRequest += 1
    }

    /// Run one card op on the detail card (or `vm`), addressed by key,
    /// and keep the panel and the focus on it.
    @discardableResult
    private func cardOp(_ vm: CardVM, reading: Bool = false, _ build: (KanbanCard) -> OpRequest?) -> Bool {
        guard reading ? canMoveCards : isEditable else {
            flash(readOnlyNotice)
            return false
        }
        let text = doc.read()
        let b = Kanban.parse(text)
        guard let c = findByKey(b, vm.id), let req = build(c) else { return false }
        let keepDetail = detailKey == vm.id
        do {
            let r = try applyOps([req])
            guard r.changed else { return false }
        } catch let e as OpError {
            flash(e.localizedMessage)
            return false
        } catch {
            return false
        }
        focusAfter(c.lane, c.index)
        if keepDetail, let k = focusKey { detailKey = k }
        return true
    }

    private func address(_ c: KanbanCard) -> JV? { OpsLive.cardAddress(doc.read(), lane: c.lane, index: c.index) }

    /// "Promover a nota…" (card detail): the host picks a template and
    /// runs `card.promote` (SPEC-TEMPLATES §4.6) on this board.
    public func requestPromote(_ vm: CardVM) {
        guard isEditable else {
            flash(readOnlyNotice)
            return
        }
        let text = doc.read()
        guard let c = findByKey(Kanban.parse(text), vm.id),
              let a = OpsLive.cardAddress(text, lane: c.lane, index: c.index) else { return }
        guard let hook = TemplateHooks.onPromoteCard else {
            flash(L("board.notice.promote_unavailable"))
            return
        }
        hook(CardPromoteRequest(boardText: text, card: a, title: vm.meta.title))
    }

    /// `card.setMeta`: due, time, priority, estimate, tags, assignees.
    @discardableResult
    public func setMeta(_ vm: CardVM, _ change: KanbanMetaChange) -> Bool {
        guard !change.isEmpty else { return false }
        return cardOp(vm) { c in
            guard let a = address(c) else { return nil }
            var pairs: [(GS, JV)] = [("card", a)]
            pairs += change.args
            return OpRequest("card.setMeta", .obj(pairs: pairs))
        }
    }

    /// `card.edit` of the title: `title` is the displayed title (every
    /// token removed, as the card shows it); the raw first line changes
    /// only where the words changed, so every token stays in place
    /// (`KanbanCardMeta.retitle`), and the body is untouched.
    @discardableResult
    public func setTitle(_ vm: CardVM, _ title: String) -> Bool {
        let t = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != vm.meta.title else { return false }
        let lines = vm.card.text.components(separatedBy: "\n")
        guard let first = KanbanCardMeta.retitle(lines.first ?? "", to: t) else { return false }
        let rest = lines.dropFirst()
        return editText(vm, ([first] + rest).joined(separator: "\n"))
    }

    /// `card.edit` of the body (the continuation lines).
    @discardableResult
    public func setBody(_ vm: CardVM, _ body: String) -> Bool {
        let first = vm.card.text.components(separatedBy: "\n").first ?? ""
        let b = body.trimmingCharacters(in: .newlines)
        let next = b.isEmpty ? first : first + "\n" + b
        guard next != vm.card.text else { return false }
        return editText(vm, next)
    }

    /// Toggle subtask `n` (the n-th `- [ ]` line of the body): one
    /// `card.edit` that changes one character.
    @discardableResult
    public func toggleSubtask(_ vm: CardVM, _ n: Int) -> Bool {
        var lines = vm.card.text.components(separatedBy: "\n")
        var seen = 0
        for i in lines.indices.dropFirst() {
            let l = lines[i]
            let lead = l.prefix { $0 == " " || $0 == "\t" }.count
            let t = Array(l.dropFirst(lead))
            guard t.count >= 5, "-*+".contains(t[0]), t[1] == " ", t[2] == "[", t[4] == "]" else { continue }
            if seen == n {
                var chars = Array(l)
                chars[lead + 3] = t[3] == " " ? "x" : " "
                lines[i] = String(chars)
                return editText(vm, lines.joined(separator: "\n"))
            }
            seen += 1
        }
        return false
    }

    @discardableResult
    func editText(_ vm: CardVM, _ text: String) -> Bool {
        cardOp(vm) { c in address(c).map { OpRequest("card.edit", .obj(["card": $0, "text": .str(GS(text))])) } }
    }

    /// `card.toggle` from the panel / the card's checkbox.
    @discardableResult
    public func toggleDone(_ vm: CardVM) -> Bool {
        cardOp(vm, reading: true) { c in address(c).map { OpRequest("card.toggle", .obj(["card": $0])) } }
    }

    /// `card.setStatus` (a click cycles, the picker sets; SPEC-PROJECTS
    /// §2.3). A card without a checkbox gains `[<symbol>] `.
    @discardableResult
    public func setStatus(_ vm: CardVM, _ change: TaskStatusChange) -> Bool {
        let ok = cardOp(vm, reading: true) { c in address(c).map { change.op("card", $0, board: true) } }
        if ok { focusAfter(vm.card.lane, vm.card.index) }
        return ok
    }

    /// The card's dates (every line; SPEC-DATES §1).
    public func dates(_ vm: CardVM) -> Ops.Dates {
        var d = Ops.Dates()
        for l in vm.card.text.split(separator: "\n", omittingEmptySubsequences: false) { d.merge(Ops.datesOf(GS(String(l)))) }
        return d
    }

    /// `date.set` on a card: due, time, remind, recurrence, … (nil clears).
    @discardableResult
    public func setDate(_ vm: CardVM, field: String, value: String?) -> Bool {
        if field == "remind", value != nil { (onReminderSet ?? DatesHooks.onReminderSet)?() }
        return cardOp(vm) { c in
            address(c).map { a in
                OpRequest("date.set", .obj(["target": a, "field": .str(GS(field)), "value": value.map { .str(GS($0)) } ?? .null]))
            }
        }
    }

    /// Apply a planned request built elsewhere (the board calendar's
    /// reschedule): one `lumi:op` transaction; Reading allowed for
    /// date moves like card moves.
    @discardableResult
    public func run(_ req: OpRequest, reading: Bool = false) -> Bool {
        guard reading ? canMoveCards : isEditable else {
            flash(readOnlyNotice)
            return false
        }
        do { return try applyOps([req]).changed } catch let e as OpError {
            flash(e.localizedMessage)
            return false
        } catch { return false }
    }

    /// The board's cards as agenda items (the calendar toggle).
    public func agendaItems(path: String = "board.md") -> [Ops.AgendaItem] {
        Ops.agendaNote(GS(path), NoteIn(text: GS(doc.read()), kind: "board"), OpCtx(frontmatter: doc.opsFrontmatter == "inline" ? "inline" : "external"))
    }

    /// `card.archive`: under `## Archive` after `***` (Obsidian Kanban).
    public func archive(_ vm: CardVM) {
        if cardOp(vm, { c in address(c).map { OpRequest("card.archive", .obj(["card": $0])) } }) {
            if detailKey != nil { detailKey = nil; detailAnchor = nil }
            focusKey = nil
            flash(L("board.notice.archived"))
        }
    }

    /// Delete from the panel (its own confirmation already happened).
    public func delete(_ vm: CardVM) {
        if cardOp(vm, { c in address(c).map { OpRequest("card.delete", .obj(["card": $0])) } }) {
            detailKey = nil
            detailAnchor = nil
            focusKey = nil
        }
    }

    // MARK: - Lanes (header menu)

    public func requestDeleteLane(_ li: Int) {
        guard isEditable else { return flash(readOnlyNotice) }
        confirmLane = li
    }

    public func confirmDeleteLane(_ yes: Bool) {
        guard let li = confirmLane else { return }
        confirmLane = nil
        guard yes else { return }
        exec { b in b.lanes.indices.contains(li) ? .deleteLane(lane: li) : nil }
        cursor = KanbanCursor(lane: max(0, li - 1), card: 0)
        focusKey = nil
    }

    /// Plan + apply board ops in one `lumi:op` transaction. An
    /// external-meta note (server) plans with `externalMeta`; the meta
    /// patches the plan returns (`lane.setWip`, a rename that carries a
    /// WIP limit) are applied to `externalMeta` and handed to
    /// `onMetaPatch` — a local file's planner writes its YAML inline.
    @discardableResult
    func applyOps(_ reqs: [OpRequest]) throws -> OpsLiveResult {
        let external = doc.opsFrontmatter != "inline"
        let r = try OpsLive.apply(reqs, to: doc, kind: "board", meta: external ? externalMeta : nil)
        if external, let write = onMetaPatch {
            for m in r.metas where !m.isEmpty {
                externalMeta = Self.patched(externalMeta, m)
                write(m)
            }
        }
        return r
    }

    /// `meta` with `p` applied (a copy; keys keep their order).
    static func patched(_ meta: JV?, _ p: MetaPatch) -> JV {
        let out = meta?.clone() ?? .emptyObj()
        for k in p.unset { out.del(k) }
        for kv in p.sets.obj { out.set(kv.k, kv.v.clone()) }
        return out
    }

    /// "Mostrar caixa de concluir": one `board.settings.set` op on the
    /// board's `show-checkboxes` key (one `lumi:op` step, so `u` / ⌘Z
    /// undoes it). Only the key's value changes in the settings block.
    public func setShowCheckboxes(_ on: Bool) {
        guard isEditable else { return flash(readOnlyNotice) }
        guard on != showCheckboxes else { return }
        do {
            try applyOps([OpRequest("board.settings.set", .obj(["key": .str("show-checkboxes"), "value": .bool(on)]))])
        } catch let e as OpError {
            flash(e.localizedMessage)
        } catch {}
    }

    /// `lane.setWip` (nil clears). A local file's planner writes the YAML
    /// inline; a server note's frontmatter changes through the host's
    /// meta path (`onMetaPatch`, `note.meta.set` semantics).
    public func setWip(lane li: Int, limit: Int?) {
        guard isEditable else { return flash(readOnlyNotice) }
        guard doc.opsFrontmatter == "inline" || onMetaPatch != nil else {
            return flash(L("board.notice.wip_frontmatter"))
        }
        guard let ref = OpsLive.laneRef(doc.read(), lane: li) else { return }
        do {
            try applyOps([OpRequest("lane.setWip", .obj(["lane": ref, "limit": limit.map { JV.int($0) } ?? .null]))])
        } catch let e as OpError {
            flash(e.localizedMessage)
        } catch {}
    }

    /// The WIP state of a lane: nil without a limit.
    public enum WipLevel: Sendable, Equatable { case under, at, over }

    public static func wipLevel(count: Int, limit: Int?) -> WipLevel? {
        guard let limit else { return nil }
        return count < limit ? .under : count == limit ? .at : .over
    }

    // MARK: - Keyboard

    /// True when the host (the Mac shell's `KeyRouter`) routes every key
    /// into `handleKey` itself. The view's own `.onKeyPress` must then
    /// stay out: the same key event would reach the model through both
    /// paths and one `j` / `l` would move two cards / columns.
    public var hostRoutesKeys = false

    /// A key delivered by the view's responder-chain `.onKeyPress`
    /// (false = not handled here, so the event keeps travelling).
    @discardableResult
    public func handleViewKey(_ e: StructuredKey) -> Bool {
        if hostRoutesKeys { return false }
        return handleKey(e)
    }

    /// Feed a key; true when the board consumed it (so the shell must not).
    @discardableResult
    public func handleKey(_ e: StructuredKey) -> Bool {
        // The palette's "Converter cartões em issues" on the focused board.
        if e.key == Self.convertKey {
            convertCards()
            return true
        }
        if editing != nil { return false }
        if confirmKey != nil {
            confirmDelete(e.key == "y" || e.key == "Y" || e.key == "Enter")
            return true
        }
        if confirmLane != nil {
            confirmDeleteLane(e.key == "y" || e.key == "Y" || e.key == "Enter")
            return true
        }
        if detailKey != nil, e.key == "Escape", pickerKey == nil {
            if detailAsk != nil { detailAsk = nil; return true }
            // the description's editor shows: Reading first (PANELREAD)
            if detailBodyMode == .editing { leaveCardBody(); return true }
            closeDetail()
            return true
        }
        if detailKey != nil, detailFocused, cardPanelKey(e) { return true }
        if issuePanelKey != nil {
            // Space stays the leader from the panel too.
            if e.key == " " { return false }
            if (e.key == "Escape" || e.key == "q") && !e.ctrl && !e.meta {
                if issuePanelKeys?(e) == true { return true }
                closeIssuePanel()
                return true
            }
            if let vm = issuePanelCard, let project {
                if e.key == "o", !e.ctrl, !e.meta {
                    _ = project.openIssueSplit?(vm.card.text)
                    return true
                }
                if e.key == "O" || (e.key == "Enter" && (e.shift || e.meta)) {
                    if project.openIssue(vm.card.text) { issuePanelKey = nil }
                    return true
                }
            }
            if issuePanelKeys?(e) == true { return true }
            if ["j", "k", "h", "l", "ArrowDown", "ArrowUp", "Enter", "e", "Tab"].contains(e.key) { return true }
            closeIssuePanel()
        }
        if pickerHandle(e) { return true }
        if keys.pending == nil, !e.ctrl, !e.meta, focusedCard != nil || e.key == "Tab" {
            // SPEC-QUADRO-VIVO §12 on note boards: `m` picker (`m d` opens
            // the issue), `X` cancels the next task, `C` comments, Tab panel
            switch e.key {
            case "m": openPicker(); return true
            case "X": if let vm = focusedCard { cardAdvance(vm, cancel: true) }; return true
            case "C": commentOnCard(); return true
            case "Tab": togglePanel(); return true
            default: break
            }
        }
        // `K` moves the focused card up, like `J` moves it down and like the
        // project Quadro; it is the hover card only on a board with no card
        // to move (a Reading board sent K to the hover card while J moved,
        // LUMI-259).
        if readOnly, e.key == "K", keys.pending == nil, focusedCard == nil || !canMoveCards { return false }
        if let c = flowConfirm {
            flowConfirm = nil
            notice = nil
            if e.key == "y" || e.key == "Enter" { moveCard(key: c.key, toLane: c.toLane, toIndex: 0) }
            return true
        }
        if flow != nil, keys.pending == nil, !e.ctrl, !e.meta, ["H", "L"].contains(e.key), let vm = focusedCard {
            flowMove(vm, key: e.key)
            return true
        }
        let had = keys.pending
        let action = keys.feed(e, cur, shape)
        pending = keys.pending
        guard let action else { return keys.pending != nil || had != nil }
        let vm = focusedCard
        switch action {
        case let .cursor(c): keyCursor(c)
        case let .moveCard(toLane, toIndex):
            if let vm { moveCard(key: vm.id, toLane: toLane, toIndex: toIndex) }
        case let .newCard(lane, index): startNew(lane: lane, index: index)
        case .newLane: startNewLane()
        case .edit:
            // Enter opens the card's detail panel; `i` edits inline.
            if let vm {
                if e.key == "Enter", let project, project.openIssue(vm.card.text) { break }
                if e.key == "Enter" && (isEditable || linkedNote(vm) != nil) { openDetail(vm) } else { startEdit(vm) }
            }
        case .toggle:
            // E16: x / gt advance the card's next task; no task = concluir
            if !canMoveCards { flash(readOnlyNotice) } else if let vm { cardAdvance(vm) }
        case .delete:
            if let vm { requestDelete(vm) }
        case .filter: filterOpen = true
        case .rename: startRename(lane: cur.lane)
        case let .moveLane(toIndex): moveLane(from: cur.lane, toIndex: toIndex)
        // Moves and toggles happen in Reading too, so their undo does.
        case .undo: if canMoveCards { doc.undo() } else { flash(readOnlyNotice) }
        case .redo: if canMoveCards { doc.redo() } else { flash(readOnlyNotice) }
        case .escape:
            if !filter.isEmpty || filterOpen {
                filter = ""
                filterOpen = false
            } else {
                return false // the shell gets Esc
            }
        }
        return true
    }

    /// Enter in the filter field: keep the filter, go to the first match.
    public func submitFilter() {
        if filter.isEmpty { filterOpen = false }
        setCursor(KanbanCursor(lane: cur.lane, card: 0))
        focusRequest += 1
    }

    public func clearFilter() {
        filter = ""
        filterOpen = false
        focusRequest += 1
    }

    // MARK: - Drag and drop

    /// Press on a card / lane header: focus it; a drag starts on movement.
    /// Card drags work in Reading too; lane drags only in Edit.
    public func canDrag() -> Bool { canMoveCards && !isFiltering && editing == nil }

    public func beginDrag(_ d: Drag) {
        guard canDrag(), d.kind == .card || isEditable else { return }
        pointer.location = d.location
        pointer.lean = 0
        drag = d
    }

    /// What a press at `p` (board space) would drag: a card, else a lane
    /// header. The board owns the drag gesture (#21: a gesture on the
    /// card dies with the card's view when the card leaves its slot), so
    /// it finds its target from the measured frames.
    public func dragTarget(at p: CGPoint) -> Drag? {
        for (li, l) in lanes.enumerated() {
            for (ci, c) in l.cards.enumerated() {
                guard let f = cardFrames[c.id], f.contains(p) else { continue }
                return Drag(kind: .card, key: c.id, fromLane: li, fromIndex: ci, size: f.size,
                            grab: CGPoint(x: p.x - f.minX, y: p.y - f.minY), location: p)
            }
        }
        for (li, l) in lanes.enumerated() {
            guard let h = laneHeaderFrames[l.id], h.contains(p) else { continue }
            let f = laneFrames[l.id] ?? h
            return Drag(kind: .lane, key: l.id, fromLane: li, fromIndex: li, size: f.size,
                        grab: CGPoint(x: p.x - f.minX, y: p.y - f.minY), location: p)
        }
        return nil
    }

    /// The drop slot for pointer `p` (the web's `dropTarget`), from the
    /// measured frames.
    func dropSlot(_ d: Drag, _ p: CGPoint) -> (lane: Int, index: Int) {
        let laneList = lanes.enumerated().filter { $0.element.id != d.key }
        if d.kind == .lane {
            var index = 0
            for (_, l) in laneList {
                guard let r = laneFrames[l.id] else { continue }
                if r.midX < p.x { index += 1 }
            }
            return (index, index)
        }
        var best = -1
        var bestDist = Double.infinity
        for (li, l) in laneList {
            guard let r = laneFrames[l.id] else { continue }
            let dist = p.x < r.minX ? r.minX - p.x : p.x > r.maxX ? p.x - r.maxX : 0
            if dist < bestDist { best = li; bestDist = dist }
        }
        guard best >= 0 else { return (d.toLane, d.toIndex) }
        var index = 0
        for c in lanes[best].cards where c.id != d.key {
            guard let r = cardFrames[c.id] else { continue }
            if r.midY < p.y { index += 1 }
        }
        return (best, index)
    }

    /// The drop slot under `p` differs from the current one.
    public func needsRetarget(_ p: CGPoint) -> Bool {
        guard let d = drag else { return false }
        let slot = dropSlot(d, p)
        return slot.lane != d.toLane || slot.index != d.toIndex
    }

    /// Pointer moved: the ghost follows (`pointer`, no board render);
    /// the observed `drag` changes only when the drop slot does. True
    /// when the slot changed (the view animates only then).
    @discardableResult
    public func updateDrag(to p: CGPoint) -> Bool {
        guard var d = drag else { return false }
        pointer.location = p
        let slot = dropSlot(d, p)
        guard slot.lane != d.toLane || slot.index != d.toIndex else { return false }
        d.toLane = slot.lane
        d.toIndex = slot.index
        d.location = p
        drag = d
        return true
    }

    /// Drop: one move (delete + insert in one transaction) when the slot changed.
    public func endDrag(cancelled: Bool = false) {
        guard let d = drag else { return }
        drag = nil
        pointer.lean = 0
        guard !cancelled else { return }
        switch d.kind {
        case .card:
            if !(d.toLane == d.fromLane && d.toIndex == d.fromIndex) {
                moveCard(key: d.key, toLane: d.toLane, toIndex: d.toIndex)
            }
        case .lane:
            if d.toIndex != d.fromLane { moveLane(from: d.fromLane, toIndex: d.toIndex) }
        }
    }

    /// Cards of lane `li` as rendered: the dragged card leaves its slot
    /// and a placeholder marks the drop target.
    public func slots(lane li: Int) -> [Slot] {
        guard lanes.indices.contains(li) else { return [] }
        let cards = lanes[li].cards
        guard let d = drag, d.kind == .card else { return cards.map(Slot.card) }
        var out = cards.filter { $0.id != d.key }.map(Slot.card)
        if d.toLane == li { out.insert(.placeholder(height: d.size.height), at: min(d.toIndex, out.count)) }
        return out
    }

    /// Lanes as rendered while a lane is dragged (`nil` = placeholder).
    public var laneOrder: [LaneVM?] {
        guard let d = drag, d.kind == .lane else { return lanes }
        var out: [LaneVM?] = lanes.filter { $0.id != d.key }
        out.insert(nil, at: min(d.toIndex, out.count))
        return out
    }
}

/// The live pointer of a board drag: the ghost reads it, nothing else, so
/// a drag frame costs one small view update (#21).
@MainActor
@Observable
public final class KanbanDragPointer {
    public var location: CGPoint = .zero
    /// Lean with horizontal velocity, degrees (≤ 7).
    public var lean: Double = 0
    public init() {}
}

/// What a project board asks its host (projects v2).
public struct KanbanProjectHooks {
    /// Move the issue a card links to a lane (title) at an index; false
    /// when the card is no issue (the board moves it as a plain card).
    public var move: @MainActor (_ cardText: String, _ toLane: String, _ toIndex: Int) -> Bool
    /// Open the issue note a card links; false when it links none.
    public var openIssue: @MainActor (_ cardText: String) -> Bool
    /// A card typed into a lane at an index becomes an issue (title);
    /// `failed` gives the title back when it could not be kept anywhere.
    public var add: (@MainActor (_ title: String, _ lane: String, _ index: Int, _ failed: @escaping @MainActor () -> Void) -> Bool)?
    /// The board's book path (card links resolve from it).
    public var boardPath: String
    /// The project's issues by path (the cards' chips, the issue panel).
    public var issues: (@MainActor () -> [String: PMIssue])?
    /// Open the card's issue note beside (`o` in the issue panel).
    public var openIssueSplit: (@MainActor (_ cardText: String) -> Bool)?
    /// Run `card.promote` for these args in ONE batch (one changeset).
    public var promote: (@MainActor (_ calls: [JV]) -> Void)?

    public init(move: @escaping @MainActor (String, String, Int) -> Bool, openIssue: @escaping @MainActor (String) -> Bool,
                add: (@MainActor (String, String, Int, @escaping @MainActor () -> Void) -> Bool)? = nil, boardPath: String = "",
                issues: (@MainActor () -> [String: PMIssue])? = nil, openIssueSplit: (@MainActor (String) -> Bool)? = nil,
                promote: (@MainActor ([JV]) -> Void)? = nil) {
        self.move = move
        self.openIssue = openIssue
        self.add = add
        self.boardPath = boardPath
        self.issues = issues
        self.openIssueSplit = openIssueSplit
        self.promote = promote
    }
}
