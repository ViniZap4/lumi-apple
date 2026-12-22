import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import UserNotifications
import LumiKit
import LumiUI

/// Preferences → Calendário (SPEC-DATES §5, §6): the reminders switch,
/// the open book's daily-note setting and timezone (server: PATCH
/// settings, `vault.manage`; local: `.lumi/book.yaml`), and the account's
/// calendar subscriptions (`lpc_` tokens: create, list, revoke; the URL
/// and its `webcal://` form are shown once).
struct CalendarSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    @State private var settings = BookDateSettings()
    @State private var gate = BookFormGate()
    @State private var saving = false
    @State private var message: String?
    /// The part changed elsewhere: only a reload lets it be saved again.
    @State private var stale = false
    @State private var permission: UNAuthorizationStatus = .notDetermined
    @State private var tokens: [CalendarTokenInfo] = []
    @State private var newName = ""
    @State private var created: (url: String, webcal: String)?
    @State private var tokenError: String?

    private var book: Book? { appState.openBook }
    private var isRemote: Bool { if case .remote = appState.explorer.source { return true } else { return false } }
    /// Only a good read of the open book may be edited and saved.
    private var loaded: Bool { gate.isReady(for: book?.id) }
    private var canManage: Bool { !isRemote || appState.can("vault.manage") }

    var body: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 22) {
            group(L("settings.calendar.reminders")) {
                Toggle(L("settings.calendar.notify"), isOn: $prefs.remindersEnabled)
                    .onChange(of: prefs.remindersEnabled) { _, _ in appState.reminders.replanSoon() }
                HStack(spacing: 8) {
                    Text(permissionLabel).font(.caption).foregroundStyle(theme.textDim)
                    if permission == .notDetermined && prefs.remindersEnabled {
                        Button(L("settings.calendar.allow")) {
                            appState.reminders.requestPermissionIfNeeded()
                            Task { try? await Task.sleep(for: .seconds(1)); permission = await appState.reminders.authorizationStatus() }
                        }
                        .controlSize(.small)
                    }
                }
                Text(L("settings.calendar.reminder_help"))
                    .font(.caption).foregroundStyle(theme.textDim)
            }
            if let book {
                group(L("settings.calendar.daily_group", book.name)) { dailyForm }
                if book.kind == .bound { group(L("settings.calendar.subscriptions")) { tokensForm } }
            } else {
                Text(L("settings.calendar.open_book"))
                    .font(.callout).foregroundStyle(theme.textDim)
            }
        }
        .task(id: book?.id) { await load() }
    }

    private var permissionLabel: String {
        switch permission {
        case .authorized, .provisional, .ephemeral: return L("settings.calendar.allowed")
        case .denied: return L("settings.calendar.denied")
        default: return L("settings.calendar.ask_later")
        }
    }

    @ViewBuilder
    private var dailyForm: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text(L("settings.calendar.folder")).foregroundStyle(theme.textDim)
                TextField(L("settings.calendar.folder.placeholder"), text: Binding(get: { settings.daily.folder.str }, set: { settings.daily.folder = GS($0) }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
            GridRow {
                Text(L("settings.calendar.format")).foregroundStyle(theme.textDim)
                HStack {
                    TextField("YYYY-MM-DD", text: Binding(get: { settings.daily.format.str }, set: { settings.daily.format = GS($0) }))
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 160)
                    Text(L("settings.calendar.today_preview", Ops.dailyPath(GS(AgendaCalendar.today()), settings.daily).str))
                        .font(.caption).foregroundStyle(theme.textDim)
                }
            }
            GridRow {
                Text(L("settings.calendar.template")).foregroundStyle(theme.textDim)
                TextField(L("settings.calendar.template.placeholder"), text: Binding(get: { settings.daily.template.str }, set: { settings.daily.template = GS($0) }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
            GridRow {
                Text(L("settings.calendar.timezone")).foregroundStyle(theme.textDim)
                Picker("", selection: $settings.timezone) {
                    ForEach(Self.zones(including: settings.timezone), id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 240)
            }
        }
        .disabled(!canManage || !loaded || saving)
        HStack(spacing: 10) {
            Button(saving ? L("settings.calendar.saving") : L("settings.calendar.save")) { Task { await save() } }
                .disabled(!canManage || saving || !loaded || stale)
            if !canManage { Text(L("settings.calendar.manage_only")).font(.caption).foregroundStyle(theme.textDim) }
            if gate.phase == .failed { Button(L("settings.book.file.retry")) { Task { await load() } } }
            if stale { Button(L("settings.book.file.reload")) { Task { await load() } }.disabled(saving) }
            if let message { Text(message).font(.caption).foregroundStyle(theme.textDim) }
        }
        Text(L("settings.calendar.daily_help"))
            .font(.caption).foregroundStyle(theme.textDim)
    }

    @ViewBuilder
    private var tokensForm: some View {
        Text(L("settings.calendar.ics_help"))
            .font(.caption).foregroundStyle(theme.textDim)
        HStack(spacing: 8) {
            TextField(L("settings.calendar.name.placeholder"), text: $newName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
            Button(L("settings.calendar.create")) { Task { await createToken() } }
        }
        if let created {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("settings.calendar.copy_now")).font(.caption.weight(.semibold)).foregroundStyle(theme.toneText("warning"))
                copyRow(created.webcal)
                copyRow(created.url)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.warning.opacity(0.08)))
        }
        if let tokenError { Text(tokenError).font(.caption).foregroundStyle(theme.toneText("danger")) }
        ForEach(tokens) { t in
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.checkmark").foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.name.isEmpty ? t.prefix + "…" : t.name).foregroundStyle(theme.text)
                    Text(L("settings.calendar.token_books", t.prefix, t.books.count) + (t.lastUsedAt.map { " · " + L("settings.calendar.token_used", String($0.prefix(10))) } ?? ""))
                        .font(.caption).foregroundStyle(theme.textDim)
                }
                Spacer()
                Button(L("settings.calendar.revoke"), role: .destructive) { Task { await revoke(t) } }.controlSize(.small)
            }
        }
    }

    private func copyRow(_ s: String) -> some View {
        HStack(spacing: 6) {
            Text(s).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button(L("settings.calendar.copy")) {
                // Whoever has the link reads the agenda: no other device gets it.
                #if canImport(AppKit)
                NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
                NSPasteboard.general.setString(s, forType: .string)
                #else
                UIPasteboard.general.setItems([["public.utf8-plain-text": s]], options: [.localOnly: true])
                #endif
            }
            .controlSize(.small)
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(theme.text)
            content()
        }
    }

    static func zones(including tz: String) -> [String] {
        var z = ["America/Sao_Paulo", "America/Manaus", "America/Fortaleza", "America/Recife", "America/Cuiaba", "America/Noronha",
                 "America/Rio_Branco", "Europe/Lisbon", "UTC", TimeZone.current.identifier]
        if !z.contains(tz) { z.insert(tz, at: 0) }
        var seen = Set<String>()
        return z.filter { seen.insert($0).inserted }
    }

    // MARK: Data

    private var client: LumiAPIClient? {
        guard let key = book?.accountKey else { return nil }
        return appState.accounts.client(for: key)
    }

    private func load() async {
        let id = book?.id
        gate.begin(id)
        created = nil
        message = nil
        stale = false
        tokens = []
        tokenError = nil
        settings = BookDateSettings()
        permission = await appState.reminders.authorizationStatus()
        guard id != nil, gate.accepts(id) else { return }
        let read = try? await appState.readOpenBookSettings()
        guard gate.finish(id, read) else { return }
        if let read { settings = read } else { message = L("settings.calendar.read_failed") }
        if isRemote { await reloadTokens() }
    }

    private func save() async {
        let id = gate.book
        guard loaded else { return }
        guard BookDateSettings.validFormat(settings.daily.format.str) else {
            message = L("settings.calendar.bad_format")
            return
        }
        let edited = settings
        let remote = isRemote
        saving = true
        defer { saving = false }
        do {
            let s = try await appState.writeBookSettings(.dates, form: gate) {
                $0.timezone = edited.timezone
                $0.daily = edited.daily
            }
            if appState.openBook?.id == id { appState.dates.settings = s }
            guard gate.accepts(id) else { return }
            _ = gate.finish(id, s)
            settings = s
            message = L(remote ? "settings.calendar.saved" : "settings.calendar.saved_local")
        } catch {
            guard gate.accepts(id) else { return }
            if let e = error as? BookSettingsFileError { stale = e == .changed; message = e.localizedDescription }
            else if case let DatesAPIError.status(_, m) = error { message = m }
            else if remote { message = L("settings.calendar.save_failed") }
            else { message = L("settings.calendar.save_failed_detail", error.localizedDescription) }
        }
    }

    private func reloadTokens() async {
        guard let client else { return }
        let id = book?.id
        let list = (try? await client.calendarTokens()) ?? []
        guard gate.accepts(id) else { return }
        tokens = list
    }

    private func createToken() async {
        guard let client, let book, let vault = book.vaultUUID, let base = book.serverURL.flatMap(URL.init(string:)) else { return }
        tokenError = nil
        do {
            let c = try await client.createCalendarToken(name: newName.isEmpty ? book.name : newName, books: [vault])
            guard gate.accepts(book.id) else { return }
            created = (c.url(serverURL: base)?.absoluteString ?? c.path, c.webcal(serverURL: base) ?? "")
            newName = ""
            await reloadTokens()
        } catch let DatesAPIError.status(_, m) {
            tokenError = m
        } catch {
            tokenError = L("settings.calendar.create_failed")
        }
    }

    private func revoke(_ t: CalendarTokenInfo) async {
        guard let client else { return }
        do {
            try await client.revokeCalendarToken(id: t.id)
            await reloadTokens()
        } catch {
            tokenError = L("settings.calendar.revoke_failed")
        }
    }
}
