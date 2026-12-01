import Foundation
import LumiKit

/// GFM table editing in the editor (SPEC-KEYMAP §4.2): insert-mode /
/// modeless `Tab`, `Shift-Tab`, `Enter` inside a table, the `Space |`
/// chords (`:table …`), and the grid widget's requests. Every change is
/// one `TableOps` plan — minimal ranged edits through the same path as
/// typing (buffer, text view, CRDT) — and one undo step.
extension VimController {
    /// UTF-16 caret the table commands act on.
    var tableCaret: Int {
        if !vimEnabled, let surface { return surface.currentSelection.location }
        return Self.utf16Offset(char: buffer.cursor, in: buffer.text)
    }

    /// The table under the caret, if any.
    public var tableAtCursor: TableModel? {
        TableOps.table(in: buffer.text, containing: tableCaret)
    }

    /// `Tab` (`.next`), `Shift-Tab` (`.previous`), `Enter` (`.down`) in
    /// insert mode or modeless editing. False → the key keeps its usual
    /// meaning (not typing, a pending map / register, a selection, or
    /// the caret is not in a table).
    @discardableResult
    public func tableKey(_ move: TableOp.Move) -> Bool {
        guard isEditable else { return false }
        if vimEnabled {
            guard state.mode == .insert, state.mapPending.isEmpty, state.pendingKeys.isEmpty,
                  state.insertOneShot == 0 else { return false }
        } else if let sel = surface?.currentSelection, sel.length > 0 {
            return false
        }
        let text = buffer.text
        let caret = tableCaret
        guard let t = TableOps.table(in: text, containing: caret), let pos = t.position(at: caret),
              let plan = TableOps.plan(.navigate(from: pos, move), table: t, in: text) else { return false }
        applyTablePlan(plan, undoGroup: nil)
        return true
    }

    /// `:table <command>` from the `Space |` chords. Outside a table it
    /// does nothing (the group is empty there).
    func performTableCommand(_ command: String) {
        let text = buffer.text
        let caret = tableCaret
        guard let t = TableOps.table(in: text, containing: caret), let pos = t.position(at: caret),
              let op = Self.tableOp(command, at: pos) else { return }
        guard let plan = TableOps.plan(op, table: t, in: text) else { return }
        applyTablePlan(plan, undoGroup: nil)
    }

    /// `row.add below`, `col.move left`, `align center`, `sort desc`,
    /// `format` … (the keymap's command names) at grid position `p`.
    public static func tableOp(_ command: String, at p: TablePosition) -> TableOp? {
        let parts = command.split(separator: " ").map(String.init)
        guard let name = parts.first else { return nil }
        let arg = parts.count > 1 ? parts[1] : ""
        switch name {
        case "row.add": return .addRow(at: p.row, arg == "above" ? .above : .below)
        case "row.delete": return .deleteRow(p.row)
        case "row.duplicate": return .duplicateRow(p.row)
        case "row.move": return .moveRow(p.row, arg == "up" ? .up : .down)
        case "col.add": return .addColumn(at: p.col, arg == "left" ? .left : .right)
        case "col.delete": return .deleteColumn(p.col)
        case "col.move": return .moveColumn(p.col, arg == "left" ? .left : .right)
        case "align":
            switch arg {
            case "left": return .align(column: p.col, .left)
            case "center": return .align(column: p.col, .center)
            case "right": return .align(column: p.col, .right)
            case "none": return .align(column: p.col, .none)
            default: return nil
            }
        case "sort": return .sort(column: p.col, descending: arg == "desc")
        case "format": return .format(p)
        default: return nil
        }
    }

    /// Apply a table plan: one commit, the caret on the plan's cell.
    /// Same `undoGroup` on consecutive calls with nothing else committed
    /// in between → one undo step (a grid cell typed into).
    public func applyTablePlan(_ plan: TablePlan, undoGroup: String?, moveCaret: Bool = true) {
        applyTableEdits(plan.edits, caret: moveCaret ? plan.caret : nil, undoGroup: undoGroup)
    }

    /// Plan + apply a grid request against the current text. Returns the
    /// plan (its cursor is where the grid goes next) or nil.
    @discardableResult
    public func performTableRequest(_ request: TableRequest, undoGroup: String?) -> TablePlan? {
        guard isEditable, let plan = TableOps.plan(request, in: buffer.text) else { return nil }
        applyTablePlan(plan, undoGroup: undoGroup, moveCaret: false)
        return plan
    }

    func applyTableEdits(_ edits: [TextEdit], caret: Int?, undoGroup: String?) {
        guard isEditable else { return }
        let live = edits.filter { !$0.isNoOp }
        let oldText = buffer.text
        let ns = NSMutableString(string: oldText)
        for e in live where !e.apply(to: ns) { return }
        let newText = ns as String
        let coalesce = undoGroup != nil && tableUndoGroup?.key == undoGroup && tableUndoGroup?.seq == localEditSeq
        if !live.isEmpty, !coalesce {
            if document == nil, vimEnabled {
                state.history.push(.init(buffer: buffer))
            } else {
                document?.breakUndoGroup()
            }
        }
        func map(_ char: Int) -> Int {
            Self.charOffset(utf16: PositionMapper.map(Self.utf16Offset(char: char, in: oldText), through: live), in: newText)
        }
        state.marks = state.marks.mapValues(map)
        if case let .visual(kind, anchor) = state.mode { state.mode = .visual(kind, anchor: map(anchor)) }
        let plainSelection = vimEnabled ? nil : surface.map { PositionMapper.map($0.currentSelection, through: live) }
        let cursor = caret.map { Self.charOffset(utf16: $0, in: newText) } ?? map(buffer.cursor)
        buffer = TextBuffer(text: newText, cursor: cursor)
        buffer.cursor = buffer.clampedCursor(allowPastEnd: !vimEnabled || state.mode.isTyping)
        state.desiredColumn = nil
        if !live.isEmpty { commitLocal(live, applyToSurface: true) }
        if undoGroup == nil {
            document?.breakUndoGroup()
            tableUndoGroup = nil
        } else {
            tableUndoGroup = (undoGroup!, localEditSeq)
        }
        if let caret, !vimEnabled {
            surface?.showSelection(NSRange(location: caret, length: 0), scroll: true)
        } else if let plainSelection {
            surface?.showSelection(plainSelection, scroll: false)
        } else {
            showEngineSelection(scroll: caret != nil)
        }
    }
}
