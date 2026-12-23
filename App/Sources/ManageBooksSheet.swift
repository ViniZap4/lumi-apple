import SwiftUI
import LumiKit
import LumiUI

/// "Livros e servidores" (SPEC-LIVROS-SERVIDORES §7), the evolution of
/// "Gerenciar livros": one row per book with where it lives, your role, the
/// shared status and the last upload, plus a per-book action menu. Keys
/// (context `books.overview`): `j/k`, `Enter` open, `m`/`.` menu, `p` People,
/// `Esc` back out (menu, then confirm, then the screen). Destructive entries
/// confirm inline. Drag still reorders.
struct ManageBooksSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var order: [Book] = []
    @State private var model = BooksOverviewModel(rows: [])
    @State private var editing: String?
    @State private var draftName = ""
    @State private var roles: [String: String] = [:]
    @State private var canManage: [String: Bool] = [:]
    @State private var relinkChoices: [String: [(AccountKey, RemoteVault)]] = [:]
    @State private var errorMessage: String?
    @FocusState private var focused: Bool
    @FocusState private var renameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("books.manage.title")).font(ShellFont.chromeBold).foregroundStyle(theme.text)
                Spacer()
                Button(L("books.common.done")) { dismiss() }.buttonStyle(.borderless)
            }
            if let reason = appState.books.readOnlyReason {
                Text(reason).font(.caption).foregroundStyle(theme.toneText("warning"))
            }
            if order.isEmpty {
                Text(L("books.overview.empty")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List {
                    ForEach(order) { book in
                        row(book)
                            .listRowBackground(model.current?.id == book.id ? theme.accent.opacity(0.14) : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { select(book) }
                    }
                    .onMove { from, to in
                        order.move(fromOffsets: from, toOffset: to)
                        appState.books.reorder(order.map(\.id))
                        rebuild()
                    }
                }
                .scrollContentBackground(.hidden)
                .frame(minHeight: 260)
            }
            footer
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 440)
        .background(theme.background)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in handle(press) }
        .task {
            focused = true
            await load()
        }
    }

    // MARK: Footer: confirm, menu, hint

    @ViewBuilder
    private var footer: some View {
        if let errorMessage {
            Text(errorMessage).font(.callout).foregroundStyle(theme.toneText("danger"))
        }
        if let action = model.confirming, let row = model.current {
            Text(row.confirmText(action))
                .font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).stroke(theme.warning, lineWidth: 0.5))
        } else if let items = model.menu {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    HStack(spacing: 8) {
                        Text(String(item.action.key)).font(ShellFont.small).foregroundStyle(theme.textDim).frame(width: 14)
                        Text(item.title).font(ShellFont.chrome)
                            .foregroundStyle(item.enabled ? (item.action.isDestructive ? theme.toneText("danger") : theme.text) : theme.textDim)
                        if let why = item.disabledReason {
                            Text(why).font(ShellFont.small).foregroundStyle(theme.textDim)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(i == model.menuCursor ? theme.accent.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                    .onTapGesture { apply(model.press(.char(item.action.key))) }
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).stroke(theme.border, lineWidth: 0.5))
            Text(L("books.overview.menu_hint")).font(ShellFont.small).foregroundStyle(theme.textDim)
        } else {
            if let notice = model.notice {
                Text(notice).font(ShellFont.small).foregroundStyle(theme.toneText("warning"))
            }
            Text(L("books.overview.hint")).font(ShellFont.small).foregroundStyle(theme.textDim)
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ book: Book) -> some View {
        let status = appState.sync.status(for: book)
        HStack(spacing: 10) {
            BookStatusDot(status: status)
            if editing == book.id {
                TextField(L("books.create.name"), text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($renameFocused)
                    .onSubmit { Task { await commitRename(book) } }
                    .lumiOnExit { cancelRename() }
                Button(L("books.common.save")) { Task { await commitRename(book) } }
                Button(L("books.common.cancel")) { cancelRename() }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.name).font(.system(.body, design: .monospaced))
                    Text(detail(book, status: status))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(theme.textDim)
                }
                Spacer()
                Button { select(book); apply(model.press(.char("m"))) } label: { Image(systemName: "ellipsis.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L("books.manage.title"))
            }
        }
        .padding(.vertical, 3)
    }

    private func detail(_ book: Book, status: BookSyncStatus) -> String {
        guard let row = model.rows.first(where: { $0.id == book.id }) else { return book.name }
        var parts = [row.whereLabel]
        if book.kind == .bound, book.vaultID == nil { parts.append(L("books.manage.incomplete", book.accountKey?.description ?? "?")) }
        if let role = row.role { parts.append(L("books.overview.role", role)) }
        parts.append(status.label)
        if row.uploadIncomplete { parts.append(L("books.manage.link_incomplete")) }
        parts.append(row.lastUpload.map { L("books.overview.last", L10n.relative($0)) } ?? L("books.overview.never"))
        return parts.joined(separator: " · ")
    }

    // MARK: Keys and actions

    private func select(_ book: Book) {
        if let i = model.rows.firstIndex(where: { $0.id == book.id }) {
            while model.cursor < i { model.press(.char("j")) }
            while model.cursor > i { model.press(.char("k")) }
        }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard editing == nil else { return .ignored }
        let key: BooksOverviewKey
        switch press.key {
        case .return: key = .enter
        case .escape: key = .escape
        case .upArrow: key = .up
        case .downArrow: key = .down
        default:
            guard press.modifiers.subtracting(.shift).isEmpty, let c = press.characters.first else { return .ignored }
            key = .char(c)
        }
        apply(model.press(key))
        return .handled
    }

    private func apply(_ effect: BooksOverviewEffect) {
        guard case let .run(action, bookID) = effect, let book = appState.books.book(bookID) else {
            if effect == .close { dismiss() }
            return
        }
        errorMessage = nil
        switch action {
        case .open, .people, .signIn: break
        default:
            if let why = appState.books.keptElsewhereReason(book.id) { errorMessage = why; return }
        }
        switch action {
        case .open:
            dismiss()
            DispatchQueue.main.async { appState.openBookFromOverlay(book) }
        case .link:
            dismiss()
            DispatchQueue.main.async { appState.linkServerBook = book }
        case .people:
            dismiss()
            Task { @MainActor in
                if appState.openBook?.id != book.id { await appState.selectBook(book) }
                appState.bookSettingsTab = .people
                appState.showBookSettings = true
            }
        case .rename:
            draftName = book.name
            editing = book.id
            renameFocused = true
        case .switchServer(let alt):
            Task { if await appState.switchServer(book.id, to: alt) { rebuild() } else { dismiss() } }
        case .relink(let key, let vaultID):
            if let vid = UUID(uuidString: vaultID) {
                Task { await relink(book, to: key, vaultID: vid) }
            }
        case .signIn:
            appState.signInPrefill = book.accountKey
            dismiss()
            appState.showAddServer = true
        case .unlink:
            if appState.bookWithheld(book) > 0 { dismiss() }
            appState.unlinkBook(book)
            refresh()
        case .remove:
            if appState.bookWithheld(book) > 0 { dismiss() }
            appState.removeBook(book)
            refresh()
        }
    }

    /// The folder starts to follow the server, unless another program keeps it.
    private func relink(_ book: Book, to key: AccountKey, vaultID: UUID) async {
        if let session = VaultSession.open(book: book, bookmark: appState.books.bookmarks.bookmark(for: book.id)) {
            defer { session.close() }
            let root = session.rootURL, rows = appState.books.keptElsewhere
            if let found = await Task.detached(operation: { MirrorKeeper.other(root, rows: rows, deep: true) }).value {
                errorMessage = found.message
                return
            }
        }
        guard appState.books.relink(book.id, to: key, vaultID: vaultID) else {
            errorMessage = appState.books.readOnlyReason ?? L("books.registry.not_saved")
            return
        }
        refresh()
        await appState.sync.refreshListings()
    }

    // MARK: Data

    private func rebuild() {
        let rows = order.map { book -> BooksOverviewRow in
            let key = book.accountKey
            let root = book.path.map { URL(fileURLWithPath: expandHomeRelative($0), isDirectory: true) }
            let incomplete = (try? LinkJob.find(bookID: book.id, root: root))?.unfinished ?? false
            return BooksOverviewRow(
                book: book,
                status: appState.sync.status(for: book),
                role: roles[book.id],
                lastUpload: appState.sync.lastSyncedAt[book.id] ?? book.disclosure.flatMap { $0.at == BooksFile.noDate ? nil : $0.at },
                uploadIncomplete: incomplete,
                signedIn: key.map { appState.accounts.state($0).isSignedIn } ?? true,
                canManage: canManage[book.id] == true,
                alternates: appState.sync.alternates[book.id] ?? [],
                relinkChoices: (relinkChoices[book.id] ?? []).map { ($0.0, $0.1.id.uuidString.lowercased(), $0.1.name) })
        }
        model.update(rows)
    }

    private func refresh() {
        order = appState.books.books.sorted(by: Book.registryOrder)
        rebuild()
    }

    private func load() async {
        appState.books.reload()
        refresh()
        for book in order where book.kind == .bound {
            guard let key = book.accountKey, appState.accounts.state(key).isSignedIn,
                  let client = appState.accounts.client(for: key) else { continue }
            if let vault = book.vaultUUID {
                if let members = try? await client.listMembers(vaultID: vault),
                   let me = members.first(where: { $0.username == key.username }) {
                    canManage[book.id] = me.capabilities.contains { $0 == "*" || $0 == "vault.*" || $0 == "vault.manage" }
                    roles[book.id] = me.roleName
                }
            } else if let server = book.serverURL {
                var choices: [(AccountKey, RemoteVault)] = []
                for acc in appState.accounts.accounts(on: server) where appState.accounts.state(acc.key).isSignedIn {
                    if let vaults = try? await appState.accounts.client(for: acc.key)?.listVaults() {
                        for v in vaults where appState.books.book(vaultID: v.id.uuidString.lowercased()) == nil {
                            choices.append((acc.key, v))
                        }
                    }
                }
                relinkChoices[book.id] = choices
            }
        }
        rebuild()
    }

    private func cancelRename() {
        editing = nil
        focused = true
    }

    private func commitRename(_ book: Book) async {
        errorMessage = nil
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { cancelRename(); return }
        switch book.kind {
        case .local:
            appState.books.rename(book.id, to: name)
        case .bound:
            guard let key = book.accountKey, let vault = book.vaultUUID,
                  let client = appState.accounts.client(for: key) else { return }
            do {
                let updated = try await client.renameVault(vaultID: vault, name: name)
                appState.books.updateCachedName(book.id, to: updated.name)
            } catch {
                errorMessage = L("books.manage.rename_failed", "\(error)")
                return
            }
        }
        cancelRename()
        refresh()
    }
}
