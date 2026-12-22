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
        /// Its place in the rules as they were read (nil: a new rule).
        var origin: Int?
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

        init(_ r: FolderRule, origin: Int) {
            self.init(folder: r.folder.str, template: r.template.str, name: r.name.str, kind: r.kind.str, promoteTarget: r.promoteTarget)
            self.origin = origin
        }

        var rule: FolderRule {
            FolderRule(folder: GS(folder), template: GS(template), name: GS(name), kind: GS(kind), promoteTarget: promoteTarget)
        }
    }

    @State private var folder = ""
    @State private var rules: [Draft] = []
    @State private var templates: [TemplateEntry] = []
    @State private var gate = BookFormGate()
    @State private var saving = false
    @State private var message: String?
    /// The part changed elsewhere: only a reload lets it be saved again.
    @State private var stale = false
    @State private var badRule: Int?

    /// Only a good read of the open book may be edited and saved.
    private var loaded: Bool { gate.isReady(for: appState.openBook?.id) }
    private var isRemote: Bool { if case .remote = appState.explorer.source { return true } else { return false } }
    private var canManage: Bool { !isRemote || appState.can("vault.manage") }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Group {
            section(L("settings.folders.templates")) {
                HStack(spacing: 10) {
                    Text(L("settings.folders.templates_folder")).foregroundStyle(theme.textDim)
                    TextField("Modelos", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                Text(L("settings.folders.templates_help"))
                    .font(.caption).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            section(L("settings.folders.rules")) {
                Text(L("settings.folders.rules_help"))
                    .font(.caption).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if rules.isEmpty {
                    Text(L("settings.folders.none")).font(.callout).foregroundStyle(theme.textDim)
                }
                ForEach($rules) { $r in
                    ruleCard($r, index: rules.firstIndex(where: { $0.id == r.id }) ?? 0)
                        .transition(appState.transition(.opacity.combined(with: .move(edge: .top))))
                }
                Button {
                    appState.withMotion(.standard) { rules.append(Draft()) }
                } label: {
                    Label(L("settings.folders.add"), systemImage: "plus")
                }
                .disabled(!canManage || rules.count >= FolderRule.maxRules)
            }
            }
            .disabled(!loaded || saving)
            HStack(spacing: 10) {
                Button(saving ? L("settings.folders.saving") : L("settings.folders.save")) { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!canManage || saving || !loaded || stale)
                if !canManage {
                    Text(L("settings.folders.manage_only")).font(.caption).foregroundStyle(theme.textDim)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(badRule != nil ? theme.toneText("danger") : theme.textDim)
                        .transition(appState.transition(.opacity))
                }
                if gate.phase == .failed {
                    Button(L("settings.book.file.retry")) { Task { await load() } }
                }
                if stale { Button(L("settings.book.file.reload")) { Task { await load() } }.disabled(saving) }
            }
        }
        .animation(appState.animation(.standard), value: rules.map(\.id))
        .animation(appState.animation(.fast), value: message)
        .task(id: appState.openBook?.id) { await load() }
    }

    private func ruleCard(_ r: Binding<Draft>, index: Int) -> some View {
        let d = r.wrappedValue
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                labeled(L("settings.folders.folder")) {
                    TextField(L("settings.folders.root"), text: r.folder).textFieldStyle(.roundedBorder).frame(width: 160)
                }
                labeled(L("settings.folders.template")) {
                    HStack(spacing: 4) {
                        TextField("Modelos/Projeto.md", text: r.template).textFieldStyle(.roundedBorder).frame(width: 200)
                        Menu {
                            Button(L("settings.folders.none_template")) { r.wrappedValue.template = "" }
                            if !templates.isEmpty { Divider() }
                            ForEach(templates) { t in Button(t.name) { r.wrappedValue.template = t.path } }
                        } label: { Image(systemName: "chevron.down") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help(L("settings.folders.pick_template"))
                    }
                }
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    appState.withMotion(.standard) { rules.removeAll { $0.id == d.id } }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.error)
                    .help(L("settings.folders.remove"))
            }
            HStack(spacing: 8) {
                labeled(L("settings.folders.name")) {
                    TextField("{{date:YYYY-MM-DD}} {{title}}", text: r.name).textFieldStyle(.roundedBorder).frame(width: 240)
                }
                Text("→ " + namePreview(d))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 14) {
                labeled(L("settings.folders.type")) {
                    Picker("", selection: r.kind) {
                        Text("—").tag("")
                        Text(L("settings.folders.kind.note")).tag("note")
                        Text(L("settings.folders.kind.board")).tag("board")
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
                    Label(L("settings.folders.promote_target"), systemImage: d.promoteTarget ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(d.promoteTarget ? theme.toneText("accent") : theme.textDim)
                }
                .buttonStyle(.plain)
                .help(L("settings.folders.promote_help"))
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
        let v = TemplateRules.Vars.now(title: L("settings.folders.sample_title"), book: appState.openBook?.name ?? "", folder: f)
        let base = d.name.trimmingCharacters(in: .whitespaces).isEmpty ? L("settings.folders.sample_title") : TemplateRules.ruleFileName(d.name, v)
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
        let book = appState.openBook?.id
        gate.begin(book)
        message = nil
        stale = false
        badRule = nil
        folder = ""
        rules = []
        templates = []
        guard book != nil else { return }
        let read = try? await appState.readOpenBookSettings()
        guard gate.finish(book, read) else { return }
        guard let read else {
            message = L("settings.folders.read_failed")
            return
        }
        folder = read.templatesFolder
        rules = read.rules.enumerated().map { Draft($0.element, origin: $0.offset) }
        if case let .success(l) = await appState.loadTemplateList(), gate.accepts(book) { templates = l.templates }
    }

    private func save() async {
        let book = gate.book
        guard loaded else { return }
        badRule = nil
        let normalized: (folder: String, rules: [FolderRule])
        switch TemplateRules.normalize(folder: folder, rules: rules.map(\.rule)) {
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
        // Normalizing keeps every rule, in order.
        let origins = rules.map(\.origin)
        let remote = isRemote
        do {
            let s = try await appState.writeBookSettings(.folders, form: gate, origins: origins) {
                $0.templatesFolder = tf
                $0.rules = normalized.rules
            }
            guard gate.accepts(book) else { return }
            _ = gate.finish(book, s)
            folder = s.templatesFolder
            rules = s.rules.enumerated().map { Draft($0.element, origin: $0.offset) }
            message = L(remote ? "settings.folders.saved" : "settings.folders.saved_local")
        } catch {
            guard gate.accepts(book) else { return }
            if let e = error as? BookSettingsFileError { stale = e == .changed; message = e.localizedDescription }
            else if case let DatesAPIError.status(_, m) = error { message = m }
            else if remote { message = L("settings.folders.save_failed") }
            else { message = L("settings.folders.save_failed_detail", error.localizedDescription) }
        }
    }
}
