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
                box { Text("Entre numa conta de servidor para criar tokens de agente.").font(.callout).foregroundStyle(theme.text.opacity(0.8)) }
            } else {
                if signedIn.count > 1 { accountPicker }
                if unsupported {
                    box { Text("Este servidor ainda não tem a camada de IA.").font(.callout).foregroundStyle(theme.text.opacity(0.8)) }
                } else {
                    if let minted { mintedPanel(minted) }
                    tokensSection
                    consentsSection
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(theme.error)
                }
            }
        }
        .task(id: account) { await reload() }
        .onAppear {
            if account == nil { account = appState.activeAccountKey ?? signedIn.first?.key }
        }
        .confirmationDialog(tokenToRevoke.map { "Revogar \"\($0.name)\"?" } ?? "Revogar token?",
                            isPresented: Binding(get: { tokenToRevoke != nil }, set: { if !$0 { tokenToRevoke = nil } }),
                            titleVisibility: .visible, presenting: tokenToRevoke) { t in
            Button("Revogar", role: .destructive) { Task { await revoke(t) } }
            Button("Cancelar", role: .cancel) { tokenToRevoke = nil }
        } message: { _ in
            Text("O agente perde o acesso na hora. As alterações que ele já fez continuam (e podem ser desfeitas).")
        }
        .confirmationDialog("Apagar todos os consentimentos?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Apagar tudo", role: .destructive) { Task { await eraseAll() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os agentes vão pedir consentimento de novo antes de ler qualquer livro.")
        }
    }

    // MARK: Pieces

    private var intro: some View {
        Text("Agentes como o Claude Code agem como você, só com o que o token permite. Ações destrutivas sempre pedem a sua aprovação aqui no app.")
            .font(.callout)
            .foregroundStyle(theme.text.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var accountPicker: some View {
        box {
            HStack {
                label("Conta", "Tokens e consentimentos são por conta de servidor.")
                Spacer(minLength: 12)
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
                heading("Tokens de agente")
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button(creating ? "Cancelar" : "Novo token…") {
                    creating.toggle()
                    if creating { draft = AgentTokenDraft() }
                }
                .disabled(minted != nil)
            }
            if creating { createForm }
            if tokens.isEmpty, !loading {
                Text("Nenhum token ainda.").font(.caption).foregroundStyle(theme.text.opacity(0.6))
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
                    Button("Revogar") { tokenToRevoke = t }
                } else {
                    Text(t.revokedAt != nil ? "revogado" : "expirado").font(.caption).foregroundStyle(theme.text.opacity(0.55))
                }
            }
        }
        .opacity(t.active ? 1 : 0.6)
    }

    private var createForm: some View {
        box {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    label("Nome", "Para você reconhecer o agente.")
                    Spacer(minLength: 12)
                    TextField("Claude Code no Mac", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                }
                HStack(alignment: .top) {
                    label("Uso", "lumi mcp (Claude Code no terminal).")
                    Spacer(minLength: 12)
                    Text("mcp").font(.system(.body, design: .monospaced)).foregroundStyle(theme.text.opacity(0.8))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Todos os meus livros (inclusive os futuros)", isOn: $draft.allBooks)
                    if !draft.allBooks {
                        if accountBooks.isEmpty {
                            Text("Nenhum livro desta conta neste Mac.").font(.caption).foregroundStyle(theme.text.opacity(0.6))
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
                    Picker("Escopo", selection: $draft.scope) {
                        ForEach(AgentScope.allCases) { s in Text(s.label).tag(s) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                    Text(draft.scope.explanation).font(.caption).foregroundStyle(theme.text.opacity(0.7))
                }
                HStack {
                    label("Validade", "Depois disso o token para de funcionar.")
                    Spacer(minLength: 12)
                    Picker("", selection: $draft.expiresInDays) {
                        ForEach(AgentTokenDraft.validityOptions, id: \.self) { d in Text("\(d) dias").tag(d) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 140)
                }
                HStack {
                    if let p = draft.problem { Text(p).font(.caption).foregroundStyle(theme.warning) }
                    Spacer()
                    Button("Criar token") { Task { await mint() } }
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
                    Text("Token criado: \(m.agentToken.name)").font(.system(.body, design: .monospaced).weight(.semibold))
                    Spacer()
                }
                Text("Copie agora: ele aparece só esta vez.")
                    .font(.caption).foregroundStyle(theme.warning)
                HStack(spacing: 8) {
                    Text(m.token)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 4).fill(theme.background))
                    Button("Copiar") { copy(m.token) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("No terminal, registre o lumi no Claude Code:").font(.caption).foregroundStyle(theme.text.opacity(0.75))
                    HStack(spacing: 8) {
                        Text(AIRules.mcpCommand)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 4).fill(theme.background))
                        Button("Copiar") { copy(AIRules.mcpCommand) }
                    }
                    HStack(spacing: 8) {
                        Button("Gravar para o lumi mcp") { writeFile(m) }
                        Text("~/.config/lumi/agent-tokens.yaml (só você lê, 0600)")
                            .font(.caption).foregroundStyle(theme.text.opacity(0.6))
                    }
                    if let fileStatus { Text(fileStatus).font(.caption).foregroundStyle(theme.text.opacity(0.75)) }
                }
                Hairline()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Usar IA nos livros deste token?").font(.system(.body).weight(.semibold))
                    Text("O conteúdo das notas que a IA ler vai para \(Self.providerName(m.agentToken.provider)). Você pode mudar isso a qualquer momento em Ajustes → IA.")
                        .font(.caption).foregroundStyle(theme.text.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(m.agentToken.books == .all ? "Sempre (todos os livros)" : "Sempre nestes livros") { Task { await consent(m, .always) } }
                        Button("Só desta vez") { Task { await consent(m, .once) } }
                        Button("Não") { Task { await consent(m, .never) } }
                    }
                    if let consentStatus { Text(consentStatus).font(.caption).foregroundStyle(theme.text.opacity(0.75)) }
                }
                HStack {
                    Spacer()
                    Button("Concluído") {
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
                heading("Consentimentos")
                Spacer()
                Button("Exportar…") { Task { await export() } }
                Button("Apagar tudo", role: .destructive) { confirmErase = true }
                    .disabled(consents.isEmpty)
            }
            if consents.isEmpty, !loading {
                Text("Nenhum consentimento: os agentes pedem antes de ler um livro.").font(.caption).foregroundStyle(theme.text.opacity(0.6))
            }
            ForEach(consents) { c in
                box {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(Self.providerName(c.provider)) · \(c.vaultID.map { appState.aiBookName($0) } ?? "todos os meus livros")")
                                .font(.system(.body, design: .monospaced)).foregroundStyle(theme.text)
                            Text(consentDetail(c)).font(.caption).foregroundStyle(theme.text.opacity(0.65))
                        }
                        Spacer()
                        Button("Revogar") { Task { await deleteConsent(c) } }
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
        }
    }

    private func tokenSummary(_ t: AgentToken) -> String {
        let books: String
        switch t.books {
        case .all: books = "todos os livros"
        case .some(let ids): books = ids.count == 1 ? appState.aiBookName(ids[0]) : "\(ids.count) livros"
        }
        return "\(t.runtime) · \(t.level.label) · \(books)"
    }

    private func tokenDates(_ t: AgentToken) -> String {
        var parts: [String] = []
        if let e = t.expiresAt { parts.append("expira em \(e.formatted(date: .abbreviated, time: .omitted))") }
        parts.append(t.lastUsedAt.map { "usado \($0.formatted(.relative(presentation: .named)))" } ?? "nunca usado")
        return parts.joined(separator: " · ")
    }

    private func consentDetail(_ c: AIConsent) -> String {
        var s = c.scopeLabel
        if let e = c.expiresAt { s += " · até \(e.formatted(date: .omitted, time: .shortened))" }
        if let u = c.updatedAt { s += " · \(u.formatted(date: .abbreviated, time: .omitted))" }
        return s
    }

    static func providerName(_ p: String) -> String {
        switch p {
        case "anthropic": return "Anthropic"
        case "apple": return "Apple (no aparelho)"
        case "ollama": return "Ollama"
        default: return p
        }
    }

    private func copy(_ s: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #endif
        appState.showToast("copiado")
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
                self.error = "Limite de 20 tokens ativos: revogue um antes."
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
            appState.showToast("token revogado")
        } catch {
            self.error = appState.describe(error)
        }
    }

    private func writeFile(_ m: MintedAgentToken) {
        guard let account else { return }
        do {
            try AgentTokensFile.upsert(server: account.serverURL, token: m.token)
            fileStatus = "Gravado. O lumi mcp usa este token para \(ServerURL.displayHost(account.serverURL))."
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
            consentStatus = "Consentimento salvo: \(scope.label)."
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
            appState.showToast("\(n) consentimento\(n == 1 ? "" : "s") apagado\(n == 1 ? "" : "s")")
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
            appState.showToast("exportado para \(url.lastPathComponent)")
            #endif
        } catch let e as LumiAPIError {
            self.error = appState.describe(e)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
