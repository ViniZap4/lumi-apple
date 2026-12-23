import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// Issue links (SPEC-PROJECTS §3.4) in the app: an issue note's "Vínculos"
// section under its properties, and the system-browser hand-off both it
// and the floating panel use. A link is opened only on the user's own
// click, `Enter` or hint, always outside the app (no referrer: a native
// open sends none), and never fetched: no preview, no title lookup.

extension AppState {
    /// Open an issue link in the default browser. Only a canonical https
    /// link gets here (`IssueLinks.of` re-validates every item); anything
    /// else is refused, never opened.
    func openIssueLink(_ url: URL, from leaf: PaneLeafID?) {
        guard url.scheme == "https", IssueLinks.canonical(url.absoluteString).reason == nil else {
            showToast(L("links.issue.invalid_item"), tone: .warning)
            return
        }
        siteFollowed(url, from: leaf)
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #endif
    }

    /// `y` on a link: its URL to the clipboard.
    func copyIssueLink(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    /// One `issue.link.add` / `issue.link.remove` from an issue note's
    /// section: the executor on a bound book, the local planner on a local
    /// one; one changeset, "Desfazer" on the toast. The refusal reason, if any.
    func writeIssueLink(_ path: String, call: ProjectVerbCall, in target: ProjectBook?) async -> IssueLinks.Reason? {
        let target = target ?? openProjectBook
        do {
            let backend = AppProjectBackend(app: self, book: target)
            let res = try await backend.runCall(call)
            let outcome = res?["outcome"]?.s.str ?? ""
            if outcome == "unchanged" {
                showToast(L("links.issue.unchanged"), tone: .info)
                return nil
            }
            let text = call.op == "issue.link.remove" ? L("links.issue.removed")
                : outcome == "retitled" ? L("links.issue.retitled") : L("links.issue.added")
            if target.isForeign {
                if let token = backend.undoToken() {
                    showToast(text, tone: .success, action: ShellToast.Action(title: L("projects.toast.undo")) { [weak self] in
                        Task { @MainActor [weak self] in
                            do {
                                try await backend.revert(token)
                                self?.showToast(L("projects.toast.undone"), tone: .info)
                            } catch {
                                self?.showToast(ProjectError.message(error, fallback: L("projects.error.undo")), tone: .warning)
                            }
                            if let id = self?.noteID(path, in: target) { await target.store.refreshFrontmatter(noteID: id) }
                        }
                    })
                } else {
                    showToast(text, tone: .success)
                }
            } else {
                offerProjectUndo(text, token: backend.undoToken()) { [weak self] in
                    if let id = self?.remoteNoteID(path) { Task { await self?.remoteVaultsStore.refreshFrontmatter(noteID: id) } }
                }
            }
            if let id = noteID(path, in: target) { await target.store.refreshFrontmatter(noteID: id) }
            if !target.isForeign { projectIssuesChanged(path) }
            for m in projectPanes.values { await m.changed() }
            return nil
        } catch {
            if let r = IssueLinks.reason(of: error) { return r }
            showToast(ProjectError.message(error, fallback: L("projects.error.save")), tone: .warning)
            return nil
        }
    }
}

/// The keyboard on an issue note's "Vínculos" rows (one pane).
@MainActor
@Observable
final class IssueLinksFocus {
    let leaf: PaneLeafID
    let path: String
    var cursor = 0
    var pendingD = false
    var box: IssueLinkBox?

    init(leaf: PaneLeafID, path: String) {
        self.leaf = leaf
        self.path = path
    }
}

/// An issue note's "Vínculos" section (either project model), under its
/// properties. Mouse: a click opens a link, `+` adds. A click on a row (or
/// the `+`) gives the rows the keyboard: `j`/`k` walk, `Enter` opens, `y` copies, `e` retitles, `d d` removes,
/// `a` adds, `Esc` leaves.
struct IssueNoteLinks: View {
    let leaf: PaneLeafID
    let path: String
    let meta: JV
    /// Inside the reader's flow under the title (no column padding).
    var inFlow = false
    let onChanged: () -> Void

    @Environment(AppState.self) private var appState

    private var items: [IssueLinkItem] { IssueLinks.read(meta[GS(IssueLinks.key)]) }
    private var canWrite: Bool { appState.can("note.edit", inBook: appState.paneBookID(leaf)) }
    private var focus: IssueLinksFocus? {
        guard let f = appState.issueLinksFocus, f.leaf == leaf, f.path == path else { return nil }
        return f
    }

