import SwiftUI
import LumiKit
import LumiUI

/// Everything about a book that is not its notes: sync details, and for
/// server books members / roles / invites / audit / rename / delete —
/// each shown only when the member holds the capability. "Pastas": the
/// templates folder and the folder rules (SPEC-TEMPLATES §3).
struct BookSettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("settings.book.title"))
                    .font(ShellFont.chromeBold)
                    .foregroundStyle(theme.textDim)
                Spacer()
                Button(L("settings.book.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .frame(height: 44)
            Hairline()
            if appState.openBook != nil {
                Picker("", selection: Binding(get: { appState.bookSettingsTab }, set: { t in
                    appState.withMotion(.fast) { appState.bookSettingsTab = t }
                })) {
                    ForEach(BookSettingsTab.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 320)
                .padding(.vertical, 8)
                Hairline()
            }
            if appState.bookSettingsTab == .folders, appState.openBook != nil {
                ScrollView {
                    FolderRulesSettingsView()
                        .padding(.horizontal, 24)
                        .padding(.top, 20)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    FolderStylesSettingsView()
                        .padding(.horizontal, 24)
                        .padding(.top, 22)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Frontmatter references as book-relative paths
                    // (SPEC-PROJECTS-V2 §3.4, decision 4): a dry run lists
                    // what changes, then one apply.
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("settings.book.refs.title")).font(ShellFont.chromeBold).foregroundStyle(theme.text)
                        Text(L("settings.book.refs.detail")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L("settings.book.refs.convert")) {
                            dismiss()
                            DispatchQueue.main.async { appState.convertRefsInBook() }
                        }
                        .disabled(!appState.can(NoteCapability.edit) && appState.openBook?.kind == .bound)
                    }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(appState.transition(.opacity))
            } else if appState.bookSettingsTab == .people, appState.openBook != nil {
                PeopleSettingsView()
                    .transition(appState.transition(.opacity))
            } else {
                content
            }
        }
        .onDisappear { appState.bookSettingsTab = .general }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 680)
        .background(theme.background)
        .overlay { AIConfirmationOverlay() }
    }

    @ViewBuilder
    private var content: some View {
        if let book = appState.openBook {
            if book.kind == .bound,
               let id = appState.selectedRemoteVaultID,
               let remote = appState.remoteVaultsStore.vaults.first(where: { $0.id == id }) {
                VStack(spacing: 0) {
                    BookDetailsPanel(book: book)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Hairline()
                    RemoteVaultDetailView(vault: remote)
                }
            } else {
                ScrollView {
                    BookDetailsPanel(book: book)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    #if os(macOS)
                    if let path = book.path {
                        Button(L("settings.book.finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    #endif
                    if book.kind == .local {
                        Button(L("books.manage.link")) {
                            dismiss()
                            DispatchQueue.main.async { appState.linkServerBook = book }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } else {
            Text(L("settings.book.none"))
                .font(ShellFont.chrome)
                .foregroundStyle(theme.textDim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
