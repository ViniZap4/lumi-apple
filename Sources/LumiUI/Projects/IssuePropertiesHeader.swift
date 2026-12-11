import SwiftUI
import LumiKit

// The issue note's properties header (projects v2): the issue's fields
// above its body, each editable in place. The app wires the commit to one
// `issue.set` per field.

/// One field of the header.
public struct IssueField: Identifiable, Equatable, Sendable {
    public let key: String
    public let label: String
    public let icon: String
    public var value: String
    public var id: String { key }

    public static var order: [(String, String, String)] { [
        ("status", L("projects.field.status"), "circle.dashed"),
        ("assignee", L("projects.field.assignee"), "person"),
        ("est", L("projects.field.est"), "number"),
        ("priority", L("projects.field.priority"), "flag"),
        ("start", L("projects.field.start"), "calendar"),
        ("due", L("projects.field.due"), "calendar.badge.clock"),
        ("labels", L("projects.field.labels"), "tag"),
        ("epic", L("projects.field.epic"), "square.stack"),
        ("milestone", L("projects.field.milestone"), "flag.checkered"),
        ("sprint", L("projects.field.sprint"), "arrow.triangle.2.circlepath"),
    ] }

    /// The fields of a projects v2 issue (SPEC-PROJECTS-V2 §3.2).
    public static var orderV2: [(String, String, String)] { [
        ("status", L("projects.field.status"), "circle.dashed"),
        ("type", L("projects2.field.type"), "square.on.square"),
        ("priority", L("projects.field.priority"), "flag"),
        ("assignee", L("projects.field.assignee"), "person"),
        ("est", L("projects.field.est"), "number"),
        ("start", L("projects.field.start"), "calendar"),
        ("due", L("projects.field.due"), "calendar.badge.clock"),
        ("labels", L("projects.field.labels"), "tag"),
        ("projects", L("projects2.field.projects"), "square.stack.3d.up"),
        ("parent", L("projects2.field.parent"), "arrow.turn.left.up"),
        ("cycle", L("projects2.field.cycle"), "arrow.triangle.2.circlepath"),
        ("release", L("projects2.field.release"), "shippingbox"),
    ] }

    /// The fields of a v2 issue's frontmatter; references show as names.
    public static func fromV2(_ fm: JV) -> [IssueField] {
        orderV2.map { key, label, icon in
            var v = ""
            if let x = fm[GS(key)] {
                if x.isArr { v = x.arr.compactMap { $0.isStr ? $0.s.str : nil }.map { ["projects"].contains(key) ? linkName($0) : $0 }.joined(separator: ", ") }
                else if x.isStr { v = x.s.str }
                else if x.isNum { v = PMFormat.est(x.n) }
            }
            if key == "assignee", !v.isEmpty, !v.hasPrefix("@") { v = "@" + v }
            if ["parent", "cycle", "release"].contains(key) { v = linkName(v) }
            return IssueField(key: key, label: label, icon: icon, value: v)
        }
    }

    /// The fields of an issue's frontmatter (all of them, empty ones too:
    /// the header is where you set them).
    public static func from(_ fm: JV) -> [IssueField] {
        order.map { key, label, icon in
            var v = ""
            if let x = fm[GS(key)] {
                if x.isArr { v = x.arr.compactMap { $0.isStr ? $0.s.str : nil }.joined(separator: ", ") }
                else if x.isStr { v = x.s.str }
                else if x.isNum { v = PMFormat.est(x.n) }
            }
            if key == "assignee", !v.isEmpty, !v.hasPrefix("@") { v = "@" + v }
            if ["epic", "milestone", "sprint"].contains(key) { v = Self.linkName(v) }
            return IssueField(key: key, label: label, icon: icon, value: v)
        }
    }

    /// `[[x]]` / `[x](path)` / a path → its name.
    public static func linkName(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[["), t.hasSuffix("]]") { t = String(t.dropFirst(2).dropLast(2)) }
        if t.hasPrefix("["), let close = t.firstIndex(of: "]") { t = String(t[t.index(after: t.startIndex)..<close]) }
        if let bar = t.firstIndex(of: "|") { t = String(t[..<bar]) }
        return t.isEmpty ? "" : ProjectPaths.name(t)
    }
}

/// Where an issue note shows its properties (`issue_props`).
public enum IssuePropsLayout: String, Sendable {
    case rail, top
}

