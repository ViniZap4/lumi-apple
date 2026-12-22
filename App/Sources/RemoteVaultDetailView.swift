import SwiftUI
import LumiKit
import LumiUI

/// Book settings for a server book (shown in `BookSettingsSheet`): name,
/// rename / send copy / transfer / delete, members, and — only when the
/// signed-in member holds the capability — roles, invites and the audit
/// log. Notes are not here: the explorer is the book's home.
struct RemoteVaultDetailView: View {
    let vault: RemoteVault
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var showCreateInvite: Bool = false
    @State private var showCreateNote: Bool = false
    @State private var showTransferOwnership: Bool = false
    @State private var showSendCopy: Bool = false
    @State private var isEditingName: Bool = false
    @State private var editedName: String = ""
    @State private var showDeleteConfirm: Bool = false
    @State private var manageError: String?
    /// `RemoteNote` queued for deletion, if any. Drives the confirmation
    /// dialog. `nil` when no delete is pending.
    @State private var noteToDelete: RemoteNote?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                memberSection
                AIBookPolicySection(vault: currentVault)
                if canManageMembers { roleSection }
                if canCreateInvites { inviteSection }
                if canReadAudit { auditSection }
                FederationsSection()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.background)
        .sheet(isPresented: $showCreateInvite) {
            CreateInviteSheet(vault: vault, roles: appState.remoteVaultsStore.roles)
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(isPresented: $showCreateNote) {
            CreateRemoteNoteSheet(vault: vault)
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(isPresented: $showTransferOwnership) {
            TransferOwnershipSheet(vault: currentVault, members: appState.remoteVaultsStore.members)
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(isPresented: $showSendCopy) {
            SendCopySheet(vault: currentVault)
                .environment(appState)
                .environment(\.theme, theme)
        }
        .confirmationDialog(
            noteToDelete.map { L("books.remote.delete_note.title_named", $0.title.isEmpty ? $0.id : $0.title) } ?? L("books.remote.delete_note.title"),
            isPresented: Binding(get: { noteToDelete != nil }, set: { if !$0 { noteToDelete = nil } }),
            titleVisibility: .visible,
            presenting: noteToDelete
        ) { row in
            Button(L("books.remote.delete_note.confirm"), role: .destructive) {
                Task { await commitDelete(row) }
            }
            Button(L("books.common.cancel"), role: .cancel) { noteToDelete = nil }
        } message: { _ in
            Text(L("books.remote.delete_note.message"))
        }
        .confirmationDialog(
            L("books.remote.delete_book.title", vault.name),
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(L("books.remote.delete_book.confirm"), role: .destructive) { Task { await commitDelete() } }
            Button(L("books.common.cancel"), role: .cancel) {}
        } message: {
            Text(L("books.remote.delete_book.message") + withheldWarning)
        }
    }

    /// Edits the server has not answered about go with the book: said before,
    /// since after it is gone there is nobody left to answer.
    private var withheldWarning: String {
        guard let book = appState.books.book(vaultID: vault.id.uuidString.lowercased()) else { return "" }
        let n = appState.bookWithheld(book)
        return n > 0 ? " " + L("sync.leave.message", n) : ""
    }

    /// Roles are an admin concern: shown with `members.manage` / `roles.*`.
    private var canManageMembers: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { ["*", "vault.*", "members.*", "members.manage", "roles.*", "roles.manage"].contains($0) }
    }

    /// `vault.manage` capability check against the current session's member row.
    private var canManageVault: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "vault.*" || $0 == "vault.manage" }
    }

    /// The freshest row for this vault. The `vault` prop is a snapshot from
    /// navigation time; the store row is replaced in place after rename or
    /// transfer-ownership, so prefer it when present.
    private var currentVault: RemoteVault {
        appState.remoteVaultsStore.vaults.first { $0.id == vault.id } ?? vault
    }

    /// The vault owner's user id (SPEC-V3 ownership). nil against pre-v3
    /// servers that don't emit `owner_user_id` yet.
    private var ownerUserID: UUID? {
        currentVault.ownerUserID
    }

    /// True when the signed-in user is this vault's owner. Ownership gates
    /// the transfer action — the server rejects non-owners with 403, so we
    /// don't offer the menu item at all.
    private var isOwner: Bool {
        guard let account = appState.activeAccount,
              let ownerUserID else { return false }
        return UUID(uuidString: account.userID) == ownerUserID
    }

    /// `vault.export` capability check — gates "Send a Copy…".
    private var canExportVault: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "vault.*" || $0 == "vault.export" }
    }

    private func commitRename() async {
        manageError = nil
        let trimmed = editedName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != vault.name else {
            isEditingName = false
            return
        }
        do {
            let renamed = try await appState.remoteVaultsStore.renameVault(vaultID: vault.id, name: trimmed)
            // Rename is for everyone (vault.manage); the book name is a cache.
            if let book = appState.books.book(vaultID: vault.id.uuidString.lowercased()) {
                appState.books.updateCachedName(book.id, to: renamed.name)
            }
            isEditingName = false
        } catch let error as LumiAPIError {
            manageError = describeManage(error)
        } catch {
            manageError = error.localizedDescription
        }
    }

    private func commitDelete() async {
        manageError = nil
        do {
            try await appState.remoteVaultsStore.deleteVault(vaultID: vault.id)
            if let book = appState.books.book(vaultID: vault.id.uuidString.lowercased()) {
                // asked before the delete; now nothing is left to wait for
                appState.removeBook(book, anyway: true)
            }
            // The store clears selectedVaultID; mirror to AppState so the
            // detail panel switches back to EmptyVaultPanel.
            appState.selectedRemoteVaultID = nil
        } catch let error as LumiAPIError {
            manageError = describeManage(error)
        } catch {
            manageError = error.localizedDescription
        }
    }

    private func describeManage(_ error: LumiAPIError) -> String {
        error.localizedMessage { code, detail in
            switch code {
            case "forbidden": return L("books.remote.error.manage_forbidden")
            case "not_found": return L("books.remote.error.book_gone")
            case "owner_protected": return detail ?? L("errors.code.owner_protected")
            default: return nil
            }
        }
    }

    @ViewBuilder
    private var auditSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(L("books.remote.audit.title"))
            if !canReadAudit && appState.remoteVaultsStore.auditEntries.isEmpty {
                Text(L("books.remote.audit.hidden"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else if appState.remoteVaultsStore.auditEntries.isEmpty {
                Text(appState.remoteVaultsStore.isLoading ? L("books.common.loading") : L("books.remote.audit.empty"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                ForEach(appState.remoteVaultsStore.auditEntries) { entry in
                    auditRow(entry)
                }
                if appState.remoteVaultsStore.auditHasMore {
                    Button {
                        Task { await appState.remoteVaultsStore.loadMoreAudit() }
                    } label: {
                        Label(L("books.common.load_more"), systemImage: "arrow.down.circle")
                            .font(.system(.callout, design: .monospaced))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.primary)
                }
            }
        }
    }

    /// `audit.read` capability check against the current session's member row.
    private var canReadAudit: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "audit.*" || $0 == "audit.read" || $0 == "vault.*" }
    }

    @ViewBuilder
    private func auditRow(_ entry: AuditEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .foregroundStyle(theme.accent)
                Text(entry.action)
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                Spacer()
                if let when = entry.createdAt {
                    Text(L10n.relative(when))
                        .font(.caption2)
                        .foregroundStyle(theme.textDim)
                }
            }
            HStack(spacing: 8) {
                if let actor = userLabel(for: entry.userID) {
                    Text(actor)
                        .font(.caption)
                        .foregroundStyle(theme.textDim)
                }
                if let ip = entry.ip, !ip.isEmpty {
                    Text("· \(ip)")
                        .font(.caption2)
                        .foregroundStyle(theme.textDim)
                }
            }
            if !entry.payload.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(entry.payload.keys.sorted(), id: \.self) { key in
                        if let value = entry.payload[key] {
                            payloadChip(key: key, value: value)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.overlayBackground)
        )
    }

    /// Resolve a user ID to a display label using the loaded members list.
    /// Falls back to a short UUID prefix when the user isn't in the vault's
    /// member list (e.g. a former member whose row was scrubbed).
    private func userLabel(for id: UUID?) -> String? {
        guard let id else { return nil }
        if let member = appState.remoteVaultsStore.members.first(where: { $0.userID == id }) {
            return "@\(member.username)"
        }
        return L("books.remote.user_id", String(id.uuidString.prefix(8).lowercased()))
    }

    private func payloadChip(key: String, value: AuditJSONValue) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.textDim)
            Text(value.preview)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(theme.background)
        .clipShape(Capsule())
    }

    @ViewBuilder
    private var inviteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle(L("books.remote.invites.title"))
                Spacer()
                if canCreateInvites {
                    Button {
                        showCreateInvite = true
                    } label: {
                        Label(L("books.remote.invites.new"), systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.primary)
                }
            }

            if appState.remoteVaultsStore.invites.isEmpty {
                Text(canCreateInvites ? L("books.remote.invites.empty") : L("books.remote.invites.hidden"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                ForEach(appState.remoteVaultsStore.invites) { invite in
                    inviteRow(invite)
                }
            }
        }
    }

    /// `members.invite` capability is owned by the current session's member
    /// row. We look it up against the vault's member list.
    private var canCreateInvites: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "members.*" || $0 == "members.invite" || $0 == "vault.*" }
    }

    @ViewBuilder
    private func inviteRow(_ invite: VaultInvite) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "envelope")
                    .foregroundStyle(invite.isActive ? theme.accent : theme.textDim)
                Text(roleName(for: invite.roleID))
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                if let hint = invite.emailHint, !hint.isEmpty {
                    Text("· \(hint)")
                        .font(.caption)
                        .foregroundStyle(theme.textDim)
                }
                Spacer()
                statusBadge(for: invite)
                if invite.isActive && canCreateInvites {
                    Button {
                        Task { await revoke(invite) }
                    } label: {
                        Label(L("books.remote.invites.revoke"), systemImage: "xmark.circle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.textDim)
                }
            }
            Text(invite.token)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.textDim)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 12) {
                if invite.maxUses > 0 {
                    Text(L("books.remote.invites.uses", invite.useCount, invite.maxUses))
                        .font(.caption2)
                        .foregroundStyle(theme.textDim)
                } else {
                    Text(L("books.remote.invites.unlimited", invite.useCount))
                        .font(.caption2)
                        .foregroundStyle(theme.textDim)
                }
                if let expires = invite.expiresAt {
                    Text(L("books.invite.expires", L10n.date(expires, date: .abbreviated, time: .shortened)))
                        .font(.caption2)
                        .foregroundStyle(theme.textDim)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.overlayBackground)
        )
        .opacity(invite.isActive ? 1.0 : 0.6)
    }

    @ViewBuilder
    private func statusBadge(for invite: VaultInvite) -> some View {
        let (label, color): (String, Color) = {
            if invite.isRevoked { return (L("books.remote.invites.state.revoked"), theme.error) }
            if invite.isExpired { return (L("books.remote.invites.state.expired"), theme.error) }
            if invite.isExhausted { return (L("books.remote.invites.state.used_up"), theme.warning) }
            return (L("books.remote.invites.state.active"), theme.accent)
        }()
        Text(label)
            .font(.system(.caption2, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(theme.background)
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func roleName(for id: UUID) -> String {
        appState.remoteVaultsStore.roles.first(where: { $0.id == id })?.name ?? L("books.remote.unknown_role")
    }

    private func revoke(_ invite: VaultInvite) async {
        try? await appState.remoteVaultsStore.revokeInvite(token: invite.token)
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if isEditingName {
                    TextField(L("books.remote.name_placeholder"), text: $editedName, onCommit: { Task { await commitRename() } })
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.title2, design: .default).weight(.semibold))
                        .frame(maxWidth: 400)
                    Button(L("books.common.save")) { Task { await commitRename() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(editedName.trimmingCharacters(in: .whitespaces).isEmpty || editedName == vault.name)
                    Button(L("books.common.cancel")) {
                        isEditingName = false
                        editedName = vault.name
                        manageError = nil
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text(vault.name)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.text)
                }
                Spacer()
                if canManageVault || isOwner || canExportVault, !isEditingName {
                    Menu {
                        if canManageVault {
                            Button {
                                editedName = vault.name
                                isEditingName = true
                            } label: {
                                Label(L("books.remote.menu.rename"), systemImage: "pencil")
                            }
                        }
                        if canExportVault {
                            Button {
                                showSendCopy = true
                            } label: {
                                Label(L("books.remote.menu.send_copy"), systemImage: "doc.on.doc")
                            }
                        }
                        if isOwner {
                            Button {
                                showTransferOwnership = true
                            } label: {
                                Label(L("books.remote.menu.transfer"), systemImage: "crown")
                            }
                        }
                        if canManageVault {
                            Divider()
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label(L("books.remote.menu.delete"), systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.textDim)
                }
                Button {
                    Task { await appState.remoteVaultsStore.selectVault(vault.id) }
                } label: {
                    Label(L("books.common.refresh"), systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.textDim)
                .disabled(appState.remoteVaultsStore.isLoading)
            }
            if let manageError {
                Text(manageError)
                    .font(.caption)
                    .foregroundStyle(theme.toneText("danger"))
            }
            Text(vault.slug)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(theme.textDim)
            if let created = vault.createdAt {
                Text(L("books.remote.created", L10n.date(created)))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            }
            if let provenance = currentVault.copiedFrom {
                Label {
                    Text(copiedFromLabel(provenance))
                        .font(.system(.caption, design: .monospaced))
                } icon: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2)
                }
                .foregroundStyle(theme.textDim)
                .help(L("books.remote.copy_hint"))
            }
            if let error = appState.remoteVaultsStore.lastError {
                Text(describe(error))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.toneText("danger"))
                    .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private var memberSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(L("books.remote.members.title"))
            if appState.remoteVaultsStore.members.isEmpty {
                Text(appState.remoteVaultsStore.isLoading ? L("books.common.loading") : L("books.remote.members.empty"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                ForEach(appState.remoteVaultsStore.members) { member in
                    memberRow(member)
                }
            }
        }
    }

    @ViewBuilder
    private func memberRow(_ member: RemoteMember) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle")
                .foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName.isEmpty ? member.username : member.displayName)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(theme.text)
                Text("@\(member.username)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            }
            Spacer()
            if member.userID == ownerUserID {
                ownerBadge
            }
            roleChip(member.roleName, isSeed: member.isSeedRole)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.overlayBackground)
        )
    }

    @ViewBuilder
    private var roleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(L("books.remote.roles.title"))
            if appState.remoteVaultsStore.roles.isEmpty {
                Text(appState.remoteVaultsStore.isLoading ? L("books.common.loading") : L("books.remote.roles.empty"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                ForEach(appState.remoteVaultsStore.roles) { role in
                    roleRow(role)
                }
            }
        }
    }

    @ViewBuilder
    private func roleRow(_ role: RemoteRole) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(role.name)
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                if role.isSeed {
                    Text(L("books.remote.roles.seed"))
                        .font(.system(.caption2, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(theme.overlayBackground)
                        .foregroundStyle(theme.textDim)
                        .clipShape(Capsule())
                }
            }
            if role.capabilities.isEmpty {
                Text(L("books.remote.roles.no_caps"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(role.capabilities, id: \.self) { cap in
                        Text(cap)
                            .font(.system(.caption2, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.overlayBackground)
                            .foregroundStyle(theme.toneText("accent"))
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle(L("books.remote.notes.title"))
                Spacer()
                if canCreateNotes {
                    Button {
                        showCreateNote = true
                    } label: {
                        Label(L("books.remote.notes.new"), systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.primary)
                }
            }
            if !canReadNotes && appState.remoteVaultsStore.notes.isEmpty {
                Text(L("books.remote.notes.hidden"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else if appState.remoteVaultsStore.notes.isEmpty {
                Text(appState.remoteVaultsStore.isLoading ? L("books.common.loading") : L("books.remote.notes.empty"))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                ForEach(appState.remoteVaultsStore.notes) { note in
                    Button {
                        openServerNote(note)
                    } label: {
                        noteRow(note)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(L("books.common.open")) { openServerNote(note) }
                        if canDeleteNotes {
                            Divider()
                            Button(L("books.common.delete_ellipsis"), role: .destructive) {
                                noteToDelete = note
                            }
                        }
                    }
                }
                if appState.remoteVaultsStore.notesHasMore {
                    Button {
                        Task { await appState.remoteVaultsStore.loadMoreNotes() }
                    } label: {
                        Label(L("books.common.load_more"), systemImage: "arrow.down.circle")
                            .font(.system(.callout, design: .monospaced))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.primary)
                }
            }
        }
    }

    /// Trigger a read-only open of the given server note. Sets the
    /// app-level selection synchronously (so the route flips immediately)
    /// and kicks off the content fetch — `RemoteNoteDetailView` renders
    /// the loading state while the request is in flight.
    private func openServerNote(_ note: RemoteNote) {
        appState.selectedRemoteNoteID = note.id
        let store = appState.remoteVaultsStore
        Task { await store.loadOpenNote(vaultID: note.vaultID, noteID: note.id) }
    }

    /// `note.read` capability check against the current session's member row.
    private var canReadNotes: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "note.*" || $0 == "note.read" || $0 == "vault.*" }
    }

    /// `note.create` capability check (slice 4b). Mirrors the note.read /
    /// note.edit checks elsewhere.
    private var canCreateNotes: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "note.*" || $0 == "note.create" || $0 == "vault.*" }
    }

    /// `note.delete` capability check (slice 4b).
    private var canDeleteNotes: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        guard let caps = me?.capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "note.*" || $0 == "note.delete" || $0 == "vault.*" }
    }

    private func commitDelete(_ row: RemoteNote) async {
        manageError = nil
        do {
            try await appState.remoteVaultsStore.deleteNote(noteID: row.id)
            // If the deleted note was open, drop it from the route. The
            // store has already cleared `openNoteContent` for us — we just
            // need to mirror that into `selectedRemoteNoteID` so RootView
            // routes back to the vault-detail view.
            if appState.selectedRemoteNoteID == row.id {
                appState.selectedRemoteNoteID = nil
                appState.remoteEditor.reset()
                appState.remoteEditorMode = .view
            }
            noteToDelete = nil
        } catch let error as LumiAPIError {
            manageError = describe(error)
            noteToDelete = nil
        } catch {
            manageError = error.localizedDescription
            noteToDelete = nil
        }
    }

    @ViewBuilder
    private func noteRow(_ note: RemoteNote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(theme.accent)
                Text(note.title.isEmpty ? note.id : note.title)
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if let updated = note.updatedAt {
                    Text(updated.formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(theme.textDim)
                }
            }
            Text(note.path)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.overlayBackground)
        )
    }

    private func copiedFromLabel(_ provenance: VaultCopyProvenance) -> String {
        if let when = provenance.copiedAt {
            return L("books.remote.copied_from_on", provenance.slug, L10n.date(when))
        }
        return L("books.remote.copied_from", provenance.slug)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(theme.toneText("accent"))
    }

    /// Crown chip marking the vault owner (SPEC-V3 ownership). The owner
    /// holds a non-removable Admin-equivalent grant — remove/demote always
    /// bounces server-side (`owner_protected`), so the badge doubles as the
    /// "why can't I touch this row" hint.
    private var ownerBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "crown.fill")
                .font(.caption2)
            Text(L("books.remote.owner"))
                .font(.system(.caption, design: .monospaced).weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(theme.overlayBackground)
                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
        )
        .foregroundStyle(theme.toneText("warning"))
        .help(L("books.remote.owner_hint"))
    }

    private func roleChip(_ name: String, isSeed: Bool) -> some View {
        Text(name)
            .font(.system(.caption, design: .monospaced).weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(theme.overlayBackground)
                    .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
            )
            .foregroundStyle(isSeed ? theme.toneText("accent") : theme.primary)
    }

    private func describe(_ error: LumiAPIError) -> String {
        error.localizedMessage()
    }
}

/// Minimal wrapping HStack-of-rows. SwiftUI doesn't have a built-in flow
/// layout pre-iOS 16+ but Layout is available on our deployment target.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var current = CGPoint.zero
        var maxX: CGFloat = 0
        var rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if current.x + size.width > width {
                current.x = 0
                current.y += rowHeight + spacing
                rowHeight = 0
            }
            maxX = max(maxX, current.x + size.width)
            rowHeight = max(rowHeight, size.height)
            current.x += size.width + spacing
        }
        return CGSize(width: maxX, height: current.y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width
        var current = CGPoint(x: bounds.minX, y: bounds.minY)
        var rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if current.x + size.width > bounds.minX + width {
                current.x = bounds.minX
                current.y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: current, proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            current.x += size.width + spacing
        }
    }
}
