import Foundation
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

/// The settings screen's hooks into the app (SPEC-SETTINGS §7, wave S2):
/// deep links, the model factory, palette entries and the live reload of
/// `settings.yaml` when the TUI writes it.
extension AppState {
    var settingsAccess: PreferencesSettingsAccess {
        PreferencesSettingsAccess(prefs: preferences)
    }

    /// A fresh model per opening: the undo stack lives for one session of
    /// the screen and is cleared on close.
    func makeSettingsModel() -> SettingsScreenModel {
        let m = SettingsScreenModel(access: settingsAccess, lang: { L10n.current.rawValue })
        // Rows with no registry row stay reachable by j/k (SPEC-KEYMAP §4.7).
        m.extraRows = [
            // "Propriedades da issue": rail (default) / top, per device.
            SettingsExtraRow(id: "x.issue-props", section: "appearance", cycle: { [unowned self] in
                preferences.issueProps = IssuePropsPlacement(stored: preferences.issueProps).next.rawValue
            }),
            SettingsExtraRow(id: "x.mfa", section: "accounts"),
            SettingsExtraRow(id: "x.calendar", section: "privacy"),
            SettingsExtraRow(id: "x.ai.inapp", section: "ai"),
            SettingsExtraRow(id: "x.ai.agents", section: "ai"),
            SettingsExtraRow(id: "x.credits", section: "about", cycle: { [unowned self] in showThemeCredits.toggle() }),
        ]
        // Registry version 5 gives these two rows to the Mac; until then
        // they are extra rows with the same ids and the same card.
        for id in Self.themeRows.reversed() where SettingsRegistry.shared.byID[id].map({ SettingsUI.onPlatform($0, "apple") }) != true {
            m.extraRows.insert(SettingsExtraRow(id: id, section: "appearance"), at: 0)
        }
        return m
    }

    static let themeRows = ["appearance.theme-dark", "appearance.theme-light"]

    /// Choose a theme: it takes the setting of its own appearance. When the
    /// system shows the other one now, say when it will be seen.
    func pickTheme(_ t: ThemeInfo) {
        _ = preferences.takeThemeSaveFailed()
        let before = preferences.themeChoice
        var choice = before
        choice.pick(t)
        preferences.themeChoice = choice
        settingsRevision += 1
        if preferences.takeThemeSaveFailed() {
            showToast(L("settings.theme.not_saved", t.name()), tone: .warning)
        } else if choice != before {
            let text = theme.id == t.id ? L("settings.theme.picked", t.name())
                : L(t.appearance == .dark ? "settings.theme.saved_dark" : "settings.theme.saved_light", t.name())
            showToast(text, action: themeUndo(from: choice, to: before))
        }
    }

    private func themeUndo(from now: ThemeChoice, to before: ThemeChoice) -> ShellToast.Action {
        ShellToast.Action(title: L("shell.undo")) { [weak self] in
            guard let self else { return }
            _ = self.preferences.takeThemeSaveFailed()
            guard self.preferences.undoTheme(from: now, to: before) else { return }
            self.settingsRevision += 1
            if self.preferences.takeThemeSaveFailed() {
                self.showToast(L("settings.theme.not_saved", self.theme.name), tone: .warning)
            }
        }
    }

    /// Saves the themes of a file. Using them is another choice.
    func addThemes(_ draft: ThemeDraft) async {
        do throws(ThemeLibrary.AddError) {
            let added = try await ThemeCenter.shared.library.add(draft, named: preferences.namedThemes)
            guard let first = added.first else { return }
            if added.count > 1 {
                showToast(L("settings.theme.add.done_many", added.count), tone: .success)
            } else {
                showToast(L("settings.theme.add.done", first.name()), tone: .success,
                          action: ShellToast.Action(title: L("settings.theme.add.use")) { [weak self] in self?.pickTheme(first) })
            }
        } catch {
            let text = switch error {
            case .full: L("settings.theme.add.full", ThemeFiles.maxFiles)
            case .tooLarge: L("settings.theme.add.too_large")
            case .failed: L("settings.theme.add.failed")
            }
            showToast(text, tone: .error)
        }
    }

    /// The theme of one appearance, from its settings row: the mode stays.
    func setTheme(_ t: ThemeInfo, for a: ThemeInfo.Appearance) {
        _ = preferences.takeThemeSaveFailed()
        let before = preferences.themeChoice
        if a == .dark { preferences.themeDark = t.id } else { preferences.themeLight = t.id }
        settingsRevision += 1
        if preferences.takeThemeSaveFailed() {
            showToast(L("settings.theme.not_saved", t.name()), tone: .warning)
        } else if preferences.themeChoice != before {
            showToast(L("settings.theme.picked", t.name()), action: themeUndo(from: preferences.themeChoice, to: before))
        }
    }

