import SwiftUI
import LumiKit
import LumiUI

/// Configurações do livro → Pastas → "Estilo das pastas" (SPEC-CORES-TIPOS
/// §7): every styled folder with its icon in its tone, what it sets, a
/// "pasta ausente" mark for a folder that no longer exists, and Remover.
/// Styles are made with `s` on a folder in the explorer.
struct FolderStylesSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var busy: String?
    @State private var message: String?

    var body: some View {
        let list = appState.bookSettings.folderStyles
        let existing = Set(appState.explorer.tree.allFolders.map(\.path))
        let can = appState.canStyleFolders
        VStack(alignment: .leading, spacing: 10) {
            Text(L("folderstyle.section.title")).font(.headline).foregroundStyle(theme.text)
            Text(L("folderstyle.section.hint"))
                .font(.caption).foregroundStyle(theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            if !appState.bookSettingsRead {
                Text(L("settings.folders.read_failed")).font(.callout).foregroundStyle(theme.toneText("warning"))
            } else if list.isEmpty {
                Text(L("folderstyle.section.none")).font(.callout).foregroundStyle(theme.textDim)
            }
            ForEach(list, id: \.path) { e in
                FolderStyleRow(entry: e, folders: list, missing: !existing.contains(e.path), canRemove: can && busy == nil && appState.bookSettingsRead) {
                    remove(e.path)
                }
            }
            if !can, !list.isEmpty {
                Text(L("folderstyle.denied")).font(.caption).foregroundStyle(theme.textDim)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(theme.toneText("danger"))
            }
        }
        .animation(appState.animation(.standard), value: list.map(\.path))
    }

    private func remove(_ path: String) {
        busy = path
        message = nil
        Task {
            message = await appState.removeFolderStyle(path)
            busy = nil
        }
    }
}

/// One "Estilo das pastas" row.
struct FolderStyleRow: View {
    let entry: KindStyle.FolderEntry
    let folders: [KindStyle.FolderEntry]
    let missing: Bool
    let canRemove: Bool
    let onRemove: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let eff = KindStyle.folderStyle(path: entry.path, folders: folders)
        HStack(spacing: 10) {
            KindIconView(LumiIcon(rawValue: eff.icon) ?? .folder, tone: eff.tone, size: 12)
                .frame(width: 16)
            Text(entry.path + "/")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(missing ? theme.textDim : theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if missing {
                Text(L("folderstyle.section.missing"))
                    .font(.caption2)
                    .foregroundStyle(theme.toneText("warning"))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().stroke(theme.warning.opacity(0.6), lineWidth: 0.5))
            }
            Spacer(minLength: 8)
            Text(detail)
                .font(.caption)
                .foregroundStyle(theme.textDim)
                .lineLimit(1)
            Button(role: .destructive, action: onRemove) {
                Text(L("folderstyle.section.remove"))
            }
            .disabled(!canRemove)
            .help(L("folderstyle.section.remove_help", entry.path))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 6).fill(theme.text.opacity(0.04)))
    }

    private var detail: String {
        var parts: [String] = []
        if let t = entry.tone { parts.append(FolderStylePickerView.toneName(t)) }
        if let i = entry.icon { parts.append(L("folderstyle.icons." + i)) }
        if entry.tone != nil {
            parts.append(entry.inherit == false ? L("folderstyle.section.only_this") : L("folderstyle.section.with_sub"))
        }
        return parts.joined(separator: " · ")
    }
}
