import SwiftUI
import LumiKit
import LumiUI

/// Slim bar above an open note (web `.note-bar`): sync dot, folder,
/// the title (click → rename in place), Reading | Source, the split
/// preview toggle, settings and Done. Single pane on macOS, its pieces
/// live in the window toolbar instead (`NoteTitleControl` in the
/// breadcrumb, `NoteBarActions` on the right): one top bar in line with
/// the traffic lights. In a split it is the primary pane's header.
struct NoteBar: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                ShellSyncDot()
                NoteTitleControl()
            }
            Spacer(minLength: 8)
            NoteBarActions()
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        // In a split the note bar IS the primary pane's header: same
        // height as the other panes' headers (one aligned header row).
        .frame(height: appState.isSplit ? ShellMetrics.paneHeaderHeight : ShellMetrics.noteBarHeight)
        .background(theme.background)
        .overlay(alignment: .bottom) { Hairline() }
        // In a split the note bar is the primary pane's header: a
        // double-click zooms it (tmux prefix z).
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if appState.isSplit { appState.toggleZoom(appState.primaryLeaf) } }
    }
}

/// The open note's folder, title (click → rename in place) and presence.
struct NoteTitleControl: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var draft = ""
    @FocusState private var titleFocused: Bool
    @State private var hoverTitle = false

    private var canWrite: Bool {
        appState.selectedEntry != nil || appState.can(NoteCapability.edit)
    }

    var body: some View {
        HStack(spacing: 8) {
            let folder = appState.openFolderPath
            if !folder.isEmpty {
                HStack(spacing: 6) {
                    let crumbs = appState.folderCrumbs(folder)
                    if crumbs.contains(where: { $0.icon != nil }) {
                        // Styled folders lead with their icon (§7.5).
                        FolderCrumbsView(crumbs)
                    } else {
                        Text(folder.split(separator: "/").joined(separator: " / "))
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Text("/").opacity(0.45)
                }
                .font(ShellFont.chrome)
                .foregroundStyle(theme.textDim)
                // The title wins the space; a long folder path truncates.
                .layoutPriority(-1)
            }
            if appState.renamingTitle {
                TextField(L("shell.notebar.title_placeholder"), text: $draft)
                    .textFieldStyle(.plain)
                    .font(ShellFont.chromeBold)
                    .foregroundStyle(theme.text)
                    .focused($titleFocused)
                    .onSubmit { appState.renameOpenNote(to: draft) }
                    .onKeyPress(.escape) {
                        appState.renamingTitle = false
                        return .handled
                    }
                    .onAppear {
                        draft = appState.openNoteTitle ?? ""
                        titleFocused = true
                    }
                    .onChange(of: titleFocused) { _, focused in
                        if !focused, appState.renamingTitle { appState.renameOpenNote(to: draft) }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(theme.text.opacity(0.06)))
                    .frame(maxWidth: 360)
            } else {
                Button {
                    beginRename()
                } label: {
                    HStack(spacing: 5) {
                        if appState.openNoteKind != .markdown {
                            Image(systemName: appState.openNoteKind.symbol)
                                .font(.system(size: 11))
                                .foregroundStyle(theme.toneIcon((appState.openNoteKind == .kanban ? LumiIcon.board : .canvas).tone))
                        }
                        Text(appState.openNoteTitle ?? "")
                    }
                        .font(ShellFont.chromeBold)
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(hoverTitle && canWrite ? theme.text.opacity(0.06) : .clear))
                }
                .buttonStyle(.plain)
                .onHover { hoverTitle = $0 }
                .help(canWrite ? L("shell.notebar.rename") : "")
                .hintTarget("notebar:title") { beginRename() }
                .padding(.horizontal, -6)
            }
            if appState.zoomedLeaf == appState.primaryLeaf, appState.isZoomed { ZoomBadge() }
            presence
        }
    }

    @ViewBuilder
    private var presence: some View {
        let peers = appState.selectedRemoteNoteID != nil ? appState.remoteVaultsStore.openNotePresence : []
        if !peers.isEmpty {
            HStack(spacing: -4) {
                ForEach(peers.prefix(4)) { peer in
                    Text(String(peer.name.prefix(1)).uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.background)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color(hex: peer.color)))
                        .overlay(Circle().stroke(theme.background, lineWidth: 1.5))
                        .help(peer.name)
                }
            }
        }
    }

    private func beginRename() {
        guard canWrite else { return }
        appState.renamingTitle = true
    }
}

