import SwiftUI
import LumiKit
import LumiUI

/// Agenda / Calendário as the view of a pane (`Space d a`, `Space d c`,
/// `:agenda`, `:calendario`; owner 2026-12-03): no sheet over the shell.
/// Keys reach it through `handleDatesPaneKey` while its pane has focus.
struct DatesPane: View {
    let leaf: PaneLeafID
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var d = appState.dates
        let tab = appState.paneSurfaces[leaf] ?? .calendar
        Group {
            if tab == .agenda {
                DatesSurfaceView(entries: appState.agendaEntriesForList, today: d.today, title: "Agenda · \(appState.openBook?.name ?? "")",
                                 loading: d.loading,
                                 tab: Binding(get: { .agenda }, set: { t in appState.withMotion(.standard) { appState.paneSurfaces[leaf] = t } }),
                                 mode: $d.mode, anchor: $d.anchor, selection: $d.selection,
                                 actions: appState.datesActions, onToday: { appState.openDaily() }, onClose: { appState.closeDates(leaf) })
            } else {
                CalendarPaneView(entries: d.entries, today: d.today, loading: d.loading, cursor: $d.cursor, filter: $d.filter,
                                 quickAdd: $d.quickAdd, actions: appState.calendarActions, dailyPreview: appState.dailyPreview(d.cursor.day),
                                 weekNumbers: UserDefaults.standard.bool(forKey: "lumi.calendar.weekNumbers"), filterFocusTick: d.filterFocusTick,
                                 onAgenda: { appState.withMotion(.standard) { appState.paneSurfaces[leaf] = .agenda } })
            }
        }
        .id(tab)
        .transition(appState.transition(.opacity.combined(with: .scale(scale: 0.985))))
        .background(theme.background)
    }
}
