import Foundation
import SwiftUI
import LumiKit
import LumiUI

// Dragging internal links (SPEC-NAVEGACAO §5.6): the reader drags a note
// link with the explorer's payload, so a pane's edge zones split and its
// centre opens it (PaneDropDelegate); outside every window it opens in a
// new window. No new keys: `⌃w f` / `⌃w F` / `⌃w T` stay the keyboard path.

extension AppState {
    /// The reader's drag hook for pane `leaf` (`context`: links written in
    /// another note than the pane's, e.g. an issue inside a board's panel).
    func linkDrag(from leaf: PaneLeafID?, context: LinkContext? = nil) -> MarkdownLinkDrag {
        MarkdownLinkDrag(path: { [weak self] url in
            self?.draggedNotePath(url, from: leaf, context: context)
        }, href: { [weak self] href in
            self?.draggedNotePath(href: href, from: leaf, context: context)
        }, detached: { [weak self] path in
            guard let self else { return }
            guard let book = self.paneBookID(leaf) ?? self.openBook?.id else { return }
            AppWindows.shared.openWindow(.note(book: book, path: path))
        })
    }

    /// The note a reader link points to (nil: external, missing, anchor).
    func draggedNotePath(_ url: URL, from leaf: PaneLeafID?, context: LinkContext? = nil) -> String? {
        let href: String
        if let h = readerHref(url, leaf: leaf) {
            href = h
        } else if url.isFileURL {
            // A server book renders without a root: by name (LUMI-258).
            let name = url.deletingPathExtension().lastPathComponent
            guard !name.isEmpty else { return nil }
            href = name
        } else {
            return nil
        }
        if case let .note(n) = classifyLink(href, from: leaf, wiki: readerHref(url, leaf: leaf) == nil ? true : nil, context: context) {
            return n.path.isEmpty ? n.id : n.path
        }
        return nil
    }

    /// The note a Live editor link's href points to (nil: not a note).
    func draggedNotePath(href: String, from leaf: PaneLeafID?, context: LinkContext? = nil) -> String? {
        if case let .note(n) = classifyLink(href, from: leaf, context: context) {
            return n.path.isEmpty ? n.id : n.path
        }
        return nil
    }

    /// Hover, click and drag for links written in another note than the
    /// pane's (SPEC-QUADRO-VIVO §11: an issue's body and comments in a
    /// board's / project's panel resolve from the issue note).
    func linkScope(from leaf: PaneLeafID?) -> MarkdownLinkScope {
        MarkdownLinkScope(hover: { [weak self] path, text in
            guard let self else { return MarkdownLinkHover { _, _ in false } }
            return self.linkHover(from: leaf, context: LinkContext(path: path, text: text))
        }, open: { [weak self] path, text, url in
            self?.routeReaderURL(url, from: leaf, context: LinkContext(path: path, text: text)) ?? false
        }, drag: { [weak self] path, text in
            guard let self else { return MarkdownLinkDrag(path: { _ in nil }, detached: { _ in }) }
            return self.linkDrag(from: leaf, context: LinkContext(path: path, text: text))
        })
    }
}
