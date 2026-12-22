import SwiftUI
import LumiKit

/// The content column of the Settings sheet: the rows stacked under the
/// section header, inset by `SettingsMetrics.contentPadding`. Kept in LumiUI
/// so the offscreen tests render the same structure the sheet does
/// (LUMI-198).
public struct SettingsContentStack<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        // a calm list at a reading width (the web's settings `.inner`)
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(.horizontal, SettingsMetrics.contentPadding)
        .padding(.top, 24).padding(.bottom, 80)
        .frame(minWidth: 0, maxWidth: SettingsMetrics.contentMax, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}

/// The chrome of a settings row: no card, a hairline under it (the web's
/// `.row`), the label on the left, the control on the right.
public struct SettingsCard: ViewModifier {
    @Environment(\.theme) private var theme
    public init() {}
    public func body(content: Content) -> some View {
        content
            .padding(.vertical, SettingsMetrics.cardPadding)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.border.opacity(0.6)).frame(height: 1) }
    }
}

public extension View {
    func settingsCard() -> some View { modifier(SettingsCard()) }
}

/// Title + badge + one-line help of a row. The title wraps at word
/// boundaries only (a word that does not fit moves the control under the
/// label, never breaks mid-word), the badge keeps its size.
public struct SettingsRowLabel: View {
    let title: Text
    let help: String
    let badge: String?
    let changed: Bool
    let section: String?
    @Environment(\.theme) private var theme

    public init(title: Text, help: String, badge: String?, changed: Bool = false, section: String? = nil) {
        self.title = title
        self.help = help
        self.badge = badge
        self.changed = changed
        self.section = section
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if changed {
                    Circle().fill(theme.accent).frame(width: 7, height: 7)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                        .accessibilityLabel(L("settings.screen.changed"))
                }
                title
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(theme.text)
                    .layoutPriority(1)
                if let badge {
                    // the source (SPEC-SETTINGS §4): quiet text, no box
                    Text(badge)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.textDim.opacity(0.8))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Text(help)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.textDim)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if let section {
                Text(section)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.textDim.opacity(0.8))
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

/// One registry row of the Settings sheet (label, help, badge and the
/// control for its type). `bookNote` stands in for the control on rows the
/// device cannot write.
public struct SettingsStandardRow<BookNote: View>: View {
    let model: SettingsScreenModel
    let row: SettingRow
    let index: Int
    let showSection: Bool
    let runAction: (String) -> Void
    let bookNote: BookNote
    @Environment(\.theme) private var theme

    public init(model: SettingsScreenModel, row: SettingRow, index: Int, showSection: Bool,
                runAction: @escaping (String) -> Void, @ViewBuilder bookNote: () -> BookNote) {
        self.model = model
        self.row = row
        self.index = index
        self.showSection = showSection
        self.runAction = runAction
        self.bookNote = bookNote()
    }

    private var focused: Bool { model.focus == .options && model.optionIndex == index }
    private var writable: Bool { row.hasScope("device") }

    public var body: some View {
        SettingsRowLayout {
            SettingsRowLabel(
                title: highlighted(model.label(row)),
                help: model.help(row),
                badge: row.type == "action" ? nil
                    : (writable ? L("settings.screen.source.device") : L("settings.screen.source.book")),
                changed: model.isNonDefault(row),
                section: showSection ? model.sectionLabel(row.section) : nil)
        } control: {
            if writable || row.type == "action" { control } else { bookNote }
        }
        .settingsCard()
    }

    /// The match highlight of a search.
    private func highlighted(_ text: String) -> Text {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return Text(text) }
        return Text(text[..<r.lowerBound]) + Text(text[r]).foregroundColor(theme.toneText("accent")).underline() + Text(text[r.upperBound...])
    }

