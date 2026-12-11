import Foundation
import SwiftUI
import LumiKit
import LumiUI

// Dragging internal links (SPEC-NAVEGACAO §5.6): the reader drags a note
// link with the explorer's payload, so a pane's edge zones split and its
// centre opens it (PaneDropDelegate); outside every window it opens in a
// new window. No new keys: `⌃w f` / `⌃w F` / `⌃w T` stay the keyboard path.

extension AppState {
    /// The reader's drag hook for pane `leaf`.
    func linkDrag(from leaf: PaneLeafID?) -> MarkdownLinkDrag {
        MarkdownLinkDrag(path: { [weak self] url in
            self?.draggedNotePath(url, from: leaf)
        }, detached: { [weak self] path in
            guard let self else { return }
            guard let book = self.paneBookID(leaf) ?? self.openBook?.id else { return }
            AppWindows.shared.openWindow(.note(book: book, path: path))
        })
    }

    /// The note a reader link points to (nil: external, missing, anchor).
    func draggedNotePath(_ url: URL, from leaf: PaneLeafID?) -> String? {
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
        if case let .note(n) = classifyLink(href, from: leaf, wiki: readerHref(url, leaf: leaf) == nil ? true : nil) {
            return n.path.isEmpty ? n.id : n.path
        }
        return nil
    }
}
