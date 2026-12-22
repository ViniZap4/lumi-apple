import SwiftUI
import LumiKit
import LumiUI

/// The template picker (SPEC-TEMPLATES §6.2), in the palette's style:
///   new    — "Nova nota a partir de modelo": a name and a folder, the
///            list with a live preview (placeholders rendered with now),
///            the final path (the folder's rule names it);
///   insert — "Inserir modelo": the list and the preview; Enter inserts
///            at the caret;
///   choose — a template for a promotion; L("templates.picker.folder_default") first.
/// ↑/↓ and ⌃n/⌃p (⌃j/⌃k) move in the fields; Tab reaches the list, where
/// j/k move and `/` goes back to the filter. Enter picks, Esc closes. An
/// empty templates folder offers L("templates.picker.examples").
struct TemplatePicker: View {
    let request: TemplatePickerRequest
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Namespace private var slab

    enum Field: Hashable { case name, folder, filter, list }

    @State private var name = ""
    @State private var folder = ""
    @State private var filter = ""
    @State private var cursor = 0
    @State private var list: TemplateList?
    @State private var error: String?
    @State private var busy = false
    @FocusState private var focus: Field?

    /// A row: nil template = "Sem modelo" / L("templates.picker.folder_default").
    struct Row: Identifiable, Equatable {
        let template: TemplateEntry?
        let label: String
        var id: String { template?.path ?? "\u{0}none" }
    }

    private var noneLabel: String? {
        switch request.mode {
        case .new: return L("templates.picker.none_rule")
        case .choose: return L("templates.picker.folder_default")
        case .insert: return nil
        }
    }

    private var rows: [Row] {
        guard let list else { return [] }
        let shown = list.shown(markdownOnly: !request.isNew, filter: filter)
        let none = noneLabel.flatMap { filter.trimmingCharacters(in: .whitespaces).isEmpty ? Row(template: nil, label: $0) : nil }
        return (none.map { [$0] } ?? []) + shown.map { Row(template: $0, label: $0.name) }
    }

    private var current: Row? {
        let r = rows
        return r.isEmpty ? nil : r[min(cursor, r.count - 1)]
    }

