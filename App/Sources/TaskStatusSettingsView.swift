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
    @State private var gate = BookFormGate()
    @State private var saving = false
    @State private var message: String?
    /// The part changed elsewhere: only a reload lets it be saved again.
    @State private var stale = false

    struct Row: Identifiable, Equatable {
        let id = UUID()
        /// Its place in the registry as it was read (nil: a new mark).
        var origin: Int?
        var symbol: String
        var name: String
        var type: String
        var next: String
        var icon: String
        var tone: String

        init(_ s: TaskStatus, origin: Int? = nil) {
            self.origin = origin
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
    /// Only a good read of the open book may be edited and saved.
    private var loaded: Bool { gate.isReady(for: book?.id) }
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
                    .disabled(!canManage || !loaded || saving)
                    .onChange(of: custom) { _, on in if !on { rows = Self.defaultRows } }
                // Seven fixed columns: scroll sideways in a narrow sheet
                // instead of widening the settings column (LUMI-198).
                ScrollView(.horizontal) { table.padding(.bottom, 4) }
                    .disabled(!custom || !canManage || !loaded || saving)
                    .opacity(custom ? 1 : 0.7)
                HStack(spacing: 10) {
                    if custom && canManage && loaded {
                        Button(L("tasks.settings.add")) {
                            rows.append(Row(TaskStatus(symbol: GS(nextFreeSymbol()), name: GS(L("tasks.settings.new_name")), type: "TODO", next: "x", icon: "circle", tone: "muted")))
                        }
                        .disabled(saving)
                        Button(L("tasks.settings.restore")) { rows = Self.defaultRows }.disabled(saving)
                    }
                    Spacer()
                    if gate.phase == .failed {
                        if let message { Text(message).font(.caption).foregroundStyle(theme.toneText("warning")) }
                        Button(L("settings.book.file.retry")) { Task { await load() } }
                    } else if !error.isEmpty && custom && loaded {
                        Text(error).font(.caption).foregroundStyle(theme.toneText("danger"))
                    } else if let message {
                        Text(message).font(.caption).foregroundStyle(theme.textDim)
                    }
                    if stale { Button(L("settings.book.file.reload")) { Task { await load() } }.disabled(saving) }
                    Button(saving ? L("tasks.settings.saving") : L("tasks.settings.save")) { Task { await save() } }
                        .disabled(!canManage || !loaded || saving || stale || (custom && !error.isEmpty))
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
        .task(id: book?.id) { await load() }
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

    private func load() async {
        let id = book?.id
        gate.begin(id)
        message = nil
        stale = false
        rows = []
        guard id != nil else { return }
        // A fresh read: the window's copy may not have arrived yet.
        let read = try? await appState.readOpenBookSettings()
        guard gate.finish(id, read) else { return }
        guard let read else {
            message = L("tasks.settings.read_failed")
            return
        }
        take(read)
    }

    private func take(_ s: BookDateSettings) {
        custom = s.taskStatusesCustom && !s.taskStatuses.isEmpty
        rows = custom ? s.taskStatuses.enumerated().map { Row($0.element, origin: $0.offset) } : Self.defaultRows
    }

    private static var defaultRows: [Row] { TaskStatus.defaults.map { Row($0) } }

    private func save() async {
        let id = gate.book
        guard loaded else { return }
        let list = custom ? rows.map(\.status) : []
        let origins = custom ? rows.map(\.origin) : []
        let isCustom = custom
        let remote = isRemote
        saving = true
        defer { saving = false }
        do {
            let s = try await appState.writeBookSettings(.statuses, form: gate, origins: origins) {
                $0.taskStatuses = list
                $0.taskStatusesCustom = isCustom
            }
            guard gate.accepts(id) else { return }
            _ = gate.finish(id, s)
            take(s)
            message = L(remote ? "tasks.settings.saved" : "tasks.settings.saved_local")
        } catch {
            guard gate.accepts(id) else { return }
            if let e = error as? BookSettingsFileError { stale = e == .changed; message = e.localizedDescription }
            else if case let DatesAPIError.status(_, m) = error { message = m }
            else if remote { message = L("tasks.settings.save_failed") }
            else { message = L("tasks.settings.save_failed_detail", error.localizedDescription) }
        }
    }
}
