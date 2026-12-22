import SwiftUI
import LumiKit

/// The folder style picker (SPEC-CORES-TIPOS §7.5), inline under the
/// folder row: two lines, Cor and Ícone (the focused line is lit), the
/// "Aplicar às subpastas" toggle and the key hints. Keys live in the
/// host (`FolderStylePick.key`); the mouse works too. Someone without
/// `vault.manage` sees the style and why it cannot change.
public struct FolderStylePickerView: View {
    let pick: FolderStylePick
    let readOnly: Bool
    let saving: Bool
    let onTone: (Int) -> Void
    let onIcon: (Int) -> Void
    let onInherit: () -> Void
    let onApply: () -> Void
    let onClear: () -> Void
    let onCancel: () -> Void
    @Environment(\.theme) private var theme

    public init(pick: FolderStylePick, readOnly: Bool, saving: Bool = false,
                onTone: @escaping (Int) -> Void = { _ in }, onIcon: @escaping (Int) -> Void = { _ in },
                onInherit: @escaping () -> Void = {}, onApply: @escaping () -> Void = {},
                onClear: @escaping () -> Void = {}, onCancel: @escaping () -> Void = {}) {
        self.pick = pick
        self.readOnly = readOnly
        self.saving = saving
        self.onTone = onTone
        self.onIcon = onIcon
        self.onInherit = onInherit
        self.onApply = onApply
        self.onClear = onClear
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                let eff = KindStyle.folderStyle(path: pick.path, folders: readOnly ? pick.orig : pick.list)
                KindIconView(LumiIcon(rawValue: eff.icon) ?? .folder, tone: eff.tone, size: 11)
                Text(L("folderstyle.title", NoteTree.baseName(pick.path)))
                    .font(ShellFont.chromeBold)
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if saving {
                    Text(L("folderstyle.saving")).font(ShellFont.small).foregroundStyle(theme.textDim)
                }
            }
            toneLine
            iconLine
            HStack(spacing: 8) {
                Button(action: onInherit) {
                    HStack(spacing: 5) {
                        Image(systemName: pick.inherit ? "checkmark.square.fill" : "square")
                            .foregroundStyle(pick.inherit ? theme.primary : theme.textDim)
                        Text(L("folderstyle.inherit")).foregroundStyle(theme.text)
                        KeyCap("i")
                    }
                    .font(ShellFont.small)
                }
                .buttonStyle(.plain)
                .disabled(readOnly)
                if let from = pick.inheritedFrom {
                    Text(L("folderstyle.inherited", toneName(from.tone), from.path))
                        .font(ShellFont.small)
                        .foregroundStyle(theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if readOnly {
                Text(L("folderstyle.denied"))
                    .font(ShellFont.small)
                    .foregroundStyle(theme.toneText("warning"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            hints
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(theme.border, lineWidth: 0.5))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("folderstyle.label", NoteTree.baseName(pick.path)))
    }

    // MARK: Lines

    private var toneLine: some View {
        line(index: 0, label: L("folderstyle.tone"), value: toneName(pick.toneID)) {
            ForEach(Array(FolderStyles.pickTones.enumerated()), id: \.offset) { i, t in
                Button { onTone(i) } label: { swatch(t, selected: i == pick.tone) }
                    .buttonStyle(.plain)
                    .help(toneName(t))
                    .disabled(readOnly)
            }
        }
    }

    private var iconLine: some View {
        line(index: 1, label: L("folderstyle.icon"), value: iconName(pick.iconID)) {
            ForEach(Array(FolderStyles.icons.enumerated()), id: \.offset) { i, id in
                let tone = pick.toneID.isEmpty ? (pick.inheritedFrom?.tone ?? "muted") : pick.toneID
                Button { onIcon(i) } label: {
                    KindIconView(LumiIcon(rawValue: id) ?? .folder, tone: tone, size: 11)
                        .frame(width: 22, height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(i == pick.icon ? theme.selectionRow : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(i == pick.icon ? theme.primary : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(iconName(id))
                .disabled(readOnly)
            }
        }
    }

    private func line<C: View>(index: Int, label: String, value: String, @ViewBuilder _ content: () -> C) -> some View {
        let focused = pick.line == index && !readOnly
        return HStack(spacing: 6) {
            Capsule().fill(focused ? theme.primary : .clear).frame(width: 2, height: 14)
            Text(label)
                .font(ShellFont.small)
                .foregroundStyle(focused ? theme.text : theme.textDim)
                .frame(width: 44, alignment: .leading)
            HStack(spacing: 3) { content() }
            Text(value)
                .font(ShellFont.small)
                .foregroundStyle(theme.textDim)
                .lineLimit(1)
                .padding(.leading, 4)
        }
    }

    private func swatch(_ tone: String, selected: Bool) -> some View {
        ZStack {
            if tone.isEmpty {
                Circle().strokeBorder(theme.textDim, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .frame(width: 11, height: 11)
            } else {
                Circle().fill(theme.toneIcon(tone)).frame(width: 11, height: 11)
            }
        }
        .frame(width: 20, height: 20)
        .overlay(Circle().stroke(selected ? theme.text : .clear, lineWidth: 1.2).frame(width: 17, height: 17))
        .contentShape(Rectangle())
    }

    private var hints: some View {
        HStack(spacing: 10) {
            hint("h l", L("folderstyle.keys.pick"))
            hint("j k", L("folderstyle.keys.line"))
            hint("x", L("folderstyle.keys.clear"))
            Button(action: onApply) { hint("⏎", L("folderstyle.keys.apply")) }.buttonStyle(.plain)
            Button(action: onCancel) { hint("esc", L("folderstyle.keys.back")) }.buttonStyle(.plain)
        }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            KeyCap(key)
            Text(label).font(ShellFont.small).foregroundStyle(theme.textDim).lineLimit(1)
        }
        .fixedSize()
    }

    // MARK: Names

    func toneName(_ t: String) -> String { Self.toneName(t) }
    func iconName(_ id: String) -> String { L("folderstyle.icons." + id) }

    public static func toneName(_ t: String) -> String {
        if t.isEmpty { return L("folderstyle.none") }
        if t.count == 1, let n = Int(t) { return L("folderstyle.tones.palette", n) }
        let (base, strong) = KindStyle.split(t)
        let name = L("folderstyle.tones." + base)
        return strong ? L("folderstyle.tones.strong", name) : name
    }
}

/// A folder path as crumbs: a styled segment shows its 12 px icon in its
/// tone before the name (SPEC-CORES-TIPOS §7.5); unstyled ones stay text.
public struct FolderCrumbsView: View {
    public struct Crumb: Equatable {
        public var name: String
        public var icon: LumiIcon?
        public var tone: String
        public init(name: String, icon: LumiIcon? = nil, tone: String = "muted") {
            self.name = name; self.icon = icon; self.tone = tone
        }
    }

    let crumbs: [Crumb]
    let font: Font
    let color: Color?
    let separator: String
    @Environment(\.theme) private var theme

    public init(_ crumbs: [Crumb], font: Font = ShellFont.chrome, color: Color? = nil, separator: String = "/") {
        self.crumbs = crumbs
        self.font = font
        self.color = color
        self.separator = separator
    }

    public var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                if i > 0 { Text(separator).opacity(0.6) }
                HStack(spacing: 4) {
                    if let icon = c.icon { KindIconView(icon, tone: c.tone, size: 10) }
                    Text(c.name).lineLimit(1)
                }
            }
        }
        .font(font)
        .foregroundStyle(color ?? theme.textDim)
    }
}