    /// Opens the screen on what `input` names: `:settings [arg]` or
    /// `lumi://settings[/arg]`. An invalid link opens nothing and says
    /// nothing; a link never changes a value.
    func openSettings(input: String) {
        let link = SettingsUI.resolveLink(.shared, input: input, platform: "apple")
        guard link.target != .invalid else { return }
        openSettings(link: link)
    }

    func openSettings(link: SettingsUI.Link) {
        settingsLink = link
        settingsLinkTick += 1
        showSettings = true
    }

    func takeSettingsLink() -> SettingsUI.Link? {
        defer { settingsLink = nil }
        return settingsLink
    }

    /// `lumi://settings…` (handled before `LumiOpenURL`, which only knows
    /// `open`). Same strictness: the whole URL goes through the vectors'
    /// resolver.
    func handleSettingsURL(_ url: URL) {
        #if canImport(AppKit)
        let link = SettingsUI.resolveLink(.shared, input: url.absoluteString, platform: "apple")
        guard link.target != .invalid else { return }
        NSApp.activate()
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        openSettings(link: link)
        #endif
    }

    /// "Adicionar conta" from the screen: the sheet closes first.
    func openAddServerFromSettings() {
        showSettings = false
        Task { @MainActor in
            signInPrefill = nil
            showAddServer = true
        }
    }

    func startSettingsWatcher() {
        let w = SettingsFileWatcher(fileURL: PreferencesStore.shared.settings.fileURL) { [weak self] in
            guard let self else { return }
            preferences.reloadFromStore()
            settingsRevision += 1
        }
        w.start()
        settingsWatcher = w
    }

    // MARK: Palette

    struct SettingPaletteEntry {
        var id: String
        var title: String
        var value: String
        var aliases: String
        var run: @MainActor () -> Void
    }

    /// Every setting of the registry on this platform: "Ajustes: <label>"
    /// with the current value; Enter flips a bool or cycles an enum in
    /// place, anything else opens the screen on the row. Actions are their
    /// own commands (SPEC-SETTINGS §7.9).
    func settingPaletteEntries() -> [SettingPaletteEntry] {
        let reg = SettingsRegistry.shared
        let lang = L10n.current.rawValue
        let access = settingsAccess
        var out: [SettingPaletteEntry] = []
        for row in reg.rows where SettingsUI.onPlatform(row, "apple") {
            let label = row.label[lang] ?? row.id
            let help = row.help[lang] ?? ""
            let aliases = "\(row.id) \(help) \(SettingsUI.sectionLabel(row.section, lang: lang))"
            let open: @MainActor () -> Void = { [unowned self] in
                openSettings(link: SettingsUI.Link(.row, section: row.section, id: row.id))
            }
            if row.type == "action" {
                out.append(SettingPaletteEntry(id: row.id, title: label, value: "", aliases: aliases) { [unowned self] in
                    runSettingAction(row.id)
                })
                continue
            }
            let v = access.value(row.id)
            let value: String
            switch row.type {
            case "bool": value = (v.boolValue ?? false) ? L("settings.palette.on") : L("settings.palette.off")
            case "enum": value = SettingsLabels.label(row, v)
            case "int", "float": value = SettingsLabels.number(row, v.doubleValue ?? 0)
            case "string" where Self.themeRows.contains(row.id):
                value = ThemeCenter.shared.picked(preferences.themeChoice, row.id == "appearance.theme-dark" ? .dark : .light).theme.name()
            case "string": value = v.stringValue ?? ""
            default: value = ""
            }
            let inPlace = row.hasScope("device") && (row.type == "bool" || row.type == "enum") && row.id != "editor.vimrc"
            out.append(SettingPaletteEntry(id: row.id, title: L("settings.palette.title", label), value: value, aliases: aliases) { [unowned self] in
                guard inPlace else { open(); return }
                let cur = access.value(row.id)
                var next = cur
                if row.type == "bool" { next = .bool(!(cur.boolValue ?? false)) }
                else if let vals = row.values.listValue, !vals.isEmpty {
                    next = vals[((vals.firstIndex(of: cur) ?? -1) + 1) % vals.count]
                }
                if access.set(row.id, next) { settingsRevision += 1 }
            })
        }
        return out
    }

    /// Contas → Segundo fator for `key` (enrolment-only session).
    func openMFASettings(for key: AccountKey) {
        mfaFocusAccount = key
        openSettings(link: SettingsUI.Link(.section, section: "accounts"))
    }

    func runSettingAction(_ id: String) {
        switch id {
        case "accounts.add":
            signInPrefill = nil
            showAddServer = true
        case "accounts.sign-out":
            let signedIn = accounts.accounts.filter { accounts.state($0.key).isSignedIn }
            if signedIn.count == 1, let a = signedIn.first { requestSignOut(a.key) }
            else { openSettings(link: SettingsUI.Link(.row, section: "accounts", id: id)) }
        case "ai.token.create":
            aiTokenCreatePending = true
            openSettings(link: SettingsUI.Link(.row, section: "ai", id: id))
        default:
            break
        }
    }
}
