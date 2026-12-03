import SwiftUI
import LumiKit
import LumiUI

/// Configurações do livro → Pastas (SPEC-TEMPLATES §3, §6.2): the
/// templates folder and the folder rules (folder, template, name pattern
/// with a live preview, kind, the promote target). Local books write
/// `.lumi/book.yaml` (other sections kept); server books PATCH
/// `templates` + `rules` (`vault.manage`; read-only otherwise).
struct FolderRulesSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    /// One editable rule (stable id for the list).
    struct Draft: Identifiable, Equatable {
        let id = UUID()
        var folder = ""
        var template = ""
        var name = ""
        /// "" | note | board | canvas
        var kind = ""
        var promoteTarget = false

        init(folder: String = "", template: String = "", name: String = "", kind: String = "", promoteTarget: Bool = false) {
            self.folder = folder
            self.template = template
            self.name = name
            self.kind = kind
            self.promoteTarget = promoteTarget
        }

        init(_ r: FolderRule) {
            self.init(folder: r.folder.str, template: r.template.str, name: r.name.str, kind: r.kind.str, promoteTarget: r.promoteTarget)
        }

        var rule: FolderRule {
            FolderRule(folder: GS(folder), template: GS(template), name: GS(name), kind: GS(kind), promoteTarget: promoteTarget)
        }
    }

    @State private var folder = ""
    @State private var rules: [Draft] = []
    @State private var templates: [TemplateEntry] = []
    @State private var loaded = false
    @State private var saving = false
    @State private var message: String?
    @State private var badRule: Int?

    private var isRemote: Bool { if case .remote = appState.explorer.source { return true } else { return false } }
    private var canManage: Bool { !isRemote || appState.can("vault.manage") }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Modelos") {
                HStack(spacing: 10) {
                    Text("Pasta de modelos").foregroundStyle(theme.textDim)
                    TextField("Modelos", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                Text("Toda nota (ou quadro, ou canvas) nesta pasta é um modelo: {{title}}, {{date}}, {{date:DD/MM/YYYY}}, {{time}}, {{book}}, {{folder}}, {{cursor}}; em tarefas promovidas, {{source}} e {{task}}.")
                    .font(.caption).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            section("Regras de pasta") {
                Text("Uma nota criada numa pasta com regra recebe o nome, o modelo e o tipo da regra (a pasta mais específica vence; “raiz” vale para o livro todo).")
                    .font(.caption).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if rules.isEmpty {
                    Text("Nenhuma regra.").font(.callout).foregroundStyle(theme.textDim)
                }
                ForEach($rules) { $r in
                    ruleCard($r, index: rules.firstIndex(where: { $0.id == r.id }) ?? 0)
                        .transition(appState.transition(.opacity.combined(with: .move(edge: .top))))
                }
                Button {
                    appState.withMotion(.standard) { rules.append(Draft()) }
                } label: {
                    Label("Adicionar regra", systemImage: "plus")
                }
                .disabled(!canManage || rules.count >= FolderRule.maxRules)
            }
            HStack(spacing: 10) {
                Button(saving ? "Salvando…" : "Salvar") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!canManage || saving || !loaded)
                if !canManage {
                    Text("Só quem gerencia o livro (vault.manage) altera isto.").font(.caption).foregroundStyle(theme.textDim)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(badRule != nil ? theme.error : theme.textDim)
                        .transition(appState.transition(.opacity))
                }
            }
        }
        .disabled(!loaded)
        .animation(appState.animation(.standard), value: rules.map(\.id))
        .animation(appState.animation(.fast), value: message)
        .task(id: appState.openBook?.id) { await load() }
    }

    private func ruleCard(_ r: Binding<Draft>, index: Int) -> some View {
        let d = r.wrappedValue
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                labeled("Pasta") {
                    TextField("raiz", text: r.folder).textFieldStyle(.roundedBorder).frame(width: 160)
                }
                labeled("Modelo") {
                    HStack(spacing: 4) {
                        TextField("Modelos/Projeto.md", text: r.template).textFieldStyle(.roundedBorder).frame(width: 200)
                        Menu {
                            Button("Nenhum") { r.wrappedValue.template = "" }
                            if !templates.isEmpty { Divider() }
                            ForEach(templates) { t in Button(t.name) { r.wrappedValue.template = t.path } }
                        } label: { Image(systemName: "chevron.down") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Escolher um modelo da pasta de modelos")
                    }
                }
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    appState.withMotion(.standard) { rules.removeAll { $0.id == d.id } }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.error)
                    .help("Remover a regra")
            }
            HStack(spacing: 8) {
                labeled("Nome") {
                    TextField("{{date:YYYY-MM-DD}} {{title}}", text: r.name).textFieldStyle(.roundedBorder).frame(width: 240)
                }
                Text("→ " + namePreview(d))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 14) {
                labeled("Tipo") {
                    Picker("", selection: r.kind) {
                        Text("—").tag("")
                        Text("Nota").tag("note")
                        Text("Quadro").tag("board")
                        Text("Canvas").tag("canvas")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }
                Button {
                    // A radio: at most one promote target (§3); a second
                    // click clears it.
                    let on = !d.promoteTarget
                    for i in rules.indices { rules[i].promoteTarget = on && rules[i].id == d.id }
                } label: {
                    Label("Recebe as tarefas promovidas", systemImage: d.promoteTarget ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(d.promoteTarget ? theme.accent : theme.textDim)
                }
                .buttonStyle(.plain)
                .help("Tarefas e cartões promovidos sem pasta vão para esta pasta")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.text.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(badRule == index ? theme.error.opacity(0.6) : .clear))
        .disabled(!canManage)
    }

    /// The rendered file name a note titled "Título" gets in the rule's
    /// folder (now, this book).
    private func namePreview(_ d: Draft) -> String {
        let f = d.folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let v = TemplateRules.Vars.now(title: "Título", book: appState.openBook?.name ?? "", folder: f)
        let base = d.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Título" : TemplateRules.ruleFileName(d.name, v)
        let ext = d.kind == "canvas" || d.template.lowercased().hasSuffix(".canvas") ? ".canvas" : ".md"
        return (f.isEmpty ? "" : f + "/") + base + ext
    }

    private func labeled<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption).foregroundStyle(theme.textDim)
            content()
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(theme.text)
            content()
        }
    }

    // MARK: Data

    private func load() async {
        loaded = false
        message = nil
        badRule = nil
        var s: BookDateSettings?
        switch appState.explorer.source {
        case let .local(root):
            s = BookDateSettings.load(root: root)
        case let .remote(vault):
            s = try? await appState.remoteVaultsStore.apiClient.bookSettings(vaultID: vault)
            if s == nil { message = "Não foi possível ler as configurações do livro." }
        case .none:
            break
        }
        if let s {
            folder = s.templatesFolder
            rules = s.rules.map(Draft.init)
            loaded = true
        }
        if case let .success(l) = await appState.loadTemplateList() { templates = l.templates }
    }

    private func save() async {
        badRule = nil
        let input = rules.map(\.rule)
        let normalized: (folder: String, rules: [FolderRule])
        switch TemplateRules.normalize(folder: folder, rules: input) {
        case let .failure(e):
            badRule = e.rule >= 0 ? e.rule : nil
            message = e.message
            return
        case let .success(n):
            normalized = n
        }
        saving = true
        defer { saving = false }
        let tf = normalized.folder == TemplatesConfig.defaultFolder.str ? "" : normalized.folder
        switch appState.explorer.source {
        case let .local(root):
            var s = BookDateSettings.load(root: root)
            s.templatesFolder = tf
            s.rules = normalized.rules
            do {
                try s.save(root: root)
                appState.applyBookSettings(s)
                folder = tf
                rules = s.rules.map(Draft.init)
                message = "Salvo em .lumi/book.yaml"
            } catch {
                message = "Não foi possível salvar: \(error.localizedDescription)"
            }
        case let .remote(vault):
            var s = appState.bookSettings
            s.templatesFolder = tf
            s.rules = normalized.rules
            do {
                let saved = try await appState.remoteVaultsStore.apiClient.patchBookSettings(vaultID: vault, s.templatesPatch)
                appState.applyBookSettings(saved)
                folder = saved.templatesFolder
                rules = saved.rules.map(Draft.init)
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
