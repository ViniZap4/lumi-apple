import SwiftUI
import LumiKit
import LumiUI

/// The one settings screen (SPEC-SETTINGS §7, wave S2): the sections of the
/// taxonomy on the left, the registry rows of the section on the right, each
/// with its one-line help. Keys follow the `settings` keymap context
/// (SPEC-KEYMAP §4.7) and are interpreted by `SettingsScreenModel`; changes
/// apply as they are made. Anything without a registry row (the theme, the
/// agent tokens, the calendar feed, ...) sits in its section below the rows.
struct SettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var model: SettingsScreenModel?
    @FocusState private var rootFocused: Bool
    @FocusState private var searchFocused: Bool
    @State private var pickSignOut = false
    /// The row whose panel has the keyboard (Enter on it; Esc returns).
    @State private var innerID: String?

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: SettingsMetrics.minSheetWidth, minHeight: 480)
        .background(theme.background)
        // An agent may ask while settings are open (sheet over the shell).
        .overlay { AIConfirmationOverlay() }
        .onAppear {
            if model == nil {
                let m = appState.makeSettingsModel()
                model = m
                consumeLink(m)
            }
            rootFocused = true
        }
        .onChange(of: appState.settingsLinkTick) { _, _ in
            if let model { consumeLink(model) }
        }
        .onChange(of: appState.settingsRevision) { _, _ in model?.reload() }
    }

    private func consumeLink(_ m: SettingsScreenModel) {
        guard let link = appState.takeSettingsLink() else { return }
        m.apply(link: link)
    }

    private var reduceMotion: Bool {
        systemReduceMotion || appState.preferences.motionLevel == .reduced || appState.preferences.reduceMotion
    }

    // MARK: Layout

    @ViewBuilder
    private func content(_ model: SettingsScreenModel) -> some View {
        VStack(spacing: 0) {
            SettingsSplit {
                sidebar(model)
            } content: {
                contentPane(model)
            }
            Divider().background(theme.border)
            footer(model)
        }
        .focusable()
        .focused($rootFocused)
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press, model) }
        .onChange(of: model.searching) { _, on in
            if on { searchFocused = true }
        }
        .confirmationDialog(L("settings.screen.sign_out_which"), isPresented: $pickSignOut) {
            ForEach(signedIn, id: \.key) { acc in
                Button(acc.key.description, role: .destructive) {
                    dismiss()
                    appState.requestSignOut(acc.key)
                }
            }
        }
    }

    private var signedIn: [Account] {
        appState.accounts.accounts.filter { appState.accounts.state($0.key).isSignedIn }
    }

    // MARK: Keys

    private func handle(_ press: KeyPress, _ model: SettingsScreenModel) -> KeyPress.Result {
        // Never inside a text field (the search field has its own handlers).
        guard !searchFocused, innerID == nil else { return .ignored }
        let mods = press.modifiers
        if mods.contains(.command) || mods.contains(.option) { return .ignored }
        let key: SettingsKey
        switch press.key {
        case .upArrow: key = .up
        case .downArrow: key = .down
        case .leftArrow: key = .left
        case .rightArrow: key = .right
        case .return: key = .enter
        case .escape: key = .escape
        case .tab: key = mods.contains(.shift) ? .shiftTab : .tab
        default:
            if mods.contains(.control) {
                guard let c = press.characters.first.map({ Character($0.lowercased()) }) ?? Optional(press.key.character) else { return .ignored }
                key = .ctrl(controlLetter(press, fallback: c))
            } else {
                guard press.characters.count == 1, let c = press.characters.first else { return .ignored }
                key = .char(c)
            }
        }
        let wasPending = model.pendingReset != nil
        let effect = model.press(key)
        switch effect {
        case .none:
            // The legend and the confirm are part of the same state.
            _ = wasPending
        case .close:
            dismiss()
        case .beginSearch:
            searchFocused = true
        case let .editString(id), let .openList(id), let .openPanel(id):
            enterInner(id)
        case .palette:
            leave { appState.openPalette() }
        case .cmdline:
            leave { appState.openPalette(commands: true) }
        case .help:
            leave { appState.showHelp = true }
        case .navBack:
            leave { appState.navBack() }
        case .navForward:
            leave { appState.navForward() }
        case let .hints(split):
            leave { appState.startHints(openElsewhere: split) }
        case let .runAction(id):
            run(action: id, model)
        }
        return .handled
    }

    /// Closes the sheet, then runs `then` (the palette, the help and the
    /// command line live under the sheet).
    private func leave(_ then: @escaping @MainActor () -> Void) {
        dismiss()
        Task { @MainActor in then() }
    }

    /// Hands the keyboard to the panel of a row (`.vimrc`, escape sequences,
    /// the AI and calendar panels, a string field). Esc returns to the list.
    private func enterInner(_ id: String) {
        innerID = id
        rootFocused = false
    }

    private func exitInner() {
        innerID = nil
        rootFocused = true
    }

    /// Control chords arrive as control characters (`⌃R` is U+0012); fold
    /// them back to the letter.
    private func controlLetter(_ press: KeyPress, fallback: Character) -> Character {
        if let u = press.characters.unicodeScalars.first, u.value >= 1, u.value <= 26,
           let l = Unicode.Scalar(u.value + 96) {
            return Character(l)
        }
        return Character(fallback.lowercased())
    }

    private func run(action id: String, _ model: SettingsScreenModel) {
        switch id {
        case "accounts.add":
            appState.openAddServerFromSettings()
        case "accounts.sign-out":
            switch signedIn.count {
            case 0: break
            case 1:
                if let acc = signedIn.first { dismiss(); appState.requestSignOut(acc.key) }
            default: pickSignOut = true
            }
        case "ai.token.create":
            model.focusRow(id)
            appState.aiTokenCreatePending = true
        default:
            break
        }
    }

    // MARK: Sidebar

    @ViewBuilder
    private func sidebar(_ model: SettingsScreenModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill").foregroundStyle(theme.primary)
                Text(L("settings.title"))
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(theme.text.opacity(0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("settings.screen.close"))
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 10)

            searchField(model)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(model.sections.enumerated()), id: \.element) { i, sec in
                        sectionButton(model, index: i, section: sec)
                    }
                }
                .padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.overlayBackground)
    }

    @ViewBuilder
    private func searchField(_ model: SettingsScreenModel) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(theme.textDim)
            TextField(L("settings.screen.search_placeholder"), text: Binding(get: { model.query }, set: { model.setQuery($0) }))
                .textFieldStyle(.plain)
                .font(.system(.callout, design: .monospaced))
                .focused($searchFocused)
                .onSubmit { endSearch(model) }
                .onKeyPress(.escape) {
                    model.setQuery("")
                    endSearch(model)
                    return .handled
                }
            if !model.query.isEmpty {
                Button {
                    model.setQuery("")
                    endSearch(model)
                } label: { Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(theme.textDim) }
                .buttonStyle(.plain)
                .accessibilityLabel(L("settings.screen.clear_search"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.background))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(searchFocused ? theme.accent.opacity(0.6) : theme.border, lineWidth: 0.5))
    }

    private func endSearch(_ model: SettingsScreenModel) {
        model.searching = false
        searchFocused = false
        rootFocused = true
    }

    @ViewBuilder
    private func sectionButton(_ model: SettingsScreenModel, index i: Int, section sec: String) -> some View {
        let selected = model.query.isEmpty && model.sectionIndex == i
        let focused = selected && model.focus == .sections
        let count = model.nonDefaultCount(sec)
        Button {
            model.selectSection(i)
            rootFocused = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: Self.icon(sec))
                    .frame(width: 18)
                    .foregroundStyle(selected ? theme.accent : theme.text.opacity(0.75))
                Text(model.sectionLabel(sec))
                    .font(.system(.body, design: .monospaced).weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.accent : theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(theme.text.opacity(0.7))
                        .accessibilityLabel(L("settings.screen.changed") + " \(count)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(selected ? theme.accent.opacity(focused ? 0.26 : 0.14) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(focused ? theme.accent.opacity(0.7) : (selected ? theme.accent.opacity(0.3) : Color.clear), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    static func icon(_ section: String) -> String {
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

    // MARK: Right pane

    @ViewBuilder
    private func contentPane(_ model: SettingsScreenModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(model)
                    if let n = model.notice {
                        Text(n == "unknown-setting" ? L("settings.screen.unknown") : n)
                            .font(.callout)
                            .foregroundStyle(theme.warning)
                    }
                    let ids = model.optionIDs
                    if ids.isEmpty {
                        Text(model.query.isEmpty ? L("settings.screen.empty_section") : L("settings.screen.no_matches"))
                            .font(.callout)
                            .foregroundStyle(theme.text.opacity(0.7))
                    }
                    ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                        if let row = model.registry.byID[id] {
                            SettingRowCard(model: model, row: row, index: i, showSection: !model.query.isEmpty,
                                           reduceMotion: reduceMotion, runAction: { run(action: $0, model) },
                                           takeFocus: { rootFocused = true },
                                           inner: innerID == id, exitInner: exitInner)
                                .id(id)
                        } else if model.isExtra(id) {
                            ExtraRowCard(model: model, id: id, index: i, inner: innerID == id, exitInner: exitInner,
                                         takeFocus: { rootFocused = true }, enter: { enterInner(id) })
                                .id(id)
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.optionIndex) { _, _ in scroll(proxy, model) }
            .onChange(of: model.focus) { _, _ in scroll(proxy, model) }
            .onChange(of: model.flashTick) { _, _ in
                if let id = model.flashID {
                    if reduceMotion { proxy.scrollTo(id, anchor: .center) }
                    else { withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, _ model: SettingsScreenModel) {
        guard model.focus == .options, model.optionIDs.indices.contains(model.optionIndex) else { return }
        let id = model.optionIDs[model.optionIndex]
        if reduceMotion { proxy.scrollTo(id) } else { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
    }

    @ViewBuilder
    private func header(_ model: SettingsScreenModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.query.isEmpty, let sec = model.currentSection {
                let n = model.nonDefaultCount(sec)
                Text(model.sectionLabel(sec).lowercased() + (n > 0 ? " · \(n)" : ""))
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
            } else {
                Text(L("settings.screen.search_placeholder").lowercased())
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                Text("“\(model.query)” · \(model.optionIDs.count)")
                    .font(.caption)
                    .foregroundStyle(theme.text.opacity(0.65))
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: Footer

    @ViewBuilder
    private func footer(_ model: SettingsScreenModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let target = model.pendingReset {
                HStack(spacing: 10) {
                    Text(confirmText(model, target))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(theme.warning)
                    Spacer()
                    Button(L("settings.legend.confirm")) { model.confirmReset(); rootFocused = true }
                    Button(L("settings.legend.cancel")) { model.cancelReset(); rootFocused = true }
                }
            }
            Text(legend(model))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.7))
                .accessibilityLabel(L("settings.screen.legend"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.overlayBackground)
    }

    private func confirmText(_ model: SettingsScreenModel, _ t: SettingsScreenModel.ResetTarget) -> String {
        switch t {
        case let .row(id):
            return L("settings.screen.confirm_row", model.registry.byID[id].map(model.label) ?? id)
        case let .section(s):
            return L("settings.screen.confirm_section", model.confirmCount(), model.sectionLabel(s))
        }
    }

    private func legend(_ model: SettingsScreenModel) -> String {
        model.legendKeys.map { "\($0.key) \(L("settings.legend." + $0.action))" }.joined(separator: " · ")
    }
}

// MARK: - Row

/// One registry row: non-default dot, label, one-line help, the control,
/// and the source badge. Highlights when focused and flashes once when its
/// value changes (never under Reduce Motion).
private struct SettingRowCard: View {
    let model: SettingsScreenModel
    let row: SettingRow
    let index: Int
    let showSection: Bool
    let reduceMotion: Bool
    let runAction: (String) -> Void
    let takeFocus: () -> Void
    let inner: Bool
    let exitInner: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var flash = false

    private var focused: Bool { model.focus == .options && model.optionIndex == index }
    private var writable: Bool { row.hasScope("device") }

    var body: some View {
        Group {
            switch row.id {
            case "editor.vimrc": VimrcEditorRow(prefs: appState.preferences)
            case "editor.escape-sequences": EscapeSequencesRow(prefs: appState.preferences)
            case "books.task-statuses": TaskStatusSettingsView()
            default: standard
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(focused ? theme.accent.opacity(0.85) : Color.clear, lineWidth: 1.25))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(theme.accent.opacity(flash ? 0.18 : 0)).allowsHitTesting(false))
        .contentShape(Rectangle())
        .onTapGesture { model.focusOption(index); takeFocus() }
        .keyboardHandoff(active: inner, exit: exitInner)
        .onChange(of: model.flashTick) { _, _ in
            guard model.flashID == row.id else { return }
            // The remote-edit flash; Reduce Motion removes it.
            guard !reduceMotion else { return }
            flash = true
            withAnimation(.easeOut(duration: 0.22)) { flash = false }
        }
        .accessibilityElement(children: .contain)
    }

    private var standard: some View {
        SettingsRowLayout {
            labelColumn
        } control: {
            if writable || row.type == "action" { control } else { bookNote }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.overlayBackground))
    }

    private var labelColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if model.isNonDefault(row) {
                    Circle().fill(theme.accent).frame(width: 7, height: 7)
                        .accessibilityLabel(L("settings.screen.changed"))
                }
                highlighted(model.label(row))
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                badge
            }
            Text(model.help(row))
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            if showSection {
                Text(model.sectionLabel(row.section))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.55))
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        if row.type != "action" {
            Text(writable ? L("settings.screen.source.device") : L("settings.screen.source.book"))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.65))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(theme.border, lineWidth: 0.5))
        }
    }

    /// The match highlight of a search.
    private func highlighted(_ text: String) -> Text {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return Text(text) }
        return Text(text[..<r.lowerBound]) + Text(text[r]).foregroundColor(theme.accent).underline() + Text(text[r.upperBound...])
    }

    private var bookNote: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(L("settings.screen.book_row"))
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.7))
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 220, alignment: .trailing)
            if appState.openBook != nil {
                Button(L("menu.book_settings")) {
                    appState.showSettings = false
                    Task { @MainActor in appState.showBookSettings = true }
                }
            }
        }
    }

    // MARK: Controls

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
            .frame(maxWidth: 220)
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
            EmptyView()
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

