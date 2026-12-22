import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import LumiKit
import LumiUI

/// Ajustes → Contas → Segundo fator (SPEC-ENTERPRISE §13): status and the
/// policy requirement, TOTP enrolment (the seed in groups of 4, copy, the
/// `otpauth://` link; no QR), confirmation with 6 digits, recovery codes
/// shown once, regenerate and remove behind a step-up (password + code on
/// `428 step_up_required`). Hidden when the server has no MFA routes
/// (404). The seed and codes live in this view's memory only.
struct MFASettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var accountKey: AccountKey?
    @State private var status: MFA.Status?
    @State private var loaded = false
    @State private var busy = false
    @State private var message: String?
    @State private var enrolment: MFA.Enrolment?
    @State private var confirmCode = ""
    @State private var codes: [String]?
    @State private var pendingRemove: String?
    @State private var prompt = SecondFactorPrompt()
    @FocusState private var codeFocused: Bool

    private var signedIn: [Account] { appState.accounts.accounts.filter { $0.signedOutAt == nil } }
    private var client: LumiAPIClient? { accountKey.flatMap { appState.accounts.client(for: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if signedIn.count > 1 {
                Picker(L("account.mfa.account"), selection: $accountKey) {
                    ForEach(signedIn) { a in
                        Text("\(a.username) · \(a.serverURL)").tag(Optional(a.key))
                    }
                }
                .frame(maxWidth: 420)
            }
            if !loaded {
                Text(L("account.mfa.loading")).font(.caption).foregroundStyle(theme.textDim)
            } else if let status {
                content(status)
            } else if accountKey != nil {
                Text(L("account.mfa.unsupported")).font(.caption).foregroundStyle(theme.textDim)
            } else {
                Text(L("account.mfa.no_account")).font(.caption).foregroundStyle(theme.textDim)
            }
            if prompt.isAsking { SecondFactorPromptView(prompt: prompt) }
            if let message {
                Text(message).font(.caption).foregroundStyle(theme.toneText("danger"))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: enrolment?.id)
        .task {
            if let focus = appState.mfaFocusAccount {
                appState.mfaFocusAccount = nil
                accountKey = focus
            } else if accountKey == nil {
                accountKey = appState.activeAccountKey ?? signedIn.first?.key
            }
        }
        .task(id: accountKey) { await load() }
    }

    // MARK: Sections

    @ViewBuilder
    private func content(_ s: MFA.Status) -> some View {
        Text(L("account.mfa.title")).font(.headline).foregroundStyle(theme.text)
        Text(statusLine(s)).font(.callout).foregroundStyle(s.hasFactor ? theme.text : theme.textDim)
        if s.required {
            Text(L(s.hasFactor ? "account.mfa.policy_met" : "account.mfa.policy_required"))
                .font(.caption).foregroundStyle(s.hasFactor ? theme.textDim : theme.toneText("warning"))
        }
        if s.isEnrolmentOnly {
            Text(L("account.mfa.restricted")).font(.caption).foregroundStyle(theme.toneText("warning"))
        }
        if let codes {
            recoveryCodes(codes)
        } else if let enrolment {
            enrolmentForm(enrolment)
        } else {
            ForEach(s.factors) { f in factorRow(f) }
            HStack(spacing: 8) {
                if s.enrolmentAvailable {
                    Button(L(s.hasFactor ? "account.mfa.add_another" : "account.mfa.add")) { Task { await begin() } }
                        .disabled(busy)
                } else {
                    Text(L("account.mfa.error.unavailable")).font(.caption).foregroundStyle(theme.textDim)
                }
                if s.hasFactor {
                    Button(L("account.mfa.regenerate")) { Task { await regenerate() } }
                        .disabled(busy)
                }
            }
            if s.hasFactor {
                Text(L("account.mfa.recovery_left", s.recoveryRemaining)).font(.caption).foregroundStyle(theme.textDim)
            }
        }
    }

    private func statusLine(_ s: MFA.Status) -> String {
        s.hasFactor ? L("account.mfa.on", s.factors.count) : L("account.mfa.off")
    }

    @ViewBuilder
    private func factorRow(_ f: MFA.Factor) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "key.horizontal").foregroundStyle(theme.accent)
            Text(f.name.isEmpty ? L("account.mfa.factor_totp") : f.name).foregroundStyle(theme.text)
            Text(f.createdAt.prefix(10)).font(.caption).foregroundStyle(theme.textDim)
            Spacer()
            if pendingRemove == f.id {
                Text(L("account.mfa.remove_confirm")).font(.caption).foregroundStyle(theme.toneText("warning"))
                Button(L("account.mfa.remove")) { Task { await remove(f.id) } }.disabled(busy)
                Button(L("books.common.cancel")) { pendingRemove = nil }
            } else {
                Button(L("account.mfa.remove")) { pendingRemove = f.id }.disabled(busy)
            }
        }
        .frame(maxWidth: 520)
    }

    @ViewBuilder
    private func enrolmentForm(_ e: MFA.Enrolment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("account.mfa.enrol_help")).font(.caption).foregroundStyle(theme.textDim)
            HStack(spacing: 8) {
                Text(MFA.groupSecret(e.secret))
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(theme.text)
                    .accessibilityLabel(L("account.mfa.secret"))
                Button(L("account.mfa.copy")) { copy(e.secret) }
                if let link = MFA.safeOtpauth(e.otpauthURI) {
                    Link(L("account.mfa.open_app"), destination: link)
                }
            }
            HStack(spacing: 8) {
                TextField(L("account.mfa.code_placeholder"), text: $confirmCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 120)
                    .focused($codeFocused)
                    .onChange(of: confirmCode) { _, v in
                        let c = MFA.cleanCode(v)
                        if c != v { confirmCode = c }
                    }
                    .onSubmit { Task { await confirm(e) } }
                Button(L("account.mfa.confirm")) { Task { await confirm(e) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || confirmCode.count != 6)
                Button(L("books.common.cancel")) { enrolment = nil; confirmCode = "" }
            }
        }
        .onAppear { codeFocused = true }
    }

    @ViewBuilder
    private func recoveryCodes(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("account.mfa.codes_once")).font(.callout).foregroundStyle(theme.toneText("warning"))
            Text(list.joined(separator: "\n"))
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .foregroundStyle(theme.text)
            HStack(spacing: 8) {
                Button(L("account.mfa.copy_codes")) { copy(list.joined(separator: "\n")) }
                Button(L("account.mfa.codes_done")) { codes = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Actions

    private func load() async {
        loaded = false
        status = nil
        enrolment = nil
        codes = nil
        message = nil
        prompt.cancel()
        guard let client else { loaded = true; return }
        do {
            status = try await client.mfaStatus()
        } catch {
            message = MFA.message(error)
        }
        loaded = true
    }

    private func refresh() async {
        guard let client else { return }
        if let s = try? await client.mfaStatus() { status = s }
    }

    private func gated<T: Sendable>(_ action: @Sendable () async throws(LumiAPIError) -> T) async -> T? {
        guard let client else { return nil }
        let needsCode = status?.hasFactor ?? true
        let methods = (status?.recoveryRemaining ?? 0) > 0 ? ["totp", "recovery"] : ["totp"]
        var lastError: String?
        busy = true
        defer { busy = false }
        message = nil
        // A wrong password or code asks again (the server rate-limits).
        for _ in 0..<3 {
            do {
                let p = prompt
                let err = lastError
                return try await StepUpGate.run(client: client, ask: {
                    await p.ask(.stepUp, methods: methods, needsCode: needsCode, error: err)
                }, action)
            } catch {
                if error.isStepUpRequired { return nil } // cancelled
                if case .server(401, let code, _) = error, code != "rate_limited" {
                    lastError = MFA.message(error)
                    continue
                }
                message = MFA.message(error)
                return nil
            }
        }
        message = lastError
        return nil
    }

    private func begin() async {
        guard let client else { return }
        if let e = await gated({ () async throws(LumiAPIError) -> MFA.Enrolment in try await client.beginTOTP() }) {
            confirmCode = ""
            enrolment = e
        }
    }

    private func confirm(_ e: MFA.Enrolment) async {
        guard let client, confirmCode.count == 6, !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            let fresh = try await client.confirmTOTP(id: e.id, code: confirmCode)
            enrolment = nil
            confirmCode = ""
            if let fresh, !fresh.isEmpty { codes = fresh }
            await refresh()
        } catch {
            confirmCode = ""
            message = MFA.message(error)
        }
    }

    private func regenerate() async {
        guard let client else { return }
        if let list = await gated({ () async throws(LumiAPIError) -> [String] in try await client.regenerateRecoveryCodes() }) {
            codes = list
            await refresh()
        }
    }

    private func remove(_ id: String) async {
        guard let client else { return }
        pendingRemove = nil
        if await gated({ () async throws(LumiAPIError) -> Bool in try await client.removeMFAFactor(id: id); return true }) != nil {
            await refresh()
        }
    }

    /// Copies a secret (TOTP seed, recovery codes): marked concealed and
    /// transient so clipboard managers skip it, and cleared after 60 s
    /// unless something else was copied since.
    private func copy(_ text: String) {
        #if canImport(AppKit)
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(text, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let mark = pb.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if NSPasteboard.general.changeCount == mark { NSPasteboard.general.clearContents() }
        }
        #else
        // The system itself forgets it, and no other device gets it.
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]],
                                      options: [.expirationDate: Date().addingTimeInterval(60), .localOnly: true])
        #endif
    }
}

