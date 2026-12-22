import SwiftUI
import LumiKit
import LumiUI

/// "Aprovar login de dispositivo" (LUMI-343, SPEC-ENTERPRISE §11.4/§11.7).
/// The code field (typed or prefilled from `lumi://device`), the account,
/// then the facts of the request (client, label, time, origin, the
/// warning) and two buttons. Aprovar has no default-action shortcut:
/// it runs only on a click, or Return/Space while it holds the focus.
/// Focus starts on Recusar, so a stray Return never approves. Esc closes.
struct DeviceApprovalSheet: View {
    @Bindable var model: DeviceApprovalModel
    let onClose: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @FocusState private var focus: Field?

    private enum Field: Hashable { case code, account, verify, deny, approve, close }

    private var reduceMotion: Bool {
        systemReduceMotion || appState.preferences.motionLevel == .reduced || appState.preferences.reduceMotion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("account.device.title")).font(.headline).foregroundStyle(theme.text)
            switch model.phase {
            case .entering, .verifying: entry
            case let .review(r), let .approving(r), let .steppingUp(r), let .denying(r): review(r)
            case .approved: done(L("account.device.approved"), tone: theme.success)
            case .denied: done(L("account.device.denied"), tone: theme.textDim)
            }
            if let e = model.error {
                Text(e.message).font(.callout).foregroundStyle(theme.toneText("danger"))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isStaticText)
            }
            if case .steppingUp = model.phase, model.prompt.isAsking {
                SecondFactorPromptView(prompt: model.prompt)
            }
            footer
        }
        .padding(24)
        .frame(width: 440)
        .background(theme.background)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.phase)
        .onAppear { focus = model.phase == .entering ? .code : .deny }
        .onChange(of: model.phase) { _, p in
            switch p {
            case .entering: focus = .code
            case .review: focus = .deny
            case .approved, .denied: focus = .close
            default: break
            }
        }
        .onDisappear { model.close() }
    }

    // MARK: Entry

    @ViewBuilder
    private var entry: some View {
        Text(L("account.device.help")).font(.callout).foregroundStyle(theme.textDim)
        TextField(L("account.device.code_placeholder"), text: $model.codeInput)
            .textFieldStyle(.roundedBorder)
            .font(.system(.title3, design: .monospaced))
            .frame(maxWidth: 200)
            .focused($focus, equals: .code)
            .disabled(model.isBusy)
            .accessibilityLabel(L("account.device.code"))
            // Return here only looks the code up (read-only).
            .onSubmit { Task { await model.verify() } }
        if model.accounts.count > 1 {
            Picker(L("account.device.account"), selection: $model.account) {
                ForEach(model.accounts, id: \.self) { k in
                    Text(appState.accountDisplay(k)).tag(Optional(k))
                }
            }
            .frame(maxWidth: 360)
            .focused($focus, equals: .account)
            .disabled(model.isBusy)
        } else if let k = model.account {
            Text(L("account.device.for_account", appState.accountDisplay(k)))
                .font(.caption).foregroundStyle(theme.textDim)
        }
        if model.phase == .verifying {
            Text(L("account.device.verifying")).font(.caption).foregroundStyle(theme.textDim)
        }
    }

    // MARK: Review

    @ViewBuilder
    private func review(_ r: DeviceRequestInfo) -> some View {
        Text(L("account.device.question", clientName(r.client), r.label))
            .font(.title3.weight(.semibold)).foregroundStyle(theme.text)
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 4) {
            if let k = model.account {
                Text(L("account.device.for_account", appState.accountDisplay(k)))
            }
            Text(L("account.device.requested", L10n.relative(r.createdAt)))
                .help(L10n.date(r.createdAt, time: .standard))
            Text(r.requester.map { L("account.device.origin", $0) } ?? L("account.device.origin_unknown"))
            Text(DeviceUserCode.display(model.normalizedCode ?? ""))
                .font(.system(.body, design: .monospaced))
        }
        .font(.callout).foregroundStyle(theme.textDim)
        Text(L("account.device.warning")).font(.callout.weight(.medium)).foregroundStyle(theme.toneText("warning"))
            .fixedSize(horizontal: false, vertical: true)
        switch model.phase {
        case .approving: Text(L("account.device.approving")).font(.caption).foregroundStyle(theme.textDim)
        case .denying: Text(L("account.device.denying")).font(.caption).foregroundStyle(theme.textDim)
        default: EmptyView()
        }
    }

    private func done(_ text: String, tone: Color) -> some View {
        Text(text).font(.callout).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Footer (Tab order: other code, deny, approve, close)

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .entering, .verifying:
                Spacer()
                Button(L("account.device.close")) { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .focused($focus, equals: .close)
                Button(L("account.device.verify")) { Task { await model.verify() } }
                    .disabled(!model.canVerify)
                    .focused($focus, equals: .verify)
            case .review, .approving, .steppingUp, .denying:
                Button(L("account.device.other_code")) { model.back() }
                    .buttonStyle(.borderless)
                    .disabled(model.isBusy)
                Spacer()
                Button(L("account.device.deny"), role: .destructive) { Task { await model.deny() } }
                    .disabled(!model.canDecide)
                    .focused($focus, equals: .deny)
                    .onKeyPress(.return) { decide(.deny) }
                // Never `.keyboardShortcut(.defaultAction)` (§11.4).
                Button(L("account.device.approve")) { Task { await model.approve() } }
                    .disabled(!model.canDecide)
                    .focused($focus, equals: .approve)
                    .onKeyPress(.return) { decide(.approve) }
                if !model.prompt.isAsking {
                    Button(L("account.device.close")) { onClose() }
                        .keyboardShortcut(.cancelAction)
                        .focused($focus, equals: .close)
                }
            case .approved, .denied:
                Spacer()
                Button(L("account.device.close")) { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .focused($focus, equals: .close)
                    .onKeyPress(.return) { onClose(); return .handled }
            }
        }
    }

    /// Return on the focused button: only the one that holds the focus.
    private func decide(_ which: Field) -> KeyPress.Result {
        guard focus == which, model.canDecide else { return .ignored }
        Task { if which == .approve { await model.approve() } else { await model.deny() } }
        return .handled
    }

    private func clientName(_ c: String) -> String {
        switch c {
        case "tui": return L("account.device.client.tui")
        case "cli": return L("account.device.client.cli")
        default: return c
        }
    }
}
