import SwiftUI
import LumiKit
import LumiUI

extension AppState {
    /// Where the keyboard is, for the command legend.
    var legendContext: LegendContext {
        if showHelp { return .help }
        if showPalette { return .palette }
        if explorer.pendingDelete != nil { return .confirm }
        if let prompt = explorer.prompt {
            if case .filter = prompt.kind { return .filter }
            return .prompt
        }
        if hoverCard?.keyboard == true { return .hover }
        if bookSwitcher != nil { return .books }
        if showFloatingExplorer { return .explorer }
        // Início over an open book takes the keys (AppState+Shell routes
        // them there): its legend, not the reader's behind it.
        if inicioVisible, !dates.isOpen { return .books }
        if let leaf = focusedSecondary {
            if paneView(leaf).isEditing {
                return preferences.vimEnabled ? (paneVim[leaf]?.legendContext ?? .normal) : .insert
            }
            return .reader
        }
        if focusedPane == .preview { return .preview }
        switch surface {
        case .empty: return .books
        case .explorer: return .home
        case .reader: return .reader
        case .editor: return preferences.vimEnabled ? liveVimStatus.legendContext : .insert
        }
    }

    /// The legend line's items for the current context and pending keys,
    /// in priority order (the line fits as many as the width allows).
    var legendItems: [LegendItem] {
        // Settings: its keys in the one status bar, no footer of its own
        if showSettings, let m = settingsScreen {
            return m.legendKeys.map { LegendItem($0.key, L("settings.legend." + $0.action)) }
                + [LegendItem("Esc q", L("settings.legend.close"))]
        }
        if unsentList != nil, !showPalette, !showHelp { return Self.unsentLegend }
        let ctx = legendContext
        if ctx == .books, inicioVisible, !showFloatingExplorer, bookSwitcher == nil, inicio.menu != nil { return Self.inicioMenuLegendItems }
        if ctx == .books, inicioVisible, !showFloatingExplorer, bookSwitcher == nil, shellPending.isEmpty { return Self.inicioLegendItems }
        switch ctx {
        case .explorer, .reader, .preview, .sidebar, .home, .hover, .books:
            var items = CommandLegend.shellItems(ctx, pending: shellPending, pane: ctx == .sidebar ? nil : paneLegendItem)
            // A focused canvas / board: its own keys first (`-` stays the
            // explorer; zoom is + = zi / _ zo / 0 zf).
            if ctx == .reader, shellPending.isEmpty, contextLegendLeaves.contains(focusedLeaf), let vm = p2Models[focusedLeaf] {
                // A project view: its own keys first, then the global ones
                // (one status bar; the rest under ⋯, SPEC-KEYMAP).
                items = CommandLegend.merged(context: vm.legendItems, global: items)
            } else if ctx == .reader, shellPending.isEmpty, !paneView(focusedLeaf).isEditing, structuredKeySinks[focusedLeaf] != nil {
                let canvas = panePath(focusedLeaf).map(NoteKind.isCanvasPath) ?? false
                let reading = paneView(focusedLeaf) == .reading
                let extra = canvas ? (reading ? CommandLegend.canvasItems : CommandLegend.canvasEditItems) : CommandLegend.boardItems
                items.removeAll { item in extra.contains { $0.keys == item.keys } }
                items.insert(contentsOf: extra, at: 0)
            }
            if isSplit, ctx == .reader || ctx == .preview, shellPending.isEmpty {
                items.insert(zoomLegendItem, at: min(items.count, 8))
            }
            return items
        default:
            let s = focusedSecondary.flatMap { paneVim[$0] } ?? liveVimStatus
            let editor = surface == .editor && !showPalette && !showHelp
            let ed = focusedSecondary.flatMap { paneEditors[$0]?.value } ?? activeEditor
            if editor, ed?.paneKeys.awaitingWindowCommand == true {
                return CommandLegend.windowCommands
            }
            let extras = CommandLegend.Extras(
                leader: s.leader,
                leaderMaps: s.leaderMaps.map { LegendItem($0.keys, $0.rhs) },
                escapeSequences: s.escapeSequences,
                recording: s.recording,
                source: noteViewMode == .source && focusedSecondary == nil,
                split: splitPreviewShown && focusedSecondary == nil,
                pane: editor ? paneLegendItem : nil
            )
            var items = CommandLegend.items(ctx, pending: editor ? s.pending : VimPendingInfo(), extras: extras)
            if ctx == .normal, editor, isSplit { items.insert(zoomLegendItem, at: min(items.count, 9)) }
            if ctx == .insert, !preferences.vimEnabled {
                items = [LegendItem("⌘E", L("keys.reading"), .app("reading")), LegendItem("⌘Z", L("keys.undo"))]
            }
            return items
        }
    }

