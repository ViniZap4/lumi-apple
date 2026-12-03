import SwiftUI
import AppKit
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
    @State private var loaded = false
    @State private var saving = false
    @State private var message: String?
    @State private var permission: UNAuthorizationStatus = .notDetermined
    @State private var tokens: [CalendarTokenInfo] = []
    @State private var newName = ""
    @State private var created: (url: String, webcal: String)?
    @State private var tokenError: String?

    private var book: Book? { appState.openBook }
    private var isRemote: Bool { if case .remote = appState.explorer.source { return true } else { return false } }
    private var canManage: Bool { !isRemote || appState.can("vault.manage") }

    var body: some View {
        @Bindable var prefs = appState.preferences
        VStack(alignment: .leading, spacing: 22) {
            group("Lembretes") {
                Toggle("Notificar lembretes deste Mac (próximos 14 dias, todos os livros)", isOn: $prefs.remindersEnabled)
                    .onChange(of: prefs.remindersEnabled) { _, _ in appState.reminders.replanSoon() }
                HStack(spacing: 8) {
                    Text(permissionLabel).font(.caption).foregroundStyle(theme.textDim)
                    if permission == .notDetermined && prefs.remindersEnabled {
                        Button("Permitir notificações") {
                            appState.reminders.requestPermissionIfNeeded()
                            Task { try? await Task.sleep(for: .seconds(1)); permission = await appState.reminders.authorizationStatus() }
                        }
                        .controlSize(.small)
                    }
                }
                Text("Um lembrete é (@2026-12-10 09:00) numa tarefa ou cartão; sem hora, toca às 09:00. Ações: Concluir, Adiar 10 min, Adiar 1 h, Amanhã.")
                    .font(.caption).foregroundStyle(theme.textDim)
            }
            if let book {
                group("Nota diária · \(book.name)") { dailyForm }
                if book.kind == .bound { group("Assinaturas de calendário") { tokensForm } }
            } else {
                Text("Abra um livro para configurar a nota diária e as assinaturas.")
                    .font(.callout).foregroundStyle(theme.textDim)
            }
        }
        .task(id: book?.id) { await load() }
    }

    private var permissionLabel: String {
        switch permission {
        case .authorized, .provisional, .ephemeral: return "Notificações permitidas."
        case .denied: return "Notificações negadas: ative em Ajustes do Sistema › Notificações › Lumi."
        default: return "O Mac pede permissão quando você define o primeiro lembrete."
        }
    }

    @ViewBuilder
    private var dailyForm: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Pasta").foregroundStyle(theme.textDim)
                TextField("Diário", text: Binding(get: { settings.daily.folder.str }, set: { settings.daily.folder = GS($0) }))
                    .textFieldStyle(.roundedBorder).frame(width: 240)
            }
            GridRow {
                Text("Formato").foregroundStyle(theme.textDim)
                HStack {
                    TextField("YYYY-MM-DD", text: Binding(get: { settings.daily.format.str }, set: { settings.daily.format = GS($0) }))
                        .textFieldStyle(.roundedBorder).frame(width: 160)
                    Text("hoje → " + Ops.dailyPath(GS(AgendaCalendar.today()), settings.daily).str)
                        .font(.caption).foregroundStyle(theme.textDim)
                }
            }
            GridRow {
                Text("Modelo").foregroundStyle(theme.textDim)
                TextField("Modelos/Diário.md (opcional)", text: Binding(get: { settings.daily.template.str }, set: { settings.daily.template = GS($0) }))
                    .textFieldStyle(.roundedBorder).frame(width: 240)
            }
            GridRow {
                Text("Fuso").foregroundStyle(theme.textDim)
                Picker("", selection: $settings.timezone) {
                    ForEach(Self.zones(including: settings.timezone), id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(width: 240)
            }
        }
        .disabled(!canManage || !loaded)
        HStack(spacing: 10) {
            Button(saving ? "Salvando…" : "Salvar") { Task { await save() } }
                .disabled(!canManage || saving || !loaded)
            if !canManage { Text("Só quem gerencia o livro (vault.manage) altera isto.").font(.caption).foregroundStyle(theme.textDim) }
            if let message { Text(message).font(.caption).foregroundStyle(theme.textDim) }
        }
        Text("{{date}}, {{date:DD/MM/YYYY}} e {{title}} no modelo viram a data e o nome da nota. O fuso vale para o calendário assinado (.ics) e para \"hoje\" no servidor.")
            .font(.caption).foregroundStyle(theme.textDim)
    }

    @ViewBuilder
    private var tokensForm: some View {
        Text("Um link .ics somente leitura com os títulos e datas deste livro (sem o texto das notas) para Calendário da Apple, Google ou Outlook. Revogue a qualquer momento.")
            .font(.caption).foregroundStyle(theme.textDim)
        HStack(spacing: 8) {
            TextField("Nome (ex.: Trabalho)", text: $newName).textFieldStyle(.roundedBorder).frame(width: 220)
            Button("Criar assinatura") { Task { await createToken() } }
        }
        if let created {
            VStack(alignment: .leading, spacing: 6) {
                Text("Copie agora: o endereço não aparece de novo.").font(.caption.weight(.semibold)).foregroundStyle(theme.warning)
                copyRow(created.webcal)
                copyRow(created.url)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.warning.opacity(0.08)))
        }
        if let tokenError { Text(tokenError).font(.caption).foregroundStyle(theme.error) }
        ForEach(tokens) { t in
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.checkmark").foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.name.isEmpty ? t.prefix + "…" : t.name).foregroundStyle(theme.text)
                    Text("\(t.prefix)… · \(t.books.count) livro(s)" + (t.lastUsedAt.map { " · usado \(String($0.prefix(10)))" } ?? ""))
                        .font(.caption).foregroundStyle(theme.textDim)
                }
                Spacer()
                Button("Revogar", role: .destructive) { Task { await revoke(t) } }.controlSize(.small)
            }
        }
    }

    private func copyRow(_ s: String) -> some View {
        HStack(spacing: 6) {
            Text(s).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button("Copiar") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s, forType: .string)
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
        permission = await appState.reminders.authorizationStatus()
        loaded = false
        created = nil
        message = nil
        switch appState.explorer.source {
        case let .local(root):
            settings = BookDateSettings.load(root: root)
            loaded = true
        case let .remote(vault):
            if let s = try? await appState.remoteVaultsStore.apiClient.bookSettings(vaultID: vault) {
                settings = s
                loaded = true
            } else {
                message = "Não foi possível ler as configurações do livro."
            }
            await reloadTokens()
        case .none:
            break
        }
    }

    private func save() async {
        guard BookDateSettings.validFormat(settings.daily.format.str) else {
            message = "O formato precisa de ano, mês e dia (YYYY, MM/M, DD/D)."
            return
        }
        saving = true
        defer { saving = false }
        switch appState.explorer.source {
        case let .local(root):
            do {
                try settings.save(root: root)
                message = "Salvo em .lumi/book.yaml"
            } catch {
                message = "Não foi possível salvar: \(error.localizedDescription)"
            }
        case let .remote(vault):
            do {
                settings = try await appState.remoteVaultsStore.apiClient.updateBookSettings(vaultID: vault, settings)
                message = "Salvo"
            } catch let DatesAPIError.status(_, m) {
                message = m
            } catch {
                message = "Não foi possível salvar."
            }
        case .none:
            break
        }
        appState.dates.settings = settings
    }

    private func reloadTokens() async {
        guard let client else { return }
        tokens = (try? await client.calendarTokens()) ?? []
    }

    private func createToken() async {
        guard let client, let book, let vault = book.vaultUUID, let base = book.serverURL.flatMap(URL.init(string:)) else { return }
        tokenError = nil
        do {
            let c = try await client.createCalendarToken(name: newName.isEmpty ? book.name : newName, books: [vault])
            created = (c.url(serverURL: base)?.absoluteString ?? c.path, c.webcal(serverURL: base) ?? "")
            newName = ""
            await reloadTokens()
        } catch let DatesAPIError.status(_, m) {
            tokenError = m
        } catch {
            tokenError = "Não foi possível criar a assinatura."
        }
    }

    private func revoke(_ t: CalendarTokenInfo) async {
        guard let client else { return }
        do {
            try await client.revokeCalendarToken(id: t.id)
            await reloadTokens()
        } catch {
            tokenError = "Não foi possível revogar."
        }
    }
}