/// A row with no registry row: the theme (cycles on `l`), the calendar feed
/// and the AI panels (Enter hands them the keyboard, Esc takes it back).
private struct ExtraRowCard: View {
    let model: SettingsScreenModel
    let id: String
    let index: Int
    let inner: Bool
    let exitInner: () -> Void
    let takeFocus: () -> Void
    let enter: () -> Void
    @Environment(\.theme) private var theme

    private var focused: Bool { model.focus == .options && model.optionIndex == index }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch id {
            case "x.theme": ThemeRow()
            case "x.calendar": CalendarSettingsView()
            case "x.ai.inapp": InAppAISettingsSection()
            case "x.ai.agents": AIAgentsSettingsView()
            default: EmptyView()
            }
            if focused && !inner && id != "x.theme" {
                Text(L("settings.screen.enter_panel"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.accent)
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(focused ? theme.accent.opacity(0.85) : Color.clear, lineWidth: 1.25))
        .contentShape(Rectangle())
        .onTapGesture { model.focusOption(index); takeFocus() }
        .keyboardHandoff(active: inner, exit: exitInner)
    }
}

extension View {
    /// Moves the key view into this row while `active` and maps Esc to `exit`.
    func keyboardHandoff(active: Bool, exit: @escaping () -> Void) -> some View {
        background(KeyViewHandoff(active: active)).onExitCommand(perform: exit)
    }
}