    @ViewBuilder
    private var control: some View {
        switch row.type {
        case "bool":
            Toggle("", isOn: Binding(
                get: { model.value(row.id).boolValue ?? false },
                set: { model.set(row.id, .bool($0)) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityLabel(model.label(row))
        case "enum":
            let vals = row.values.listValue ?? []
            Picker("", selection: Binding<Int>(
                get: { vals.firstIndex(of: model.value(row.id)) ?? 0 },
                set: { if vals.indices.contains($0) { model.set(row.id, vals[$0]) } }
            )) {
                ForEach(Array(vals.enumerated()), id: \.offset) { i, v in
                    Text(SettingsLabels.label(row, v)).tag(i)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityLabel(model.label(row))
        case "int", "float":
            numberControl
        case "action":
            Button(L("settings.screen.run")) { model.focusOption(index); runAction(row.id) }
        case "string":
            Text(model.value(row.id).stringValue ?? "")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        default:
            Color.clear.frame(width: 0, height: 0)
        }
    }

    private var numberControl: some View {
        let range = row.values.mapValue
        let lo = range?["min"]?.doubleValue ?? -.greatestFiniteMagnitude
        let hi = range?["max"]?.doubleValue ?? .greatestFiniteMagnitude
        let step = range?["step"]?.doubleValue ?? 1
        let value = Binding<Double>(
            get: { model.value(row.id).doubleValue ?? 0 },
            set: { model.set(row.id, .number($0), coalesce: true) }
        )
        // the value beside its stepper, one line (the web's `.range`)
        return HStack(spacing: 8) {
            if focused && model.stepperOpen {
                Text(L("settings.screen.stepper"))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.toneText("accent"))
            }
            Text(SettingsLabels.number(row, value.wrappedValue))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(theme.textDim)
                .frame(minWidth: 44, alignment: .trailing)
            Stepper(value: value, in: lo...hi, step: step) {
                Text(SettingsLabels.number(row, value.wrappedValue))
            }
            .labelsHidden()
        }
        .fixedSize()
    }
}

/// A section in the settings sidebar (the web's `.sec`): the UI sans,
/// sentence case, never truncated (a long name wraps), the count of
/// changed rows quiet on the right.
public struct SettingsSectionItem: View {
    let icon: String
    let label: String
    let count: Int
    let selected: Bool
    let focused: Bool
    @Environment(\.theme) private var theme

    /// The SF Symbol of a settings section.
    public static func icon(_ section: String) -> String {
        switch section {
        case "general": return "house"
        case "appearance": return "paintbrush.fill"
        case "editor": return "square.and.pencil"
        case "keyboard": return "command"
        case "books": return "books.vertical"
        case "accounts": return "person.crop.circle"
        case "ai": return "sparkles"
        case "sync": return "arrow.triangle.2.circlepath"
        case "privacy": return "lock.shield"
        default: return "info.circle"
        }
    }

    public init(icon: String, label: String, count: Int, selected: Bool, focused: Bool) {
        self.icon = icon
        self.label = label
        self.count = count
        self.selected = selected
        self.focused = focused
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .frame(width: 16)
                .foregroundStyle(selected ? theme.accent : theme.textDim)
            Text(label)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? theme.text : theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textDim)
                    .accessibilityLabel(L("settings.screen.changed") + " \(count)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? theme.text.opacity(focused ? 0.10 : 0.06) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(focused ? theme.accent.opacity(0.5) : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// The sidebar's head: "Settings" and the key that closes it (Esc), as
/// the web's settings screen; no close glyph.
public struct SettingsSidebarHead: View {
    let close: () -> Void
    @Environment(\.theme) private var theme

    public init(close: @escaping () -> Void) { self.close = close }

    public var body: some View {
        HStack(spacing: 8) {
            Text(L("settings.title"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.text)
            Spacer()
            Text("Esc")
                .font(.system(size: 11))
                .foregroundStyle(theme.textDim.opacity(0.8))
                .onTapGesture(perform: close)
                .accessibilityLabel(L("settings.screen.close"))
                .accessibilityAddTraits(.isButton)
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }
}

/// A section's heading over its rows: sentence case, the UI sans.
public struct SettingsSectionTitle: View {
    let text: String
    @Environment(\.theme) private var theme
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(theme.text)
            .padding(.bottom, 12)
    }
}
