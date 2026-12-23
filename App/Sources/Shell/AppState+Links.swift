import Foundation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// MARK: - Link routing (SPEC-PARTE2 §3 "Following links")

/// What the hover card shows.
enum HoverTarget: Equatable {
    /// `anchor`: the heading / block the link names (the card shows it).
    case note(ExplorerNote, anchor: String? = nil)
    case missing(String)
    case external(String)

    var key: String {
        switch self {
        case let .note(n, a): return "n:" + n.id + (a.map { "#" + $0 } ?? "")
        case let .missing(p): return "m:" + p
        case let .external(u): return "u:" + u
        }
    }
}

/// A hover the intent may turn into a card.
struct HoverRequest {
    var target: HoverTarget
    /// Link rect in window-content coordinates (top-left origin).
    var rect: CGRect
    var fromLeaf: PaneLeafID?
    var keyboard: Bool
    /// The link's own notice (ambiguous wikilink).
    var notice: String?
    /// The hovered link as written (single-link convert).
    var source: HoverLinkSource?
}

/// Where a hovered wikilink is written: the pane's note and the href as
/// the surface reported it (the convert action finds it in the text).
struct HoverLinkSource: Equatable {
    var path: String
    var target: String
}

struct HoverCardState: Equatable, Identifiable {
    let id = UUID()
    var target: HoverTarget
    /// The link's rect in the shell's coordinate space.
    var anchor: CGRect
    var fromLeaf: PaneLeafID?
    var keyboard: Bool
    var body: String?
    var truncated = false
    var error: String?
    /// A board / canvas target: drawn as a mini board / canvas.
    var structured: StructuredMini?
    /// `[[nota#Título]]` / `#^id`: the source line of the target in
    /// `body` — the card shows the whole note scrolled there, flashed.
    var revealLine: Int?
    var notice: String?
    var source: HoverLinkSource?
}

/// The note a link is written in, when it is not the pane's own (a link
/// inside the hover card is relative to the hovered note).
struct LinkContext {
    var path: String
    var text: String
}

extension AppState {
    /// Notes of the open book, for link resolution.
    var linkNotes: [ExplorerNote] { explorer.tree.allNotes.compactMap(\.note) }

    /// Text of the note a pane shows (wiki-link detection, hover bodies).
    func paneText(_ leaf: PaneLeafID?) -> String {
        guard let leaf, leaf != primaryLeaf, let path = noteLayout.notePath(leaf) else { return openNoteText }
        if let doc = localDocs.peek(paneDocKey(path, leaf: leaf)) { return doc.currentText }
        if case let .remote(vault, store)? = paneSource(leaf), let row = store.notes.first(where: { $0.path == path || $0.id == path }),
           let s = store.pooledSession(vaultID: vault, noteID: row.id), s.hasSynced {
            return s.text
        }
        return ""
    }

    /// The reader rewrites `[[x]]` to `[x](x.md)`; tell those apart by
    /// the wiki targets written in the note.
    func wikiTarget(for href: String, in text: String) -> String? {
        wikiTarget(for: href, targets: LinkRouting.wikiTargetList(in: text))
    }