    private var vars: TemplateRules.Vars {
        var v = TemplateRules.Vars.now(title: name.trimmingCharacters(in: .whitespaces).isEmpty ? L("templates.sample.title") : name,
                                       book: appState.openBook?.name ?? "", folder: folder)
        if case .choose = request.mode {
            v.source = L("templates.sample.source")
            v.task = L("templates.sample.task")
        }
        return v
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()
            if request.isNew { nameFields }
            filterField
            Hairline()
            HStack(alignment: .top, spacing: 0) {
                listColumn
                    .frame(width: 260)
                Rectangle().fill(theme.textDim.opacity(0.15)).frame(width: 1)
                previewColumn
            }
            .frame(height: 300)
            if let error {
                Hairline()
                Text(error)
                    .font(ShellFont.small)
                    .foregroundStyle(theme.toneText("danger"))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(appState.transition(.opacity))
            }
            Hairline()
            footer
        }
        .frame(width: 720)
        .lumiGlass(theme: theme, radius: LumiRadius.xl)
        .task { await load() }
        .onAppear {
            if case let .new(f) = request.mode { folder = f }
            DispatchQueue.main.async { focus = request.isNew ? .name : .filter }
        }
        .onChange(of: filter) { _, _ in cursor = 0 }
        .animation(appState.animation(.fast), value: error)
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.doc")
                .foregroundStyle(theme.accent)
            Text(request.title)
                .font(ShellFont.chromeBold)
                .foregroundStyle(theme.text)
            if case let .choose(_, subject, _) = request.mode, !subject.isEmpty {
                Text(subject)
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    private var nameFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                field(L("templates.picker.name"), text: $name, prompt: L("templates.picker.name_prompt"), which: .name)
                field(L("templates.picker.folder"), text: $folder, prompt: L("templates.picker.root_paren"), which: .folder)
                    .frame(width: 220)
            }
            if let p = finalPath {
                HStack(spacing: 4) {
                    Text("→").foregroundStyle(theme.textDim)
                    Text(p.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.text)
                        .lineLimit(1).truncationMode(.middle)
                    if let r = p.rule {
                        Text("· " + L("templates.rule_suffix", r.folder.isEmpty ? L("templates.root") : r.folder.str))
                            .font(ShellFont.small).foregroundStyle(theme.toneText("accent"))
                    }
                }
                .font(ShellFont.small)
                .transition(appState.transition(.opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .animation(appState.animation(.fast), value: finalPath?.path)
    }

    private var finalPath: (path: String, rule: FolderRule?)? {
        let typed = name.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return nil }
        return TemplateRules.previewPath(typed: typed, folder: folder, settings: appState.bookSettings,
                                         template: current?.template, vars: vars)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String, which: Field) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(ShellFont.small)
                .foregroundStyle(theme.textDim)
            TextField("", text: text, prompt: Text(prompt).foregroundStyle(theme.textDim.opacity(0.7)))
                .textFieldStyle(.plain)
                .font(ShellFont.row)
                .foregroundStyle(theme.text)
                .focused($focus, equals: which)
                .onSubmit { pick() }
                .modifier(PickerFieldKeys(move: move, close: close, toList: { focus = .list }))
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.text.opacity(0.05)))
    }

    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 11))
                .foregroundStyle(theme.textDim)
            TextField("", text: $filter, prompt: Text(L("templates.picker.filter", list?.folder ?? appState.bookSettings.effectiveTemplatesFolder))
                .foregroundStyle(theme.textDim.opacity(0.7)))
                .textFieldStyle(.plain)
                .font(ShellFont.row)
                .foregroundStyle(theme.text)
                .focused($focus, equals: .filter)
                .onSubmit { pick() }
                .modifier(PickerFieldKeys(move: move, close: close, toList: { focus = .list }))
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    @ViewBuilder
    private var listColumn: some View {
        let items = rows
        Group {
            if list == nil && error == nil {
                Text(L("templates.picker.loading")).font(ShellFont.small).foregroundStyle(theme.textDim)
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if items.isEmpty || (items.count == 1 && items[0].template == nil && (list?.templates.isEmpty ?? true)) {
                emptyState(items)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, row in
                                rowView(row, selected: i == min(cursor, items.count - 1))
                                    .id(row.id)
                                    .staggerIn(i, active: appState.motionEnabled)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { cursor = i; pick() }
                                    .onTapGesture { cursor = i }
                            }
                        }
                        .padding(6)
                        .animation(appState.animation(.travel), value: cursor)
                    }
                    .onChange(of: cursor) { _, c in
                        if c < items.count { proxy.scrollTo(items[c].id) }
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .list)
        .onKeyPress { press in listKey(press) }
    }

    private func emptyState(_ items: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !items.isEmpty { rowView(items[0], selected: true) }
            Text(filter.isEmpty
                 ? L("templates.picker.empty", list?.folder ?? "Modelos")
                 : L("templates.picker.no_match", filter))
                .font(ShellFont.small)
                .foregroundStyle(theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            if filter.isEmpty, appState.can("note.create") {
                Button(L("templates.picker.examples")) { Task { await examples() } }
                    .controlSize(.small)
                    .disabled(busy)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rowView(_ row: Row, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon(row.template))
                .font(.system(size: 11))
                .foregroundStyle(selected ? theme.accent : theme.textDim)
                .frame(width: 16)
            Text(row.label)
                .font(ShellFont.row)
                .foregroundStyle(row.template == nil ? theme.textDim : theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.primary.opacity(theme.isDark ? 0.18 : 0.12))
                    .matchedGeometryEffect(id: "template-slab", in: slab)
            }
        }
    }

    private func icon(_ t: TemplateEntry?) -> String {
        switch t?.kind {
        case nil: return "folder.badge.gearshape"
        case "board": return "rectangle.split.3x1"
        case "canvas": return "square.on.square"
        default: return "doc.text"
        }
    }

    @ViewBuilder
    private var previewColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let t = current?.template {
                    Text(t.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(theme.textDim)
                    if t.kind == "canvas" {
                        Text(L("templates.picker.canvas_no_preview")).font(ShellFont.small).foregroundStyle(theme.textDim)
                    } else {
                        Text(TemplateRules.render(t.preview ?? "", vars))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(theme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if current != nil {
                    Text(request.isNew
                         ? L("templates.picker.none_help")
                         : L("templates.picker.default_help"))
                        .font(ShellFont.small)
                        .foregroundStyle(theme.textDim)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .id(current?.id)
            .transition(appState.transition(.opacity))
        }
        .animation(appState.animation(.fast), value: current?.id)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            KeyCap("⏎")
            Text(request.isInsert ? L("templates.picker.insert") : request.isNew ? L("templates.picker.create") : L("templates.picker.choose"))
            KeyCap("↑↓")
            Text(L("templates.picker.move"))
            KeyCap("⇥")
            Text(L("templates.picker.list"))
            KeyCap("esc")
            Text(L("templates.picker.close"))
            Spacer()
        }
        .font(ShellFont.small)
        .foregroundStyle(theme.textDim)
        .padding(.horizontal, 16)
        .frame(height: 30)
    }

    // MARK: Behaviour

    private func load() async {
        switch await appState.loadTemplateList() {
        case let .success(l):
            withAnimation(appState.animation(.standard)) { list = l }
            error = nil
        case let .failure(m):
            list = TemplateList()
            error = m
        }
    }

    private func examples() async {
        busy = true
        let existing = Set(list?.templates.map(\.path) ?? [])
        let err = await appState.createExampleTemplates(folder: list?.folder ?? appState.bookSettings.effectiveTemplatesFolder,
                                                        existing: existing)
        await load()
        if let err { error = err }
        busy = false
    }

    private func move(_ d: Int) {
        let n = rows.count
        guard n > 0 else { return }
        cursor = max(0, min(n - 1, min(cursor, n - 1) + d))
    }

    private func close() { appState.closeTemplatePicker() }

    private func pick() {
        guard !busy, let row = current ?? (request.isNew ? Row(template: nil, label: "") : nil) else { return }
        if request.isInsert && row.template == nil { return }
        busy = true
        Task { @MainActor in
            let err = await appState.pickTemplate(request, row.template, name: name, folder: folder)
            busy = false
            error = err
        }
    }

    private func listKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape: close(); return .handled
        case .return: pick(); return .handled
        case .downArrow: move(1); return .handled
        case .upArrow: move(-1); return .handled
        default: break
        }
        switch press.characters {
        case "j": move(1); return .handled
        case "k": move(-1); return .handled
        case "g": cursor = 0; return .handled
        case "G": cursor = max(0, rows.count - 1); return .handled
        case "q": close(); return .handled
        case "/": focus = .filter; return .handled
        default: return .ignored
        }
    }
}

/// Keys of the picker's text fields: ↑/↓, ⌃n/⌃p, ⌃j/⌃k move; Esc
/// closes; Tab moves to the list.
private struct PickerFieldKeys: ViewModifier {
    let move: (Int) -> Void
    let close: () -> Void
    let toList: () -> Void

    func body(content: Content) -> some View {
        content
            .onKeyPress(.escape) { close(); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(keys: ["n", "j"]) { p in
                guard p.modifiers.contains(.control) else { return .ignored }
                move(1); return .handled
            }
            .onKeyPress(keys: ["p", "k"]) { p in
                guard p.modifiers.contains(.control) else { return .ignored }
                move(-1); return .handled
            }
    }
}
