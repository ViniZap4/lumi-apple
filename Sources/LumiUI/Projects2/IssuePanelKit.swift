import SwiftUI
import LumiKit

// The shared pieces of both panel shapes (SPEC-QUADRO-VIVO §11): a note
// issue ("the panel is the note") and a card / issue without its own note
// (the card panel). Same chrome, header, property chips, body with tasks
// as rows inside it, section heads and chips, so the two shapes look and
// key the same. Colours are theme tones only.

/// The floating panel's chrome: rounded, hairline (accent when focused), shadow.
struct IPChrome<Content: View>: View {
    var focused: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: CGFloat(PanelLayout.cornerRadius), style: .continuous).fill(theme.background))
            .overlay(RoundedRectangle(cornerRadius: CGFloat(PanelLayout.cornerRadius), style: .continuous)
                .strokeBorder(focused ? theme.primary.opacity(0.6) : theme.text.opacity(0.12), lineWidth: focused ? 1 : 0.5))
            .clipShape(RoundedRectangle(cornerRadius: CGFloat(PanelLayout.cornerRadius), style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
    }
}

/// A small icon button of the panel's top bar.
struct IPBarButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 11
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).foregroundStyle(theme.ramp.ink3)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

/// A section head ("DAQUI VAI PARA", "COMENTÁRIOS · 3").
struct IPHead: View {
    let text: String
    var trailing: AnyView?
    @Environment(\.theme) private var theme

    init(_ text: String, trailing: AnyView? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text.uppercased())
                .font(.system(size: 10.5, design: .monospaced)).tracking(0.8)
                .foregroundStyle(theme.ramp.ink3)
            Spacer(minLength: 0)
            if let trailing { trailing }
        }
        .padding(.top, 18).padding(.bottom, 7)
    }
}

/// The status pill (stage tone).
struct IPStatusPill: View {
    let name: String
    let symbol: String
    let tone: String
    @Environment(\.theme) private var theme

    var body: some View {
        let c = theme.toneIcon(tone)
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
            Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(c)
        .padding(.horizontal, 7).frame(height: 18)
        .background(Capsule().fill(c.opacity(0.12)))
    }
}

/// The segmented progress bar and its one-line summary
/// ("1/3 · 1 fazendo · 1 atrasada · 1 cancelada"); text always present.
struct IPProgressLine: View {
    let counts: QVTaskCounts
    let late: Int
    @Environment(\.theme) private var theme

    var body: some View {
        let c = counts
        HStack(spacing: 10) {
            GeometryReader { g in
                let total = max(1, CGFloat(c.total))
                let gaps = CGFloat(max(0, [c.done, c.doing, c.todo].filter { $0 > 0 }.count - 1)) * 2
                let w = max(0, g.size.width - gaps)
                HStack(spacing: 2) {
                    if c.done > 0 { Capsule().fill(theme.toneSlot("success")).frame(width: w * CGFloat(c.done) / total) }
                    if c.doing > 0 { Capsule().fill(theme.toneSlot("accent")).frame(width: w * CGFloat(c.doing) / total) }
                    if c.todo > 0 { Capsule().fill(theme.ramp.ink3.opacity(0.45)).frame(width: w * CGFloat(c.todo) / total) }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(width: 84, height: 5)
            HStack(spacing: 0) {
                Text("\(c.done)/\(c.total)").foregroundStyle(theme.toneIcon("success"))
                if c.doing > 0 { sep; Text(L("projects2.flow.doing", c.doing)).foregroundStyle(theme.toneIcon("accent")) }
                if late > 0 { sep; Text(P2FlowText.late(late)).foregroundStyle(theme.toneIcon("warning")) }
                if c.canceled > 0 { sep; Text(L("projects2.flow.canceled_n", c.canceled)).foregroundStyle(theme.ramp.ink3) }
            }
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("projects2.flow.progress_a11y", c.done, c.total))
    }

    private var sep: some View { Text(" · ").foregroundStyle(theme.ramp.ink3) }
}

/// A property chip: "Tipo  Funcionalidade"; focused = the row under the cursor.
struct IPPropChip: View {
    let label: String
    let value: String
    var focused = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(theme.ramp.ink3)
            Text(value).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(theme.ramp.ink1).lineLimit(1)
        }
        .padding(.horizontal, 8).frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused ? theme.primary.opacity(0.14) : theme.ramp.surface3))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(focused ? theme.primary.opacity(0.55) : .clear, lineWidth: 1))
    }
}

/// A date / recurrence / priority chip (no emoji: an SF Symbol and the
/// localized value; overdue in the warning tone with a ⚠ glyph, §7).
struct IPDateChip: View {
    let chip: PanelDateChip
    let today: String
    @Environment(\.theme) private var theme

