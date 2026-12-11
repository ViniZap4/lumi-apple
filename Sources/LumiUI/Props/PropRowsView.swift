import SwiftUI
import LumiKit

// The typed properties of a note (SPEC-PROPRIEDADES §7): the rail (a
// two-column grid, labels in ink3 in a fixed left column, values in ink1,
// 28 pt rows) or the top line (compact `label value` chips). Hover shows
// a faint wash and the type glyph; the focused row gets the accent wash.
// Empty values read `—`. Tones by name only.

/// A property value, display only.
public struct PropValueView: View {
    let row: PropRow
    let sources: PropSources
    var inline = false

    public init(row: PropRow, sources: PropSources, inline: Bool = false) {
        self.row = row
        self.sources = sources
        self.inline = inline
    }

    @Environment(\.theme) private var theme

    /// The SF Symbol of a note kind (SPEC-CORES-TIPOS kind icons).
    static func kindSymbol(_ kind: String) -> String {
        switch kind {
        case "issue": return "smallcircle.filled.circle"
        case "project": return "square.stack.3d.up"
        case "cycle": return "arrow.triangle.2.circlepath"
        case "release": return "shippingbox"
        default: return "doc.text"
        }
    }

    /// The type glyph a row shows on hover.
    public static func typeSymbol(_ t: PropType) -> String {
        switch t {
        case .text: return "text.alignleft"
        case .number: return "number"
        case .date, .datetime: return "calendar"
        case .checkbox: return "checkmark.square"
        case .list, .multiselect: return "list.bullet"
        case .tags: return "tag"
        case .select, .status: return "chevron.up.chevron.down"
        case .person: return "person"
        case .note: return "doc.text"
        case .raw: return "curlybraces"
        case .hidden: return "eye.slash"
        }
    }

    public var body: some View {
        let ramp = theme.ramp
        let font = Font.system(size: LumiType.xs)
        if row.isEmpty {
            Text("—").font(font).foregroundStyle(ramp.ink3)
        } else {
            switch row.desc.registry {
            case "issue_statuses": status
            case "issue_types": type
            case "priority":
                let p = row.strings.first ?? ""
                HStack(spacing: 3) {
                    Image(systemName: "flag.fill").font(.system(size: 9))
                    Text(p).font(font.monospacedDigit())
                }
                .foregroundStyle(theme.toneIcon(PropOptions.priorityTone(p)))
            default: typed
            }
        }
    }

    private var status: some View {
        let v = row.strings.first ?? ""
        let reg = sources.registry ?? P2Registry()
        let st = reg.status(v)
        return IPStatusPill(name: st?.name ?? v, symbol: P2StatusIcon.symbol(st?.icon ?? "", category: st?.category ?? "todo"),
                            tone: st.map(PropOptions.stageTone) ?? "muted")
    }

    @ViewBuilder
    private var type: some View {
        let v = row.strings.first ?? ""
        let t = sources.registry?.type(v)
        HStack(spacing: 4) {
            if let reg = sources.registry { P2TypeIcon(type: v, registry: reg, size: 11) }
            Text(t?.name ?? v).font(.system(size: LumiType.xs))
                .foregroundStyle(t.map { theme.toneIcon($0.tone.isEmpty ? "muted" : $0.tone) } ?? theme.ramp.ink1)
        }
    }

    @ViewBuilder
    private var typed: some View {
        let ramp = theme.ramp
        let font = Font.system(size: LumiType.xs)
        switch row.desc.type {
        case .date, .datetime:
            let v = row.strings.first ?? ""
            let spec = DateChips.spec(field: row.key == "start" ? "start" : "due", value: v, time: "", raw: v,
                                      range: NSRange(location: 0, length: 0), today: sources.today, done: false)
            DateChip(spec.label, kind: spec.icon, tone: dateTone(spec.tone))
        case .checkbox:
            let on = row.value?.isBool == true && row.value!.b
            Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 12))
                .foregroundStyle(on ? theme.accent : ramp.ink3)
                .accessibilityLabel(on ? L("props.yes") : L("props.no"))
        case .tags:
            P2FlowWrap(spacing: 4) {
                ForEach(row.strings, id: \.self) { t in
                    Text("#" + t).font(.system(size: 11)).foregroundStyle(ramp.ink2)
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(Capsule().fill(ramp.surfaceSunk))
                }
            }
        case .person:
            P2FlowWrap(spacing: 6) {
                ForEach(row.strings, id: \.self) { p in
                    HStack(spacing: 5) {
                        PropAvatar(name: p, size: 16)
                        Text(String(p.drop(while: { $0 == "@" }))).font(font).foregroundStyle(ramp.ink1)
                    }
                }
            }
        case .note:
            P2FlowWrap(spacing: 8) {
                ForEach(row.strings, id: \.self) { n in
                    let path = Props.noteRef(n, sources.notePaths)
                    let kind = path.flatMap { p in sources.notes.first { $0.path == p }?.kind } ?? ""
                    HStack(spacing: 4) {
                        Image(systemName: Self.kindSymbol(kind)).font(.system(size: 9.5)).foregroundStyle(ramp.ink3)
                        Text(path.flatMap { p in sources.notes.first { $0.path == p }?.title } ?? PropDisplay.noteName(n, sources.notePaths))
                            .font(font).foregroundStyle(path == nil ? ramp.ink3 : ramp.ink1).lineLimit(1)
                    }
                }
            }
        case .raw:
            Text(PropValues.rawText(row.value)).font(.system(size: 11, design: .monospaced)).foregroundStyle(ramp.ink2)
                .lineLimit(inline ? 1 : 4)
        case .list, .multiselect:
            P2FlowWrap(spacing: 4) {
                ForEach(row.strings, id: \.self) { t in
                    Text(t).font(.system(size: 11)).foregroundStyle(ramp.ink1)
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(Capsule().fill(ramp.surface2))
                }
            }
        default:
            Text(PropDisplay.text(row, notes: sources.notePaths)).font(font.monospacedDigit()).foregroundStyle(ramp.ink1)
                .lineLimit(inline ? 1 : 3)
        }
    }

    private func dateTone(_ t: DateChipSpec.Tone) -> Color? {
        switch t {
        case .normal: return theme.ramp.ink1
        case .today: return theme.accent
        case .overdue: return theme.toneIcon("warning")
        case .muted: return theme.ramp.ink3
        }
    }
}

