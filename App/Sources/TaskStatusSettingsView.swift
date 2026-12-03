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

    static let types: [(String, String)] = [
        ("TODO", "A fazer"), ("IN_PROGRESS", "Em andamento"), ("DONE", "Feito"), ("CANCELLED", "Cancelado"), ("NON_TASK", "Não é tarefa"),
    ]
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
                Text("Status das tarefas · \(book.name)").font(.headline).foregroundStyle(theme.text)
                Text("Clique num marcador avança para o próximo; botão direito (ou gs no editor) escolhe. Modificadores ! ? * somam-se a qualquer status: [x!], [/?]. `x` alterna feito e mantém o modificador.")
                    .font(.caption).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Usar marcações próprias neste livro", isOn: $custom)
                    .disabled(!canManage)
                    .onChange(of: custom) { _, on in if !on { rows = TaskStatus.defaults.map(Row.init) } }
                table
                    .disabled(!custom || !canManage)
                    .opacity(custom ? 1 : 0.7)
                HStack(spacing: 10) {
                    if custom && canManage {
                        Button("Adicionar status") {
                            rows.append(Row(TaskStatus(symbol: GS(nextFreeSymbol()), name: "Novo", type: "TODO", next: "x", icon: "circle", tone: "muted")))
                        }
                        Button("Restaurar padrão") { rows = TaskStatus.defaults.map(Row.init) }
                    }
                    Spacer()
                    if !error.isEmpty && custom {
                        Text(error).font(.caption).foregroundStyle(theme.error)
                    } else if let message {
                        Text(message).font(.caption).foregroundStyle(theme.textDim)
                    }
                    Button(saving ? "Salvando…" : "Salvar") { Task { await save() } }
                        .disabled(!canManage || saving || (custom && !error.isEmpty))
                        .keyboardShortcut(.defaultAction)
                }
                if !canManage {
                    Text("Somente quem gerencia o livro (vault.manage) muda as marcações.")
                        .font(.caption).foregroundStyle(theme.textDim)
                }
            } else {
                Text("Abra um livro para configurar os status das tarefas.")
                    .font(.callout).foregroundStyle(theme.textDim)
            }
        }
        .task(id: book?.id) { load() }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("").frame(width: 22)
                Text("Marca").frame(width: 44, alignment: .leading)
                Text("Nome").frame(minWidth: 120, alignment: .leading)
                Text("Tipo").frame(width: 130, alignment: .leading)
                Text("Próximo").frame(width: 60, alignment: .leading)
                Text("Ícone").frame(width: 110, alignment: .leading)
                Text("Tom").frame(width: 100, alignment: .leading)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(theme.textDim)
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TaskStatusGlyph(symbol: row.symbol, size: 13, set: StatusSet(rows.map(\.status)))
                        .frame(width: 22)
                    TextField("", text: $row.symbol)
                        .frame(width: 44)
                        .onChange(of: row.symbol) { _, v in if v.count > 1 { row.symbol = String(v.suffix(1)) } }
                    TextField("Nome", text: $row.name).frame(minWidth: 120)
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
                        .help("Remover")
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
                message = "Salvo em .lumi/book.yaml"
            } catch {
                message = "Não foi possível salvar: \(error.localizedDescription)"
            }
        case let .remote(vault):
            do {
                let back = try await appState.remoteVaultsStore.apiClient.patchBookSettings(vaultID: vault, s.statusesPatch)
                appState.applyBookSettings(back)
                message = "Salvo"
            } catch let DatesAPIError.status(_, m) {
                message = m
            } catch {
                message = "Não foi possível salvar."
            }
        case .none:
            break
        }
    }
}
