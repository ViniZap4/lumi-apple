import SwiftUI
import LumiKit
import LumiUI

/// `?` overlay: the whole keymap on one card. Any key closes it.
struct KeymapHelpOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    static var sections: [(String, [(String, String)])] { [
        (L("keys.help.home"), [
            ("space g h  :inicio", L("keys.help.home.back")), ("j k  5j", L("keys.help.home.move")),
            ("gg  G  ⌃d ⌃u", L("keys.help.first_last_half")), ("Tab  ⇧Tab", L("keys.help.home.section")), ("⏎  l", L("keys.help.open")),
            ("/  n N", L("keys.help.filter_clears")), ("b", L("keys.help.home.recent_book")), ("o", L("keys.help.open_split")),
            ("h  ⎋", L("keys.help.home.clear")), ("f", L("keys.help.hints")),
            ("x", L("keys.help.home.check")), ("gb", L("keys.help.books")), ("⎋", L("keys.help.home.back_book")), ("r", L("keys.help.home.refresh")),
        ]),
        (L("keys.help.switcher"), [
            (L("keys.help.switcher.type"), L("keys.help.switcher.filter")), ("j k  ↑↓  ⌃n ⌃p", L("keys.help.switcher.move")),
            ("⏎", L("keys.help.switcher.open")), ("Tab  /  ⇧Tab", L("keys.help.switcher.tab")),
            (L("keys.help.k.list_loa"), L("keys.help.switcher.list")), (L("keys.help.k.list_move"), L("keys.help.move")),
            ("g1–g9  [ ]", L("keys.help.switcher.jump")), ("⎋", L("keys.help.switcher.esc")), (L("keys.help.k.list_q"), L("keys.help.close")),
        ]),
        (L("keys.help.explorer"), [
            ("-  <leader>e  :explore", L("keys.help.explorer.open")), (L("keys.help.k.toolbar_keys"), L("keys.help.explorer.open_mouse")),
            ("j k  h l  gg G", L("keys.help.explorer.move")), ("⏎", L("keys.help.open_here")), ("⌃v  ⌃s", L("keys.help.explorer.split")),
            (L("keys.help.explorer.row_keys"), L("keys.help.explorer.row")),
            ("/  n N", L("keys.help.filter")), ("a r d  y p", L("keys.help.explorer.ops")), (L("keys.help.k.gb_root"), L("keys.help.explorer.switcher")),
            (L("keys.help.k.close_keys"), L("keys.help.explorer.close")),
        ]),
        (L("keys.help.links"), [
            (L("keys.help.k.gf_link"), L("keys.help.links.follow")), ("⌃w f  ⌃w ⏎", L("keys.help.links.follow_split")), ("⌃w F", L("keys.help.links.follow_stacked")),
            (L("keys.help.k.cmd_click"), L("keys.help.links.split")), ("K", L("keys.help.links.hover")), (L("keys.help.links.hover_key"), L("keys.help.links.hover_mouse")),
            (L("keys.help.k.card_scroll"), L("keys.help.scroll")), (L("keys.help.k.card_open"), L("keys.help.links.open_split")), (L("keys.help.k.card_close"), L("keys.help.close")),
        ]),
        (L("keys.help.note"), [
            ("i  e  ⌘E", L("keys.help.note.edit")), ("⌥⌘L  ⌥⌘S", L("keys.help.note.modes")), ("q", L("keys.help.note.close")),
            ("j k  d u", L("keys.help.scroll")), ("gg  G", L("keys.help.note.top")), ("y", L("keys.help.note.copy")),
            (":q  :wq", L("keys.help.note.leave")), ("\\p  :preview split", L("keys.help.note.preview")),
            (L("keys.help.k.bc_edit"), L("keys.help.note.to_edit")), (L("keys.help.k.bc_read"), L("keys.help.note.to_reading")),
            (L("keys.help.k.c_in"), L("keys.help.zoom_in")), (L("keys.help.k.c_out"), L("keys.help.zoom_out")), (L("keys.help.k.c_fit"), L("keys.help.fit")),
            (L("keys.help.k.bc_explorer"), L("keys.help.note.explorer")),
        ]),
        (L("keys.help.splits"), [
            ("⌃w v  :vsplit [note]", L("keys.help.splits.vertical")), ("⌃w s  :split [note]", L("keys.help.splits.horizontal")),
            ("⌃w q  :q  :close", L("keys.help.splits.close")), ("⌃w o  :only", L("keys.help.splits.only")), ("⌃w =", L("keys.help.splits.equal")),
            ("⌃w < >  ⌃w + -", L("keys.help.splits.resize")), (L("keys.help.splits.drag_key"), L("keys.help.splits.drag")),
            ("⌃w z  :zoom", L("keys.help.splits.zoom")), (L("keys.help.splits.dbl_key"), L("keys.help.splits.zoom_mouse")),
            (L("keys.help.splits.drop_key"), L("keys.help.splits.drop")),
        ]),
        (L("keys.help.panes"), [
            ("⌃h ⌃j ⌃k ⌃l", L("keys.help.panes.dir")), ("⌃w h j k l", L("keys.help.panes.vim")),
            ("⌃w w  ⌃w W", L("keys.help.panes.next")), ("⌃w p", L("keys.help.panes.last")),
            (L("keys.help.panes.click_key"), L("keys.help.panes.click")), (L("keys.help.panes.insert_mode"), L("keys.help.panes.insert")),
        ]),
        (L("keys.help.app"), [
            ("space  ⌘K", L("keys.help.app.palette")), ("space ;", L("keys.help.app.cmdline")), ("space n n  n k", L("keys.help.app.new")), ("space n t", L("keys.help.app.template")),
            ("space i t", L("keys.help.app.insert_template")), ("space t n  t t", L("keys.help.app.task")),
            ("gb  ⇧⌘B", L("keys.help.app.switch")), ("[  ]", L("keys.help.app.prev_next")),
            ("⌃1–9  g1–9", L("keys.help.app.number")), ("⌥⌘,", L("keys.help.app.book_settings")), ("⌘,  :settings", L("keys.help.app.settings")),
            ("f  F", L("keys.help.app.hints")), ("?", L("keys.help.app.help")),
            ("<leader>z  :zen  ⌃⌘Z", L("keys.help.app.zen")),
        ]),
    ] }

    /// A v2 project in the focused pane: its keys first
    /// (SPEC-NAVEGACAO-PROJETOS §10: `?` lists the view's keys).
    static func projectSections(_ view: P2ViewID) -> [(String, [(String, String)])] { [
        (L("keys.help.project"), [
            ("1–6", L("keys.help.project.views")), ("v", L("keys.help.project.pick")), ("]v  [v", L("keys.help.project.step")),
            ("j k  h l", L("keys.help.project.move")), ("a  /", L("keys.help.project.new")), ("⏎  o", L("keys.help.project.open")),
            ("g42⏎", L("keys.help.project.cycle")), ("⎋", L("keys.help.project.escape")), ("space P k…g", L("keys.help.project.space")),
        ] + viewKeys(view)),
        (L("keys.help.panel"), [
            ("Tab", L("keys.help.panel.tab")), ("j k", L("keys.help.panel.rows")), ("e  i  ⏎", L("keys.help.panel.edit")),
            ("space v p  v c", L("keys.help.panel.props")), ("⌃w z", L("keys.help.panel.zoom")), ("⎋  q", L("keys.help.panel.close")),
            ("f", L("keys.help.app.hints")),
        ]),
    ] }

    /// The view's own keys (§1: `?` lists them): Roadmap's dates and zoom,
    /// Lista's folds, the grouping picker and `s s`.
    static func viewKeys(_ view: P2ViewID) -> [(String, String)] {
        switch view {
        case .roadmap: return [("h l  H L", L("keys.help.project.road")), ("+ -  t", L("keys.help.project.road_zoom"))]
        case .list: return [("h l", L("keys.help.project.fold")), ("s g  s s", L("keys.help.project.group"))]
        default: return [("s g  s s", L("keys.help.project.group"))]
        }
    }

    var body: some View {
        let first = appState.focusedP2Model.map { Self.projectSections($0.view) } ?? Array(Self.sections[0...1])
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L("keys.help.title"))
                    .font(ShellFont.chromeBold)
                    .foregroundStyle(theme.text)
                Spacer()
                Text(L("keys.help.any_key"))
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
            }
            Grid(alignment: .topLeading, horizontalSpacing: 36, verticalSpacing: 18) {
                GridRow {
                    section(first[0])
                    section(first[1])
                }
                GridRow {
                    section(Self.sections[2])
                    section(Self.sections[3])
                }
                GridRow {
                    section(Self.sections[4])
                    section(Self.sections[5])
                }
            }
        }
        .padding(24)
        .frame(width: 640)
        .background(ElevatedSurface())
        .onTapGesture { appState.showHelp = false }
    }

    private func section(_ s: (String, [(String, String)])) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(s.0.uppercased())
                .font(ShellFont.small)
                .foregroundStyle(theme.toneText("accent"))
                .padding(.bottom, 2)
            ForEach(Array(s.1.enumerated()), id: \.offset) { _, kv in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(kv.0)
                        .font(ShellFont.chromeBold)
                        .foregroundStyle(theme.text)
                        .frame(width: 104, alignment: .leading)
                    Text(kv.1)
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.textDim)
                }
            }
        }
    }
}
