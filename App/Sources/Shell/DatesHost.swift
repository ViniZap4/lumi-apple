import SwiftUI
import LumiKit
import LumiUI

/// The agenda / calendar surface over the shell (Space d a, Space d c):
/// a large floating panel; keys go to `handleDatesKey`.
struct DatesHost: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var d = appState.dates
        let entries = d.tab == .agenda ? appState.agendaEntriesForList : d.entries
        DatesSurfaceView(entries: entries, today: d.today, title: "Agenda · \(appState.openBook?.name ?? "")",
                         loading: d.loading, tab: $d.tab, mode: $d.mode, anchor: $d.anchor, selection: $d.selection,
                         actions: appState.datesActions, onToday: { appState.openDaily() }, onClose: { appState.closeDates() })
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
            .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 24, y: 8)
            .frame(maxWidth: 980, maxHeight: 720)
            .padding(.horizontal, 40).padding(.vertical, 50)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress(phases: .down) { press in
                let key: String
                switch press.key {
                case .escape: key = "Escape"
                case .return: key = "Enter"
                case .downArrow: key = "ArrowDown"
                case .upArrow: key = "ArrowUp"
                case .tab: key = "Tab"
                default: key = press.characters
                }
                return appState.handleDatesKey(key, control: press.modifiers.contains(.control)) ? .handled : .ignored
            }
    }
}
