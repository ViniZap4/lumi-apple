import SwiftUI
import UniformTypeIdentifiers
import LumiKit
import LumiUI

/// "Adicionar tema…": the file picker, then the sheet that shows what the
/// file holds. A view of its own: a view presents one file picker only, and
/// the root's is for folders.
struct ThemeAdding: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var bound = appState
        Color.clear
            // By content, not by extension: a theme file may have any.
            .fileImporter(isPresented: $bound.showThemeImporter, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                guard case let .success(urls) = result, let url = urls.first else { return }
                Task { appState.themeDraft = await Task.detached { ThemeDraft.read(url) }.value }
            }
            .sheet(item: $bound.themeDraft) { draft in
                ThemeAddView(draft: draft, ids: ThemeCenter.shared.library.ids(for: draft, named: appState.preferences.namedThemes)) {
                    Task {
                        await appState.addThemes(draft)
                        appState.themeDraft = nil
                    }
                } onCancel: {
                    appState.themeDraft = nil
                }
                .environment(\.theme, theme)
            }
            .accessibilityHidden(true)
    }
}