    private var zoomLegendItem: LegendItem {
        LegendItem("⌃w z", isZoomed ? L("keys.unzoom") : L("keys.zoom"), .app("zoom"),
                   tip: L("keys.tip.zoom_note"))
    }

    /// Pending keys to echo at the start of the legend (`"a2d`, `g`, `5`).
    var legendPending: String {
        switch legendContext {
        case .explorer, .reader, .preview, .sidebar, .home: return shellPending
        case .books: return bookSwitcher?.pending ?? shellPending
        case .normal, .visual, .visualLine, .visualBlock, .operatorPending:
            let ed = focusedSecondary.flatMap { paneEditors[$0]?.value } ?? activeEditor
            if ed?.paneKeys.awaitingWindowCommand == true { return "^W" }
            return (focusedSecondary.flatMap { paneVim[$0] } ?? liveVimStatus).pending.display
        default: return ""
        }
    }

    /// Items for the floating explorer's footer: the navigation legend of
    /// whatever it is doing (files, books, filter, prompt, confirm).
    var floatingLegendItems: [LegendItem] {
        if explorer.pendingDelete != nil { return CommandLegend.items(.confirm) }
        if let prompt = explorer.prompt {
            if case .filter = prompt.kind { return CommandLegend.items(.filter) }
            return CommandLegend.items(.prompt)
        }
        return CommandLegend.shellItems(.explorer, pending: shellPending)
    }

    /// `3/12` in the floating explorer's footer.
    var floatingStat: String? {
        let n = explorer.nav.entries.count
        return n == 0 ? L("explorer.no_items") : "\(explorer.nav.cursor + 1)/\(n)"
    }

    /// A click on a legend item: the same as typing its keys.
    func runLegendAction(_ action: LegendAction) {
        switch action {
        case let .keys(keys):
            for stroke in Self.strokes(keys) { _ = handleShellKey(stroke) }
        case let .vim(notation):
            let ed = focusedSecondary.flatMap { paneEditors[$0]?.value } ?? activeEditor
            guard let ed, let inputs = VimInput.parse(notation: notation) else { return }
            ed.focusTextView()
            for i in inputs { ed.send(i) }
        case let .ex(command):
            if command == "q" { closeFocusedPane() } else { performHostCommand(command) }
        case let .app(id):
            switch id {
            case "vsplit": splitPane(.vertical)
            case "hsplit": splitPane(.horizontal)
            case "closePane": closeFocusedPane()
            case "onlyPane": onlyPane()
            case "equalPanes": performLayout(.equalize)
            case "zoom": toggleZoom()
            case "panes": _ = performPane(.next)
            case "explorer": openFloatingExplorer()
            case "books": openBookSwitcher()
            case "hints": startHints()
            case "settings": showSettings = true
            case "reading": setEditing(false)
            case "toggleMode": setNoteViewMode(noteViewMode == .live ? .source : .live)
            case "readPreview": focusPane(.preview)
            default: break
            }
        }
    }

    /// Legend key text → key strokes (`gg`, `⏎`, `Esc`, `⌃v`, ` `).
    static func strokes(_ keys: String) -> [KeyStroke] {
        switch keys {
        case "⏎": return [.key(.enter)]
        case "Esc": return [.key(.escape)]
        default: break
        }
        if keys.hasPrefix("⌃"), keys.count == 2 { return [.char(String(keys.last!), control: true)] }
        return keys.map { KeyStroke(String($0)) }
    }
}

/// The floating explorer's footer: its own navigation legend with the
/// item count.
struct FloatingExplorerLegend: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        LegendLine(items: appState.floatingLegendItems, pending: appState.shellPending, stat: appState.floatingStat) {
            appState.runLegendAction($0)
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .overlay(alignment: .top) { Hairline() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("explorer.keys_a11y"))
    }
}
