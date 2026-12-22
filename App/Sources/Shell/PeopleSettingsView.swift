import SwiftUI
import LumiKit
import LumiUI

/// The "Pessoas" tab of the book settings (SPEC-LIVROS-SERVIDORES §4): who
/// reaches this book, with role and since-when, on the existing members,
/// roles and invites endpoints. Every control stays visible and says why
/// when it is disabled. Keys: `j/k` move, `r` role, `x` remove (inline
/// confirm), `i` invite by link, Esc backs out of the inline step first.
struct PeopleSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var model: PeopleModel?
    @State private var showInvite = false
    /// Group and organization grants (SPEC-ENTERPRISE §6.1); nil: the
    /// server has no organization (section hidden) or not loaded yet.
    @State private var grants: [BookGrant]?
    @FocusState private var focused: Bool

    private var store: RemoteVaultsStore { appState.remoteVaultsStore }

    var body: some View {
        Group {
            if appState.openBook?.kind != .bound || appState.selectedRemoteVaultID == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("books.people.not_server")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                    if let book = appState.openBook, book.kind == .local {
                        Button(L("books.manage.link")) {
                            appState.showBookSettings = false
                            DispatchQueue.main.async { appState.linkServerBook = book }
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let model {
                content(model)
            } else {
                Color.clear
            }
        }
        .onAppear(perform: setUp)
        .onChange(of: store.members) { _, _ in refresh() }
        .onChange(of: store.roles) { _, _ in refresh() }
        .sheet(isPresented: $showInvite) {
            if let vault = vault {
                CreateInviteSheet(vault: vault, roles: store.roles)
                    .environment(appState)
                    .environment(\.theme, theme)
            }
        }
    }

    private var vault: RemoteVault? {
        guard let id = appState.selectedRemoteVaultID else { return nil }
        return store.vaults.first { $0.id == id }
    }

    private func setUp() {
        guard model == nil else { return }
        model = PeopleModel(
            changeRole: { (uid, rid) async throws(LumiAPIError) in
                try await appState.remoteVaultsStore.changeMemberRole(userID: uid, roleID: rid)
            },
            remove: { (uid) async throws(LumiAPIError) in
                try await appState.remoteVaultsStore.removeMember(userID: uid)
            })
        refresh()
        Task { await store.refreshInvites() }
        Task { await loadGrants() }
        focused = true
    }

    private func loadGrants() async {
        guard let id = appState.selectedRemoteVaultID else { return }
        grants = (try? await store.apiClient.bookGrants(vaultID: id)) ?? nil
    }

    private func refresh() {
        model?.update(members: store.members, roles: store.roles, ownerID: vault?.ownerUserID,
                      meUsername: appState.activeAccount?.username)
    }

    private var canInvite: Bool {
        PeopleLogic.canInvite(store.members, meUsername: appState.activeAccount?.username)
    }

    // MARK: Content

    private func content(_ m: PeopleModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("books.people.title")).font(ShellFont.chromeBold).foregroundStyle(theme.text)
                Text(L("books.people.subtitle")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                if m.rows.isEmpty {
                    Text(store.isLoading ? L("books.common.loading") : L("books.people.empty"))
                        .font(ShellFont.chrome).foregroundStyle(theme.textDim)
                }
                ForEach(Array(m.rows.enumerated()), id: \.element.id) { i, row in
                    rowView(m, i, row)
                }
                if let e = m.error { Text(e).font(ShellFont.chrome).foregroundStyle(theme.toneText("danger")) }
                groupsSection
                inviteSection
                Text(L("books.people.hint")).font(ShellFont.small).foregroundStyle(theme.textDim).padding(.top, 6)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusable()
        .focused($focused)
        .onKeyPress(phases: .down) { press in handle(press, m) }
        .animation(appState.animation(.fast), value: m.mode)
    }

    /// "Grupos": who reaches the book through a group or the whole
    /// organization, with the role and whether sub-groups inherit it.
    /// Read-only here (grants are managed in the admin panel for now).
    @ViewBuilder
    private var groupsSection: some View {
        if let grants, !grants.isEmpty {
            Text(L("books.people.groups")).font(ShellFont.chromeBold).foregroundStyle(theme.text).padding(.top, 10)
            ForEach(grants) { g in
                HStack(spacing: 10) {
                    Image(systemName: g.subjectKind == "org" ? "building.2" : "person.2").foregroundStyle(theme.accent)
                    Text(g.subjectTitle).font(ShellFont.row).foregroundStyle(theme.text)
                    Spacer(minLength: 8)
                    Text(g.detail).font(ShellFont.small).foregroundStyle(theme.textDim)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
            }
        }
    }

    private func rowView(_ m: PeopleModel, _ i: Int, _ row: PeopleRow) -> some View {
        let selected = i == m.selection
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle").foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(row.title).font(ShellFont.row).foregroundStyle(theme.text)
                        if row.isMe { badge(L("books.people.you")) }
                        if row.isOwner { badge(L("books.people.owner")) }
                    }
                    HStack(spacing: 6) {
                        Text("@\(row.member.username)").font(ShellFont.small).foregroundStyle(theme.textDim)
                        if let d = row.member.joinedAt {
                            Text(L("books.people.since", L10n.date(d))).font(ShellFont.small).foregroundStyle(theme.textDim)
                        }
                    }
                }
                Spacer()
                roleControl(m, i, row)
                Button(role: .destructive) { m.select(i); m.askRemove() } label: { Image(systemName: "person.badge.minus") }
                    .buttonStyle(.borderless)
                    .disabled(row.removeBlock != nil)
                    .help(row.removeBlock.map(blockText) ?? L("books.people.remove"))
            }
            if selected, case let .choosingRole(idx) = m.mode {
                Text(L("books.people.role_pick", row.title)).font(ShellFont.small).foregroundStyle(theme.textDim)
                ForEach(Array(m.roles.enumerated()), id: \.element.id) { j, role in
                    HStack {
                        Image(systemName: j == idx ? "chevron.right" : "").frame(width: 12)
                        Text(role.name).font(ShellFont.chrome).foregroundStyle(j == idx ? theme.text : theme.textDim)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { m.move(j - idx); Task { await m.applyRole() } }
                }
            }
            if selected, m.mode == .confirmingRemove {
                HStack {
                    Text(L("books.people.remove_confirm", row.title, appState.openBook?.name ?? ""))
                        .font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                    Spacer()
                    Button(L("books.common.cancel")) { m.cancel() }
                    Button(L("books.people.remove_yes"), role: .destructive) { Task { await m.confirmRemove() } }
                }
            }
            if selected, m.mode == .browsing, let why = row.changeBlock ?? row.removeBlock {
                Text(blockText(why)).font(ShellFont.small).foregroundStyle(theme.textDim)
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? theme.overlayBackground : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(selected ? theme.accent.opacity(0.5) : .clear, lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture { m.select(i); focused = true }
    }

    @ViewBuilder
    private func roleControl(_ m: PeopleModel, _ i: Int, _ row: PeopleRow) -> some View {
        if row.changeBlock == nil, !m.roles.isEmpty {
            Menu {
                ForEach(m.roles) { role in
                    Button(role.name) { m.select(i); m.beginRoleChange(); selectRole(m, role) }
                }
            } label: { chip(row.member.roleName) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L("books.people.change"))
        } else {
            chip(row.member.roleName)
                .help(row.changeBlock.map(blockText) ?? "")
        }
    }

    private func selectRole(_ m: PeopleModel, _ role: RemoteRole) {
        guard let idx = m.roles.firstIndex(where: { $0.id == role.id }), case let .choosingRole(cur) = m.mode else { return }
        m.move(idx - cur)
        Task { await m.applyRole() }
    }

    private func chip(_ name: String) -> some View {
        Text(name)
            .font(.system(.caption, design: .monospaced).weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(theme.overlayBackground).overlay(Capsule().stroke(theme.border, lineWidth: 0.5)))
            .foregroundStyle(theme.primary)
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(ShellFont.small).padding(.horizontal, 5)
            .background(Capsule().fill(theme.overlayBackground)).foregroundStyle(theme.textDim)
    }

    private func blockText(_ b: PeopleBlock) -> String {
        switch b {
        case .noCapability: return L("books.people.block.no_cap")
        case .owner: return L("books.people.block.owner")
        case .yourself: return L("books.people.block.self")
        }
    }

    // MARK: Invites (links)

    private var inviteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("books.people.invites")).font(ShellFont.chromeBold).foregroundStyle(theme.textDim)
                Spacer()
                Button(L("books.people.invite")) { showInvite = true }
                    .disabled(!canInvite)
                    .help(canInvite ? "" : L("books.people.invite_blocked"))
            }
            if !canInvite {
                Text(L("books.people.invite_blocked")).font(ShellFont.small).foregroundStyle(theme.textDim)
            } else {
                let active = store.invites.filter(\.isActive)
                if active.isEmpty {
                    Text(L("books.people.invites_none")).font(ShellFont.small).foregroundStyle(theme.textDim)
                }
                ForEach(active) { inv in
                    HStack {
                        Text(L("books.people.invite_line", roleName(inv.roleID), inv.useCount, inv.maxUses))
                            .font(ShellFont.small).foregroundStyle(theme.text)
                        Spacer()
                        Button(L("books.people.revoke")) { Task { try? await store.revokeInvite(token: inv.token) } }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(.top, 12)
    }

    private func roleName(_ id: UUID) -> String { store.roles.first { $0.id == id }?.name ?? "?" }

    // MARK: Keys

    private func handle(_ press: KeyPress, _ m: PeopleModel) -> KeyPress.Result {
        if press.modifiers.contains(.command) || press.modifiers.contains(.control) { return .ignored }
        switch (m.mode, press.key) {
        case (.browsing, .escape): return .ignored            // closes the sheet
        case (_, .escape): m.cancel(); return .handled
        case (_, .downArrow): m.move(1); return .handled
        case (_, .upArrow): m.move(-1); return .handled
        case (.choosingRole, .return): Task { await m.applyRole() }; return .handled
        case (.confirmingRemove, .return): Task { await m.confirmRemove() }; return .handled
        default: break
        }
        switch press.characters {
        case "j": m.move(1)
        case "k": m.move(-1)
        case "G": m.bottom()
        case "g": m.top()
        case "r": m.beginRoleChange()
        case "x": m.askRemove()
        case "y": if m.mode == .confirmingRemove { Task { await m.confirmRemove() } } else { return .ignored }
        case "i": if canInvite { showInvite = true } else { return .ignored }
        default: return .ignored
        }
        return .handled
    }
}
