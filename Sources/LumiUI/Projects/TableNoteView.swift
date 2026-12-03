import SwiftUI
import LumiKit

// The generic "visão de tabela" note view (SPEC-PROJECTS §4.5): a note
// whose frontmatter says `lumi-view: table` (+ `columns: [...]`, an
// optional hand-written `folder:`) lists the frontmatter of the notes of
// its folder as a sortable table. Read-only: the definition is edited in
// Source; j/k + ↩ (or a double-click) open a row, v / ⌘-click beside.

@Observable
@MainActor
public final class TableNoteModel {
    public var def: TableViewDef
    public var rows: [TableViewRow] = []
    public var loading = true
    public var sortColumn: String?
    public var ascending = true
    public var cursor = 0
    @ObservationIgnored public var onOpen: (String, Bool) -> Void = { _, _ in }
    @ObservationIgnored var pendingG = false

    public init(def: TableViewDef) {
        self.def = def
    }

    public var shown: [TableViewRow] {
        guard let c = sortColumn else { return rows }
        return TableViewRow.sort(rows, by: c, ascending: ascending)
    }

    public func sort(_ c: String) {
        if sortColumn == c { ascending.toggle() } else {
            sortColumn = c
            ascending = true
        }
    }

    /// j/k/gg/G/↩/v/s. True when handled.
    @discardableResult
    public func handleKey(_ key: String, command: Bool = false) -> Bool {
        let n = shown.count
        let g = pendingG
        pendingG = false
        switch key {
        case "j", "Down": cursor = min(max(0, n - 1), cursor + 1)
        case "k", "Up": cursor = max(0, cursor - 1)
        case "g": if g { cursor = 0 } else { pendingG = true }
        case "G": cursor = max(0, n - 1)
        case "Enter", "v":
            if shown.indices.contains(cursor) { onOpen(shown[cursor].path, key == "v" || command) }
        default: return false
        }
        return true
    }
}

public struct TableNoteView: View {
    @Bindable var model: TableNoteModel
    let title: String
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    public init(model: TableNoteModel, title: String) {
        self.model = model
        self.title = title
    }

    public var body: some View {
        let ramp = theme.ramp
        let rows = model.shown
        let cols = model.def.columns
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LumiSpace.sp2) {
                Image(systemName: "tablecells").foregroundStyle(ramp.ink3)
                Text(title).font(.system(size: LumiType.md, weight: .semibold))
                Text((model.def.folder.isEmpty ? "raiz do livro" : model.def.folder) + " · " + PMFormat.plural(rows.count, "nota", "notas"))
                    .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                if model.loading { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(.horizontal, LumiSpace.sp4).padding(.vertical, LumiSpace.sp3)
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow {
                            ForEach(cols, id: \.self) { c in
                                Button { model.sort(c) } label: {
                                    HStack(spacing: 3) {
                                        Text(TableViewDef.label(c).uppercased()).font(.system(size: LumiType.xxs, weight: .semibold)).tracking(0.6)
                                        if model.sortColumn == c { Image(systemName: model.ascending ? "arrow.up" : "arrow.down").font(.system(size: 8, weight: .bold)) }
                                    }
                                    .foregroundStyle(model.sortColumn == c ? ramp.ink1 : ramp.ink3)
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairline).frame(height: 1) }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                            GridRow {
                                ForEach(cols, id: \.self) { c in
                                    Text(r.cells[c] ?? "")
                                        .font(.system(size: LumiType.sm))
                                        .lineLimit(1)
                                        .frame(minWidth: c == "title" ? 220 : 80, maxWidth: 360, alignment: .leading)
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                }
                            }
                            .background(model.cursor == i ? theme.selectedBackground : .clear)
                            .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.onOpen(r.path, false) }
                            .simultaneousGesture(TapGesture().modifiers(.command).onEnded { model.onOpen(r.path, true) })
                            .onTapGesture { model.cursor = i }
                            .id(i)
                        }
                    }
                    .padding(.horizontal, LumiSpace.sp2)
                    if rows.isEmpty, !model.loading {
                        Text("Nenhuma nota em \(model.def.folder.isEmpty ? "raiz do livro" : model.def.folder).")
                            .font(.callout).foregroundStyle(ramp.ink3).padding(LumiSpace.sp4)
                    }
                }
                .onChange(of: model.cursor) { _, c in
                    if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo(c) } } else { proxy.scrollTo(c) }
                }
            }
            PMHints(text: "j/k linhas · ↩ abre · v abre ao lado · clique no cabeçalho ordena · a definição fica no Source (lumi-view, columns, folder)")
        }
        .foregroundStyle(ramp.ink1)
        .background(theme.background)
    }
}
