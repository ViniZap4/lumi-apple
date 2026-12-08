import SwiftUI
import LumiKit
import LumiUI

/// Preferences → Tarefas (SPEC-PROJECTS §2.1): the open book's status
/// registry ("marcações"). Local books write `task_statuses` to
/// `.lumi/book.yaml`; server books PATCH `task_statuses` (`vault.manage`;
/// `[]` restores the defaults). Validation is the shared
/// `Ops.validateTaskStatuses`, so the server never refuses what this
/// form accepts.
struct TaskStatusSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    @State private var rows: [Row] = []
    @State private var custom = false
    @State private var loadedFor: String?
    @State private var saving = false
    @State private var message: String?

    struct Row: Identifiable, Equatable {
        let id = UUID()
        var symbol: String
        var name: String
        var type: String
        var next: String
        var icon: String
        var tone: String

        init(_ s: TaskStatus) {
            symbol = s.symbol.str
            name = s.name.str
            type = s.type.str
            next = s.next.str
            icon = s.icon.str
            tone = s.tone.str
        }

        var status: TaskStatus {
            TaskStatus(symbol: GS(symbol), name: GS(name), type: GS(type), next: GS(next), icon: GS(icon), tone: GS(tone))
        }
    }

    static var types: [(String, String)] {
        [("TODO", L("tasks.type.todo")), ("IN_PROGRESS", L("tasks.type.in_progress")), ("DONE", L("tasks.type.done")),
         ("CANCELLED", L("tasks.type.cancelled")), ("NON_TASK", L("tasks.type.non_task"))]
    }
    static let icons = ["circle", "check", "half", "cancel", "forward", "calendar", "alert", "question", "star", "quote", "info",
                        "bookmark", "idea", "thumbs-up", "thumbs-down", "pin"]
    static let tones = ["muted", "primary", "accent", "success", "warning", "danger", "info", "secondary"]

    private var book: Book? { appState.openBook }
    private var isRemote: Bool { if case .remote = appState.explorer.source { return true } else { return false } }
    private var canManage: Bool { !isRemote || appState.can("vault.manage") }
    private var error: String { Ops.validateTaskStatuses(rows.map(\.status)).str }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let book {
                Text(L("tasks.settings.title", book.name)).font(.headline).foregroundStyle(theme.text)
                Text(L("tasks.settings.help"))
                    .font(.caption).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(L("tasks.settings.custom"), isOn: $custom)
                    .disabled(!canManage)
                    .onChange(of: custom) { _, on in if !on { rows = TaskStatus.defaults.map(Row.init) } }
                // Seven fixed columns: scroll sideways in a narrow sheet
                // instead of widening the settings column (LUMI-198).
                ScrollView(.horizontal) { table.padding(.bottom, 4) }
                    .disabled(!custom || !canManage)
                    .opacity(custom ? 1 : 0.7)
                HStack(spacing: 10) {
                    if custom && canManage {
                        Button(L("tasks.settings.add")) {
                            rows.append(Row(TaskStatus(symbol: GS(nextFreeSymbol()), name: GS(L("tasks.settings.new_name")), type: "TODO", next: "x", icon: "circle", tone: "muted")))
                        }
                        Button(L("tasks.settings.restore")) { rows = TaskStatus.defaults.map(Row.init) }
                    }
                    Spacer()
                    if !error.isEmpty && custom {
                        Text(error).font(.caption).foregroundStyle(theme.error)
                    } else if let message {
                        Text(message).font(.caption).foregroundStyle(theme.textDim)
                    }
                    Button(saving ? L("tasks.settings.saving") : L("tasks.settings.save")) { Task { await save() } }
                        .disabled(!canManage || saving || (custom && !error.isEmpty))
                        .keyboardShortcut(.defaultAction)
                }
                if !canManage {
                    Text(L("tasks.settings.manage_only"))
                        .font(.caption).foregroundStyle(theme.textDim)
                }
            } else {
                Text(L("tasks.settings.open_book"))
                    .font(.callout).foregroundStyle(theme.textDim)
            }
        }
        .task(id: book?.id) { load() }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("").frame(width: 22)
                Text(L("tasks.settings.col.mark")).frame(width: 44, alignment: .leading)
                Text(L("tasks.settings.col.name")).frame(minWidth: 120, alignment: .leading)
                Text(L("tasks.settings.col.type")).frame(width: 130, alignment: .leading)
                Text(L("tasks.settings.col.next")).frame(width: 60, alignment: .leading)
                Text(L("tasks.settings.col.icon")).frame(width: 110, alignment: .leading)
                Text(L("tasks.settings.col.tone")).frame(width: 100, alignment: .leading)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(theme.textDim)
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TaskStatusGlyph(symbol: row.symbol, size: 13, set: StatusSet(rows.map(\.status)))
                        .frame(width: 22)
                    TextField("", text: $row.symbol)
                        .frame(width: 44)
                        .onChange(of: row.symbol) { _, v in if v.count > 1 { row.symbol = String(v.suffix(1)) } }
                    TextField(L("tasks.settings.col.name"), text: $row.name).frame(minWidth: 120)
                    Picker("", selection: $row.type) {
                        ForEach(Self.types, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden().frame(width: 130)
                    Picker("", selection: $row.next) {
                        ForEach(rows.map(\.symbol).filter { !$0.isEmpty }, id: \.self) { Text("[\($0)]").tag($0) }
                    }
                    .labelsHidden().frame(width: 60)
                    Picker("", selection: $row.icon) {
                        ForEach(Self.icons, id: \.self) { i in Label(i, systemImage: TaskStatusLook.symbol(i)).tag(i) }
                    }
                    .labelsHidden().frame(width: 110)
                    Picker("", selection: $row.tone) {
                        ForEach(Self.tones, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 100)
                    Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain)
                        .help(L("tasks.settings.remove"))
                }
            }
        }
    }

    private func nextFreeSymbol() -> String {
        let used = Set(rows.map(\.symbol))
        for c in "abdefghjkmnoqrstuvwyz0123456789" where !used.contains(String(c)) { return String(c) }
        return "#"
    }

    private func load() {
        let s = appState.bookSettings
        custom = s.taskStatusesCustom && !s.taskStatuses.isEmpty
        rows = (custom ? s.taskStatuses : TaskStatus.defaults).map(Row.init)
        loadedFor = book?.id
        message = nil
    }

    private func save() async {
        var s = appState.bookSettings
        s.taskStatusesCustom = custom
        s.taskStatuses = custom ? rows.map(\.status) : []
        saving = true
        defer { saving = false }
        switch appState.explorer.source {
        case let .local(root):
            // Keep what is on disk (daily, rules…), change only the registry.
            var disk = BookDateSettings.load(root: root)
            disk.taskStatuses = s.taskStatuses
            disk.taskStatusesCustom = s.taskStatusesCustom
            do {
                try disk.save(root: root)
                appState.applyBookSettings(disk)
                message = L("tasks.settings.saved_local")
            } catch {
                message = L("tasks.settings.save_failed_detail", error.localizedDescription)
            }
        case let .remote(vault):
            do {
                let back = try await appState.remoteVaultsStore.apiClient.patchBookSettings(vaultID: vault, s.statusesPatch)
                appState.applyBookSettings(back)
                message = L("tasks.settings.saved")
            } catch let DatesAPIError.status(_, m) {
                message = m
            } catch {
                message = L("tasks.settings.save_failed")
            }
        case .none:
            break
        }
    }
}
