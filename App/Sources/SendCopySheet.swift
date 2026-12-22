import SwiftUI
import LumiKit
import LumiUI

/// Modal form for SPEC-V3 "share a copy": forks the vault's current state
/// into a brand-new vault owned by another user on the same server. The
/// copy shares nothing after creation — no membership, no live link. On
/// success the result panel shows the fork's name + slug so the sender can
/// tell the recipient what to look for.
struct SendCopySheet: View {
    let vault: RemoteVault
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var recipientUsername: String = ""
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var fork: RemoteVault?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(fork == nil ? L("books.copy.title", vault.name) : L("books.copy.sent"))
                    .font(.headline)
                    .foregroundStyle(theme.text)
                Spacer()
                Button(fork == nil ? L("books.common.cancel") : L("books.common.done")) { dismiss() }
                    .buttonStyle(.borderless)
            }

            if let fork {
                resultPanel(fork)
            } else {
                form
            }
        }
        .padding(24)
        .frame(minWidth: 380)
        .background(theme.background)
    }

    @ViewBuilder
    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldLabel(L("books.copy.recipient"))
            TextField(L("books.copy.recipient_placeholder"), text: $recipientUsername)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS) || os(visionOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { Task { await submit() } }

            Text(L("books.copy.detail"))
                .font(.caption)
                .foregroundStyle(theme.textDim)

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(theme.toneText("danger"))
                    .padding(.vertical, 4)
            }

            HStack {
                Spacer()
                Button {
                    Task { await submit() }
                } label: {
                    Text(isSubmitting ? L("books.copy.sending") : L("books.copy.submit"))
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedRecipient.isEmpty || isSubmitting)
            }
        }
    }

    @ViewBuilder
    private func resultPanel(_ fork: RemoteVault) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(L("books.copy.done", trimmedRecipient, fork.name))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.text)
            } icon: {
                Image(systemName: "doc.on.doc.fill")
                    .foregroundStyle(theme.accent)
            }
            Text(fork.slug)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(theme.textDim)
                .textSelection(.enabled)
            Text(L("books.copy.done_detail"))
                .font(.caption)
                .foregroundStyle(theme.textDim)
        }
    }

    private var trimmedRecipient: String {
        recipientUsername.trimmingCharacters(in: .whitespaces)
    }

    private func submit() async {
        errorMessage = nil
        let recipient = trimmedRecipient
        guard !recipient.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            fork = try await appState.remoteVaultsStore.sendCopy(recipientUsername: recipient)
        } catch let error as LumiAPIError {
            errorMessage = describe(error)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func describe(_ error: LumiAPIError) -> String {
        if error.isRecipientNotFound {
            return L("books.copy.no_user", trimmedRecipient)
        }
        return error.localizedMessage { code, detail in
            switch code {
            case "forbidden": return L("books.copy.forbidden")
            case "validation", "validation_failed": return detail ?? L("books.copy.invalid")
            default: return nil
            }
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(theme.textDim)
    }
}
