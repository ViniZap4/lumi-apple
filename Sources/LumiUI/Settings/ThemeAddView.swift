import SwiftUI
import LumiKit

/// A theme before it is in use: its page, text and colours.
public struct ThemePreview: View {
    let info: ThemeInfo
    public init(_ info: ThemeInfo) { self.info = info }

    public var body: some View {
        let c = info.colors
        VStack(alignment: .leading, spacing: 8) {
            Text(info.name()).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(c[.text]))
            Text(L("settings.theme.add.sample")).font(.system(size: 12)).foregroundStyle(Color(c[.textDim]))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                ForEach([ThemeSlot.primary, .secondary, .accent, .success, .warning, .error, .info], id: \.self) { s in
                    Circle().fill(Color(c[s])).frame(width: 12, height: 12)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(c[.background])))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(c[.border]), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// What a chosen file holds, shown before it is saved: how each theme looks,
/// what lumi changed in it and where its colours came from; or why it cannot
/// be used.
public struct ThemeAddView: View {
    let draft: ThemeDraft
    /// The id each theme would be saved under, as it was on opening: saving
    /// makes them taken.
    @State private var ids: [String]
    /// Offscreen renders have no scroll view content.
    let scrolls: Bool
    let onAdd: () -> Void
    let onCancel: () -> Void
    @State private var showsSources: Bool
    @State private var saving = false
    @Environment(\.theme) private var theme

    public init(draft: ThemeDraft, ids: [String], scrolls: Bool = true, showsSources: Bool = false, onAdd: @escaping () -> Void,
                onCancel: @escaping () -> Void) {
        self.draft = draft
        _ids = State(initialValue: ids)
        self.scrolls = scrolls
        self.onAdd = onAdd
        self.onCancel = onCancel
        _showsSources = State(initialValue: showsSources)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L(draft.themes.isEmpty ? "settings.theme.add.failed_title" : "settings.theme.add.title"))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(([draft.file] + [draft.format?.label].compactMap(\.self)).joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(theme.textDim).lineLimit(1).truncationMode(.middle)
            }
            if scrolls {
                ScrollView { content }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 420)
            } else {
                content
            }
            HStack(spacing: 10) {
                if !draft.themes.isEmpty {
                    Text(L("settings.theme.add.note")).font(.system(size: 11.5)).foregroundStyle(theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(L(draft.themes.isEmpty ? "settings.theme.add.close" : "books.common.cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                if !draft.themes.isEmpty {
                    Button(L("settings.theme.add.confirm")) { saving = true; onAdd() }
                        .buttonStyle(.borderedProminent).tint(theme.primary)
                        .keyboardShortcut(.defaultAction).disabled(saving)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.background)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            lines(Array(draft.errors.prefix(Self.maxLines)), of: draft.errors.count, theme.toneText("danger"))
            ForEach(Array(draft.themes.enumerated()), id: \.offset) { i, t in one(t, id: i < ids.count ? ids[i] : t.theme.id) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func one(_ t: ThemeDraft.Theme, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ThemePreview(t.theme)
            Text(t.theme.name()).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text)
            Text(([L(t.theme.appearance == .dark ? "settings.theme.add.dark" : "settings.theme.add.light")]
                    + (t.theme.credit.isEmpty ? [] : [L("settings.theme.add.by", t.theme.credit)])).joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(theme.textDim)
            if id != t.theme.id {
                line(L("settings.theme.add.renamed", ThemeFiles.shown(id: t.theme.id), ThemeFiles.shown(id: id)), theme.textDim)
            }
            lines(t.warnings.prefix(Self.maxLines).map { $0.message(.warning) }, of: t.warnings.count, theme.textDim)
            if !t.from.isEmpty {
                Button { showsSources.toggle() } label: {
                    Label(L("settings.theme.add.from"), systemImage: showsSources ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12)).foregroundStyle(theme.text)
                }
                .buttonStyle(.plain)
                .accessibilityValue(L(showsSources ? "settings.credits.hide" : "settings.credits.show"))
                if showsSources { sources(t) }
            }
        }
    }

    private func sources(_ t: ThemeDraft.Theme) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 3) {
            ForEach(ThemeSlot.allCases.filter { t.from[$0] != nil }, id: \.self) { s in
                Text(s.rawValue + " ← " + (t.from[s] ?? "")).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textDim)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
    }

    /// A hostile file has something to say about each of its lines.
    private static let maxLines = 12

    @ViewBuilder
    private func lines(_ l: [String], of count: Int, _ c: Color) -> some View {
        ForEach(Array(l.enumerated()), id: \.offset) { _, s in line(s, c) }
        if count > l.count { line(L("settings.theme.add.more", count - l.count), c) }
    }

    private func line(_ s: String, _ c: Color) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(c).fixedSize(horizontal: false, vertical: true)
    }
}
