import Foundation
import LumiKit
import LumiUI

/// Internal link kind icons (SPEC-CORES-TIPOS §8) for the reader and Live
/// Preview: the shared link resolver over the book's note list (one
/// memoised resolve per folder + target per list), then one lookup in the
/// learned kinds. No file read, network request or frontmatter parse.
extension AppState {
    /// The link-kind hook of pane `leaf`'s note; nil when the setting is
    /// off or the pane has no book.
    func linkKinds(from leaf: PaneLeafID?) -> MarkdownLinkKinds? {
        guard preferences.linkKindIcons else { return nil }
        let bookKey = paneBookID(leaf) ?? ""
        let notes = linkNotes(for: leaf)
        guard !notes.isEmpty else { return nil }
        let rev = linkKindIndex(bookKey, notes: notes)
        let fromPath = panePath(leaf) ?? ""
        let tones = preferences.kindTones
        let key = "\(bookKey)\u{1}\(fromPath)\u{1}\(rev)\u{1}\(tones ? 1 : 0)\u{1}\(activeBookID ?? "")"
        let targets = WikiTargetsBox()
        return MarkdownLinkKinds(
            key: key,
            url: { [weak self] url in
                guard let self, let (raw, wiki) = self.linkKindSource(url, leaf: leaf, targets: targets) else { return nil }
                return self.linkKindIcon(raw, wiki: wiki, from: fromPath, bookKey: bookKey, kindTones: tones)
            },
            href: { [weak self] raw, wiki in
                self?.linkKindIcon(raw, wiki: wiki, from: fromPath, bookKey: bookKey, kindTones: tones)
            }
        )
    }

    /// The (memoised) index of book `bookKey`, rebuilt when its note
    /// list changes; returns its revision.
    private func linkKindIndex(_ bookKey: String, notes: [ExplorerNote]) -> Int {
        let paths = notes.map(LinkRouting.notePath)
        if let cur = linkKindIndexes[bookKey], cur.index.paths == paths { return cur.rev }
        var titles: [String: String] = [:]
        for n in notes {
            let t = n.title.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping.lowercased()
            if !t.isEmpty, titles[t] == nil { titles[t] = LinkRouting.notePath(n) }
        }
        linkKindRev += 1
        // Other books' indexes are dropped with their last pane.
        if linkKindIndexes.count > 4 { linkKindIndexes = linkKindIndexes.filter { $0.key.isEmpty } }
        linkKindIndexes[bookKey] = (linkKindRev, LinkKindIndex(paths: paths, titles: titles))
        return linkKindRev
    }

    /// The decision for one link (`raw`: the wikilink's inner text, or
    /// the markdown href).
    func linkKindIcon(_ raw: String, wiki: Bool, from fromPath: String, bookKey: String, kindTones: Bool) -> KindStyle.LinkIcon? {
        guard linkKindIndexes[bookKey] != nil else { return nil }
        let res = linkKindIndexes[bookKey]!.index.resolve(raw, wiki: wiki, from: fromPath)
        let home = bookKey.isEmpty
        let learned = res.flatMap { r in r.isDir || !home ? nil : learnedKind(r.path) }
        return KindStyle.linkIcon(raw: raw, wiki: wiki, from: fromPath, resolution: res,
                                  book: home ? bookSettings.kindBook : KindStyle.Book(),
                                  learned: learned, linkKindIcons: true, kindTones: kindTones)
    }

    /// What the kind index learned of `path` (boards, projects, issues…).
    func learnedKind(_ path: String) -> KindStyle.Learned? {
        if noteKindCache[path] == .kanban { return KindStyle.Learned(icon: LumiIcon.board.rawValue, tone: LumiIcon.board.tone) }
        if let icon = noteIconCache[path] { return KindStyle.Learned(icon: icon.rawValue, tone: noteToneCache[path] ?? icon.tone) }
        return nil
    }

    /// A rendered link as the source wrote it: a wikilink's target (the
    /// reader rewrites `[[x]]` to `[x](x.md)`; told apart by the wiki
    /// targets written in the note) or a book-rooted href.
    private func linkKindSource(_ url: URL, leaf: PaneLeafID?, targets: WikiTargetsBox) -> (String, Bool)? {
        let href: String
        if url.isFileURL {
            let base = isCrossBook(leaf) ? paneSource(leaf)?.localRoot : session?.rootURL
            guard let root = base?.standardizedFileURL.path else { return nil }
            let p = url.standardizedFileURL.path
            guard p.hasPrefix(root + "/") else { return nil }
            href = "/" + String(p.dropFirst(root.count + 1)) + (url.fragment(percentEncoded: true).map { "#" + $0 } ?? "")
        } else {
            guard url.scheme == nil else { return nil }
            href = url.absoluteString
        }
        if targets.list == nil { targets.list = LinkRouting.wikiTargetList(in: paneText(leaf)) }
        if let t = wikiTarget(for: href, targets: targets.list ?? []) { return (t, true) }
        return (href, false)
    }

    /// The kind index learned something: icons redraw in place, once per
    /// run-loop turn however many heads arrived.
    func linkKindsLearned() {
        guard !linkKindsPostPending else { return }
        linkKindsPostPending = true
        Task { @MainActor [weak self] in
            self?.linkKindsPostPending = false
            NotificationCenter.default.post(name: MarkdownLinkKinds.didChange, object: nil)
        }
    }
}

/// The wiki targets of the rendered note, listed once per hook.
private final class WikiTargetsBox {
    var list: [String]?
}
