import SwiftUI
import UniformTypeIdentifiers
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

/// Settings → "IA e agentes" (SPEC-AI §2, §5): the agent tokens of one
/// account (list, create, revoke; the `lpk_` shown once, with the
/// `claude mcp add` hint and a way to write it for `lumi mcp`) and the
/// consent ledger (revoke one, erase all, export). The app never uses
/// the tokens itself.
struct AIAgentsSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    @State private var account: AccountKey?
    @State private var tokens: [AgentToken] = []
    @State private var consents: [AIConsent] = []
    @State private var loading = false
    @State private var error: String?
    @State private var unsupported = false
    @State private var creating = false
    @State private var draft = AgentTokenDraft()
    @State private var minted: MintedAgentToken?
    @State private var fileStatus: String?
    @State private var consentStatus: String?
    @State private var tokenToRevoke: AgentToken?
    @State private var confirmErase = false

    private var signedIn: [Account] {
        appState.accounts.accounts.filter { appState.accounts.state($0.key).isSignedIn }
    }

    private var client: LumiAPIClient? { account.flatMap { appState.accounts.client(for: $0) } }

    /// Bound books of the selected account (the token's book choices).
    private var accountBooks: [Book] {
        appState.books.books.filter { $0.kind == .bound && $0.accountKey == account && $0.vaultID != nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            intro
            if signedIn.isEmpty {
                box { Text(L("ai.agents.sign_in_first")).font(.callout).foregroundStyle(theme.text.opacity(0.8)) }
            } else {
                if signedIn.count > 1 { accountPicker }
                if unsupported {
                    box { Text(L("ai.agents.unsupported")).font(.callout).foregroundStyle(theme.text.opacity(0.8)) }
                } else {
                    if let minted { mintedPanel(minted) }
                    tokensSection
                    consentsSection
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(theme.toneText("danger"))
                }
            }
        }
        .task(id: account) { await reload() }
        .onAppear {
            if account == nil { account = appState.activeAccountKey ?? signedIn.first?.key }
            startCreateIfAsked()
        }
        .onChange(of: appState.aiTokenCreatePending) { _, _ in startCreateIfAsked() }
        .confirmationDialog(tokenToRevoke.map { L("ai.agents.revoke_named", $0.name) } ?? L("ai.agents.revoke_token"),
                            isPresented: Binding(get: { tokenToRevoke != nil }, set: { if !$0 { tokenToRevoke = nil } }),
                            titleVisibility: .visible, presenting: tokenToRevoke) { t in
            Button(L("ai.agents.revoke"), role: .destructive) { Task { await revoke(t) } }
            Button(L("ai.agents.cancel"), role: .cancel) { tokenToRevoke = nil }
        } message: { _ in
            Text(L("ai.agents.revoke_detail"))
        }
        .confirmationDialog(L("ai.agents.erase_all_title"), isPresented: $confirmErase, titleVisibility: .visible) {
            Button(L("ai.agents.erase_all"), role: .destructive) { Task { await eraseAll() } }
            Button(L("ai.agents.cancel"), role: .cancel) {}
        } message: {
            Text(L("ai.agents.erase_all_detail"))
        }
    }

    /// "Criar token de agente" from the settings screen or the palette.
    private func startCreateIfAsked() {
        guard appState.aiTokenCreatePending else { return }
        appState.aiTokenCreatePending = false
        draft = AgentTokenDraft()
        creating = true
    }

    // MARK: Pieces

    private var intro: some View {
        Text(L("ai.agents.intro"))
            .font(.callout)
            .foregroundStyle(theme.text.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var accountPicker: some View {
        box {
            SettingsRowLayout {
                label(L("ai.agents.account"), L("ai.agents.account.detail"))
            } control: {
                Picker("", selection: $account) {
                    ForEach(signedIn) { a in Text(a.key.description).tag(Optional(a.key)) }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
            }
        }
    }

    private var tokensSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                heading(L("ai.agents.tokens"))
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button(creating ? L("ai.agents.cancel") : L("ai.agents.new_token")) {
                    creating.toggle()
                    if creating { draft = AgentTokenDraft() }
                }
                .disabled(minted != nil)
            }
            if creating { createForm }
            if tokens.isEmpty, !loading {
                Text(L("ai.agents.no_tokens")).font(.caption).foregroundStyle(theme.text.opacity(0.6))
            }
            ForEach(tokens) { t in tokenRow(t) }
        }
    }

    private func tokenRow(_ t: AgentToken) -> some View {
        box {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(t.name).font(.system(.body, design: .monospaced).weight(.semibold)).foregroundStyle(theme.text)
                        Text(t.prefix + "…").font(ShellFont.small).foregroundStyle(theme.text.opacity(0.55))
                    }
                    Text(tokenSummary(t)).font(.caption).foregroundStyle(theme.text.opacity(0.7))
                    Text(tokenDates(t)).font(.caption).foregroundStyle(theme.text.opacity(0.55))
                }
                Spacer(minLength: 8)
                if t.active {
                    Button(L("ai.agents.revoke")) { tokenToRevoke = t }
                } else {
                    Text(t.revokedAt != nil ? L("ai.agents.revoked") : L("ai.agents.expired")).font(.caption).foregroundStyle(theme.text.opacity(0.55))
                }
            }
        }
        .opacity(t.active ? 1 : 0.6)
    }

    private var createForm: some View {
        box {
            VStack(alignment: .leading, spacing: 12) {
                SettingsRowLayout {
                    label(L("ai.agents.name"), L("ai.agents.name.detail"))
                } control: {
                    TextField(L("ai.token.default_name"), text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 160, maxWidth: 240)
                }
                SettingsRowLayout {
                    label(L("ai.agents.use"), L("ai.agents.use.detail"))
                } control: {
                    Text("mcp").font(.system(.body, design: .monospaced)).foregroundStyle(theme.text.opacity(0.8))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L("ai.agents.all_books_toggle"), isOn: $draft.allBooks)
                    if !draft.allBooks {
                        if accountBooks.isEmpty {
                            Text(L("ai.agents.no_books")).font(.caption).foregroundStyle(theme.text.opacity(0.6))
                        }
                        ForEach(accountBooks) { b in
                            Toggle(b.name, isOn: Binding(
                                get: { draft.books.contains(b.vaultID ?? "") },
                                set: { on in
                                    guard let id = b.vaultID else { return }
                                    if on { draft.books.insert(id) } else { draft.books.remove(id) }
                                }))
                            .padding(.leading, 18)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Picker(L("ai.agents.scope"), selection: $draft.scope) {
                        ForEach(AgentScope.allCases) { s in Text(s.label).tag(s) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                    Text(draft.scope.explanation).font(.caption).foregroundStyle(theme.text.opacity(0.7))
                }
                SettingsRowLayout {
                    label(L("ai.agents.validity"), L("ai.agents.validity.detail"))
                } control: {
                    Picker("", selection: $draft.expiresInDays) {
                        ForEach(AgentTokenDraft.validityOptions, id: \.self) { d in Text(L("ai.agents.days", d)).tag(d) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 140)
                }
                HStack {
                    if let p = draft.problem { Text(p).font(.caption).foregroundStyle(theme.toneText("warning")) }
                    Spacer()
                    Button(L("ai.agents.create_token")) { Task { await mint() } }
                        .disabled(draft.problem != nil || loading)
                }
            }
        }
    }

    private func mintedPanel(_ m: MintedAgentToken) -> some View {
        box {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "key.fill").foregroundStyle(theme.primary)
                    Text(L("ai.agents.token_created", m.agentToken.name)).font(.system(.body, design: .monospaced).weight(.semibold))
                    Spacer()
                }
                Text(L("ai.agents.copy_now"))
                    .font(.caption).foregroundStyle(theme.toneText("warning"))
                HStack(spacing: 8) {
                    Text(m.token)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 4).fill(theme.background))
                    Button(L("ai.agents.copy")) { copy(m.token, secret: true) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("ai.agents.register_mcp")).font(.caption).foregroundStyle(theme.text.opacity(0.75))
                    HStack(spacing: 8) {
                        Text(AIRules.mcpCommand)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 4).fill(theme.background))
                        Button(L("ai.agents.copy")) { copy(AIRules.mcpCommand) }
                    }
                    HStack(spacing: 8) {
                        Button(L("ai.agents.write_file")) { writeFile(m) }
                        Text(L("ai.agents.file_path"))
                            .font(.caption).foregroundStyle(theme.text.opacity(0.6))
                    }
                    if let fileStatus { Text(fileStatus).font(.caption).foregroundStyle(theme.text.opacity(0.75)) }
                }
                Hairline()
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("ai.agents.consent_title")).font(.system(.body).weight(.semibold))
                    Text(L("ai.consent.body", Self.providerName(m.agentToken.provider)))
                        .font(.caption).foregroundStyle(theme.text.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(m.agentToken.books == .all ? L("ai.agents.always_all") : L("ai.agents.always_these")) { Task { await consent(m, .always) } }
                        Button(L("ai.consent.once")) { Task { await consent(m, .once) } }
                        Button(L("ai.consent.never")) { Task { await consent(m, .never) } }
                    }
                    if let consentStatus { Text(consentStatus).font(.caption).foregroundStyle(theme.text.opacity(0.75)) }
                }
                HStack {
                    Spacer()
                    Button(L("ai.agents.done")) {
                        minted = nil
                        fileStatus = nil
                        consentStatus = nil
                    }
                }
            }
        }
    }

    private var consentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                heading(L("ai.agents.consents"))
                Spacer()
                Button(L("ai.agents.export")) { Task { await export() } }
                Button(L("ai.agents.erase_all"), role: .destructive) { confirmErase = true }
                    .disabled(consents.isEmpty)
            }
            if consents.isEmpty, !loading {
                Text(L("ai.agents.no_consents")).font(.caption).foregroundStyle(theme.text.opacity(0.6))
            }
            ForEach(consents) { c in
                box {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(Self.providerName(c.provider)) · \(c.vaultID.map { appState.aiBookName($0) } ?? L("ai.agents.all_my_books"))")
                                .font(.system(.body, design: .monospaced)).foregroundStyle(theme.text)
                            Text(consentDetail(c)).font(.caption).foregroundStyle(theme.text.opacity(0.65))
                        }
                        Spacer()
                        Button(L("ai.agents.revoke")) { Task { await deleteConsent(c) } }
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private func box<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.overlayBackground))
    }

    private func heading(_ s: String) -> some View {
        Text(s).font(.system(.headline, design: .monospaced)).foregroundStyle(theme.text)
    }

    private func label(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(.body, design: .monospaced).weight(.semibold)).foregroundStyle(theme.text)
            Text(detail).font(.caption).foregroundStyle(theme.text.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tokenSummary(_ t: AgentToken) -> String {
        let books: String
        switch t.books {
        case .all: books = L("ai.agents.all_books")
        case .some(let ids): books = ids.count == 1 ? appState.aiBookName(ids[0]) : L("ai.agents.n_books", ids.count)
        }
        return "\(t.runtime) · \(t.level.label) · \(books)"
    }

    private func tokenDates(_ t: AgentToken) -> String {
        var parts: [String] = []
        if let e = t.expiresAt { parts.append(L("ai.agents.expires_on", L10n.date(e))) }
        parts.append(t.lastUsedAt.map { L("ai.agents.used", L10n.relative($0)) } ?? L("ai.agents.never_used"))
        return parts.joined(separator: " · ")
    }

    private func consentDetail(_ c: AIConsent) -> String {
        var s = c.scopeLabel
        if let e = c.expiresAt { s += " · " + L("ai.agents.until", L10n.date(e, date: .omitted, time: .shortened)) }
        if let u = c.updatedAt { s += " · " + L10n.date(u) }
        return s
    }

    static func providerName(_ p: String) -> String {
        switch p {
        case "anthropic": return "Anthropic"
        case "apple": return L("ai.agents.provider_apple")
        case "ollama": return "Ollama"
        default: return p
        }
    }

    /// `secret`: whoever has it can use it, so no other device gets it.
    private func copy(_ s: String, secret: Bool = false) {
        if secret {
            DeviceClipboard.copy(s)
        } else {
            #if canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
            #else
            UIPasteboard.general.string = s
            #endif
        }
        appState.showToast(L("ai.toast.copied"))
    }

    // MARK: Actions

    private func reload() async {
        guard let client else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            tokens = try await client.listAgentTokens()
            consents = try await client.listAIConsents()
            unsupported = false
        } catch {
            if case .server(404, _, _) = error { unsupported = true } else { self.error = appState.describe(error) }
        }
    }

    private func mint() async {
        guard let client, let req = draft.request else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            minted = try await client.mintAgentToken(req)
            creating = false
            tokens = (try? await client.listAgentTokens()) ?? tokens
        } catch {
            if case .server(409, "too_many_tokens", _) = error {
                self.error = L("ai.agents.too_many_tokens")
            } else {
                self.error = appState.describe(error)
            }
        }
    }

    private func revoke(_ t: AgentToken) async {
        tokenToRevoke = nil
        guard let client else { return }
        do {
            try await client.revokeAgentToken(id: t.id)
            tokens = (try? await client.listAgentTokens()) ?? tokens
            appState.showToast(L("ai.agents.token_revoked"))
        } catch {
            self.error = appState.describe(error)
        }
    }

    private func writeFile(_ m: MintedAgentToken) {
        guard let account else { return }
        do {
            try AgentTokensFile.upsert(server: account.serverURL, token: m.token)
            fileStatus = L("ai.agents.file_written", ServerURL.displayHost(account.serverURL))
        } catch {
            fileStatus = error.message
        }
    }

    private func consent(_ m: MintedAgentToken, _ scope: AIConsentScope) async {
        guard let client else { return }
        do {
            switch m.agentToken.books {
            case .all:
                _ = try await client.setAIConsent(provider: m.agentToken.provider, vaultID: nil, scope: scope)
            case .some(let ids):
                for id in ids {
                    guard let uuid = UUID(uuidString: id) else { continue }
                    _ = try await client.setAIConsent(provider: m.agentToken.provider, vaultID: uuid, scope: scope)
                }
            }
            consentStatus = L("ai.agents.consent_saved", scope.label)
            consents = (try? await client.listAIConsents()) ?? consents
        } catch {
            consentStatus = appState.describe(error)
        }
    }

    private func deleteConsent(_ c: AIConsent) async {
        guard let client else { return }
        do {
            try await client.deleteAIConsent(id: c.id)
            consents = (try? await client.listAIConsents()) ?? consents
        } catch {
            self.error = appState.describe(error)
        }
    }

    private func eraseAll() async {
        guard let client else { return }
        do {
            let n = try await client.eraseAIConsents()
            consents = []
            appState.showToast(L("ai.agents.consents_erased", n))
        } catch {
            self.error = appState.describe(error)
        }
    }

    private func export() async {
        guard let client else { return }
        do {
            let data = try await client.exportAIConsents()
            #if canImport(AppKit)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "lumi-ai.json"
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            appState.showToast(L("ai.agents.exported", url.lastPathComponent))
            #endif
        } catch let e as LumiAPIError {
            self.error = appState.describe(e)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