    /// `wikiTarget(for:in:)` over the note's already-listed wiki targets.
    func wikiTarget(for href: String, targets: [String]) -> String? {
        guard !targets.isEmpty else { return nil }
        let file = String(href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        // The rendered href may arrive encoded once or twice
        // (`Texto%2520e…`); the last decoded form is the written name.
        var h = (LinkRouting.decodedForms(file).last ?? file).lowercased()
        if h.hasPrefix("/") { h.removeFirst() }
        if h.hasSuffix(".md") { h.removeLast(3) }
        let base = NoteTree.baseName(h)
        return targets.first {
            let t = $0.lowercased()
            return t == h || t == base || NoteTree.baseName(t) == base && h.hasSuffix(t)
        }
    }

    // MARK: Ambiguous wikilinks (CONTRACT links §1)

    /// The wikilink target an href stands for in pane `leaf`'s note, nil
    /// when it is not a wikilink (`[[#x]]` same-note links included).
    func wikiTargetOf(_ href: String, from leaf: PaneLeafID?, wiki: Bool? = nil, context: LinkContext? = nil) -> String? {
        let h = href.trimmingCharacters(in: .whitespaces)
        let target: String?
        switch wiki {
        case true?: target = h
        case false?: target = nil
        case nil: target = wikiTarget(for: h, in: context?.text ?? paneText(leaf))
        }
        guard let target, !target.hasPrefix("#"), !LinkRouting.wikiName(target).isEmpty else { return nil }
        return target
    }

    /// "Ambíguo: N notas com este nome…" for a wikilink written in
    /// `fromPath`; nil when the bare name names one note.
    func wikiNotice(_ target: String, from fromPath: String, leaf: PaneLeafID? = nil) -> String? {
        // A cross-book pane: ambiguity within its own book (not cached).
        if isCrossBook(leaf) {
            var index = LinkBookIndex(paths: linkNotes(for: leaf).map(LinkRouting.notePath))
            return index.notice(target, from: fromPath)
        }
        let paths = linkNotes.map(LinkRouting.notePath)
        if linkBookIndex?.paths != paths { linkBookIndex = LinkBookIndex(paths: paths) }
        return linkBookIndex?.notice(target, from: fromPath)
    }

    func linkNoticeText(_ href: String, from leaf: PaneLeafID?, wiki: Bool? = nil, context: LinkContext? = nil) -> String? {
        guard let target = wikiTargetOf(href, from: leaf, wiki: wiki, context: context) else { return nil }
        return wikiNotice(target, from: context?.path ?? panePath(leaf) ?? "", leaf: leaf)
    }

    /// The reader / Live Preview notice hook for pane `leaf`.
    func linkNotice(from leaf: PaneLeafID?) -> MarkdownLinkNotice {
        MarkdownLinkNotice(
            url: { [weak self] url in
                guard let self, let href = self.readerHref(url, leaf: leaf) else { return nil }
                return self.linkNoticeText(href, from: leaf)
            },
            href: { [weak self] href in self?.linkNoticeText(href, from: leaf) }
        )
    }

    /// The hover card's notice and convert source for a link.
    func hoverExtras(_ href: String, from leaf: PaneLeafID?, wiki: Bool? = nil, context: LinkContext? = nil) -> (String?, HoverLinkSource?) {
        guard let target = wikiTargetOf(href, from: leaf, wiki: wiki, context: context),
              let path = context?.path ?? panePath(leaf) else { return (nil, nil) }
        return (wikiNotice(target, from: path, leaf: leaf), HoverLinkSource(path: path, target: target))
    }

    func classifyLink(_ href: String, from leaf: PaneLeafID?, wiki: Bool? = nil, context: LinkContext? = nil) -> LinkTarget {
        let fromPath = context?.path ?? panePath(leaf) ?? ""
        // A cross-book pane resolves its links in its own book (§3.1).
        let scope = paneScope
        let tree = noteLayout
        // `[[#Título]]` / `[[#^id]]`: this note.
        if wiki == true, href.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            let anchor = String(href.trimmingCharacters(in: .whitespaces).dropFirst())
            return .anchor(String(anchor.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""))
        }
        if wiki == true { return scope.classify(href, from: leaf, fromPath: fromPath, in: tree, wiki: true) }
        if wiki == nil, let target = wikiTarget(for: href, in: context?.text ?? paneText(leaf)) {
            let w = scope.classify(target, from: leaf, fromPath: fromPath, in: tree, wiki: true)
            if case .note = w { return w }
        }
        return scope.classify(href, from: leaf, fromPath: fromPath, in: tree)
    }

