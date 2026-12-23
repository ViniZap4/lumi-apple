import SwiftUI
import LumiKit

/// The panel body (SPEC-QUADRO-VIVO §11 "Reading first", PANELREAD) for
/// the issue panel and the card panel's description: the note rendered as
/// Reading by the app's reader (the note reader's path, at panel scale:
/// no caret, no raw markdown; a click follows a link or cycles a task,
/// a double-click enters the editor there) until the panel enters the
/// editor. `editor` is the host's: it mounts the live editor only while
/// `editing` (a note's host keeps its document bound meanwhile, so its
/// text keeps feeding Reading).
struct PanelReadingBody<Editor: View>: View {
    let editing: Bool
    /// What Reading parses (the editor's text, a title `# H1` left out).
    let text: String
    let scale: Double
    let emptyText: String
    let onLink: (URL) -> Bool
    let onToggleTask: ((DrawnTask) -> Void)?
    let onDoubleClick: @MainActor (PanelClickSpot) -> Void
    /// A double-click on the empty body: the editor at its start.
    let onEnter: () -> Void
    /// A single click on the body: the panel cursor to the body row.
    var onClick: (@MainActor () -> Void)? = nil
    /// Reading's scroll view, once mounted: hint mode reads the body's
    /// links and checkboxes from it (SPEC-NAVEGACAO §3.2, §3.3).
    var onScrollView: (@MainActor (MarkdownPlatformScrollView) -> Void)? = nil
    @ViewBuilder let editor: () -> Editor
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack(alignment: .topLeading) {
            editor()
            if !editing { reading }
        }
    }

    @ViewBuilder
    private var reading: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(emptyText)
                .font(.system(size: LumiType.sm)).foregroundStyle(theme.ramp.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: onEnter)
                .onTapGesture { onClick?() }
        } else {
            MarkdownReader(title: "", text: text, scale: scale, readingWidth: 4000,
                           onInAppLink: onLink, onToggleTask: onToggleTask, showsHeader: false)
                .environment(\.markdownDoubleClick, MarkdownDoubleClick(handle: onDoubleClick, click: onClick))
                .environment(\.markdownReaderCompactInsets, true)
                // the panel's headings stay close to the body, no H2 rule
                .environment(\.markdownHeadingsCompact, true)
                .environment(\.markdownScrollViewSink, onScrollView.map { MarkdownScrollViewSink(attach: $0) })
        }
    }
}