/// The open note's actions: publish, Reading | Live | Source, the split
/// preview, settings, zoom (split) and Done.
struct NoteBarActions: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    private var editing: Bool { appState.isEditing }

    private var canWrite: Bool {
        appState.selectedEntry != nil || appState.can(NoteCapability.edit)
    }

    /// Remote markdown note of a book that feeds a publish mirror (M3).
    private var publishNoteID: String? {
        guard let id = appState.selectedRemoteNoteID, appState.openNoteKind == .markdown,
              appState.can(NoteCapability.edit), appState.remoteVaultsStore.hasPublishMirror else { return nil }
        return id
    }

    var body: some View {
        HStack(spacing: 4) {
            if let id = publishNoteID {
                let on = appState.remoteVaultsStore.publishFlags[id] == true
                iconButton(on ? "globe.americas.fill" : "globe.americas", active: on,
                           help: on ? L("shell.notebar.published") : L("shell.notebar.publish"),
                           id: "notebar:publish") {
                    Task {
                        do {
                            try await appState.remoteVaultsStore.setNotePublish(noteID: id, publish: !on)
                            appState.showToast(on ? L("shell.notebar.unpublished_toast") : L("shell.notebar.publish_toast"), tone: .info)
                        } catch {
                            appState.showToast(L("shell.notebar.publish_failed", appState.describe(error)), tone: .warning)
                        }
                    }
                }
                .task(id: id) { await appState.remoteVaultsStore.learnPublishFlag(noteID: id) }
            }
            NoteModeSwitch(
                views: appState.openNoteViews,
                selection: appState.noteViewMode,
                canEdit: canWrite
            ) { appState.setNoteViewMode($0) }
            .help(L("shell.notebar.mode_help"))
            // Like the switch and ⌘E: a board / canvas goes Reading ⇄
            // Edit (never Source), a markdown note Reading ⇄ editing.
            .hintTarget("notebar:mode") { appState.toggleEditing() }

            iconButton(appState.splitPreviewShown ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                       active: appState.splitPreviewShown && appState.noteViewMode == .source,
                       help: L("shell.notebar.split_help"), id: "notebar:split") {
                appState.toggleSplitPreview()
            }
            .disabled(!canWrite)
            iconButton("slider.horizontal.3", active: false, help: L("shell.notebar.settings_help"), id: "notebar:settings") {
                appState.showSettings = true
            }
            if appState.isSplit {
                PaneZoomButton(zoomed: appState.zoomedLeaf == appState.primaryLeaf) {
                    appState.toggleZoom(appState.primaryLeaf)
                }
                .hintTarget("notebar:zoom") { appState.toggleZoom(appState.primaryLeaf) }
            }
            if editing {
                Rectangle().fill(theme.border.opacity(0.6)).frame(width: 1, height: 16).padding(.horizontal, 4)
                Button(L("shell.notebar.done")) { appState.setEditing(false) }
                    .controlSize(.small)
                    .help(L("shell.notebar.done_help"))
                    .hintTarget("notebar:done") { appState.setEditing(false) }
            }
        }
        .task(id: appState.selectedRemoteVaultID) { await appState.remoteVaultsStore.learnPublishLinks() }
    }

    private func iconButton(_ symbol: String, active: Bool, help: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(active ? theme.primary : theme.textDim)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(active ? theme.primary.opacity(0.12) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
        .hintTarget(id, action: action)
    }
}

/// Reading | Live | Source — a compact segmented switch with a sliding
/// selection (the views come from the note-view registry, so kanban /
/// canvas notes get Board / Canvas here later).
struct NoteModeSwitch: View {
    let views: [NoteViewMode]
    let selection: NoteViewMode
    let canEdit: Bool
    let onSelect: (NoteViewMode) -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Namespace private var pill
    @State private var hover: NoteViewMode?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(views, id: \.self) { view in
                let selected = view == selection
                let enabled = canEdit || !view.isEditing
                Button {
                    onSelect(view)
                } label: {
                    Text(view.label)
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? theme.text : (enabled ? theme.textDim : theme.textDim.opacity(0.45)))
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(theme.background)
                                    .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: 1.5, y: 0.5)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            } else if hover == view, enabled {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.text.opacity(0.05))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .onHover { hover = $0 ? view : (hover == view ? nil : hover) }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.text.opacity(0.06)))
        .animation(appState.animation(.fast), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("shell.notebar.view_a11y"))
    }
}
