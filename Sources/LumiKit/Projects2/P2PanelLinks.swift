import Foundation

/// The paste box of an issue's "Vínculos" section (SPEC-PROJECTS §3.4):
/// the URL, then `Tab` for an optional title; `Enter` runs
/// `issue.link.add`. Retitling (`e`) keeps the URL and edits the title.
public struct IssueLinkBox: Equatable, Sendable {
    public var url: String
    public var title: String
    /// The item being retitled (its URL is fixed), nil = a new link.
    public var retitle: Int?
    /// The title field has the keyboard.
    public var titleFocused: Bool
    /// Why the last attempt was refused (one line under the box).
    public var error: IssueLinks.Reason?

    public init(url: String = "", title: String = "", retitle: Int? = nil, titleFocused: Bool = false, error: IssueLinks.Reason? = nil) {
        self.url = url
        self.title = title
        self.retitle = retitle
        self.titleFocused = titleFocused
        self.error = error
    }

    /// The `issue.link.add` call for the box, or why it is refused. Checked
    /// here first so a refusal never costs a round trip; the planner (or
    /// the executor) checks again.
    public func call(path: String) -> Result<ProjectVerbCall, IssueLinkRefusal> {
        let (u, reason) = IssueLinks.canonical(url)
        if let reason { return .failure(IssueLinkRefusal(reason: reason)) }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, let r = IssueLinks.titleReason(t) { return .failure(IssueLinkRefusal(reason: r)) }
        // a retitle sends the title even when empty ("" clears it)
        return .success(IssueLinks.addCall(path: path, url: u, title: retitle != nil ? t : (t.isEmpty ? nil : t)))
    }
}

public struct IssueLinkRefusal: Error, Equatable, Sendable {
    public var reason: IssueLinks.Reason
}

// The "Vínculos" section of the floating issue panel (SPEC-PROJECTS §3.4):
// one row per stored item after the properties; `Enter` opens a link in
// the system browser (never fetched, never inside the app), `y` copies
// it, `e` edits its title, `d d` removes it, `a` pastes a new one. Writes
// are one op each (`issue.link.add` / `issue.link.remove`) through the
// backend: the executor on a bound book, the local planner on a local
// one; one changeset, one "Desfazer".
extension P2ViewModel {
    /// Every stored item of the panel issue (links and inert text).
    public var panelLinkItems: [IssueLinkItem] {
        guard panelPath != nil else { return [] }
        return IssueLinks.read(panelMeta?[GS(IssueLinks.key)])
    }

    /// The section's rows: one per item; with none, the empty row while
    /// the grid is open (or a box is) for someone who can write.
    var panelLinkRows: [P2PanelRow] {
        let n = panelLinkItems.count
        if n > 0 { return (0..<n).map { .link($0) } }
        return canWrite && (panelPropsOpen || linkBox != nil) && panelPath != nil ? [.links] : []
    }

    /// The item under the panel's cursor.
    public var panelLinkUnderCursor: (index: Int, item: IssueLinkItem)? {
        guard case let .link(i)? = panelCurrentRow else { return nil }
        let items = panelLinkItems
        return items.indices.contains(i) ? (i, items[i]) : nil
    }

    /// `Enter` / a click: the canonical URL opens in the system browser.
    /// An item that breaks the rules is inert and never opens.
    public func openPanelLink(_ index: Int? = nil) {
        let items = panelLinkItems
        guard let i = index ?? panelLinkUnderCursor?.index, items.indices.contains(i) else { return }
        guard let l = items[i].link, let url = URL(string: l.url), url.scheme == "https" else {
            onFlash?(L("links.issue.invalid_item"), true, nil)
            return
        }
        onOpenExternal?(url)
    }

    /// `y`: the item's URL to the clipboard (the text as written for an invalid one).
    public func copyPanelLink() {
        guard let (_, it) = panelLinkUnderCursor else { return }
        onCopyText?(it.link?.url ?? it.raw)
        onFlash?(L("links.issue.copied"), false, nil)
    }

    /// `a` (or the "+" button): the paste box.
    public func beginLinkAdd() {
        guard panelPath != nil else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        linkBox = IssueLinkBox()
        if let i = panelRows.firstIndex(where: { $0.kind == "link" }), panelFocused { panelField = i }
    }

    /// The palette's "Issue: vincular link externo" (`link.item.add`,
    /// SPEC-KEYMAP §4.1): the issue open in the panel, else the one under
    /// the cursor (its panel opens first), gets the paste box. False when
    /// there is no issue here: the shell refuses with a notice.
    @discardableResult
    public func paletteLinkAdd() -> Bool {
        if !panelOpen {
            guard selectedRow != nil else { return false }
            openPanel()
        }
        guard panelPath != nil else { return false }
        beginLinkAdd()
        return true
    }

    /// `e`: edit the title of the link under the cursor.
    public func beginLinkRetitle() {
        guard let (i, it) = panelLinkUnderCursor else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        guard let l = it.link else { onFlash?(L("links.issue.invalid_item"), true, nil); return }
        linkBox = IssueLinkBox(url: l.url, title: l.title, retitle: i, titleFocused: true)
    }

    /// `Esc` in the box: nothing is written.
    public func cancelLinkBox() { linkBox = nil }

    /// `Enter` in the box: one `issue.link.add`; a refusal stays in the
    /// box as one line.
    public func submitLinkBox() {
        guard let box = linkBox, let path = panelPath else { return }
        switch box.call(path: path) {
        case let .failure(r):
            linkBox?.error = r.reason
        case let .success(call):
            runLinkCall(call, path: path, closeBox: true)
        }
    }

    /// `d d`: remove the item under the cursor (by its URL as written, so a
    /// hand-written invalid one can go too), with "Desfazer".
    public func removePanelLink() {
        guard let (_, it) = panelLinkUnderCursor, let path = panelPath else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        runLinkCall(IssueLinks.removeCall(path: path, item: it), path: path, closeBox: false)
    }

    func runLinkCall(_ call: ProjectVerbCall, path: String, closeBox: Bool) {
        let backend = backend
        Task { @MainActor [weak self] in
            do {
                let res = try await backend.runCall(call)
                let token = backend.undoToken()
                guard let self else { return }
                if closeBox { self.linkBox = nil }
                let outcome = res?["outcome"]?.s.str ?? ""
                if outcome == "unchanged" {
                    self.onFlash?(L("links.issue.unchanged"), false, nil)
                    return
                }
                await self.reload()
                if self.panelPath == path { await self.loadPanelText(path) }
                let n = self.panelLinkItems.count
                if case let .link(i)? = self.panelCurrentRow, i >= n, n > 0, let r = self.panelRows.firstIndex(of: .link(n - 1)) {
                    self.panelField = r
                }
                self.onWrote?()
                let text = call.op == "issue.link.remove" ? L("links.issue.removed")
                    : outcome == "retitled" ? L("links.issue.retitled") : L("links.issue.added")
                self.onFlash?(text, false, token)
            } catch {
                guard let self else { return }
                if let r = IssueLinks.reason(of: error) {
                    if closeBox, self.linkBox != nil { self.linkBox?.error = r } else { self.onFlash?(r.message, true, nil) }
                } else {
                    self.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
                }
            }
        }
    }
}