/// The header itself — shared by the issue note's reader and the issue
/// panel of a project card. Keyboard: the host moves `cursor` (j/k) and
/// bumps `editTick` (e / ↩) to edit the field under it; ↩ commits (one
/// `issue.set`), Esc cancels.
public struct IssuePropertiesHeader: View {
    let path: String
    let issueKey: String?
    let fields: [IssueField]
    let onCommit: (String, String) -> Void
    /// The field under the keyboard (nil: none).
    let cursor: Int?
    /// Bumped to edit the field under `cursor`.
    let editTick: Int
    /// The panel layout: one column, no "Issue" row.
    let compact: Bool
    let readOnly: Bool

    /// The book's issue registry (display names and tones); nil = raw values.
    let registry: P2Registry?
    /// The issue note's layout (ignored when `compact`).
    let layout: IssuePropsLayout
    let onHide: (() -> Void)?
    let onLayout: ((IssuePropsLayout) -> Void)?

    public init(path: String, issueKey: String?, fields: [IssueField], cursor: Int? = nil, editTick: Int = 0,
                compact: Bool = false, readOnly: Bool = false, registry: P2Registry? = nil, layout: IssuePropsLayout = .top,
                onHide: (() -> Void)? = nil, onLayout: ((IssuePropsLayout) -> Void)? = nil,
                onCommit: @escaping (String, String) -> Void) {
        self.registry = registry
        self.layout = layout
        self.onHide = onHide
        self.onLayout = onLayout
        self.path = path
        self.issueKey = issueKey
        self.fields = fields
        self.cursor = cursor
        self.editTick = editTick
        self.compact = compact
        self.readOnly = readOnly
        self.onCommit = onCommit
    }

    @Environment(\.theme) private var theme
    @State private var editing: String?
    @State private var text = ""
    @FocusState private var focus: String?

    @State private var showEmpty = false

    public var body: some View {
        if compact {
            grid
        } else if layout == .rail {
            rail
        } else {
            topLine
        }
    }

    // MARK: Issue note layouts (calm: no tiles, display names, tones)

    private var filled: [(Int, IssueField)] {
        fields.enumerated().filter { !$0.element.value.isEmpty || editing == $0.element.key }.map { ($0.offset, $0.element) }
    }

    private var empties: [(Int, IssueField)] {
        fields.enumerated().filter { $0.element.value.isEmpty && editing != $0.element.key }.map { ($0.offset, $0.element) }
    }

    /// One compact borderless wrapping line above the body.
    private var topLine: some View {
        let ramp = theme.ramp
        return P2FlowWrap(spacing: 14) {
            if let issueKey {
                Text(issueKey).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(theme.accent)
                    .padding(.vertical, 3)
            }
            ForEach(filled, id: \.1.id) { i, f in item(f, focused: cursor == i, inline: true) }
            if showEmpty { ForEach(empties, id: \.1.id) { i, f in item(f, focused: cursor == i, inline: true) } }
            moreButton
            if let onHide { hideButton(onHide) }
        }
        .padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 9)
        .frame(maxWidth: 860, alignment: .leading)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
        .onChange(of: editTick) { _, _ in
            if let cursor, fields.indices.contains(cursor) { begin(fields[cursor]) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("projects.issue.properties"))
    }

