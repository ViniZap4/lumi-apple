import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

/// State behind "Ligar a um servidor…" before the job starts: which account,
/// create or merge, the target book. Once the person continues, a `LinkFlow`
/// (LumiKit) owns the run; nothing here talks to the server except the
/// read-only listing of merge targets.
@MainActor
@Observable
final class LinkServerModel {
    let book: Book
    var accountKey: AccountKey?
    var mode: LinkMode = .create
    var name: String
    var vaults: [RemoteVault] = []
    var vaultsLoading = false
    var vaultIndex = 0
    var jobInBook = false
    var writeIDs = true
    var flow: LinkFlow?
    var existing: LinkJob?
    var error: String?
    var starting = false
    var copied = false
    @ObservationIgnored private var session: VaultSession?

    init(book: Book) {
        self.book = book
        self.name = book.name
    }

    func signedInAccounts(_ appState: AppState) -> [Account] {
        appState.accounts.accounts.filter { appState.accounts.state($0.key).isSignedIn }
    }

    /// The folder, opened through its bookmark (sandbox) or its path.
    func root(_ appState: AppState) -> URL? {
        if session == nil {
            session = VaultSession.open(book: book, bookmark: appState.books.bookmarks.bookmark(for: book.id))
        }
        return session?.rootURL
    }

    func close() {
        session?.close()
        session = nil
    }

    func prepare(_ appState: AppState) {
        accountKey = accountKey ?? signedInAccounts(appState).first?.key
        guard let root = root(appState) else { error = L("books.link.no_folder"); return }
        if let job = try? LinkJob.find(bookID: book.id, root: root), job.unfinished {
            existing = job
            if let acc = signedInAccounts(appState).first(where: { $0.serverURL == job.server && $0.username == job.account }) {
                accountKey = acc.key
            }
        }
    }

    func loadVaults(_ appState: AppState) async {
        guard mode == .merge, let key = accountKey, let client = appState.accounts.client(for: key) else { return }
        vaultsLoading = true
        defer { vaultsLoading = false }
        let all = (try? await client.listVaults()) ?? []
        vaults = all.filter { $0.canEdit != false && !$0.isMirror }
        vaultIndex = min(vaultIndex, max(0, vaults.count - 1))
    }

    /// Continue from the choice step: scan, then the disclosure (or the run
    /// when the same server was already accepted and nothing grew).
    func begin(_ appState: AppState) async {
        guard let key = accountKey, let client = appState.accounts.client(for: key), let root = root(appState) else { return }
        starting = true
        defer { starting = false }
        error = nil
        let rows = appState.books.keptElsewhere
        if let found = await Task.detached(operation: { MirrorKeeper.other(root, rows: rows, deep: true) }).value {
            error = found.message
            return
        }
        var targetVault: RemoteVault?
        if mode == .merge {
            guard vaults.indices.contains(vaultIndex) else { return }
            targetVault = vaults[vaultIndex]
        }
        let vaultForText = targetVault?.id
        let f = LinkFlow(book: book, root: root, account: key, api: LumiLinkAPI(client: client), registry: appState.books,
                         serverText: { [client] noteID in
            // keep_server / keep_both: the whole server note, frontmatter included (as the TUI writes it).
            guard let vault = vaultForText else { return nil }
            guard let c = try? await client.getNoteContent(vaultID: vault, noteID: noteID) else { return nil }
            return LinkServerText.render(c)
        })
        f.mode = mode
        f.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? book.name : name.trimmingCharacters(in: .whitespacesAndNewlines)
        f.jobInBook = jobInBook
        f.writeIDs = writeIDs
        if let t = targetVault {
            f.target = LinkRemoteVault(id: t.id.uuidString.lowercased(), name: t.name)
            if let ms = try? await client.listMembers(vaultID: t.id) { f.targetMembers = ms.map(\.username) }
        }
        do { try f.scan() } catch { self.error = L("books.link.no_folder"); return }
        flow = f
        if f.totals.count == 0 { error = L("books.link.empty"); flow = nil; return }
        f.review()
    }

