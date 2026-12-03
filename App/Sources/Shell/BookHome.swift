import SwiftUI
import LumiKit
import LumiUI

/// A book with no note open (HOME2, owner 2026-12-03): no longer a
/// destination — a quiet backdrop behind the floating explorer. The
/// book's recents live on Início (Recentes, `f` per book); Esc goes there.
struct BookHome: View {
    let book: Book
    @Environment(AppState.self) private var appState

    var body: some View {
        BookBackdropView(name: book.name)
            .lumiEnter(.cover, spring: .gentle, trigger: book.id)
            .onChange(of: appState.explorer.tree.noteCount, initial: true) { _, n in
                if n > 0 { appState.bookNoteCounts[book.id] = n }
            }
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