    var body: some View {
        let tone: Color = chip.late ? theme.toneIcon("warning") : theme.ramp.ink3
        HStack(spacing: 3) {
            Image(systemName: chip.late ? "exclamationmark.triangle.fill" : Self.symbol(chip.field)).font(.system(size: 9, weight: .semibold))
            Text(Self.label(chip, today: today)).font(.system(size: 10.5, design: .monospaced)).lineLimit(1)
        }
        .foregroundStyle(tone)
        .padding(.horizontal, 5).frame(height: 17)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(chip.late ? tone.opacity(0.12) : theme.ramp.surface3))
        .help(Self.help(chip.field))
        .fixedSize()
    }

    static func symbol(_ field: String) -> String {
        switch field {
        case "due": return DateIcon.due.symbol
        case "scheduled": return DateIcon.scheduled.symbol
        case "start": return DateIcon.start.symbol
        case "recurrence": return DateIcon.recurrence.symbol
        case "remind": return DateIcon.remind.symbol
        case "priority": return "flag.fill"
        default: return DateIcon.due.symbol
        }
    }

    static func help(_ field: String) -> String {
        switch field {
        case "due": return DateIcon.due.label
        case "scheduled": return DateIcon.scheduled.label
        case "start": return DateIcon.start.label
        case "recurrence": return DateIcon.recurrence.label
        case "remind": return DateIcon.remind.label
        default: return L("projects2.field.priority")
        }
    }

    static func label(_ c: PanelDateChip, today: String) -> String {
        switch c.field {
        case "recurrence": return KanbanCardDetail.ruleLabel(c.value)
        case "priority": return c.value.uppercased()
        case "remind":
            let day = String(c.value.prefix(10))
            let time = c.value.count > 11 ? " " + c.value.dropFirst(11) : ""
            return KanbanCardMeta.dueLabel(day, today: today) + time
        default: return KanbanCardMeta.dueLabel(c.value, today: today)
        }
    }
}

/// Inline markdown of a task's text (links and code as the reader shows them).
enum IPInline {
    static func text(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// One task of the body, drawn in place inside it (§11): the status glyph
/// (click = the click cycle, right-click = the status picker), the text,
/// its date chips and the overdue mark. The row under the cursor carries
/// the accent ring.
struct IPTaskRow: View {
    let task: P2PanelTask
    let today: String
    var focused = false
    var editable = true
    let cycle: () -> Void
    let pick: (TaskStatusChange) -> Void
    let focus: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let dim = task.category == "done" || task.category == "canceled"
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { focus(); if editable { cycle() } } label: {
                TaskStatusGlyph(symbol: task.marker, modifier: task.modifier, size: 13)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            .help(L("projects2.ipanel.task_cycle_help"))
            Text(IPInline.text(task.text.isEmpty ? " " : task.text))
                .font(.system(size: LumiType.sm))
                .foregroundStyle(dim ? ramp.ink3 : ramp.ink1)
                .strikethrough(task.category == "canceled" || task.category == "done", color: ramp.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !task.chips.isEmpty {
                HStack(spacing: 4) {
                    ForEach(task.chips, id: \.self) { IPDateChip(chip: $0, today: today) }
                }
            }
        }
        .padding(.leading, CGFloat(task.depth) * 18)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused ? theme.accent.opacity(0.08) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(focused ? theme.accent.opacity(0.55) : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { focus() }
        .contextMenu {
            if editable { TaskStatusPickerItems(symbol: task.marker, modifier: task.modifier, pick: pick) }
        }
    }
}

/// The body of either shape: prose rendered by the shared renderer and
/// the tasks as interactive rows in their place. No edit mode is needed
/// to toggle a task; the prose opens the editor (`e` / `i`).
struct IPBody: View {
    let segments: [PanelBodySegment]
    let tasks: [P2PanelTask]
    let today: String
    var focusedTask: Int?
    var editable = true
    var hintPrefix: String?
    var emptyText: String
    let cycle: (Int) -> Void
    let pick: (Int, TaskStatusChange) -> Void
    let focus: (Int) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        if segments.isEmpty {
            Text(emptyText)
                .font(.system(size: LumiType.sm)).foregroundStyle(theme.ramp.ink3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, s in
                    switch s {
                    case let .prose(text):
                        CompactProse(text: text, scale: 0.9)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case let .task(i):
                        if tasks.indices.contains(i) {
                            row(i).id("row-task-\(i)")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ i: Int) -> some View {
        let r = IPTaskRow(task: tasks[i], today: today, focused: focusedTask == i, editable: editable,
                          cycle: { cycle(i) }, pick: { pick(i, $0) }, focus: { focus(i) })
        if let hintPrefix {
            r.lumiHintTarget("\(hintPrefix).task.\(i)", action: { cycle(i) })
        } else {
            r
        }
    }
}

/// A row of the flow strip / supporting notes / actions: a key cap, a
/// label, focus ring.
struct IPActionRow<Leading: View>: View {
    var key: String?
    let title: String
    var focused = false
    var tone: String?
    @ViewBuilder var leading: () -> Leading
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading()
                Text(title).font(.system(size: LumiType.xs))
                    .foregroundStyle(tone.map { theme.toneIcon($0) } ?? theme.ramp.ink1)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let key { P2Kbd(key) }
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused ? theme.accent.opacity(0.08) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(focused ? theme.accent.opacity(0.55) : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