/// The second-factor question, inline: a password for a step-up, the
/// method (authenticator or recovery code) and the code. Return submits,
/// Esc cancels; focus starts on the first field.
struct SecondFactorPromptView: View {
    @Bindable var prompt: SecondFactorPrompt
    @Environment(\.theme) private var theme
    @FocusState private var focus: Field?

    private enum Field { case password, code }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L(prompt.kind == .stepUp ? "account.mfa.stepup_title" : "account.mfa.sso_title"))
                .font(.headline).foregroundStyle(theme.text)
            Text(L(prompt.kind == .stepUp ? "account.mfa.stepup_help" : "account.mfa.sso_help"))
                .font(.caption).foregroundStyle(theme.textDim)
            if let e = prompt.error {
                Text(e).font(.caption).foregroundStyle(theme.toneText("danger"))
            }
            if prompt.kind == .stepUp {
                SecureField(L("account.mfa.password"), text: $prompt.password)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .focused($focus, equals: .password)
                    .onSubmit { if prompt.needsCode { focus = .code } else { prompt.submit() } }
            }
            if prompt.needsCode {
                if prompt.methods.count > 1 {
                    Picker(L("account.mfa.method"), selection: $prompt.method) {
                        ForEach(prompt.methods, id: \.self) { m in
                            Text(L(m == "recovery" ? "account.mfa.method_recovery" : "account.mfa.method_totp")).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                }
                TextField(L(prompt.method == "recovery" ? "account.mfa.recovery_placeholder" : "account.mfa.code_placeholder"),
                          text: $prompt.code)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 200)
                    .focused($focus, equals: .code)
                    .onSubmit { prompt.submit() }
            }
            HStack(spacing: 8) {
                Button(L("account.mfa.confirm")) { prompt.submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!prompt.canSubmit)
                Button(L("books.common.cancel")) { prompt.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.text.opacity(0.05)))
        .onAppear { focus = prompt.kind == .stepUp ? .password : .code }
        .onDisappear { prompt.cancel() }
    }
}
