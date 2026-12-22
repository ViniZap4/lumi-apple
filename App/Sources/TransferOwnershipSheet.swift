import SwiftUI
import LumiKit
import LumiUI

/// Modal form for handing a vault to another member (SPEC-V3 ownership).
/// Owner-only — the caller gates presentation on `isOwner`; the server
/// enforces the same rule with a 403. Picks the new owner from the vault's
/// member list (current owner excluded) and requires an explicit
/// confirmation before firing the irreversible transfer.
struct TransferOwnershipSheet: View {
    let vault: RemoteVault
    let members: [RemoteMember]
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var selectedUserID: UUID?
    @State private var showConfirm: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var transferred: RemoteVault?

    /// Everyone the vault can be handed to: members minus the current owner.
    private var candidates: [RemoteMember] {
        members.filter { $0.userID != vault.ownerUserID }
    }

    private var selectedMember: RemoteMember? {
        candidates.first { $0.userID == selectedUserID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(transferred == nil ? L("books.transfer.title", vault.name) : L("books.transfer.done_title"))
                    .font(.headline)
                    .foregroundStyle(theme.text)
                Spacer()
                Button(transferred == nil ? L("books.common.cancel") : L("books.common.done")) { dismiss() }
                    .buttonStyle(.borderless)
            }

            if let transferred {
                resultPanel(transferred)
            } else {
                form
            }
        }
        .padding(24)
        .frame(minWidth: 380)
        .background(theme.background)
        .onAppear {
            if selectedUserID == nil {
                selectedUserID = candidates.first?.userID
            }
        }
        .confirmationDialog(
            confirmTitle,
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button(L("books.transfer.confirm"), role: .destructive) {
                Task { await submit() }
            }
            Button(L("books.common.cancel"), role: .cancel) {}
        } message: {
            Text(L("books.transfer.confirm_detail"))
        }
    }

    private var confirmTitle: String {
        if let member = selectedMember {
            return L("books.transfer.confirm_title", member.username, vault.name)
        }
        return L("books.transfer.confirm_title_plain")
    }

    @ViewBuilder
    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            if candidates.isEmpty {
                Text(L("books.transfer.no_members"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                fieldLabel(L("books.transfer.new_owner"))
                Picker(L("books.transfer.new_owner"), selection: $selectedUserID) {
                    ForEach(candidates) { member in
                        Text(memberLabel(member)).tag(Optional(member.userID))
                    }
                }
                .pickerStyle(.menu)

                Text(L("books.transfer.hint"))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(theme.toneText("danger"))
                    .padding(.vertical, 4)
            }

            HStack {
                Spacer()
                Button {
                    showConfirm = true
                } label: {
                    Text(isSubmitting ? L("books.transfer.submitting") : L("books.remote.menu.transfer"))
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedUserID == nil || isSubmitting)
            }
        }
    }

    @ViewBuilder
    private func resultPanel(_ vault: RemoteVault) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(resultLabel(vault))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.text)
            } icon: {
                Image(systemName: "crown.fill")
                    .foregroundStyle(theme.warning)
            }
            Text(L("books.transfer.done_detail"))
                .font(.caption)
                .foregroundStyle(theme.textDim)
        }
    }

    private func resultLabel(_ vault: RemoteVault) -> String {
        if let owner = members.first(where: { $0.userID == vault.ownerUserID }) {
            return L("books.transfer.done_named", owner.username, vault.name)
        }
        return L("books.transfer.done_plain", vault.name)
    }

    private func memberLabel(_ member: RemoteMember) -> String {
        member.displayName.isEmpty
            ? "@\(member.username)"
            : "\(member.displayName) (@\(member.username))"
    }

    private func submit() async {
        errorMessage = nil
        guard let userID = selectedUserID else {
            errorMessage = L("books.transfer.pick_member")
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            transferred = try await appState.remoteVaultsStore.transferOwnership(newOwnerUserID: userID)
        } catch let error as LumiAPIError {
            errorMessage = describe(error)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func describe(_ error: LumiAPIError) -> String {
        error.localizedMessage { code, detail in
            switch code {
            case "forbidden": return L("books.transfer.forbidden")
            case "validation", "validation_failed": return detail ?? L("books.transfer.not_member")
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