    func resume(_ appState: AppState) {
        guard let job = existing, let key = accountKey, let client = appState.accounts.client(for: key), let root = root(appState) else { return }
        let vault = job.vault.flatMap(UUID.init(uuidString:))
        let f = LinkFlow(book: book, root: root, account: key, api: LumiLinkAPI(client: client), registry: appState.books,
                         serverText: { [client] noteID in
            guard let vault, let c = try? await client.getNoteContent(vaultID: vault, noteID: noteID) else { return nil }
            return LinkServerText.render(c)
        })
        flow = f
        f.resume(job)
    }

    func restart() {
        existing?.discard()
        existing = nil
    }
}

/// "Ligar a um servidor…" (SPEC-LIVROS-SERVIDORES §2): choose, disclosure,
/// progress, per-conflict resolution, final report. Keyboard first: ⏎ goes
/// on, Esc backs out, `j/k` move in lists, conflicts answer to one letter.
struct LinkServerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var model: LinkServerModel
    @FocusState private var focus: Field?

    enum Field: Hashable { case name, list, keys }

    init(book: Book) { _model = State(initialValue: LinkServerModel(book: book)) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            Group {
                if let flow = model.flow {
                    switch flow.phase {
                    case .choose: chooseStep
                    case .disclosure: DisclosureStep(flow: flow, onCancel: { model.flow = nil })
                    case .running: runningStep(flow)
                    case .conflicts: ConflictStep(flow: flow)
                    case .report: ReportStep(flow: flow, model: model, finish: finish)
                    case let .interrupted(needsSignIn): interruptedStep(flow, needsSignIn: needsSignIn)
                    }
                } else {
                    chooseStep
                }
            }
            .transition(appState.transition(.opacity))
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 440, idealHeight: 560)
        .background(theme.background)
        .animation(appState.animation(.fast), value: model.flow?.phase)
        .onAppear { model.prepare(appState) }
        .onDisappear { model.close() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("books.link.title")).font(ShellFont.chromeBold).foregroundStyle(theme.text)
                Text(model.book.name).font(ShellFont.small).foregroundStyle(theme.textDim)
            }
            Spacer()
            if model.flow?.phase != .running {
                Button(L("books.common.cancel")) { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
    }

    private func close() {
        model.flow?.cancel()
        dismiss()
    }

    private func finish() {
        model.flow?.dismissJob()
        appState.books.reload()
        Task {
            await appState.sync.refreshListings()
            await appState.bookBecameBound()
        }
        dismiss()
    }

    // MARK: Choose

    private var chooseStep: some View {
        let accounts = model.signedInAccounts(appState)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("books.link.subtitle")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                if let job = model.existing {
                    HStack {
                        Text(L("books.link.resume_banner", job.remaining)).font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                        Spacer()
                        Button(L("books.link.restart")) { model.restart() }
                        Button(L("books.link.resume")) { model.resume(appState) }.keyboardShortcut("r", modifiers: [])
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 6).stroke(theme.warning, lineWidth: 0.5))
                }
                if accounts.isEmpty {
                    Text(L("books.link.no_account")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                } else {
                    Picker(L("books.link.account"), selection: Binding(get: { model.accountKey ?? accounts[0].key },
                                                                        set: { model.accountKey = $0; Task { await model.loadVaults(appState) } })) {
                        ForEach(accounts) { Text($0.key.description).tag($0.key) }
                    }
                    Picker("", selection: Binding(get: { model.mode }, set: { model.mode = $0; Task { await model.loadVaults(appState) } })) {
                        Text(L("books.link.mode.create")).tag(LinkMode.create)
                        Text(L("books.link.mode.merge")).tag(LinkMode.merge)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if model.mode == .create {
                        TextField(L("books.link.name"), text: $model.name)
                            .textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .name)
                            .onSubmit { go() }
                    } else {
                        mergeList
                    }
                    Toggle(L("books.link.option.ids"), isOn: $model.writeIDs).font(ShellFont.chrome)
                    Toggle(L("books.link.option.job_in_book"), isOn: $model.jobInBook).font(ShellFont.chrome)
                }
                if let e = model.error {
                    Text(e).font(ShellFont.chrome).foregroundStyle(theme.toneText("danger"))
                }
                HStack {
                    Text(L("books.link.hint.choose")).font(ShellFont.small).foregroundStyle(theme.textDim)
                    Spacer()
                    Button(L("books.link.continue")) { go() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canContinue)
                }
            }
            .padding(20)
        }
        .onAppear { if model.mode == .create { focus = .name } }
    }

    private var canContinue: Bool {
        guard model.accountKey != nil, !model.starting else { return false }
        return model.mode == .create ? !model.name.trimmingCharacters(in: .whitespaces).isEmpty : model.vaults.indices.contains(model.vaultIndex)
    }

    private func go() {
        guard canContinue else { return }
        Task { await model.begin(appState) }
    }

    private var mergeList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("books.link.targets")).font(ShellFont.chromeBold).foregroundStyle(theme.textDim)
            if model.vaultsLoading {
                Text(L("books.common.loading")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
            } else if model.vaults.isEmpty {
                Text(L("books.link.targets_none")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
            }
            ForEach(Array(model.vaults.enumerated()), id: \.element.id) { i, v in
                HStack {
                    Text(v.name).font(ShellFont.row).foregroundStyle(theme.text)
                    Spacer()
                    if let role = v.role { Text(role).font(ShellFont.small).foregroundStyle(theme.textDim) }
                }
                .padding(.vertical, 4).padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 5).fill(i == model.vaultIndex ? theme.overlayBackground : .clear))
                .contentShape(Rectangle())
                .onTapGesture { model.vaultIndex = i; focus = .list }
            }
        }
        .focusable()
        .focused($focus, equals: .list)
        .onKeyPress(characters: CharacterSet(charactersIn: "jk")) { press in
            model.vaultIndex = max(0, min(model.vaults.count - 1, model.vaultIndex + (press.characters == "j" ? 1 : -1)))
            return .handled
        }
        .onKeyPress(.downArrow) { model.vaultIndex = min(model.vaults.count - 1, model.vaultIndex + 1); return .handled }
        .onKeyPress(.upArrow) { model.vaultIndex = max(0, model.vaultIndex - 1); return .handled }
        .task { await model.loadVaults(appState); focus = .list }
    }

    // MARK: Running / interrupted

    private func runningStep(_ flow: LinkFlow) -> some View {
        let p = flow.progress
        return VStack(alignment: .leading, spacing: 12) {
            Text(L("books.link.running")).font(ShellFont.chromeBold).foregroundStyle(theme.text)
            if p.notesTotal > 0 {
                ProgressView(value: Double(p.notesDone), total: Double(max(1, p.notesTotal)))
                Text(L("books.link.progress.notes", p.notesDone, p.notesTotal, bytes(p.bytesSent)))
                    .font(ShellFont.chrome).foregroundStyle(theme.textDim)
            }
            if p.filesTotal > 0 {
                ProgressView(value: Double(p.filesDone), total: Double(max(1, p.filesTotal)))
                Text(L("books.link.progress.files", p.filesDone, p.filesTotal))
                    .font(ShellFont.chrome).foregroundStyle(theme.textDim)
            }
            if p.notesTotal == 0 && p.filesTotal == 0 { ProgressView().controlSize(.small) }
            Spacer()
            HStack {
                Spacer()
                Button(L("books.link.stop")) { flow.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }

    private func interruptedStep(_ flow: LinkFlow, needsSignIn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(flow.keeper?.message ?? (needsSignIn ? L("books.link.needs_login") : L("books.link.interrupted")))
                .font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
            Spacer()
            HStack {
                Spacer()
                Button(L("books.common.cancel")) { close() }
                if let job = flow.job {
                    Button(L("books.link.resume")) { flow.resume(job) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
    }

    private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

// MARK: - Disclosure (§3.4)

private struct DisclosureStep: View {
    let flow: LinkFlow
    let onCancel: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let t = flow.totals
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("books.link.disc.title")).font(ShellFont.chromeBold).foregroundStyle(theme.text)
                    Text(L("books.link.disc.dest", ServerURL.displayHost(flow.account.serverURL), flow.account.username))
                        .font(ShellFont.chrome).foregroundStyle(theme.text)
                    Text(flow.account.serverURL).font(ShellFont.small).foregroundStyle(theme.textDim)
                    Text(L("books.link.disc.access")).font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                    if !flow.targetMembers.isEmpty {
                        Text(L("books.link.disc.members", flow.targetMembers.joined(separator: ", ")))
                            .font(ShellFont.chrome).foregroundStyle(theme.textDim)
                    }
                    Text(L("books.link.disc.counts", t.notes, t.canvases, t.files, ByteCountFormatter.string(fromByteCount: t.bytes, countStyle: .file)))
                        .font(ShellFont.chrome).foregroundStyle(theme.text)
                    if t.skipped > 0 {
                        Text(L("books.link.disc.skipped", t.skipped)).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                    }
                    if !t.largest.isEmpty {
                        Text(L("books.link.disc.largest")).font(ShellFont.chromeBold).foregroundStyle(theme.textDim)
                        ForEach(t.largest, id: \.path) { e in
                            HStack {
                                Text(e.path).font(ShellFont.small).foregroundStyle(theme.text).lineLimit(1)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                                    .font(ShellFont.small).foregroundStyle(theme.textDim)
                            }
                        }
                    }
                    Text(L("books.link.disc.sends")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                    Text(L("books.link.disc.not_sent")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                    if !t.sensitive.isEmpty {
                        Text(L("books.link.disc.sensitive")).font(ShellFont.chromeBold).foregroundStyle(theme.toneText("warning"))
                        ForEach(t.sensitive, id: \.path) { e in
                            Toggle(e.path, isOn: Binding(get: { flow.excluded.contains(e.path) },
                                                         set: { on in if on { flow.excluded.insert(e.path) } else { flow.excluded.remove(e.path) } }))
                                .font(ShellFont.small)
                        }
                    }
                    if flow.book.disclosure != nil {
                        Text(L("books.link.disc.grown")).font(ShellFont.small).foregroundStyle(theme.textDim)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Hairline()
            HStack {
                Text(L("books.link.hint.disclosure")).font(ShellFont.small).foregroundStyle(theme.textDim)
                Spacer()
                Button(L("books.common.cancel")) { onCancel() }
                Button(L("books.link.disc.send")) { flow.accept() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
    }
}

// MARK: - Conflicts (§2.5, owner decision 1)

private struct ConflictStep: View {
    let flow: LinkFlow
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool
    @State private var applyToRest = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let plan = flow.conflictPlan, let e = plan.current {
                Text(L("books.link.conflict.title", min(plan.items.count, plan.items.firstIndex(of: e).map { $0 + 1 } ?? 1), plan.items.count))
                    .font(ShellFont.chromeBold).foregroundStyle(theme.text)
                Text(e.conflict?.kind == "path" ? L("books.link.conflict.path") : L("books.link.conflict.id"))
                    .font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("books.link.conflict.local", e.path)).font(ShellFont.row).foregroundStyle(theme.text)
                    Text(L("books.link.conflict.server", e.conflict?.otherPath.isEmpty == false ? (e.conflict?.otherPath ?? "") : (e.conflict?.otherNoteID ?? "")))
                        .font(ShellFont.row).foregroundStyle(theme.textDim)
                    Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)).font(ShellFont.small).foregroundStyle(theme.textDim)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6).stroke(theme.border, lineWidth: 0.5))
                HStack(spacing: 8) {
                    choice("b", L("books.link.conflict.both"), .keepBoth)
                    choice("l", L("books.link.conflict.keep_local"), .keepLocal)
                    choice("s", L("books.link.conflict.keep_server"), .keepServer)
                    choice("p", L("books.link.conflict.skip"), .skip)
                }
                HStack {
                    Toggle(L("books.link.conflict.all") + " (a)", isOn: $applyToRest).font(ShellFont.chrome)
                    Spacer()
                    Button(L("books.link.conflict.back") + " (u)") { flow.backConflict() }
                        .disabled(plan.cursor == 0)
                }
                Text(L("books.link.conflict.hint")).font(ShellFont.small).foregroundStyle(theme.textDim)
            } else {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Text(L("books.link.hint.conflict")).font(ShellFont.small).foregroundStyle(theme.textDim)
        }
        .padding(20)
        .focusable()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(characters: CharacterSet(charactersIn: "blspau")) { press in
            switch press.characters {
            case "b": pick(.keepBoth)
            case "l": pick(.keepLocal)
            case "s": pick(.keepServer)
            case "p": pick(.skip)
            case "a": applyToRest.toggle()
            case "u": flow.backConflict()
            default: return .ignored
            }
            return .handled
        }
    }

    private func choice(_ key: String, _ title: String, _ r: LinkResolution) -> some View {
        Button("\(title) (\(key))") { pick(r) }
    }

    private func pick(_ r: LinkResolution) {
        flow.chooseConflict(r, applyToRest: applyToRest)
    }
}

// MARK: - Report (§2.6)

private struct ReportStep: View {
    let flow: LinkFlow
    let model: LinkServerModel
    let finish: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        let r = flow.report
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let r {
                        Text(r.incomplete ? L("books.link.report.incomplete") : L("books.link.report.done"))
                            .font(ShellFont.chromeBold).foregroundStyle(r.incomplete ? theme.toneText("warning") : theme.toneText("info"))
                        Text(L("books.link.report.target", flow.name, ServerURL.displayHost(flow.account.serverURL)))
                            .font(ShellFont.chrome).foregroundStyle(theme.text)
                        Text(L("books.link.report.files", r.notes, r.canvases, r.files)).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                        let c = r.counts
                        Text(L("books.link.report.counts", c["sent"] ?? 0, c["exists"] ?? 0, c["conflict"] ?? 0,
                               c["skipped"] ?? 0, c["failed"] ?? 0, c["pending"] ?? 0))
                            .font(ShellFont.chrome).foregroundStyle(theme.textDim)
                        Text(L("books.link.report.bytes", ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file), Int(r.elapsedMS / 1000)))
                            .font(ShellFont.chrome).foregroundStyle(theme.textDim)
                        if r.epochs.count == 2 {
                            Text(L("books.link.report.epochs", r.epochs[0], r.epochs[1])).font(ShellFont.small).foregroundStyle(theme.textDim)
                        }
                        if flow.idsWritten > 0 {
                            Text(L("books.link.report.ids", flow.idsWritten)).font(ShellFont.small).foregroundStyle(theme.textDim)
                        }
                        switch flow.settingsNote {
                        case .none: EmptyView()
                        case let .sent(keys):
                            Text(L("books.link.report.settings_sent", keys.joined(separator: ", "))).font(ShellFont.small).foregroundStyle(theme.textDim)
                        case .keptServer:
                            Text(L("books.link.report.settings_kept")).font(ShellFont.small).foregroundStyle(theme.textDim)
                        case let .failed(why):
                            Text(L("books.link.report.settings_failed", why)).font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                        }
                        if flow.bindNote == .vaultAlreadyListed {
                            Text(L("books.link.report.vault_listed")).font(ShellFont.chrome).foregroundStyle(theme.toneText("warning"))
                        }
                        if r.incomplete {
                            Text(L("books.link.report.resume_hint")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                        }
                        if !r.problems.isEmpty {
                            Text(L("books.link.report.problems")).font(ShellFont.chromeBold).foregroundStyle(theme.textDim).padding(.top, 6)
                            ForEach(Array(r.problems.enumerated()), id: \.offset) { _, p in problem(p) }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Hairline()
            HStack {
                Text(model.copied ? L("books.link.report.copied") : L("books.link.hint.report")).font(ShellFont.small).foregroundStyle(theme.textDim)
                Spacer()
                Button(L("books.link.report.copy")) { copy() }
                if r?.incomplete == true, let job = flow.job {
                    Button(L("books.link.resume")) { flow.resume(job) }
                }
                Button(L("books.link.report.done_btn")) { finish() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .focusable()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(characters: CharacterSet(charactersIn: "c")) { _ in copy(); return .handled }
    }

    private func problem(_ p: LinkProblem) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(L("books.link.state." + p.state.rawValue)).font(ShellFont.small).foregroundStyle(theme.toneText("warning"))
                Text(p.path).font(ShellFont.small).foregroundStyle(theme.text).lineLimit(1)
            }
            let why = reason(p.reason.isEmpty ? p.resolution : p.reason)
            if !why.isEmpty { Text(why).font(ShellFont.small).foregroundStyle(theme.textDim) }
            if !p.copyPath.isEmpty { Text(L("books.link.report.copy_at", p.copyPath)).font(ShellFont.small).foregroundStyle(theme.textDim) }
        }
    }

    private func reason(_ code: String) -> String {
        guard !code.isEmpty else { return "" }
        let key = "books.link.reason." + code
        let s = L(key)
        return s == key ? code : s
    }

    private func copy() {
        guard let r = flow.report else { return }
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.plainText(name: flow.name), forType: .string)
        #endif
        model.copied = true
    }
}
