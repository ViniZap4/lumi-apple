import Foundation

// The card panel (SPEC-QUADRO-VIVO §11, second shape: an item without its
// own note, docs/briefs/issue-model.md): the same panel as a note issue —
// header, properties, the card's text rendered with its tasks as rows in
// place, then "Notas de apoio" (the notes the card links: open one, link
// an existing note, create a new linked note) and the actions ("Promover a
// nota" with a preview). `j`/`k` walk one list of rows, `x` / `X` / `Enter`
// act on the row under the cursor, `e` / `i` edit the description.

/// An inline ask of the card panel.
public enum CardPanelAsk: Equatable, Sendable {
    /// "Promover a nota": the preview, confirmed with `y` / `Enter`.
    case promote
    /// "Vincular nota": the picker over the book's notes.
    case link
    /// "Nova nota de apoio": its title.
    case create
}

/// A row of the card panel's one list.
public enum CardPanelRow: Equatable, Sendable {
    case task(Int)
    /// A supporting note by its link target (as written in the card).
    case note(String)
    /// `link` | `create` | `promote`
    case action(String)

    public var kind: String {
        switch self {
        case .task: return "task"
        case .note: return "note"
        case .action: return "action"
        }
    }
}

/// The host creates a supporting note for a card: a title, beside the board.
public struct LinkedNoteRequest: Sendable {
    public var boardText: String
    public var title: String
    public init(boardText: String, title: String) {
        self.boardText = boardText
        self.title = title
    }
}

@MainActor
public enum CardPanelHooks {
    /// Create a note titled `title` next to the board whose text is
    /// `boardText`; the completion gets its book path (nil: not created).
    public static var onCreateLinkedNote: ((LinkedNoteRequest, @escaping @MainActor (String?) -> Void) -> Void)?
}

extension KanbanBoardModel {
    /// The card's text below its first line, as the panel draws it.
    public static func panelText(_ vm: CardVM) -> String { cardTasksText(vm.card) }

    /// The tasks of a card (display text without date tokens, chips, depth).
    public func panelTasks(_ vm: CardVM) -> [P2PanelTask] {
        let text = Self.panelText(vm)
        return PanelText.tasks(text, today: todayProvider(), statuses: OpsLive.activeStatuses)
    }

    /// The body segments of a card: its continuation prose and task rows.
    public func panelSegments(_ vm: CardVM, tasks: [P2PanelTask]) -> [PanelBodySegment] {
        var lines: [Int: Int] = [:]
        for (i, t) in tasks.enumerated() { lines[t.line] = i }
        return PanelText.segments(Self.panelText(vm), taskLines: lines)
    }

    /// The notes a card links (title line included), in order.
    public func supportNotes(_ vm: CardVM) -> [String] { PanelText.links(vm.card.text) }

    /// The note a card is only a link to (`[[nota]]`, `![[nota]]`,
    /// `[t](nota.md)`; LUMI-235): its target as written, else nil.
    public func linkedNote(_ vm: CardVM) -> String? { Self.soleLink(vm.card.text) }

    /// The target when the whole (trimmed) text is one note link or embed.
    public nonisolated static func soleLink(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("\n") else { return nil }
        let wiki = #"^!?\[\[([^\]|#^]+)(?:[#^][^\]|]*)?(?:\|[^\]]*)?\]\]$"#
        if let r = t.range(of: wiki, options: .regularExpression), r == t.startIndex..<t.endIndex,
           let m = try? NSRegularExpression(pattern: wiki).firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let g = Range(m.range(at: 1), in: t) {
            return String(t[g]).trimmingCharacters(in: .whitespaces)
        }
        let md = #"^!?\[[^\]]*\]\(<?([^)>#]+\.md)(?:#[^)>]*)?>?\)$"#
        if let m = try? NSRegularExpression(pattern: md).firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let g = Range(m.range(at: 1), in: t) {
            let raw = String(t[g])
            return raw.removingPercentEncoding ?? raw
        }
        return nil
    }

    /// A supporting note's book path, when it resolves.
    public func supportPath(_ target: String) -> String? { PanelText.resolve(target, paths: notes.map(\.path)) }

    /// The panel's rows in order: tasks → supporting notes → actions.
    public func panelRows(_ vm: CardVM) -> [CardPanelRow] {
        var out: [CardPanelRow] = []
        // a link-only card: its note is the first row (Enter / o open it, LUMI-235)
        if let t = linkedNote(vm), !supportNotes(vm).contains(t) { out.append(.note(t)) }
        out += panelTasks(vm).indices.map { .task($0) }
        out += supportNotes(vm).map { .note($0) }
        if isEditable { out += ["link", "create", "promote"].map { .action($0) } }
        return out
    }

