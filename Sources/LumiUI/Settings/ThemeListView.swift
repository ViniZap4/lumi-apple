import SwiftUI
import LumiKit

/// A theme in miniature: its page, text and three colours, or the flag of
/// a pride theme.
public struct ThemeSwatch: View {
    let theme: ThemeInfo
    public init(_ theme: ThemeInfo) { self.theme = theme }

    public var body: some View {
        let c = theme.colors
        ZStack {
            Color(c[.background])
            if theme.flag.isEmpty {
                HStack(spacing: 3) {
                    ForEach(Array([c[.text], c[.primary], c[.accent], c[.secondary]].enumerated()), id: \.offset) { _, x in
                        Circle().fill(Color(x)).frame(width: 5, height: 5)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(theme.flag.enumerated()), id: \.offset) { _, x in Color(x) }
                }
            }
        }
        .frame(width: 36, height: 16)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color(c[.border]), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// A theme in a list: its swatch, its name and whether it is the one in use.
public struct ThemeRow: View {
    let info: ThemeInfo
    let label: String
    let isCurrent: Bool
    @Environment(\.theme) private var theme

    public init(_ info: ThemeInfo, label: String? = nil, isCurrent: Bool = false) {
        self.info = info
        self.label = label ?? info.name()
        self.isCurrent = isCurrent
    }

    public var body: some View {
        HStack(spacing: 10) {
            ThemeSwatch(info)
            Text(label).font(.system(size: 13)).foregroundStyle(theme.text).lineLimit(1)
            Spacer(minLength: 8)
            if isCurrent { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.accent) }
        }
    }
}

/// What is wrong with a file of the person's folder, or what it stands for.
/// With no theme to show, the file's name comes first.
public struct ThemeFileNotes: View {
    let entry: ThemeEntry
    let showsFile: Bool
    @Environment(\.theme) private var theme