/// Where the rows sit.
public enum PropRowsLayout: Sendable {
    /// The side rail: label column + value.
    case rail
    /// The compact top line: `label value` chips that wrap.
    case top
}

/// The editable rows of a note's properties. The host owns the state
/// (cursor, the open editor) and the writes; this draws and reports.
public struct PropRowsView: View {
    let rows: [PropRow]
    let layout: PropRowsLayout
    let sources: PropSources
    let readOnly: Bool
    /// The row under the keyboard (nil: the rows don't have it).
    let cursor: Int?
    /// The key whose editor is open (a popover under its value).
    let editing: String?
    /// The `a` key box is open.
    let adding: Bool
    /// Empty rows show (the rail always; the top line on "+N").
    let showEmpty: Bool
    let tap: (Int) -> Void
    let commit: (PropRow, PropInput) -> Void
    let addKey: (String) -> Void
    let cancel: () -> Void
    let add: () -> Void

    public init(rows: [PropRow], layout: PropRowsLayout, sources: PropSources, readOnly: Bool = false, cursor: Int? = nil,
                editing: String? = nil, adding: Bool = false, showEmpty: Bool = true,
                tap: @escaping (Int) -> Void, commit: @escaping (PropRow, PropInput) -> Void,
                addKey: @escaping (String) -> Void, cancel: @escaping () -> Void, add: @escaping () -> Void) {
        self.rows = rows
        self.layout = layout
        self.sources = sources
        self.readOnly = readOnly
        self.cursor = cursor
        self.editing = editing
        self.adding = adding
        self.showEmpty = showEmpty
        self.tap = tap
        self.commit = commit
        self.addKey = addKey
        self.cancel = cancel
        self.add = add
    }

    @Environment(\.theme) private var theme
    @State private var hover: String?

    /// The rows on screen (index into `rows`).
    private var visible: [(Int, PropRow)] {
        rows.enumerated().filter { showEmpty || !$0.element.isEmpty || editing == $0.element.key || cursor == $0.offset }
            .map { ($0.offset, $0.element) }
    }

    public var body: some View {
        switch layout {
        case .rail: rail
        case .top: top
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(visible, id: \.1.id) { i, r in railRow(i, r) }
            addButton.padding(.top, 6)
        }
    }

    private var top: some View {
        P2FlowWrap(spacing: 4) {
            ForEach(visible, id: \.1.id) { i, r in topChip(i, r) }
            addButton
        }
    }

    private func railRow(_ i: Int, _ r: PropRow) -> some View {
        let ramp = theme.ramp
        let on = cursor == i
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(r.label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                .lineLimit(1).truncationMode(.tail)
                .frame(width: 74, alignment: .leading)
            value(r, inline: false)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hover == r.key, !readOnly, !r.desc.readonly {
                Image(systemName: PropValueView.typeSymbol(r.desc.type)).font(.system(size: 9.5)).foregroundStyle(ramp.ink3)
            }
        }
        .padding(.horizontal, 6).frame(minHeight: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(on ? ramp.accentWash : hover == r.key ? ramp.surface2.opacity(0.7) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 ? r.key : (hover == r.key ? nil : hover) }
        .onTapGesture { tap(i) }
        .popover(isPresented: binding(r.key), arrowEdge: .bottom) { editor(r) }
        .help(r.desc.readonly ? L("props.read_only") : r.label)
        .id("prop-\(r.key)")
    }

    private func topChip(_ i: Int, _ r: PropRow) -> some View {
        let ramp = theme.ramp
        let on = cursor == i
        return HStack(spacing: 5) {
            Text(r.label).font(.system(size: 11)).foregroundStyle(ramp.ink3)
            value(r, inline: true)
        }
        .padding(.horizontal, 6).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(on ? ramp.accentWash : hover == r.key ? ramp.surface2.opacity(0.7) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 ? r.key : (hover == r.key ? nil : hover) }
        .onTapGesture { tap(i) }
        .popover(isPresented: binding(r.key), arrowEdge: .bottom) { editor(r) }
        .id("prop-\(r.key)")
    }

    @ViewBuilder
    private func value(_ r: PropRow, inline: Bool) -> some View {
        PropValueView(row: r, sources: sources, inline: inline)
    }

    @ViewBuilder
    private var addButton: some View {
        if !readOnly {
            Button(action: add) {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 9, weight: .semibold))
                    Text(L("props.add")).font(.system(size: 11))
                }
                .foregroundStyle(theme.ramp.ink3)
                .padding(.horizontal, 6).frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("props.add") + " (a)")
            .popover(isPresented: Binding(get: { adding }, set: { if !$0, adding { cancel() } }), arrowEdge: .bottom) {
                PropAddKeyEditor(present: Set(rows.filter { !$0.isEmpty }.map(\.key)), sources: sources, accept: addKey, cancel: cancel)
            }
        }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { editing == key }, set: { if !$0, editing == key { cancel() } })
    }

    private func editor(_ r: PropRow) -> some View {
        PropEditorView(row: r, sources: sources, commit: { commit(r, $0) }, cancel: cancel)
    }
}