#if canImport(AppKit)
import AppKit

/// Hands the keyboard to the controls of the row's panel without relying on
/// the system key-view loop (buttons, pop-ups and steppers only join it with
/// "Full Keyboard Access" on). The anchor sits behind the row; the controls
/// whose frame lies inside it are the panel. On activation the first one
/// takes focus, and while active Tab / Shift-Tab walk them in reading order
/// (wrapping), so the panel is operable on a default Mac. Space and Return
/// act on the focused control natively; Esc is the row's exit command.
private struct KeyViewHandoff: NSViewRepresentable {
    let active: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.anchor = view
        if active {
            guard !context.coordinator.handed else { return }
            context.coordinator.handed = true
            DispatchQueue.main.async { context.coordinator.begin() }
        } else {
            context.coordinator.end()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.end() }

    @MainActor
    final class Coordinator {
        var handed = false
        weak var anchor: NSView?
        private var monitor: Any?

        func begin() {
            guard handed else { return }
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, self.handed, event.keyCode == 48,
                          event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
                    return self.tab(backward: event.modifierFlags.contains(.shift)) ? nil : event
                }
            }
            _ = focus(step: nil, backward: false)
        }

        func end() {
            handed = false
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// The panel's controls in reading order.
        private func controls() -> [NSView] {
            guard let anchor, let window = anchor.window, let root = window.contentView else { return [] }
            let box = flip(anchor.convert(anchor.bounds, to: nil), in: window)
            var found: [NSView] = []
            func walk(_ v: NSView) {
                if v.isHidden || v.alphaValue == 0 { return }
                if let c = v as? NSControl, !(c is NSScroller), c.isEnabled, !c.isHiddenOrHasHiddenAncestor,
                   (c as? NSTextField).map({ $0.isEditable }) ?? true {
                    found.append(c)
                    if c is NSPopUpButton || c is NSSegmentedControl { return }
                }
                v.subviews.forEach(walk)
            }
            walk(root)
            let frames = found.map { flip($0.convert($0.bounds, to: nil), in: window) }
            let inBox = PanelFocusOrder.inside(frames, container: box)
            let ordered = PanelFocusOrder.order(inBox.map { frames[$0] }).map { found[inBox[$0]] }
            return ordered
        }

        private func flip(_ r: NSRect, in window: NSWindow) -> CGRect {
            CGRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height)
        }

        private func current(in list: [NSView], window: NSWindow) -> Int? {
            var r: NSResponder? = window.firstResponder
            if let tv = r as? NSTextView, tv.isFieldEditor, let owner = tv.delegate as? NSView { r = owner }
            guard let v = r as? NSView else { return nil }
            return list.firstIndex { $0 === v || v.isDescendant(of: $0) }
        }

        private func tab(backward: Bool) -> Bool {
            guard let window = anchor?.window else { return false }
            let list = controls()
            guard !list.isEmpty else { return false }
            // Only while the focus is inside this panel (or nowhere in the window).
            let cur = current(in: list, window: window)
            if cur == nil, let fr = window.firstResponder as? NSView, fr !== window.contentView,
               !(window.firstResponder is NSWindow) { return false }
            return focus(step: cur, backward: backward)
        }

        private func focus(step current: Int?, backward: Bool) -> Bool {
            guard let window = anchor?.window else { return false }
            let list = controls()
            guard var i = PanelFocusOrder.step(count: list.count, current: current, backward: backward) else { return false }
            // A control may refuse (disabled by state): try the following ones.
            for _ in list.indices {
                if window.makeFirstResponder(list[i]) { return true }
                guard let n = PanelFocusOrder.step(count: list.count, current: i, backward: backward) else { return false }
                i = n
            }
            return false
        }
    }
}
#else
private struct KeyViewHandoff: View { let active: Bool; var body: some View { EmptyView() } }
#endif

