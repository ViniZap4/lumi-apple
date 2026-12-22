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

/// The themes of one appearance, by family, with a filter. Plain on
/// purpose: the picker's own design comes later.
public struct ThemeListView: View {
    let themes: [ThemeInfo]
    let current: String
    /// Offscreen renders have no scroll view content.
    let scrolls: Bool
    let onPick: (ThemeInfo) -> Void
    @Environment(\.theme) private var theme
    @State private var query: String
    @State private var cursor: String?
    @FocusState private var focused: Bool

    public init(themes: [ThemeInfo], current: String, query: String = "", scrolls: Bool = true, onPick: @escaping (ThemeInfo) -> Void) {
        self.themes = themes
        self.current = current
        self.scrolls = scrolls
        self.onPick = onPick
        _query = State(initialValue: query)
        _cursor = State(initialValue: current)
    }

    private var groups: [(family: ThemeFamily, themes: [ThemeInfo])] {
        ThemeCatalog.grouped(themes.filter { $0.matches(query) })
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
        }
        .background(theme.background)
        .onAppear { focused = true }
    }

    @ViewBuilder
    private func rows(_ groups: [(family: ThemeFamily, themes: [ThemeInfo])]) -> some View {
        if groups.isEmpty {
            Text(L("settings.theme.none", query)).font(.system(size: 12)).foregroundStyle(theme.textDim).padding(12)
        }
        ForEach(groups, id: \.family.id) { g in
            Text(g.family.name())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.textDim)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(g.themes) { t in row(t).id(t.id) }
        }
    }

    private func row(_ t: ThemeInfo) -> some View {
        Button { onPick(t) } label: {
            HStack(spacing: 10) {
                ThemeSwatch(t)
                Text(t.name()).font(.system(size: 13)).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 8)
                if t.id == current { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.accent) }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(t.id == cursor ? theme.selectedBackground : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.name())
        .accessibilityAddTraits(t.id == current ? .isSelected : [])
    }

    private func move(_ d: Int, _ flat: [ThemeInfo]) {
        guard !flat.isEmpty else { return }
        let i = flat.firstIndex { $0.id == cursor } ?? (d > 0 ? -1 : 0)
        cursor = flat[(i + d + flat.count) % flat.count].id
    }
}
