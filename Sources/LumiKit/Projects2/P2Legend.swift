import Foundation

// The project view's keys (§1: the view's five most used keys plus
// `? teclas`), handed to the shell's status bar.

public extension P2ViewModel {
    /// The project view's own keys for the one status bar (SPEC-KEYMAP,
    /// DESIGN-LANGUAGE: a single legend line): the shell puts them first,
    /// then its global keys, the rest under `⋯`. The view never draws a
    /// second hint row of its own.
    var legendItems: [LegendItem] {
        legendPairs.map { LegendItem($0.0, $0.1) }
    }

    internal var legendPairs: [(String, String)] {
        if conversation.composing {
            return [("⌘⏎", L("projects2.legend.send")), ("Esc", L("projects2.legend.leave_composer"))]
        }
        if panelOpen, panelFocused, conversation.isOpen {
            return [("j/k", L("projects2.legend.move")), ("⏎", L("projects2.legend.expand")), ("r", L("projects2.legend.reply")),
                    ("x", L("projects2.legend.resolve")), ("C", L("projects2.legend.comment")), ("Esc", L("projects2.legend.panel_close"))]
        }
        if mode == .bodyEdit {
            return [("⌘⏎", L("projects2.legend.save")), ("Esc", L("projects2.legend.cancel"))]
        }
        if panelOpen, panelFocused {
            let kind = panelRowKind
            if kind == "task" {
                return [("j/k", L("projects2.legend.move")), ("x", L("projects2.legend.task_cycle")), ("X", L("projects2.legend.task_cancel")),
                        ("C", L("projects2.legend.comment")), ("Tab", L("projects2.legend.panel_focus")), ("Esc", L("projects2.legend.panel_close"))]
            }
            if kind == "comment" {
                return [("j/k", L("projects2.legend.move")), ("⏎", L("projects2.legend.expand")), ("C", L("projects2.legend.comment")), ("Esc", L("projects2.legend.panel_close"))]
            }
            return [("j/k", L("projects2.legend.move")), ("␣vp", L("projects2.legend.panel_fields")), ("␣vc", L("note.sheet.title")),
                    ("e", L("projects2.legend.edit_here")), ("^w z", L("projects2.legend.zoom")),
                    ("^d/^u", L("projects2.legend.panel_scroll")), ("f", L("projects2.legend.panel_hints")),
                    ("Tab", L("projects2.legend.panel_focus")), ("Esc", L("projects2.legend.panel_close")), ("?", L("projects2.legend.help"))]
        }
        // the view's five most used keys plus `? teclas` (§1)
        let tail = [("?", L("projects2.legend.keys"))]
        switch view {
        case .board:
            return [("h l", L("projects2.legend.column")), ("x", L("projects2.legend.advance")), ("Tab", L("projects2.legend.panel")),
                    ("a", L("projects2.legend.new")), ("/", L("projects2.legend.filter"))] + tail
        case .list:
            return [("j k", L("projects2.legend.move")), ("h l", L("projects2.legend.fold")), ("Tab", L("projects2.legend.panel")),
                    ("a", L("projects2.legend.new")), ("/", L("projects2.legend.filter"))] + tail
        case .tree:
            return [("j k", L("projects2.legend.move")), ("h l", L("projects2.legend.fold")), ("Tab", L("projects2.legend.panel")),
                    ("a", L("projects2.legend.new")), ("/", L("projects2.legend.filter"))] + tail
        case .roadmap:
            return [("h l", L("projects2.legend.time")), ("j k", L("projects2.legend.bar")), ("Tab", L("projects2.legend.panel")),
                    ("+ -", L("projects2.legend.road_zoom")), ("/", L("projects2.legend.filter"))] + tail
        case .cycle:
            if cyc.carry != nil {
                return [("j k", L("projects2.legend.move")), ("⏎", L("projects2.legend.close_cycle")), ("Esc", L("projects2.legend.cancel"))]
            }
            if cyc.picker != nil {
                return [("j k", L("projects2.legend.move")), ("/", L("projects2.legend.filter")), ("⏎", L("projects2.legend.cycle_step")),
                        ("Esc", L("projects2.legend.panel_close"))]
            }
            return [("[c ]c", L("projects2.legend.cycle_step")), ("c", L("projects2.legend.cycles")), ("L H", L("projects2.legend.plan")),
                    ("h l", L("projects2.legend.column")), ("X", L("projects2.legend.close_cycle"))] + tail
        case .reports:
            return [("h l", L("projects2.legend.chart")), ("t", L("projects2.legend.table")), ("[c ]c", L("projects2.legend.cycle_step")),
                    ("1–6", L("projects2.legend.views"))] + tail
        }
    }
}