    /// The GitHub-like side rail: label above value.
    private var rail: some View {
        let ramp = theme.ramp
        return ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 6) {
                    if let issueKey {
                        Text(issueKey).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(theme.accent)
                    }
                    Text(L("projects2.props.title")).font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(ramp.ink3)
                    Spacer(minLength: 0)
                    if let onLayout {
                        Button { onLayout(.top) } label: {
                            Image(systemName: "rectangle.topthird.inset.filled").font(.system(size: 10.5))
                        }
                        .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                        .help(L("projects2.props.layout_top"))
                    }
                    if let onHide { hideButton(onHide) }
                }
                ForEach(filled, id: \.1.id) { i, f in railRow(f, focused: cursor == i) }
                if showEmpty { ForEach(empties, id: \.1.id) { i, f in railRow(f, focused: cursor == i) } }
                moreButton
            }
            .padding(.horizontal, 16).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 236)
        .overlay(alignment: .leading) { Rectangle().fill(ramp.hairlineSoft).frame(width: 1) }
        .onChange(of: editTick) { _, _ in
            if let cursor, fields.indices.contains(cursor) { begin(fields[cursor]) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("projects.issue.properties"))
    }

    private func railRow(_ f: IssueField, focused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(f.label).font(.system(size: LumiType.xxs)).foregroundStyle(theme.ramp.ink3)
            item(f, focused: focused, inline: false)
        }
    }

    @ViewBuilder
    private var moreButton: some View {
        let n = empties.count
        if n > 0 || showEmpty {
            Button { withAnimation(.easeOut(duration: 0.16)) { showEmpty.toggle() } } label: {
                Text(showEmpty ? L("projects2.props.fewer") : "+\(n)")
                    .font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(theme.ramp.ink3)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.plain)
            .help(L("projects2.props.more_help"))
        }
    }

    private func hideButton(_ hide: @escaping () -> Void) -> some View {
        Button(action: hide) {
            Image(systemName: "sidebar.trailing").font(.system(size: 10.5))
        }
        .buttonStyle(.plain).foregroundStyle(theme.ramp.ink3)
        .help(L("projects2.props.hide") + " (␣vp)")
    }

    /// One property, borderless: its value in its tone (tap edits in place).
    @ViewBuilder
    private func item(_ f: IssueField, focused: Bool, inline: Bool) -> some View {
        let ramp = theme.ramp
        Group {
            if editing == f.key {
                TextField(f.label, text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: LumiType.xs))
                    .frame(minWidth: 90, maxWidth: inline ? 180 : .infinity)
                    .focused($focus, equals: f.key)
                    .onSubmit { commit(f) }
                    .onExitCommand { editing = nil }
            } else if f.value.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: f.icon).font(.system(size: 9.5))
                    Text(inline ? f.label : L("projects.issue.empty_set"))
                }
                .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3.opacity(0.8))
            } else {
                value(f, inline: inline)
            }
        }
        .padding(.vertical, 2)
        .overlay(alignment: .bottom) {
            if focused && editing != f.key { Rectangle().fill(theme.accent.opacity(0.8)).frame(height: 1.2).offset(y: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { begin(f) }
        .help(inline ? f.label + " · " + L("projects.issue.edit_field", f.label.lowercased()) : L("projects.issue.edit_field", f.label.lowercased()))
    }

    @ViewBuilder
    private func value(_ f: IssueField, inline: Bool) -> some View {
        let ramp = theme.ramp
        let font = Font.system(size: LumiType.xs)
        switch f.key {
        case "status":
            let st = registry?.status(f.value)
            let tone = st.map(P2ViewModel.stageTone) ?? statusToneFallback(f.value)
            HStack(spacing: 4) {
                Image(systemName: P2StatusIcon.symbol(st?.icon ?? "", category: st?.category ?? "todo")).font(.system(size: 10, weight: .semibold))
                Text(st?.name ?? f.value).font(.system(size: LumiType.xs, weight: .medium))
            }
            .foregroundStyle(theme.toneIcon(tone))
        case "type":
            let t = registry?.type(f.value)
            HStack(spacing: 4) {
                if let registry { P2TypeIcon(type: f.value, registry: registry, size: 11) }
                Text(t?.name ?? f.value).font(font).foregroundStyle(t.map { theme.toneIcon($0.tone.isEmpty ? "muted" : $0.tone) } ?? ramp.ink1)
            }
        case "priority":
            let c: Color = f.value == "p1" ? theme.error : f.value == "p2" ? theme.warning : ramp.ink3
            HStack(spacing: 3) {
                Image(systemName: "flag.fill").font(.system(size: 9))
                Text(f.value).font(font.monospacedDigit())
            }
            .foregroundStyle(c)
        case "assignee":
            let name = String(f.value.drop(while: { $0 == "@" }))
            HStack(spacing: 5) {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(theme.accent)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(theme.accent.opacity(0.16)))
                Text(name).font(font).foregroundStyle(ramp.ink1)
            }
        case "start", "due":
            let today = DateChips.today()
            let spec = DateChips.spec(field: f.key, value: f.value, time: "", raw: f.value,
                                      range: NSRange(location: 0, length: 0), today: today, done: false)
            DateChip(spec.label, kind: f.key == "start" ? .start : spec.icon, tone: dateTone(spec.tone))
        case "labels":
            Text(f.value.split(separator: ",").map { "#" + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
                .font(font).foregroundStyle(ramp.ink2).lineLimit(inline ? 1 : 3)
        case "est":
            HStack(spacing: 3) {
                Image(systemName: f.icon).font(.system(size: 9.5)).foregroundStyle(ramp.ink3)
                Text(f.value).font(font.monospacedDigit()).foregroundStyle(ramp.ink1)
            }
        default:
            HStack(spacing: 4) {
                if inline { Image(systemName: f.icon).font(.system(size: 9.5)).foregroundStyle(ramp.ink3) }
                Text(f.value).font(font).foregroundStyle(ramp.ink1).lineLimit(inline ? 1 : 3)
            }
        }
    }

    private func dateTone(_ t: DateChipSpec.Tone) -> Color? {
        switch t {
        case .normal: return nil
        case .today: return theme.accent
        case .overdue: return theme.error
        case .muted: return theme.ramp.ink3
        }
    }

    private func statusToneFallback(_ s: String) -> String {
        let l = s.lowercased()
        if ["done", "feito", "concluído", "concluida", "concluída", "fechada", "closed"].contains(l) { return "success" }
        if l.contains("bloq") || l == "blocked" { return "warning" }
        return "accent"
    }

    // MARK: Panel grid (compact; unchanged)

    private var grid: some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 8) {
            if !compact { HStack(spacing: 8) {
                if let issueKey {
                    Text(issueKey)
                        .font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(theme.accent.opacity(0.14)))
                        .foregroundStyle(theme.accent)
                }
                Text(L("projects.issue.label")).font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(ramp.ink3)
                Spacer()
            } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 150 : 170), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(Array(fields.enumerated()), id: \.element.id) { i, f in cell(f, focused: cursor == i) }
            }
        }
        .padding(.horizontal, compact ? 0 : 28).padding(.vertical, compact ? 0 : 12)
        .frame(maxWidth: compact ? .infinity : 860, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(compact ? Color.clear : ramp.surface1.opacity(0.55))
        .overlay(alignment: .bottom) { if !compact { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) } }
        .onChange(of: editTick) { _, _ in
            if let cursor, fields.indices.contains(cursor) { begin(fields[cursor]) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("projects.issue.properties"))
    }

    @ViewBuilder
    private func cell(_ f: IssueField, focused: Bool = false) -> some View {
        let ramp = theme.ramp
        HStack(spacing: 6) {
            Image(systemName: f.icon).font(.system(size: 10, weight: .medium)).foregroundStyle(ramp.ink3).frame(width: 14)
            Text(f.label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            if editing == f.key {
                TextField(f.label, text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: LumiType.xs))
                    .focused($focus, equals: f.key)
                    .onSubmit { commit(f) }
                    .onExitCommand { editing = nil }
            } else {
                Text(f.value.isEmpty ? "—" : f.value)
                    .font(.system(size: LumiType.xs, weight: f.key == "status" ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(f.value.isEmpty ? ramp.ink3 : (f.key == "status" ? statusTint(f.value) : ramp.ink1))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous)
            .fill(editing == f.key ? ramp.surface3 : ramp.surface2.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous)
            .stroke(theme.accent.opacity(focused && editing != f.key ? 0.8 : 0), lineWidth: 1.2))
        .contentShape(Rectangle())
        .onTapGesture { begin(f) }
        .help(L("projects.issue.edit_field", f.label.lowercased()))
    }

    private func statusTint(_ s: String) -> Color {
        let l = s.lowercased()
        if ["done", "feito", "concluído", "concluida", "concluída", "fechada", "closed"].contains(l) { return theme.primary }
        if l.contains("bloq") || l == "blocked" { return theme.warning }
        return theme.accent
    }

    private func begin(_ f: IssueField) {
        guard !readOnly else { return }
        text = f.key == "assignee" ? String(f.value.drop(while: { $0 == "@" })) : f.value
        editing = f.key
        focus = f.key
    }

    private func commit(_ f: IssueField) {
        editing = nil
        let raw = text.trimmingCharacters(in: .whitespaces)
        let old = f.key == "assignee" ? String(f.value.drop(while: { $0 == "@" })) : f.value
        if raw != old { onCommit(f.key, raw) }
    }
}
