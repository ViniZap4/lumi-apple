import SwiftUI
import LumiKit
import LumiUI

/// Two-pane settings: sections list on the left, current section's controls
/// on the right. Matches the macOS System Settings convention and gives
/// future sections room to grow without scrolling-through-everything.
struct SettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    enum Section: String, CaseIterable, Identifiable {
        case general, appearance, editor, vim, navigation, chrome, calendar, tasks, ai
        var id: String { rawValue }
        var label: String {
            switch self {
            case .general: return L("settings.section.general")
            case .appearance: return L("settings.section.appearance")
            case .editor: return L("settings.section.editor")
            case .vim: return L("settings.section.vim")
            case .navigation: return L("settings.section.navigation")
            case .chrome: return L("settings.section.chrome")
            case .calendar: return L("settings.section.calendar")
            case .tasks: return L("settings.section.tasks")
            case .ai: return L("settings.section.ai")
            }
        }
        var icon: String {
            switch self {
            case .general: return "house"
            case .appearance: return "paintbrush.fill"
            case .editor: return "square.and.pencil"
            case .vim: return "command"
            case .navigation: return "rectangle.3.group"
            case .chrome: return "macwindow"
            case .calendar: return "calendar"
            case .tasks: return "checklist"
            case .ai: return "sparkles"
            }
        }
    }

    @State private var selected: Section = .general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().background(theme.border)
            contentPane
        }
        .frame(minWidth: 680, minHeight: 520)
        .background(theme.background)
        .overlay(alignment: .topTrailing) {
            Button(action: { dismiss() }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    // textDim was nearly invisible on light themes;
                    // dial up to 60 % text so the dismiss target is
                    // findable everywhere without screaming.
                    .foregroundStyle(theme.text.opacity(0.6))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(12)
        }
        // An agent may ask while settings are open (sheet over the shell).
        .overlay { AIConfirmationOverlay() }
    }

    // MARK: - Sidebar

    @ViewBuilder
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .foregroundStyle(theme.primary)
                Text(L("settings.title"))
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ForEach(Section.allCases) { section in
                let isSelected = selected == section
                Button {
                    selected = section
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.icon)
                            .frame(width: 18)
                            // Subtle accent treatment instead of fully-
                            // filled accent + theme.background text. The
                            // previous combo produced weak perceptual
                            // contrast on saturated-accent themes like
                            // tokyo-night (light-cyan accent + dark-navy
                            // text reads as a low-vibration pair even
                            // though the hex values pass a strict ratio).
                            .foregroundStyle(isSelected ? theme.accent : theme.text.opacity(0.75))
                        Text(section.label)
                            .font(.system(.body, design: .monospaced).weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? theme.accent : theme.text)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isSelected ? theme.accent.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(isSelected ? theme.accent.opacity(0.45) : Color.clear, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }
            Spacer()
        }
        .frame(width: 200, alignment: .topLeading)
        .background(theme.overlayBackground)
    }

    // MARK: - Content pane

    @ViewBuilder
    private var contentPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                sectionHeader
                switch selected {
                case .general: generalSection
                case .appearance: appearanceSection
                case .editor: editorSection
                case .vim: vimSection
                case .navigation: navigationSection
                case .chrome: chromeSection
                case .calendar: CalendarSettingsView()
                case .tasks: TaskStatusSettingsView()
                case .ai:
                    InAppAISettingsSection()
                    Hairline()
                    AIAgentsSettingsView()
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var sectionHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(selected.label.lowercased())
                .font(.system(.title2, design: .monospaced).weight(.semibold))
                .foregroundStyle(theme.text)
            // Subtitle moved from `theme.textDim` to dimmed `theme.text`
            // so the breadcrumb-style hint stays legible on light themes.
            Text(headerSubtitle)
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.65))
        }
        .padding(.bottom, 8)
    }

    private var headerSubtitle: String {
        switch selected {
        case .general: return L("settings.subtitle.general")
        case .appearance: return L("settings.subtitle.appearance")
        case .editor: return L("settings.subtitle.editor")
        case .vim: return L("settings.subtitle.vim")
        case .navigation: return L("settings.subtitle.navigation")
        case .chrome: return L("settings.subtitle.chrome")
        case .calendar: return L("settings.subtitle.calendar")
        case .tasks: return L("settings.subtitle.tasks")
        case .ai: return L("settings.subtitle.ai")
        }
    }

    // MARK: - Sections
    //
    // Each section grabs @Bindable inside its own scope so the row-level
    // `$prefs.field` returns a real `Binding`. Trying to pass `Bindable<T>`
    // across function boundaries crosses the wires — Bindable is the
    // *property-wrapper* projection, not a Binding, and the row helpers
    // (Toggle, Picker, Stepper) need a concrete Binding<Field>.

    /// Geral (HOME.md, owner 2026-12-03): L("settings.general.on_launch") and "Ao
    /// abrir um livro". Deep links (lumi://open) always open their target.
    @ViewBuilder
    private var generalSection: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 14) {
            // "Idioma / Language" (i18n): automatic follows the system
            // (pt* → pt-BR, else English); applies live.
            pickerRow(
                title: L("settings.language.title"),
                detail: L("settings.language.detail"),
                selection: $prefs.language,
                options: LumiLanguage.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.general.on_launch"),
                detail: L("settings.general.on_launch.detail"),
                selection: $prefs.onLaunch,
                options: LaunchTarget.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.general.on_book_open"),
                detail: L("settings.general.on_book_open.detail"),
                selection: $prefs.onBookOpen,
                options: BookOpenTarget.allCases,
                label: { $0.label }
            )
        }
    }

    @ViewBuilder
    private var appearanceSection: some View {
        @Bindable var prefs = appState.preferences
        @Bindable var bound = appState
        VStack(alignment: .leading, spacing: 14) {
            pickerRow(
                title: L("settings.appearance.mode"),
                detail: L("settings.appearance.mode.detail"),
                selection: $prefs.themeMode,
                options: LumiPreferences.ThemeMode.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.appearance.theme"),
                detail: L("settings.appearance.theme.detail"),
                selection: $bound.theme,
                options: LumiTheme.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.appearance.reading_font"),
                detail: L("settings.appearance.reading_font.detail"),
                selection: $prefs.readingFontFamily,
                options: LumiPreferences.ReadingFontFamily.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.appearance.divider"),
                detail: L("settings.appearance.divider.detail"),
                selection: $prefs.hrStyle,
                options: MarkdownHrStyle.allCases,
                label: { $0.label }
            )
            toggleRow(
                title: L("settings.appearance.favicons"),
                detail: L("settings.appearance.favicons.detail"),
                isOn: $prefs.showLinkFavicons
            )
            toggleRow(
                title: L("settings.appearance.animate"),
                detail: L("settings.appearance.animate.detail"),
                isOn: $prefs.contentAnimations
            )
            pickerRow(
                title: L("settings.appearance.motion"),
                detail: L("settings.appearance.motion.detail"),
                selection: $prefs.motionLevel,
                options: MotionLevel.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.appearance.reading_width"),
                detail: L("settings.appearance.reading_width.detail"),
                selection: $prefs.readingMeasure,
                options: ReadingMeasure.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.appearance.density"),
                detail: L("settings.appearance.density.detail"),
                selection: $prefs.density,
                options: ShellDensity.allCases,
                label: { $0.label }
            )
        }
    }

    @ViewBuilder
    private var editorSection: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 14) {
            pickerRow(
                title: L("settings.editor.open_mode"),
                detail: L("settings.editor.open_mode.detail"),
                selection: $prefs.defaultOpenMode,
                options: LumiPreferences.DefaultOpenMode.allCases,
                label: { $0.label }
            )
            pickerRow(
                title: L("settings.editor.edit_mode"),
                detail: L("settings.editor.edit_mode.detail"),
                selection: $prefs.editMode,
                options: LumiPreferences.EditMode.allCases,
                label: { $0.label }
            )
            stepperRow(
                title: L("settings.editor.font_size"),
                detail: L("settings.editor.font_size.detail"),
                value: $prefs.editorFontSize,
                in: 11.0...22.0,
                step: 1.0,
                format: { String(format: "%.0f pt", $0) }
            )
            toggleRow(
                title: L("settings.editor.line_numbers"),
                detail: L("settings.editor.line_numbers.detail"),
                isOn: $prefs.showLineNumbers
            )
            toggleRow(
                title: L("settings.editor.relative_numbers"),
                detail: L("settings.editor.relative_numbers.detail"),
                isOn: $prefs.relativeLineNumbers
            )
            toggleRow(
                title: L("settings.editor.numbers_live"),
                detail: L("settings.editor.numbers_live.detail"),
                isOn: $prefs.lineNumbersInLive
            )
            toggleRow(
                title: L("settings.editor.suggest_source"),
                detail: L("settings.editor.suggest_source.detail"),
                isOn: $prefs.suggestInSource
            )
            toggleRow(
                title: L("settings.editor.suggest_live"),
                detail: L("settings.editor.suggest_live.detail"),
                isOn: $prefs.suggestInLive
            )
            toggleRow(
                title: L("settings.editor.suggest_words"),
                detail: L("settings.editor.suggest_words.detail"),
                isOn: $prefs.suggestWords
            )
            toggleRow(
                title: L("settings.editor.snippets"),
                detail: L("settings.editor.snippets.detail"),
                isOn: $prefs.suggestSnippets
            )
            toggleRow(
                title: L("settings.editor.closers"),
                detail: L("settings.editor.closers.detail"),
                isOn: $prefs.suggestClosers
            )
            pickerRow(
                title: L("settings.editor.link_format"),
                detail: L("settings.editor.link_format.detail"),
                selection: $prefs.linkFormat,
                options: LinkFormat.allCases,
                label: { $0.label }
            )
            toggleRow(
                title: L("settings.editor.syntax_color"),
                detail: L("settings.editor.syntax_color.detail"),
                isOn: $prefs.editorSyntaxColor
            )
        }
    }

    @ViewBuilder
    private var vimSection: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 14) {
            toggleRow(
                title: L("settings.vim.enable"),
                detail: L("settings.vim.enable.detail"),
                isOn: $prefs.vimEnabled
            )
            toggleRow(
                title: L("settings.vim.block_cursor"),
                detail: L("settings.vim.block_cursor.detail"),
                isOn: $prefs.vimBlockCursor
            )
            toggleRow(
                title: L("settings.vim.jj"),
                detail: L("settings.vim.jj.detail"),
                isOn: $prefs.jjEscapeMapping
            )
            EscapeSequencesRow(prefs: appState.preferences)
            stepperRow(
                title: L("settings.vim.escape_timeout"),
                detail: L("settings.vim.escape_timeout.detail"),
                value: Binding<Double>(
                    get: { Double(prefs.escapeTimeoutMs) },
                    set: { prefs.escapeTimeoutMs = Int($0) }
                ),
                in: Double(EscapeSequences.timeoutMinMs)...Double(EscapeSequences.timeoutMaxMs),
                step: 50,
                format: { "\(Int($0)) ms" }
            )
            toggleRow(
                title: L("settings.vim.wrap"),
                detail: L("settings.vim.wrap.detail"),
                isOn: $prefs.lineWrapping
            )
            VimrcEditorRow(prefs: appState.preferences)
        }
    }

    @ViewBuilder
    private var navigationSection: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 14) {
            toggleRow(
                title: L("settings.nav.preview"),
                detail: L("settings.nav.preview.detail"),
                isOn: $prefs.explorerShowPreview
            )
            toggleRow(
                title: L("settings.nav.hidden"),
                detail: L("settings.nav.hidden.detail"),
                isOn: Binding(
                    get: { prefs.explorerShowHidden },
                    set: {
                        prefs.explorerShowHidden = $0
                        appState.explorer.setShowHidden($0)
                    }
                )
            )
            toggleRow(
                title: L("settings.nav.jk_scroll"),
                detail: L("settings.nav.jk_scroll.detail"),
                isOn: $prefs.jkScrollInView
            )
            toggleRow(
                title: L("settings.nav.ctrl_hjkl"),
                detail: L("settings.nav.ctrl_hjkl.detail"),
                isOn: $prefs.ctrlHJKLPanes
            )
            toggleRow(
                title: L("settings.nav.hover"),
                detail: L("settings.nav.hover.detail"),
                isOn: $prefs.hoverPreviews
            )
            toggleRow(
                title: L("settings.nav.preview_return"),
                detail: L("settings.nav.preview_return.detail"),
                isOn: $prefs.previewReturnMovesCursor
            )
        }
    }

    @ViewBuilder
    private var chromeSection: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 14) {
            toggleRow(
                title: L("settings.chrome.legend"),
                detail: L("settings.chrome.legend.detail"),
                isOn: $prefs.showKeybindsBar
            )
        }
    }

    // MARK: - Reusable rows

    @ViewBuilder
    private func toggleRow(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        rowContainer {
            HStack(alignment: .top) {
                settingLabel(title: title, detail: detail)
                Spacer(minLength: 12)
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    @ViewBuilder
    private func pickerRow<Value: Hashable & Identifiable, S: Sequence>(
        title: String,
        detail: String,
        selection: Binding<Value>,
        options: S,
        label: @escaping (Value) -> String
    ) -> some View where S.Element == Value {
        rowContainer {
            HStack(alignment: .top) {
                settingLabel(title: title, detail: detail)
                Spacer(minLength: 12)
                Picker("", selection: selection) {
                    ForEach(Array(options)) { opt in
                        Text(label(opt)).tag(opt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 220)
            }
        }
    }

    @ViewBuilder
    private func stepperRow(
        title: String,
        detail: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double,
        format: @escaping (Double) -> String
    ) -> some View {
        rowContainer {
            HStack(alignment: .top) {
                settingLabel(title: title, detail: detail)
                Spacer(minLength: 12)
                Stepper(value: value, in: range, step: step) {
                    Text(format(value.wrappedValue))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(theme.text)
                        .frame(minWidth: 90, alignment: .trailing)
                }
                .labelsHidden()
            }
        }
    }

    @ViewBuilder
    private func rowContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.overlayBackground)
            )
    }

    @ViewBuilder
    private func settingLabel(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .foregroundStyle(theme.text)
            // The description used to be `theme.textDim` which on every
            // dark theme sat just above the row background's overlay
            // tint — borderline unreadable in the screenshot the user
            // flagged. Bump to a dimmed `theme.text` so the explanation
            // text reads everywhere without competing with the title.
            Text(detail)
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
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