    var body: some View {
        let items = items
        if IssueLinksSection.shows(items: items.count, boxOpen: focus?.box != nil) {
            IssueLinksSection(items: items, cursor: focus.map { min($0.cursor, max(0, items.count - 1)) }, canWrite: canWrite,
                              box: Binding(get: { focus?.box }, set: { take().box = $0 }),
                              hintPrefix: "note.\(leaf.raw)",
                              open: { i in appState.openIssueNoteLink(items, i, from: leaf) },
                              focus: { i in take().cursor = i },
                              add: { take().box = IssueLinkBox() },
                              submit: { submit() },
                              cancel: { focus?.box = nil })
                .propsColumn(inFlow: inFlow, horizontal: 22, top: 4)
        }
    }

    private func take() -> IssueLinksFocus {
        if let f = focus { return f }
        let f = IssueLinksFocus(leaf: leaf, path: path)
        appState.propsFocus = nil
        appState.issueLinksFocus = f
        return f
    }

    private func submit() {
        let f = take()
        guard let box = f.box else { return }
        switch box.call(path: path) {
        case let .failure(r): f.box?.error = r.reason
        case let .success(call):
            let book = appState.projectBook(for: leaf)
            Task { @MainActor in
                if let r = await appState.writeIssueLink(path, call: call, in: book) {
                    f.box?.error = r
                } else {
                    f.box = nil
                    onChanged()
                }
            }
        }
    }
}

extension AppState {
    func openIssueNoteLink(_ items: [IssueLinkItem], _ i: Int, from leaf: PaneLeafID?) {
        guard items.indices.contains(i) else { return }
        guard let l = items[i].link, let url = URL(string: l.url) else {
            showToast(L("links.issue.invalid_item"), tone: .warning)
            return
        }
        openIssueLink(url, from: leaf)
    }

    /// A key on an issue note's "Vínculos" rows; false = not theirs.
    func handleIssueLinksKey(_ k: KeyStroke) -> Bool {
        guard let f = issueLinksFocus else { return false }
        guard f.leaf == focusedLeaf else { issueLinksFocus = nil; return false }
        if f.box != nil || k.command || k.option || k.control { return false }
        guard let fm = issueFrontmatter(f.path, in: projectBook(for: f.leaf)) else { issueLinksFocus = nil; return false }
        let items = IssueLinks.read(fm[GS(IssueLinks.key)])
        let canWrite = can("note.edit", inBook: paneBookID(f.leaf))
        let tok: String
        switch k.special {
        case .enter?: tok = "<CR>"
        case .escape?: tok = "<Esc>"
        case .down?: tok = "j"
        case .up?: tok = "k"
        case nil: guard let c = k.chars else { return false }; tok = c
        default: return false
        }
        let wasD = f.pendingD
        f.pendingD = false
        let cur = min(f.cursor, max(0, items.count - 1))
        switch tok {
        case "j": f.cursor = min(cur + 1, max(0, items.count - 1))
        case "k": f.cursor = max(0, cur - 1)
        case "<CR>": openIssueNoteLink(items, cur, from: f.leaf)
        case "y":
            guard items.indices.contains(cur) else { return true }
            copyIssueLink(items[cur].link?.url ?? items[cur].raw)
            showToast(L("links.issue.copied"), tone: .success)
        case "a":
            guard canWrite else { showToast(L("props.read_only"), tone: .warning); return true }
            f.box = IssueLinkBox()
        case "e":
            guard canWrite else { showToast(L("props.read_only"), tone: .warning); return true }
            guard items.indices.contains(cur), let l = items[cur].link else { return true }
            f.box = IssueLinkBox(url: l.url, title: l.title, retitle: cur, titleFocused: true)
        case "d":
            guard wasD else { f.pendingD = true; return true }
            guard canWrite else { showToast(L("props.read_only"), tone: .warning); return true }
            guard items.indices.contains(cur) else { return true }
            let call = IssueLinks.removeCall(path: f.path, item: items[cur])
            let book = projectBook(for: f.leaf)
            Task { @MainActor in
                if let r = await writeIssueLink(f.path, call: call, in: book) { showToast(r.message, tone: .warning) }
            }
        case "<Esc>", "q": issueLinksFocus = nil
        default: return false
        }
        return true
    }
}
