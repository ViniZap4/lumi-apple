import SwiftUI
import LumiKit
import LumiUI

/// A book with no note open (HOME2, owner 2026-12-03): no longer a
/// destination — a quiet backdrop behind the floating explorer, never
/// blank: the book's name, sync dot · note count and the ways out. The
/// explorer comes up over it whenever the book arrives here
/// (AppState+EmptyBook); Esc goes to Início, where the recents live.
struct BookHome: View {
    let book: Book
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        BookBackdropView(info) { way in
            switch way {
            case .explorer: appState.openFloatingExplorer()
            case .inicio: appState.showInicio()
            case .books: appState.openFloatingExplorer(level: .books)
            case .create:
                appState.openFloatingExplorer()
                appState.beginCreate()
            case .palette: appState.openPalette()
            case .help: appState.showHelp = true
            }
        }
        .lumiEnter(.cover, spring: .gentle, trigger: book.id)
        .onChange(of: appState.explorer.tree.noteCount, initial: true) { _, n in
            if n > 0 { appState.bookNoteCounts[book.id] = n }
        }
    }

    private var info: BookBackdropInfo {
        let status = appState.sync.status(for: book)
        let loading = appState.bookLoading == book.id || (book.kind == .bound && appState.remoteVaultsStore.isLoading)
        let tree = appState.explorer.tree.noteCount
        // A count of 0 is only trusted once the list is in.
        let notes: Int? = loading ? nil : (tree > 0 ? tree : (appState.explorer.source == .none ? nil : 0))
        return BookBackdropInfo(name: book.name, statusLabel: InicioHost.statusPT(status),
                                statusColor: BooksColumns.color(status, theme), syncing: status == .syncing,
                                notes: notes, loading: loading, pulse: appState.remotePulse)
    }
}

/// Toolbar button that opens the floating explorer (the mouse way in).
struct ExplorerButton: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            if appState.showFloatingExplorer { appState.closeFloatingExplorer() } else { appState.openFloatingExplorer() }
        } label: {
            Image(systemName: "sidebar.squares.left")
                .font(.system(size: 13))
                .foregroundStyle(appState.showFloatingExplorer ? theme.primary : theme.textDim)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(LiftButtonStyle(enabled: appState.motionEnabled))
        .help("Explorer (- · <leader>e · :explore · ⌘\\)")
        .accessibilityLabel("Explorer")
    }
}
