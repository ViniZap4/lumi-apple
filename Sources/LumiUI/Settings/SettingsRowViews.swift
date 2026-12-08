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
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(SettingsMetrics.contentPadding)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

/// The card chrome of a settings row.
public struct SettingsCard: ViewModifier {
    @Environment(\.theme) private var theme
    public init() {}
    public func body(content: Content) -> some View {
        content
            .padding(SettingsMetrics.cardPadding)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.overlayBackground))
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
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                    .layoutPriority(1)
                if let badge {
                    Text(badge)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(theme.text.opacity(0.65))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(theme.border, lineWidth: 0.5))
                }
            }
            Text(help)
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            if let section {
                Text(section)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.55))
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
        return Text(text[..<r.lowerBound]) + Text(text[r]).foregroundColor(theme.accent).underline() + Text(text[r.upperBound...])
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
        return VStack(alignment: .trailing, spacing: 4) {
            Stepper(value: value, in: lo...hi, step: step) {
                Text(SettingsLabels.number(row, value.wrappedValue))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(theme.text)
                    .frame(minWidth: 90, alignment: .trailing)
            }
            .labelsHidden()
            if focused && model.stepperOpen {
                Text(L("settings.screen.stepper"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.accent)
            } else {
                Text(SettingsLabels.number(row, value.wrappedValue))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.8))
            }
        }
    }
}