    /// Follow `href` written in pane `leaf`'s note. External links open in
    /// the browser only here — an explicit action (click, Enter, `gf`).
    @discardableResult
    func openLink(_ href: String, where target: LinkOpenWhere, from leaf: PaneLeafID?, wiki: Bool? = nil,
                  context: LinkContext? = nil) -> Bool {
        // Activating any link closes the hover card first (§4.1 rule 1).
        if hoverCard != nil { closeHoverCard(restoreFocus: false) }
        // A loose file follows a relative link to a sibling .md / .txt as
        // another loose file; the rest is inert (SPEC-NAVEGACAO §7.1).
        if let loose = looseFile {
            if let url = LooseFile.follow(href: href, from: loose.url) {
                openLooseFile(url)
                return true
            }
            if !href.contains("://") {
                showToast(L("nav.file.inert_link"), tone: .info)
                return true
            }
        }
        switch classifyLink(href, from: leaf, wiki: wiki, context: context) {
        case let .note(n):
            let path = n.path.isEmpty ? n.id : n.path
            let anchor = LinkRouting.anchor(of: href, wiki: wiki ?? false)
            // `[[nota#Título]]` / `[x](nota.md#titulo)` to the note already
            // here: just scroll.
            if let anchor, target == .current, path == panePath(leaf), context == nil {
                revealAnchor(anchor, path: path, leaf: leaf)
                return true
            }
            openNoteIn(path, where: target, from: leaf, sameBook: true)
            if let anchor { revealAnchor(anchor, path: path, leaf: target == .current ? leaf : nil) }
        case let .missing(p):
            showToast(L("links.toast.no_note_at", p), tone: .warning)
        case let .external(url):
            openExternal(url, from: leaf)
        case let .anchor(name):
            // `[[#Título]]`, `[[#^id]]`, `#slug`: the note in this pane.
            let sub = name.removingPercentEncoding ?? name
            guard let path = context?.path ?? panePath(leaf), !sub.isEmpty else { return false }
            if context != nil, path != panePath(leaf) {
                openNoteIn(path, where: target, from: leaf, sameBook: true)
                revealAnchor(sub, path: path, leaf: target == .current ? leaf : nil)
                return true
            }
            revealAnchor(sub, path: path, leaf: leaf)
        case .unsafe:
            showToast(L("links.toast.not_followed"), tone: .warning)
        }
        return true
    }

