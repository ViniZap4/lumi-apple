import SwiftUI
import LumiKit
import LumiUI

/// "Add server…" / sign-in flow: URL → `GET /api/info` → credentials or
/// invite. Also used to re-sign-in an existing account.
struct SignInSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable, Identifiable {
        case signIn, register, invite
        var id: String { rawValue }
        var label: String {
            switch self {
            case .signIn: return L("account.mode.sign_in")
            case .register: return L("account.mode.register")
            case .invite: return L("account.mode.invite")
            }
        }
    }

    @State private var mode: Mode = .signIn
    @State private var serverURL: String = ""
    @State private var serverInfo: ServerInfo?
    @State private var serverInfoNote: String?
    @State private var isCheckingServer = false
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var displayName: String = ""
    @State private var tosVersion: String = ""
    @State private var privacyVersion: String = ""
    @State private var agreedToTerms: Bool = false
    @State private var errorMessage: String?
    /// Whether the typed server takes new accounts (LUMI-357).
    @State private var signup: SignupGate?
    /// `mode` changes because signup closed: the message stays.
    @State private var closing = false
    /// From the click to the answer: nothing can be changed or sent again.
    @State private var submitting = false
    @State private var submission: Task<Void, Never>?
    @FocusState private var focus: AccountField?

    // Invite-accept-only state.
    @State private var inviteToken: String = ""
    @State private var invitePreview: InvitePreview?
    @State private var isFetchingPreview: Bool = false
    /// Enabled SSO providers of the server (SPEC-ENTERPRISE §9.1); none on
    /// servers without SSO, so no button shows.
    @State private var ssoFinder: SSOProviderFinder?
    @State private var ssoBusy = false
    /// A provider sign-in left a request with the administrators. Told until
    /// the person goes on.
    @State private var isRequested = false
    @State private var ssoAuth = SSOWebAuth()
    /// The lumi second factor of an SSO sign-in (`#sso_mfa`).
    @State private var ssoPrompt = SecondFactorPrompt()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(theme.text)
                Spacer()
                Button(L("books.common.cancel")) {
                    submission?.cancel()
                    dismiss()
                }
                .buttonStyle(.borderless)
            }

            Picker(L("account.mode.picker"), selection: $mode) {
                ForEach(modes) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .disabled(submitting)
            .onChange(of: mode) { _, _ in
                if !closing { errorMessage = nil }
                isRequested = false
                closing = false
                invitePreview = nil
                findProviders()
                // Back to signing in, with the address written before.
                if mode == .signIn, focus != .server { finder.written(serverURL) }
            }
            // The option goes away with it: back to signing in.
            .onChange(of: signupClosed) { _, closed in
                guard closed, mode == .register else { return }
                closing = true
                mode = .signIn
                // It was for an account that will not be created.
                password = ""
            }
            if signupClosed, mode != .invite {
                Text(L("account.signup_closed"))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
            }

            VStack(alignment: .leading, spacing: 8) {
                fieldLabel(L("account.field.server_url"))
                HStack {
                    TextField("https://lumi.example.com", text: $serverURL)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .server)
                        #if os(iOS) || os(visionOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit { Task { await checkServer() } }
                        .onChange(of: serverURL) { _, _ in serverInfo = nil; serverInfoNote = nil; isRequested = false; findProviders() }
                    Button {
                        Task { await checkServer() }
                    } label: {
                        if isCheckingServer { ProgressView().controlSize(.small) } else { Text(L("account.check")) }
                    }
                    .disabled(serverURL.isEmpty || isCheckingServer)
                }
                if let info = serverInfo {
                    Text("\(info.name ?? L("account.server_default_name"))\(info.version.map { " · v\($0)" } ?? "")")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(theme.text)
                }
                if let note = serverInfoNote {
                    Text(note)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(theme.textDim)
                }
                if let normalized = try? ServerURL.normalize(serverURL), ServerURL.isInsecure(normalized) {
                    Text(L("account.plain_http_warning"))
                        .font(.caption)
                        .foregroundStyle(theme.toneText("warning"))
                }

                if mode == .invite {
                    fieldLabel(L("account.field.invite"))
                    TextField(L("account.field.invite_placeholder"), text: $inviteToken)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .invite)
                        .autocorrectionDisabled()
                        #if os(iOS) || os(visionOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onChange(of: inviteToken) { _, raw in
                            if let parsed = extractServerAndToken(from: raw) {
                                serverURL = parsed.serverURL
                                inviteToken = parsed.token
                            }
                        }

                    HStack {
                        Button {
                            Task { await fetchPreview() }
                        } label: {
                            if isFetchingPreview {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(L("account.preview_invite"))
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(serverURL.isEmpty || inviteToken.isEmpty || isFetchingPreview)
                        Spacer()
                    }

                    if let preview = invitePreview {
                        invitePreviewPanel(preview)
                    }
                } else {
                    fieldLabel(L("account.field.username"))
                    TextField("alice", text: $username)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        #if os(iOS) || os(visionOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    fieldLabel(L("account.field.password"))
                    SecureField("•••••••••", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(mode == .signIn ? .password : .newPassword)
                        .focused($focus, equals: .password)
                    if mode == .signIn, let ssoFinder, !ssoFinder.providers.isEmpty {
                        ssoButtons(ssoFinder.providers)
                    }
                }

                if mode == .register || (mode == .invite && (invitePreview?.requiresSignup ?? false)) {
                    if mode == .invite {
                        fieldLabel(L("account.field.username_new"))
                        TextField("alice", text: $username)
                            .textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .username)
                            .autocorrectionDisabled()
                            #if os(iOS) || os(visionOS)
                            .textInputAutocapitalization(.never)
                            #endif

                        fieldLabel(L("account.field.password"))
                        SecureField("•••••••••", text: $password)
                            .textFieldStyle(.roundedBorder)
                            .textContentType(.newPassword)
                            .focused($focus, equals: .password)
                    }

                    fieldLabel(L("account.field.display_name"))
                    TextField("Alice", text: $displayName)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .displayName)

                    DisclosureGroup(L("account.consent.title")) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("account.consent.detail"))
                                .font(.caption)
                                .foregroundStyle(theme.textDim)
                            fieldLabel(L("account.consent.tos_version"))
                            TextField("v1", text: $tosVersion)
                                .textFieldStyle(.roundedBorder)
                                .focused($focus, equals: .tosVersion)
                                .autocorrectionDisabled()
                                #if os(iOS) || os(visionOS)
                                .textInputAutocapitalization(.never)
                                #endif
                            fieldLabel(L("account.consent.privacy_version"))
                            TextField("v1", text: $privacyVersion)
                                .textFieldStyle(.roundedBorder)
                                .focused($focus, equals: .privacyVersion)
                                .autocorrectionDisabled()
                                #if os(iOS) || os(visionOS)
                                .textInputAutocapitalization(.never)
                                #endif
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption)
                    .foregroundStyle(theme.text)

                    Toggle(isOn: $agreedToTerms) {
                        Text(L("account.consent.agree"))
                            .font(.caption)
                            .foregroundStyle(theme.text)
                    }
                }
            }
            .disabled(submitting)

            // The second factor of a password or SSO sign-in (§13.3).
            if ssoPrompt.isAsking {
                SecondFactorPromptView(prompt: ssoPrompt)
            }

            if isRequested { requestedNotice }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(theme.toneText("danger"))
                    .padding(.vertical, 4)
            }

            HStack {
                Spacer()
                Button { submit() } label: {
                    if submitting || appState.accounts.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(submitButtonLabel)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(minWidth: 380)
        .background(theme.background)
        // Learned quietly once the address is written, never half-typed: no
        // note, no error.
        .onChange(of: focus) { from, to in
            if AccountField.addressIsWritten(from, to) {
                Task { await gate.ask(serverURL) }
                if mode == .signIn { finder.written(serverURL) }
            }
        }
        // Closed another way than Cancel.
        .onDisappear { submission?.cancel() }
        .onDisappear { ssoFinder?.stop() }
        .onAppear {
            if let prefill = appState.signInPrefill {
                serverURL = prefill.serverURL
                username = prefill.username
                Task { await finder.ask(prefill.serverURL) }
                Task { await gate.ask(prefill.serverURL) }
            }
        }
    }

    private var gate: SignupGate {
        if let signup { return signup }
        let accounts = appState.accounts
        let g = SignupGate { server in
            do throws(LumiAPIError) { return .success(try await accounts.serverInfo(serverURL: server)) } catch { return .failure(error) }
        }
        signup = g
        return g
    }

    private var signupClosed: Bool { signup?.isClosed(serverURL) ?? false }

    private var modes: [Mode] { signupClosed ? [.signIn, .invite] : Mode.allCases }

    /// "Entrar com <provedor>" (SPEC-ENTERPRISE §9.2–§9.3).
    private func ssoButtons(_ providers: [SSO.Provider]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("account.sso.or")).font(.caption).foregroundStyle(theme.textDim).padding(.top, 4)
            ForEach(providers) { p in
                Button {
                    Task { await signInWithSSO(p) }
                } label: {
                    HStack(spacing: 10) {
                        ProviderMarkView(p.mark, text: theme.text)
                        Text(L("account.sso.sign_in_with", p.displayName))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(ssoBusy || appState.accounts.isBusy)
            }
        }
    }

    private var finder: SSOProviderFinder {
        if let ssoFinder { return ssoFinder }
        let accounts = appState.accounts
        let f = SSOProviderFinder { await accounts.ssoProviders(serverURL: $0) }
        ssoFinder = f
        return f
    }

    /// Only signing in goes through a provider.
    private func findProviders() { finder.typed(mode == .signIn ? serverURL : "") }

    /// News, not an error: nothing here is in the colour of one.
    private var requestedNotice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "paperplane").foregroundStyle(theme.toneText("info")).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("account.sso.requested.title")).font(.callout.weight(.semibold)).foregroundStyle(theme.text)
                Text(L("account.sso.requested.detail")).font(.callout).foregroundStyle(theme.textDim)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.overlayBackground))
        .accessibilityElement(children: .combine)
    }

    private func signInWithSSO(_ provider: SSO.Provider) async {
        errorMessage = nil
        isRequested = false
        ssoBusy = true
        defer { ssoBusy = false }
        do {
            _ = try await ssoAuth.signIn(accounts: appState.accounts, serverURL: serverURL, provider: provider,
                                         prompt: ssoPrompt)
            appState.signInPrefill = nil
            await appState.accountsChanged()
            dismiss()
        } catch {
            isRequested = SSOWebAuth.isRequest(error)
            errorMessage = SSOWebAuth.message(error)
        }
    }

    /// `GET /api/info`: show name/version; warn when the same public key
    /// is already registered under another URL (§2.1). Pre-feed servers
    /// answer 404 — that's fine, we just can't show the details.
    private func checkServer() async {
        errorMessage = nil
        guard let normalized = try? ServerURL.normalize(serverURL) else {
            errorMessage = L("account.error.invalid_url")
            return
        }
        isCheckingServer = true
        defer { isCheckingServer = false }
        do {
            if mode == .signIn { await finder.ask(normalized) }
            guard let info = try await gate.ask(normalized)?.get() else { return }
            serverInfo = info
            serverInfoNote = nil
            if let key = info.publicKey {
                let known = Set(appState.accounts.accounts.map(\.serverURL)).subtracting([normalized])
                for other in known {
                    if let otherInfo = try? await appState.accounts.serverInfo(serverURL: other), otherInfo.publicKey == key {
                        serverInfoNote = L("account.same_server", other)
                        serverURL = other
                        await gate.ask(other)
                        break
                    }
                }
            }
        } catch let error as LumiAPIError where error.isEndpointMissing {
            serverInfo = nil
            serverInfoNote = L("account.server_old")
        } catch let error as LumiAPIError {
            serverInfo = nil
            errorMessage = describe(error)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var title: String {
        switch mode {
        case .signIn: return appState.signInPrefill == nil ? L("account.title.add_server") : L("account.title.sign_in")
        case .register: return L("account.title.register")
        case .invite: return L("account.title.invite")
        }
    }

    private var submitButtonLabel: String {
        switch mode {
        case .signIn: return L("account.mode.sign_in")
        case .register: return L("account.mode.register")
        case .invite:
            return (invitePreview?.requiresSignup ?? !alreadySignedInToThisServer) ? L("account.submit.accept_register") : L("account.submit.accept")
        }
    }

    /// Signed-in account on the typed server (invite accept as existing user).
    private var existingAccountOnThisServer: AccountKey? {
        guard let normalized = try? ServerURL.normalize(serverURL) else { return nil }
        let candidates = appState.accounts.accounts(on: normalized).filter { appState.accounts.state($0.key).isSignedIn }
        return (candidates.first { $0.username == username } ?? candidates.first)?.key
    }

    private var alreadySignedInToThisServer: Bool { existingAccountOnThisServer != nil }

    @ViewBuilder
    private func invitePreviewPanel(_ preview: InvitePreview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "envelope.fill")
                    .foregroundStyle(theme.primary)
                Text(preview.vaultName)
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                Text("·").foregroundStyle(theme.textDim)
                Text(preview.roleName)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.toneText("accent"))
            }
            if let email = preview.emailHint, !email.isEmpty {
                Text(L("account.invite.for", email))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
            }
            if let expiry = preview.expiresAt {
                Text(L("books.invite.expires", L10n.date(expiry, date: .abbreviated, time: .shortened)))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
            }
            if let max = preview.maxUses {
                Text(L("books.remote.invites.uses", preview.useCount, max))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.overlayBackground)
        )
    }

    private var canSubmit: Bool {
        guard !submitting, !appState.accounts.isBusy,
              (try? ServerURL.normalize(serverURL)) != nil
        else { return false }
        switch mode {
        case .signIn:
            return !username.isEmpty && !password.isEmpty
        case .register:
            return !username.isEmpty && !password.isEmpty && !displayName.isEmpty && agreedToTerms
        case .invite:
            guard !inviteToken.isEmpty, let preview = invitePreview else { return false }
            if preview.requiresSignup {
                return !username.isEmpty && !password.isEmpty && !displayName.isEmpty && agreedToTerms
            }
            // Existing-user path: must already be signed in to this server.
            return alreadySignedInToThisServer
        }
    }

    private func fetchPreview() async {
        errorMessage = nil
        isFetchingPreview = true
        defer { isFetchingPreview = false }
        do {
            invitePreview = try await appState.accounts.previewInvite(serverURL: serverURL, token: inviteToken)
        } catch let error as LumiAPIError {
            invitePreview = nil
            errorMessage = describe(error)
        } catch {
            invitePreview = nil
            errorMessage = error.localizedDescription
        }
    }

    private func submit() {
        guard !submitting, let form = AccountForm(server: serverURL, username: username, password: password, displayName: displayName,
                                                  tosVersion: tosVersion, privacyVersion: privacyVersion) else { return }
        errorMessage = nil
        isRequested = false
        submitting = true
        // Copied before anything waits: the policy may change `mode` below.
        submission = Task { [mode, inviteToken, invitePreview, existingAccountOnThisServer] in
            await send(form, as: mode, invite: inviteToken, preview: invitePreview, existing: existingAccountOnThisServer)
            submitting = false
        }
    }

    /// Reads no field of the sheet: only what was submitted.
    private func send(_ form: AccountForm, as asked: Mode, invite: String, preview: InvitePreview?, existing: AccountKey?) async {
        let accounts = appState.accounts
        do {
            switch asked {
            case .signIn:
                let prompt = ssoPrompt
                let r = try await accounts.signIn(
                    serverURL: form.server, username: form.username, password: form.password,
                    askCode: { methods, err in await prompt.ask(.code, methods: methods, error: err) })
                if r.restricted {
                    // Enrolment-only session: straight to Contas → Segundo fator.
                    appState.signInPrefill = nil
                    await appState.accountsChanged()
                    dismiss()
                    appState.openMFASettings(for: r.account.key)
                    return
                }
            case .register:
                _ = try await gate.signUp(form) { (f) async throws(LumiAPIError) -> Account in
                    try await accounts.register(serverURL: f.server, username: f.username, password: f.password, displayName: f.displayName,
                                                tosVersion: f.tosVersion, privacyVersion: f.privacyVersion)
                }
            case .invite:
                guard let preview else {
                    errorMessage = L("account.error.preview_first")
                    return
                }
                if preview.requiresSignup {
                    _ = try await accounts.acceptInviteWithSignup(
                        serverURL: form.server, token: invite, username: form.username, password: form.password, displayName: form.displayName,
                        tosVersion: form.tosVersion, privacyVersion: form.privacyVersion)
                } else {
                    guard let key = existing else {
                        errorMessage = L("account.error.sign_in_first")
                        return
                    }
                    _ = try await accounts.acceptInviteAsExistingUser(key, token: invite)
                }
            }
            appState.signInPrefill = nil
            await appState.accountsChanged()
            dismiss()
        } catch let error as LumiAPIError {
            errorMessage = describe(error)
            // The name stays; that password was for an account not created.
            if asked == .register, SignupGate.isClosed(error) {
                password = ""
                focus = .password
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Parse a pasted invite URL into (serverURL, token). Accepts shapes like
    /// `https://lumi.example.com/invite/abc123` or
    /// `https://lumi.example.com/api/invites/abc123`. Returns nil if `raw`
    /// doesn't look like a URL containing an `/invite[s]/` path component.
    private func extractServerAndToken(from raw: String) -> (serverURL: String, token: String)? {
        guard let url = URL(string: raw),
              let host = url.host,
              let scheme = url.scheme,
              !url.pathComponents.isEmpty
        else { return nil }
        let components = url.pathComponents
        guard let idx = components.firstIndex(where: { $0 == "invite" || $0 == "invites" }),
              idx + 1 < components.count
        else { return nil }
        let token = components[idx + 1]
        let server = "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
        return (server, token)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(theme.textDim)
    }

    private func describe(_ error: LumiAPIError) -> String {
        if case .unauthorized = error { return L("errors.code.invalid_credentials") }
        if case .server(401, let code, _) = error {
            if code == "mfa_cancelled" { return L("account.mfa.cancelled") }
            return MFA.message(error)
        }
        return error.localizedMessage()
    }
}