    public init(_ entry: ThemeEntry, showsFile: Bool) {
        self.entry = entry
        self.showsFile = showsFile
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsFile { Text(entry.shownFile).font(.system(size: 12)).foregroundStyle(theme.textDim).lineLimit(1) }
            ForEach(Array(entry.notes().enumerated()), id: \.offset) { _, note in
                Text(note).font(.system(size: 11)).foregroundStyle(entry.errors.isEmpty ? theme.textDim : theme.toneText("warning"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The themes of one appearance, by family, with a filter. Plain on
/// purpose: the picker's own design comes later.
public struct ThemeListView: View {
    let themes: [ThemeInfo]
    let current: String
    /// Offscreen renders have no scroll view content.
    let scrolls: Bool
    let onPick: (ThemeInfo) -> Void
    /// The person's files: what they say goes under their themes, and those
    /// with no theme to choose are listed after them.
    let files: [ThemeEntry]
    let names: ThemeNames
    let onAdd: (() -> Void)?
    @Environment(\.theme) private var theme
    @State private var query: String
    @State private var cursor: String?
    @FocusState private var focused: Bool

    public init(themes: [ThemeInfo], current: String, query: String = "", files: [ThemeEntry] = [], names: ThemeNames = .builtIn,
                scrolls: Bool = true,
                onAdd: (() -> Void)? = nil, onPick: @escaping (ThemeInfo) -> Void) {
        self.themes = themes
        self.files = files
        self.names = names
        self.onAdd = onAdd
        self.current = current
        self.scrolls = scrolls
        self.onPick = onPick
        _query = State(initialValue: query)
        _cursor = State(initialValue: current)
    }

    private var groups: [(family: ThemeFamily, themes: [ThemeInfo])] {
        ThemeCatalog.grouped(themes.filter { $0.matches(query) })
    }

    /// Files that give nothing to choose: broken, or another has their id.
    /// Not while a filter is on.
    private var idle: [ThemeEntry] {
        query.isEmpty ? files.filter { $0.theme == nil || $0.shadowedBy != nil && themes.first?.appearance == $0.theme?.appearance } : []
    }

    public var body: some View {
        let groups = groups
        let flat = groups.flatMap(\.themes)
        VStack(spacing: 0) {
            TextField("", text: $query, prompt: Text(L("settings.theme.filter")).foregroundStyle(theme.textDim))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(theme.text)
                .focused($focused)
                .accessibilityLabel(L("settings.theme.filter"))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .onSubmit { if let t = flat.first(where: { $0.id == cursor }) ?? flat.first { onPick(t) } }
                .onKeyPress(.downArrow) { move(1, flat); return .handled }
                .onKeyPress(.upArrow) { move(-1, flat); return .handled }
                .onKeyPress(keys: ["n", "j", "p", "k"]) { p in
                    guard p.modifiers.contains(.control) else { return .ignored }
                    move("nj".contains(p.key.character) ? 1 : -1, flat)
                    return .handled
                }
                .onChange(of: query) { _, _ in
                    let l = self.groups.flatMap(\.themes)
                    if !l.contains(where: { $0.id == cursor }) { cursor = l.first?.id }
                }
            Rectangle().fill(theme.ramp.hairline).frame(height: 1)
            if scrolls {
                ScrollViewReader { proxy in
                    ScrollView { LazyVStack(alignment: .leading, spacing: 0) { rows(groups) }.padding(.bottom, 8) }
                        .onAppear { proxy.scrollTo(current, anchor: .center) }
                        .onChange(of: cursor) { _, c in if let c { proxy.scrollTo(c) } }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) { rows(groups) }.padding(.bottom, 8)
            }
            if let onAdd {
                Rectangle().fill(theme.ramp.hairline).frame(height: 1)
                Button(action: onAdd) {
                    Label(L("settings.theme.add"), systemImage: "plus").font(.system(size: 12)).foregroundStyle(theme.text)
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(theme.background)
        .onAppear { focused = true }
    }

    @ViewBuilder
    private func rows(_ groups: [(family: ThemeFamily, themes: [ThemeInfo])]) -> some View {
        if groups.isEmpty {
            Text(L("settings.theme.none", query)).font(.system(size: 12)).foregroundStyle(theme.textDim).padding(12)
        }
        let idle = idle
        if !idle.isEmpty, groups.first?.family != .personal {
            header(.personal)
            idleRows(idle)
        }
        ForEach(groups, id: \.family.id) { g in
            header(g.family)
            ForEach(g.themes) { t in row(t).id(t.id) }
            if g.family == .personal { idleRows(idle) }
        }
    }

    private func header(_ f: ThemeFamily) -> some View {
        Text(f.name())
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(theme.textDim)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func idleRows(_ l: [ThemeEntry]) -> some View {
        ForEach(l) { ThemeFileNotes($0, showsFile: true).padding(.horizontal, 12).padding(.vertical, 5) }
    }

    private func row(_ t: ThemeInfo) -> some View {
        let label = ThemeFiles.label(t, among: names)
        let file = t.isPersonal ? files.first { $0.shadowedBy == nil && $0.theme.map { ThemeFiles.same($0.id, t.id) } == true } : nil
        return Button { onPick(t) } label: {
            VStack(alignment: .leading, spacing: 0) {
                ThemeRow(t, label: label, isCurrent: ThemeFiles.same(t.id, current)).frame(height: 28)
                if let file, !file.notes().isEmpty {
                    ThemeFileNotes(file, showsFile: false).padding(.leading, 46).padding(.bottom, 6)
                }
            }
            .padding(.horizontal, 12)
            .background(t.id == cursor ? theme.selectedBackground : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(([label] + (file?.notes() ?? [])).joined(separator: ". "))
        .accessibilityAddTraits(t.id == current ? .isSelected : [])
    }

    private func move(_ d: Int, _ flat: [ThemeInfo]) {
        guard !flat.isEmpty else { return }
        let i = flat.firstIndex { $0.id == cursor } ?? (d > 0 ? -1 : 0)
        cursor = flat[(i + d + flat.count) % flat.count].id
    }
}