    /// `leaf`: the pane the link is in; its book's account followed it.
    func openExternal(_ href: String, from leaf: PaneLeafID?) {
        guard let safe = LivePreview.safeHref(href), let url = URL(string: safe), !url.isFileURL else {
            showToast(L("links.toast.not_followed"), tone: .warning)
            return
        }
        siteFollowed(url, from: leaf)
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    /// Where the click that is being handled opens (⌘ vsplit, ⇧⌘ hsplit).
    var clickWhere: LinkOpenWhere {
        #if canImport(AppKit)
        guard let e = NSApp.currentEvent, e.type == .leftMouseDown || e.type == .leftMouseUp else { return .current }
        let m = e.modifierFlags
        return LinkOpenWhere.fromClick(command: m.contains(.command), shift: m.contains(.shift)) ?? .current
        #else
        return .current
        #endif
    }

    /// A rendered link as an href relative to the book: file URLs inside
    /// the book become `/path`; anything else keeps its text. nil = not a
    /// note link the app routes (attachments the system opens).
    func readerHref(_ url: URL, leaf: PaneLeafID? = nil) -> String? {
        if url.isFileURL {
            // A cross-book pane's file links are inside its own book.
            let base = isCrossBook(leaf) ? paneSource(leaf)?.localRoot : session?.rootURL
            guard let root = base?.standardizedFileURL.path else { return nil }
            let p = url.standardizedFileURL.path
            // A rooted markdown link (`[x](/a/b.md)`) resolved to the
            // filesystem root: `/` is the book root (CONTRACT links §1).
            let rel = p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : String(p.drop { $0 == "/" })
            let ext = (rel as NSString).pathExtension.lowercased()
            guard ext == "md" || ext == "canvas" || ext.isEmpty else { return nil }
            // Keep `#Título` / `#^id` for heading / block navigation.
            return "/" + rel + (url.fragment(percentEncoded: true).map { "#" + $0 } ?? "")
        }
        return url.absoluteString
    }

    /// A link clicked (or hint-clicked, or followed with Enter) in a
    /// rendered note of pane `leaf`. True = handled (no system fallback).
    func routeReaderURL(_ url: URL, where target: LinkOpenWhere? = nil, from leaf: PaneLeafID?,
                        context: LinkContext? = nil) -> Bool {
        if hoverCard != nil { closeHoverCard(restoreFocus: false) }
        guard let href = readerHref(url, leaf: leaf) else {
            // A note link with no local book root to resolve against (a
            // server book renders without one): resolve it by name inside
            // the book instead of handing a file:// URL to Finder, which
            // answered "The application can't be opened. -50" (LUMI-258).
            if url.isFileURL {
                let ext = url.pathExtension.lowercased()
                guard ext == "md" || ext == "canvas" || ext.isEmpty else { return false }
                let name = url.deletingPathExtension().lastPathComponent
                guard !name.isEmpty else { return false }
                return openLink(name + (url.fragment(percentEncoded: true).map { "#" + $0 } ?? ""),
                                where: target ?? clickWhere, from: leaf, wiki: true, context: context)
            }
            return false
        }
        if url.scheme == nil || url.isFileURL {
            return openLink(href, where: target ?? clickWhere, from: leaf, context: context)
        }
        switch classifyLink(href, from: leaf, context: context) {
        case .external:
            openExternal(href, from: leaf)
            return true
        default:
            return openLink(href, where: target ?? clickWhere, from: leaf, context: context)
        }
    }

    /// A link clicked inside the hover card: resolved from the hovered
    /// note, opened like a reader click (⌘ → beside); the card closes.
    func hoverCardLink(_ url: URL) -> Bool {
        guard let card = hoverCard else { return false }
        var context: LinkContext?
        if let path = card.notePath { context = LinkContext(path: path, text: hoverRawText ?? card.body ?? "") }
        if url.scheme == nil || url.isFileURL, readerHref(url, leaf: card.fromLeaf) == nil { return false }
        let w = clickWhere
        closeHoverCard(restoreFocus: false)
        return routeReaderURL(url, where: w, from: card.fromLeaf, context: context)
    }

    // MARK: Hover corridor

    /// The pointer in shell coordinates (the hover card's space).
    var hoverPointer: CGPoint? {
        #if canImport(AppKit)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let content = window.contentView else { return nil }
        let p = window.mouseLocationOutsideOfEventStream
        return CGPoint(x: p.x - hintRegistry.globalOrigin.x, y: content.bounds.height - p.y - hintRegistry.globalOrigin.y)
        #else
        return nil
        #endif
    }

    /// The shown card's frame (shell coordinates).
    var hoverCardFrame: CGRect? {
        guard let card = hoverCard else { return nil }
        let size = CGSize(width: HoverCardView.size.width, height: card.isNote ? HoverCardView.size.height : 150)
        return HoverPreview.place(anchor: card.anchor, size: size, container: hoverShellSize)
    }

    /// A link surface reports "no link here": start the grace, unless the
    /// pointer is crossing the gap / safe triangle towards the card.
    func hoverLinkLeft() {
        if let card = hoverCard, !card.keyboard, let frame = hoverCardFrame, let p = hoverPointer,
           HoverPreview.inCorridor(p, link: card.anchor, card: frame) {
            return
        }
        hoverIntentStore?.leave()
    }

    /// ⌘-click (split) / ⇧⌘-click (stacked) on a Live Preview link.
    func openLiveLink(_ link: LiveLink, from leaf: PaneLeafID?) {
        switch link {
        case let .external(href):
            openExternal(href, from: leaf)
        case let .note(href):
            let w = clickWhere
            openLink(href, where: w == .current ? .vsplit : w, from: leaf)
        case .inert:
            break
        }
    }

    /// `gf`, `Enter` on a link, `⌃w f` / `⌃w Enter` / `⌃w F`, `:follow`.
    func followLinkInFocusedPane(_ target: LinkOpenWhere) {
        let leaf = focusedLeaf
        // A canvas: its selected file node (gf here, ⌃w f in a split).
        if focusedPane != .preview, !paneView(leaf).isEditing, let sink = structuredKeySinks[leaf],
           let path = panePath(leaf), NoteKind.isCanvasPath(path) {
            if target == .current {
                _ = sink(StructuredKey("g"))
                _ = sink(StructuredKey("f"))
            } else {
                _ = sink(StructuredKey("w", ctrl: true))
                _ = sink(StructuredKey("f"))
            }
            return
        }
        if focusedPane != .preview, let editor = paneEditor(leaf) {
            guard let l = editor.linkUnderCursor else {
                showToast(L("links.toast.no_link_cursor"), tone: .warning)
                return
            }
            openLink(l.href, where: target, from: leaf, wiki: l.wiki)
            return
        }
        if target == .current, MarkdownReading.loadSelectedMedia(in: paneScrollView(leaf)) { return }
        guard let (url, _) = MarkdownReading.selectedLink(in: paneScrollView(leaf)) else {
            showToast(L("links.toast.no_link_here"), tone: .warning)
            return
        }
        if !routeReaderURL(url, where: target, from: leaf) { openExternal(url.absoluteString, from: leaf) }
    }

    // MARK: - Hover card (SPEC-PARTE2 §4)

    var hoverIntent: HoverIntent<HoverRequest> {
        if let h = hoverIntentStore { return h }
        let h = HoverIntent<HoverRequest>(onShow: { [weak self] req in self?.showHoverCard(req) },
                                          onHide: { [weak self] in self?.dismissHoverCard() })
        hoverIntentStore = h
        return h
    }

    func hoverTarget(href: String, from leaf: PaneLeafID?, wiki: Bool? = nil, context: LinkContext? = nil) -> HoverTarget? {
        switch classifyLink(href, from: leaf, wiki: wiki, context: context) {
        case let .note(n): return .note(n, anchor: LinkRouting.anchor(of: href, wiki: wiki ?? false))
        case let .missing(p): return .missing(p)
        case let .external(u): return .external(u)
        case .anchor, .unsafe: return nil
        }
    }

    /// The reader's hover hook for pane `leaf` (`context`: links written
    /// in another note, e.g. an issue's comments in a board's panel).
    func linkHover(from leaf: PaneLeafID?, context: LinkContext? = nil) -> MarkdownLinkHover {
        MarkdownLinkHover { [weak self] url, rect in
            guard let self else { return false }
            guard let url, self.preferences.hoverPreviews, self.hoverCard?.keyboard != true,
                  let href = self.readerHref(url, leaf: leaf), let target = self.hoverTarget(href: href, from: leaf, context: context) else {
                self.hoverLinkLeft()
                return false
            }
            let (notice, source) = self.hoverExtras(href, from: leaf, context: context)
            self.hoverIntent.enter(HoverRequest(target: target, rect: rect, fromLeaf: leaf, keyboard: false,
                                                notice: notice, source: source), key: target.key)
            return true
        }
    }

    /// Live Preview links (the editor).
    func liveLinkHovered(_ link: LiveLink?, rect: CGRect, from leaf: PaneLeafID?) {
        guard preferences.hoverPreviews, hoverCard?.keyboard != true, let link else {
            hoverLinkLeft()
            return
        }
        let target: HoverTarget?
        var extras: (String?, HoverLinkSource?) = (nil, nil)
        switch link {
        case let .note(href):
            target = hoverTarget(href: href, from: leaf)
            extras = hoverExtras(href, from: leaf)
        case let .external(href): target = .external(href)
        case .inert: target = nil
        }
        guard let target else { hoverLinkLeft(); return }
        hoverIntent.enter(HoverRequest(target: target, rect: rect, fromLeaf: leaf, keyboard: false,
                                       notice: extras.0, source: extras.1), key: target.key)
    }

    /// `K`: the card for the link under the cursor / the selected link.
    func hoverFromKeyboard() {
        let leaf = focusedLeaf
        var target: HoverTarget?
        var extras: (String?, HoverLinkSource?) = (nil, nil)
        var rect = CGRect.zero
        if focusedPane != .preview, let editor = paneEditor(leaf) {
            guard let l = editor.linkUnderCursor else {
                showToast(L("links.toast.no_link_cursor"), tone: .warning)
                return
            }
            target = hoverTarget(href: l.href, from: leaf, wiki: l.wiki)
            extras = hoverExtras(l.href, from: leaf, wiki: l.wiki)
            let frame = paneGlobalFrames[leaf] ?? CGRect(origin: hintRegistry.globalOrigin, size: hintRegistry.bounds.size)
            rect = CGRect(x: frame.minX + 48, y: frame.minY + 56, width: 1, height: 1)
        } else if let (url, r) = MarkdownReading.selectedLink(in: paneScrollView(leaf)), let href = readerHref(url, leaf: leaf) {
            target = hoverTarget(href: href, from: leaf)
            extras = hoverExtras(href, from: leaf)
            rect = r
        } else {
            showToast(L("links.toast.no_link_here"), tone: .warning)
            return
        }
        guard let target else { return }
        hoverReturnSlot = currentSlot
        resignTextResponder()
        hoverIntent.showNow(HoverRequest(target: target, rect: rect, fromLeaf: leaf, keyboard: true,
                                         notice: extras.0, source: extras.1), key: target.key)
    }

    /// The card's reader attached its scroll view: a heading / block
    /// card scrolls to its target and flashes it (once; the layout may
    /// need a few frames).
    func hoverCardScrollView(_ scroll: MarkdownPlatformScrollView) {
        hoverCoordinator.attach(scrollView: scroll)
        guard let card = hoverCard, let line = card.revealLine, hoverRevealed != card.id else { return }
        hoverRevealed = card.id
        let id = card.id
        Task { @MainActor [weak self, weak scroll] in
            for _ in 0..<30 {
                guard let self, let scroll, self.hoverCard?.id == id else { return }
                if MarkdownReading.revealSourceLine(line, in: scroll) { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private func showHoverCard(_ req: HoverRequest) {
        hoverScrollAccum = 0
        let anchor = req.rect.offsetBy(dx: -hintRegistry.globalOrigin.x, dy: -hintRegistry.globalOrigin.y)
        var card = HoverCardState(target: req.target, anchor: anchor, fromLeaf: req.fromLeaf, keyboard: req.keyboard)
        card.notice = req.notice
        card.source = req.source
        withMotion(.fast) { hoverCard = card }
        hoverPendingCtrlW = false
        if case let .note(n, anchor) = req.target { loadHoverBody(card.id, note: n, anchor: anchor, leaf: req.fromLeaf) }
    }

    private func dismissHoverCard() {
        withMotion(.fast) { hoverCard = nil }
        hoverPendingCtrlW = false
    }

    /// Close the card; a keyboard card hands the keys back.
    func closeHoverCard(restoreFocus: Bool = true) {
        let wasKeyboard = hoverCard?.keyboard == true
        hoverIntentStore?.close()
        hoverPendingCtrlW = false
        hoverScrollAccum = 0
        if hoverCard != nil { hoverCard = nil }
        if wasKeyboard, restoreFocus { focusSlot(hoverReturnSlot) }
    }

    func hoverOpen(_ target: LinkOpenWhere) {
        guard let card = hoverCard else { return }
        closeHoverCard(restoreFocus: true)
        switch card.target {
        case let .note(n, anchor):
            let path = n.path.isEmpty ? n.id : n.path
            openNoteIn(path, where: target, from: card.fromLeaf, sameBook: true)
            if let anchor { revealAnchor(anchor, path: path, leaf: nil) }
        case let .external(u): openExternal(u, from: card.fromLeaf)
        case let .missing(p): showToast(L("links.toast.no_note_at", p), tone: .warning)
        }
    }

    /// `leaf`: the pane the link is in — a cross-book pane's links point
    /// into its own book (SPEC-PARTE2 §3.1).
    private func loadHoverBody(_ id: UUID, note: ExplorerNote, anchor: String? = nil, leaf: PaneLeafID? = nil) {
        hoverAnchor = anchor
        let path = note.path.isEmpty ? note.id : note.path
        let crossBook = isCrossBook(leaf)
        // Unsaved text of an open note wins.
        if let doc = localDocs.peek(paneDocKey(path, leaf: leaf)) {
            applyHoverBody(id, doc.currentText, error: nil, path: path)
            return
        }
        if !crossBook, openNotePath == path, !openNoteText.isEmpty {
            applyHoverBody(id, openNoteText, error: nil, path: path)
            return
        }
        switch paneSource(leaf) {
        case let .local(root)?:
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else {
                applyHoverBody(id, nil, error: L("links.hover.cant_read"), path: path)
                return
            }
            Task { @MainActor [weak self] in
                let raw: String? = await Task.detached(priority: .userInitiated) {
                    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? h.close() }
                    return (try? h.read(upToCount: 256 * 1024)).map { String(decoding: $0, as: UTF8.self) }
                }.value
                self?.applyHoverBody(id, raw, error: raw == nil ? L("links.hover.cant_read") : nil, path: path)
            }
        case let .remote(vault, store)?:
            if let s = store.pooledSession(vaultID: vault, noteID: note.id), s.hasSynced {
                applyHoverBody(id, s.text, error: nil, path: path)
                return
            }
            Task { @MainActor [weak self] in
                do {
                    let body = try await store.noteBody(noteID: note.id)
                    self?.applyHoverBody(id, body, error: nil, path: path)
                } catch {
                    self?.applyHoverBody(id, nil, error: self?.describe(error) ?? L("links.hover.cant_load"), path: path)
                }
            }
        case nil:
            break
        }
    }

    private func applyHoverBody(_ id: UUID, _ raw: String?, error: String?, path: String) {
        guard hoverCard?.id == id else { return }
        hoverRawText = raw
        // `[[nota#Título]]` / `[[nota#^id]]`: the whole note, scrolled to
        // the heading / block with a soft flash (DESIGN 1202), not only
        // the section.
        if let anchor = hoverAnchor, let raw, StructuredMini.make(path: path, text: raw) == nil {
            let a = HoverPreview.anchored(raw, subpath: anchor)
            hoverCard?.structured = nil
            hoverCard?.body = a.text
            hoverCard?.truncated = a.truncated
            hoverCard?.revealLine = a.line
            noteKindLearned(path, text: raw)
            return
        }
        if let raw {
            hoverCard?.structured = StructuredMini.make(path: path, text: raw)
            noteKindLearned(path, text: raw)
            let ex = HoverPreview.excerpt(raw)
            hoverCard?.body = ex.text
            hoverCard?.truncated = ex.truncated
        } else {
            hoverCard?.error = error
        }
    }

    /// Keys while a card shows (SPEC-PARTE2 §4.1 rule 4): the card's own
    /// keys (j/k d/u scroll, Enter/o opens, `⌃w f`/`v` split, `⌃w F`/`s`
    /// stacked, Esc/q/K close) stay with it; any other key closes the card
    /// and then runs normally (returns false).
    func handleHoverKey(_ k: KeyStroke) -> Bool {
        guard hoverCard != nil else { return false }
        if k.command {
            closeHoverCard(restoreFocus: false)
            return false
        }
        if hoverPendingCtrlW {
            hoverPendingCtrlW = false
            let c = k.control ? k.chars?.lowercased() : k.chars
            switch (c, k.special) {
            case ("f", _), ("v", _), (_, .enter?): hoverOpen(.vsplit)
            case ("F", _), ("s", _): hoverOpen(.hsplit)
            default: break
            }
            return true
        }
        if k.control, k.chars?.lowercased() == "w" { hoverPendingCtrlW = true; return true }
        let c = hoverCoordinator
        switch (k.chars, k.special) {
        case ("j", _), (_, .down?): c.glide(by: 44)
        case ("k", _), (_, .up?): c.glide(by: -44)
        case ("d", _): c.scrollHalfPage(direction: 1)
        case ("u", _): c.scrollHalfPage(direction: -1)
        case (_, .enter?), ("o", _): hoverOpen(.current)
        case ("q", _), (_, .escape?), ("K", _): closeHoverCard()
        default:
            closeHoverCard(restoreFocus: false)
            return false
        }
        return true
    }

    // MARK: Close at once (SPEC-PARTE2 §4.1)

    /// A key while an editable text view has the keyboard: `Esc` closes
    /// only the card (consumed); typing closes it and then types.
    func hoverEditorKey(isEscape: Bool) -> Bool {
        guard hoverCard != nil else { return false }
        closeHoverCard(restoreFocus: false)
        return isEscape
    }

    /// A mouse-down anywhere outside the card closes it (rule 1 and 6);
    /// the click then does what it would. `point` is in shell space.
    func hoverMouseDown(at point: CGPoint) {
        guard hoverCard != nil else { return }
        if let frame = hoverCardFrame, frame.contains(point) { return }
        closeHoverCard(restoreFocus: false)
    }

    /// A wheel / trackpad scroll outside the card (rule 3): more than the
    /// threshold since the card showed closes it.
    func hoverScrolled(_ dy: CGFloat, at point: CGPoint) {
        guard hoverCard != nil else { hoverScrollAccum = 0; return }
        if let frame = hoverCardFrame, frame.contains(point) { return }
        hoverScrollAccum += abs(dy)
        if hoverScrollAccum > HoverIntent<HoverRequest>.scrollThreshold { closeHoverCard(restoreFocus: false) }
    }

    /// Navigation, focus and layers (rules 2 and 9): any change of this
    /// value closes the card.
    var hoverCloseSignature: Int {
        var h = Hasher()
        h.combine(noteLayout)
        h.combine(focusedLeaf)
        h.combine(primaryLeaf)
        h.combine(noteViewMode)
        h.combine(openBook?.id)
        h.combine(inicio.shown)
        h.combine(showPalette)
        h.combine(showFloatingExplorer)
        h.combine(hintSession != nil)
        h.combine(showHelp)
        h.combine(projectSheet != nil)
        h.combine(bookSwitcher != nil)
        h.combine(selectedEntry?.relativePath)
        h.combine(selectedRemoteNoteID)
        return h.finalize()
    }
}