/// The theme picker: the app's colour theme has no registry row yet.
private struct ThemeRow: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var bound = appState
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("settings.appearance.theme"))
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                Text(L("settings.appearance.theme.detail"))
                    .font(.caption)
                    .foregroundStyle(theme.text.opacity(0.7))
            }
            Spacer(minLength: 12)
            Picker("", selection: $bound.theme) {
                ForEach(LumiTheme.allCases) { t in Text(t.label).tag(t) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 220)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.overlayBackground))
    }
}

private extension LumiTheme {
    var label: String {
        rawValue
            .replacingOccurrences(of: "-", with: " ")
            .capitalizedFirst()
    }
}

private extension String {
    func capitalizedFirst() -> String {
        guard let first = self.first else { return self }
        return first.uppercased() + dropFirst()
    }
}

/// Insert-mode escape sequences (`jk`, `ff`), same rules as the web.
private struct EscapeSequencesRow: View {
    @Bindable var prefs: LumiPreferences
    @Environment(\.theme) private var theme
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.vim.escape.title"))
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .foregroundStyle(theme.text)
            Text(L("settings.vim.escape.detail", EscapeSequences.maxCount))
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.7))
            HStack(spacing: 6) {
                ForEach(prefs.escapeSequences, id: \.self) { seq in
                    HStack(spacing: 4) {
                        Text(seq).font(.system(.callout, design: .monospaced))
                        Button {
                            prefs.escapeSequences.removeAll { $0 == seq }
                        } label: { Image(systemName: "xmark").font(.caption2) }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).stroke(theme.border, lineWidth: 0.5))
                }
                TextField(L("settings.vim.escape.add"), text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .frame(width: 90)
                    .onSubmit(add)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(theme.error)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.overlayBackground))
    }

    private func add() {
        switch EscapeSequences.validate(draft) {
        case let .success(v):
            if prefs.escapeSequences.count >= EscapeSequences.maxCount {
                error = L("settings.vim.escape.max", EscapeSequences.maxCount)
                return
            }
            if !prefs.escapeSequences.contains(v) { prefs.escapeSequences.append(v) }
            draft = ""
            error = nil
        case let .failure(e):
            error = e.message
        }
    }
}