    public var detailCurrentRow: CardPanelRow? {
        guard detailFocused, let vm = detailCard else { return nil }
        let rows = panelRows(vm)
        return rows.indices.contains(detailRow) ? rows[detailRow] : nil
    }

    /// A click on a row: the cursor rests there and the panel has the keys.
    public func panelRowClicked(_ row: CardPanelRow) {
        guard let vm = detailCard, let i = panelRows(vm).firstIndex(of: row) else { return }
        detailFocused = true
        detailRow = i
    }

    /// The n-th task of the card steps (`card.task.setStatus`, one undo).
    public func setCardTask(_ vm: CardVM, _ n: Int, _ change: TaskStatusChange) {
        guard canMoveCards else { flash(readOnlyNotice); return }
        let text = doc.read()
        guard let c = findByKey(Kanban.parse(text), vm.id), let addr = OpsLive.cardAddress(text, lane: c.lane, index: c.index),
              change != .toggle else { return }
        let args = change.statusArgs ?? .emptyObj()
        args.set("card", addr)
        args.set("n", .int(n))
        let keep = detailKey == vm.id
        do {
            _ = try applyOps([OpRequest("card.task.setStatus", args)])
        } catch let e as OpError {
            flash(e.localizedMessage)
        } catch {}
        focusAfter(c.lane, c.index)
        if keep, let k = focusKey { detailKey = k }
    }

    /// Append a link to `path` on its own line of the card (once).
    @discardableResult
    public func linkNote(_ vm: CardVM, path: String) -> Bool {
        let link = PanelText.wikilink(path)
        guard !supportNotes(vm).contains(where: { supportPath($0) == path }) else {
            flash(L("board.cardpanel.already_linked"))
            return false
        }
        let body = vm.meta.body
        let next = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? link : body + "\n" + link
        return setBody(vm, next)
    }

    /// "Nova nota de apoio": the host creates the note, then it is linked.
    public func createLinkedNote(_ vm: CardVM, title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        guard isEditable else { flash(readOnlyNotice); return }
        guard let hook = CardPanelHooks.onCreateLinkedNote else { flash(L("board.cardpanel.create_unavailable")); return }
        let key = vm.id
        hook(LinkedNoteRequest(boardText: doc.read(), title: t)) { [weak self] path in
            guard let self, let path else { return }
            if !self.notes.contains(where: { $0.path == path }) { self.notes.append(CanvasNoteRef(path: path, title: t)) }
            guard let cur = self.lanes.flatMap(\.cards).first(where: { $0.id == key }) ?? self.detailCard else { return }
            self.linkNote(cur, path: path)
        }
    }

    /// Keys while the card panel has the focus. True = consumed.
    func cardPanelKey(_ e: StructuredKey) -> Bool {
        guard let vm = detailCard, !e.ctrl, !e.meta else { return false }
        if let ask = detailAsk {
            // the picker / title fields own their keys; the preview asks y/n
            guard ask == .promote else { return false }
            detailAsk = nil
            if e.key == "y" || e.key == "Y" || e.key == "Enter" { requestPromote(vm) }
            return true
        }
        let rows = panelRows(vm)
        let cur = rows.indices.contains(detailRow) ? rows[detailRow] : nil
        switch e.key {
        case "j", "ArrowDown": detailRow = min(max(0, rows.count - 1), detailRow + 1)
        case "k", "ArrowUp": detailRow = max(0, detailRow - 1)
        case "g": detailRow = 0
        case "G": detailRow = max(0, rows.count - 1)
        case "Tab": detailFocused = false
        case "q": closeDetail()
        case "e", "i": detailEditRequest += 1
        case "x", "Enter", "o":
            switch cur {
            case let .task(i)?:
                if e.key == "o" { return true }
                setCardTask(vm, i, .cycle)
            case let .note(target)?:
                if let p = supportPath(target) { onOpenNote?(p, e.key == "o") } else { flash(L("board.cardpanel.note_missing", target)) }
            case let .action(a)?:
                runPanelAction(vm, a)
            case nil:
                return false
            }
        case "X":
            if case let .task(i)? = cur {
                let t = panelTasks(vm)
                setCardTask(vm, i, .set(symbol: t.indices.contains(i) && t[i].category == "canceled" ? " " : "-", modifier: nil))
            }
        case "p": runPanelAction(vm, "promote")
        default: return false
        }
        return true
    }

    public func runPanelAction(_ vm: CardVM, _ a: String) {
        guard isEditable else { flash(readOnlyNotice); return }
        switch a {
        case "link": detailAsk = .link
        case "create": detailAsk = .create
        case "promote": detailAsk = .promote
        default: break
        }
        if let i = panelRows(vm).firstIndex(of: .action(a)) { detailRow = i }
    }
}