/// Per-device `.vimrc` editor: live per-line diagnostics while typing,
/// applied to every editor on Save (web parity). The text is parsed by
/// `Vimrc` — a safe subset that never executes anything.
private struct VimrcEditorRow: View {
    @Bindable var prefs: LumiPreferences
    @Environment(\.theme) private var theme
    @State private var draft = ""
    @State private var loaded = false

    var body: some View {
        let parsed = Vimrc.parse(draft)
        let dirty = draft != prefs.vimrc
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(".vimrc")
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                Spacer()
                Text(dirty ? L("settings.vimrc.unsaved") : L("settings.vimrc.applied"))
                    .font(.caption)
                    .foregroundStyle(dirty ? theme.warning : theme.textDim)
            }
            Text(L("settings.vimrc.detail"))
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $draft)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 150, maxHeight: 260)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.background))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.border, lineWidth: 0.5))
            if !parsed.diagnostics.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(parsed.diagnostics.enumerated()), id: \.offset) { _, d in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("L\(d.line)")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(theme.textDim)
                                .frame(minWidth: 30, alignment: .trailing)
                            Text(d.severity.rawValue)
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(color(d.severity))
                            Text(d.message)
                                .font(.caption)
                                .foregroundStyle(theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Button(L("settings.vimrc.save")) { prefs.vimrc = draft }
                    .disabled(!dirty)
                    .keyboardShortcut("s", modifiers: .command)
                Button(L("settings.vimrc.revert")) { draft = prefs.vimrc }
                    .disabled(!dirty)
                Button(L("settings.vimrc.example")) { draft = Vimrc.example }
                    .disabled(!draft.isEmpty)
                Spacer()
                Text(L("settings.vimrc.mappings", parsed.maps.count) + " · " + L("settings.vimrc.leader", parsed.leader) + (parsed.errorCount > 0 ? " · " + L("settings.vimrc.errors", parsed.errorCount) : ""))
                    .font(.caption)
                    .foregroundStyle(parsed.errorCount > 0 ? theme.error : theme.textDim)
            }
            .font(.callout)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.overlayBackground))
        .onAppear {
            if !loaded {
                draft = prefs.vimrc
                loaded = true
            }
        }
    }

    private func color(_ s: VimrcDiagnostic.Severity) -> Color {
        switch s {
        case .error: return theme.error
        case .warning: return theme.warning
        case .info: return theme.info
        }
    }
}
