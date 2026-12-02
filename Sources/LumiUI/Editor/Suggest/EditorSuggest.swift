import SwiftUI
import LumiKit

public extension EnvironmentValues {
    /// Editor suggestions in Source (app preference `suggestInSource`).
    @Entry var lumiSuggestInSource: Bool = true
    /// Editor suggestions in Live Preview (app preference `suggestInLive`).
    @Entry var lumiSuggestInLive: Bool = true
    /// The open book's suggestion index; nil → only the book-independent
    /// providers (callouts, fences, frontmatter keys, this note's tags).
    @Entry var lumiSuggestStore: SuggestIndexStore? = nil
    /// Which v2 providers may open: words, `/` snippets, closers (app
    /// preferences `suggest_words` / `suggest_snippets` / `suggest_closers`).
    @Entry var lumiSuggestOptions: SuggestOptions = .all
}

extension SuggestItem.Kind {
    /// SF Symbol for the row glyph.
    var symbol: String {
        switch self {
        case .note: return "doc.text"
        case .heading: return "number"
        case .block: return "text.append"
        case .media: return "photo"
        case .tag: return "tag"
        case .callout: return "quote.bubble"
        case .lang: return "chevron.left.forwardslash.chevron.right"
        case .key: return "key"
        case .snippet: return "slash.circle"
        case .word: return "textformat.abc"
        case .closer: return "arrow.right.to.line"
        }
    }
}

/// The popup: at most 8 rows visible (a window that follows the
/// selection), each a kind glyph, the label and a dim detail; an
/// optional section header. Theme tokens only; no animation (it sits
/// on the typing path).
struct SuggestPopupView: View {
    let items: [SuggestItem]
    let selected: Int
    var section: String?
    let theme: ThemeTokens
    var fontSize: CGFloat = 12
    var onPick: ((Int) -> Void)?

    static let width: CGFloat = 340
    static let rowHeight: CGFloat = 24
    static let headerHeight: CGFloat = 20
    static let maxRows = 8

    /// First visible row so `selected` stays in the window.
    static func windowStart(selected: Int, count: Int) -> Int {
        guard count > maxRows else { return 0 }
        return min(max(0, selected - maxRows + 1), count - maxRows)
    }

    var body: some View {
        let first = Self.windowStart(selected: selected, count: items.count)
        let visible = Array(items.enumerated()).dropFirst(first).prefix(Self.maxRows)
        VStack(alignment: .leading, spacing: 0) {
            if let section {
                Text(section)
                    .font(.system(size: fontSize - 2, weight: .medium))
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: Self.headerHeight)
            }
            ForEach(Array(visible), id: \.offset) { i, item in
                HStack(spacing: 8) {
                    Image(systemName: item.kind.symbol)
                        .font(.system(size: fontSize - 1, weight: .medium))
                        .foregroundStyle(i == selected ? theme.primary : theme.textDim)
                        .frame(width: 16)
                    Text(item.label)
                        .font(.system(size: fontSize))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    if let detail = item.detail {
                        Text(detail)
                            .font(.system(size: fontSize - 1, design: .monospaced))
                            .foregroundStyle(theme.textDim)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: Self.rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(i == selected ? theme.selectedBackground : Color.clear)
                )
                .contentShape(Rectangle())
                .onTapGesture { onPick?(i) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(i == selected ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(theme.border, lineWidth: 0.5))
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    static func height(rows: Int, section: Bool) -> CGFloat {
        CGFloat(min(rows, maxRows)) * rowHeight + 8 + (section ? headerHeight : 0)
    }
}

/// Which setting gates suggestions: "Sugestões no Live" in Live
/// Preview, "Sugestões no Source" otherwise.
public enum SuggestGate {
    public static func enabled(_ presentation: EditorPresentation, inSource: Bool, inLive: Bool) -> Bool {
        presentation.isLive ? inLive : inSource
    }
}

/// Keys the popup understands while it is open.
enum SuggestKey: Equatable {
    /// `accept` is Tab / Ctrl-y (every item); `enter` accepts only hard
    /// items — on soft ones (words, closers) Enter makes the new line.
    case next, previous, accept, enter, dismiss
}

#if canImport(AppKit)
import AppKit

extension SuggestKey {
    /// ↑/↓, Ctrl-n/Ctrl-p, Tab/Ctrl-y/Enter, Esc (also Ctrl-[ and Ctrl-c).
    /// Anything else is not the popup's.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags.contains(.control), flags.subtracting(.control).isEmpty {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "n": self = .next
            case "p": self = .previous
            case "y": self = .accept
            case "[", "c": self = .dismiss
            default: return nil
            }
            return
        }
        guard flags.isEmpty else { return nil }
        switch event.keyCode {
        case 125: self = .next
        case 126: self = .previous
        case 48: self = .accept
        case 36, 76: self = .enter
        case 53: self = .dismiss
        default: return nil
        }
    }
}

/// Editor suggestions for the macOS text view (SPEC-PARTE2 "Sugestões
/// no editor"): detection after typing, the popup at the caret, keys
/// while it is open, and accept as one minimal ranged edit through
/// `VimController`. Only while typing (vim insert mode, or plain
/// editing); never in read-only sessions; never steals normal-mode keys.
@MainActor
final class EditorSuggest {
    private weak var textView: VimAppKitTextView?
    var enabled = false {
        didSet { if !enabled { close() } }
    }
    var store: SuggestIndexStore?
    var theme: ThemeTokens = .tokyoNight
    /// v2 provider families (settings sub-toggles).
    var options: SuggestOptions = .all {
        didSet { if options.words != oldValue.words { wordsStale = true } }
    }

    private(set) var result: SuggestResult?
    var items: [SuggestItem] { result?.items ?? [] }
    private(set) var selected = 0
    private var host: NSHostingView<SuggestPopupView>?
    private var scheduled = false
    private var scheduledMayOpen = false
    private var scheduledExplicit = false
    /// Index with this note's live facts, cached per session.
    private var sessionView: SuggestIndexView?
    private var sessionVersion = -1
    private var sessionLine = -1
    private var sessionExplicit = false
    /// The session view carries this note's own facts (full rescan).
    private var sessionFull = false
    private var lastPrepare = Date.distantPast
    static let wordsPrepareInterval: TimeInterval = 10
    /// Esc on a soft popup: it stays closed while the result starts here.
    private var suppressedFrom: Int?
    /// Open-note words, rescanned in the background after edits settle.
    private(set) var openWords: WordTable = .empty
    private var wordsStale = true
    private var wordsWork: DispatchWorkItem?
    private var wordsTask: Task<Void, Never>?
    /// Fence state above the caret line, kept until an edit lands above it.
    private var fenceCache: (line: Int, value: (UInt16, Int)?)?
    private weak var observedStorage: NSTextStorage?
    nonisolated(unsafe) private var editObserver: NSObjectProtocol?

    init(textView: VimAppKitTextView) {
        self.textView = textView
    }

    deinit {
        if let editObserver { NotificationCenter.default.removeObserver(editObserver) }
    }

    /// Track edits (local and remote) to invalidate the fence cache and
    /// schedule the open-note word scan.
    private func observeEdits() {
        guard let ts = textView?.textStorage, observedStorage !== ts else { return }
        if let editObserver { NotificationCenter.default.removeObserver(editObserver) }
        observedStorage = ts
        fenceCache = nil
        wordsStale = true
        editObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: ts, queue: nil
        ) { [weak self] note in
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let loc = storage.editedRange.location
            MainActor.assumeIsolated { self?.textEdited(at: loc) }
        }
    }

    private func textEdited(at location: Int) {
        if let fc = fenceCache, location < fc.line { fenceCache = nil }
        wordsStale = true
        scheduleWordsScan()
    }

    /// Debounced, off the main thread: the open note's words (caret
    /// line left out, so a half-typed word never suggests itself).
    private func scheduleWordsScan(delay: TimeInterval = 0.6) {
        guard enabled, options.words, wordsStale else { return }
        wordsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.startWordsScan() }
        }
        wordsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startWordsScan() {
        guard let tv = textView, wordsStale else { return }
        wordsStale = false
        let text = tv.string
        let caret = tv.selectedRange().location
        wordsTask?.cancel()
        wordsTask = Task.detached(priority: .utility) { [weak self] in
            let line = EditorSuggest.lineNumber(of: caret, in: text as NSString)
            let table = WordTable(notes: [SuggestWordScan.words(text, skipLine: line)])
            guard !Task.isCancelled else { return }
            await self?.setOpenWords(table)
        }
    }

    private func setOpenWords(_ table: WordTable) {
        openWords = table
        sessionView?.openWords = table
    }

    /// Scan the open note's words now (tests).
    func scanWordsNow() {
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        wordsStale = false
        setOpenWords(WordTable(notes: [SuggestWordScan.words(tv.string, skipLine: Self.lineNumber(of: tv.selectedRange().location, in: ns))]))
    }

    var isOpen: Bool { host?.isHidden == false && result != nil }
    /// The popup view (tests, offscreen renders).
    var popupView: NSView? { host }

    func configure(enabled: Bool, store: SuggestIndexStore?, theme: ThemeTokens, options: SuggestOptions = .all) {
        self.store = store
        if self.options != options { self.options = options }
        if self.theme != theme {
            self.theme = theme
            if isOpen { render() }
        }
        self.enabled = enabled
    }

    // MARK: Triggers

    /// After a key: `mayOpen` when the key changed the text.
    func scheduleRefresh(mayOpen: Bool, explicit: Bool = false) {
        guard enabled || explicit || isOpen, mayOpen || explicit || isOpen else { return }
        scheduledMayOpen = scheduledMayOpen || mayOpen
        scheduledExplicit = scheduledExplicit || explicit
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            let open = self.scheduledMayOpen, explicit = self.scheduledExplicit
            self.scheduledMayOpen = false
            self.scheduledExplicit = false
            self.refresh(mayOpen: open, explicit: explicit)
        }
    }

    /// Typing context: vim insert mode, or plain (non-vim) editing.
    private var isTyping: Bool {
        guard let tv = textView, let c = tv.controller, c.isEditable, !tv.hasMarkedText() else { return false }
        return c.vimEnabled ? c.state.mode == .insert : true
    }

    /// `explicit` (Ctrl-Space) opens even with the setting off and lists
    /// empty queries.
    func refresh(mayOpen: Bool, explicit requested: Bool = false) {
        // An explicitly opened popup stays explicit while it is open.
        let explicit = requested || (isOpen && sessionExplicit)
        guard enabled || explicit || isOpen, isTyping, let tv = textView else { close(); return }
        let sel = tv.selectedRange()
        let text = tv.string as NSString
        observeEdits()
        if wordsStale, wordsWork == nil || wordsWork?.isCancelled == true { scheduleWordsScan(delay: 0) }
        let fenceAt: (Int) -> (UInt16, Int)? = { [weak self] lineStart in
            if let fc = self?.fenceCache, fc.line == lineStart { return fc.value }
            let v = SuggestInput.openFence(in: text, before: lineStart)
            self?.fenceCache = (lineStart, v)
            return v
        }
        guard sel.length == 0, let input = SuggestInput.make(text: text, caret: sel.location, explicit: explicit, openFence: fenceAt)
        else { suppressedFrom = nil; close(); return }
        guard mayOpen || explicit || isOpen else { return }
        // The note's own facts are rescanned once per session (and when
        // the caret changes line or the book index lands), not per key —
        // and only when a provider that reads them could open (links,
        // tags, frontmatter): words, snippets and closers never need it.
        let full = input.explicit || input.fmAbove != nil || input.before.contains("[") || input.before.contains("#")
        // Words open on almost any word: their sessions only refresh the
        // book index every few seconds (`prepare` hashes the note list).
        if !isOpen, full || Date().timeIntervalSince(lastPrepare) > Self.wordsPrepareInterval {
            lastPrepare = Date()
            store?.prepare()
        }
        let lineStart = text.lineRange(for: NSRange(location: sel.location, length: 0)).location
        let version = store?.version ?? 0
        if sessionView == nil || sessionVersion != version || sessionLine != lineStart || (full && !sessionFull) {
            if full {
                sessionView = SuggestIndexView.editing(store?.index ?? .empty, selfPath: tv.controller?.state.fileName,
                                                       text: tv.string, caretLine: Self.lineNumber(of: sel.location, in: text))
            } else {
                sessionView = SuggestIndexView(index: store?.index ?? .empty, selfPath: tv.controller?.state.fileName)
            }
            sessionView?.openWords = openWords
            sessionVersion = version
            sessionLine = lineStart
            sessionFull = full
        }
        guard let view = sessionView, let r = SuggestProviders.suggest(input, view, options: options), !r.items.isEmpty
        else { suppressedFrom = nil; close(); return }
        // Esc on a soft popup holds until the caret leaves that word / opener.
        if r.isSoft, !explicit, suppressedFrom == r.from { close(); return }
        suppressedFrom = nil
        let keep = selected < items.count ? items[selected].id : nil
        if !isOpen { sessionExplicit = requested }
        result = r
        selected = keep.flatMap { id in r.items.firstIndex { $0.id == id } } ?? 0
        render()
    }

    nonisolated static func lineNumber(of offset: Int, in text: NSString) -> Int {
        var n = 0
        var pos = 0
        let end = min(offset, text.length)
        while pos < end {
            let r = text.range(of: "\n", options: [], range: NSRange(location: pos, length: end - pos))
            guard r.location != NSNotFound else { break }
            n += 1
            pos = NSMaxRange(r)
        }
        return n
    }

    // MARK: Keys

    /// A key while the popup is open. True when consumed.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let tv = textView, !tv.hasMarkedText() else { return false }
        // Ctrl-Space: explicit request while typing (even with the
        // setting off; empty queries list too).
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .control, isTyping {
            scheduleRefresh(mayOpen: true, explicit: true)
            return true
        }
        guard isOpen, let key = SuggestKey(event: event) else { return false }
        return handle(key)
    }

    @discardableResult
    func handle(_ key: SuggestKey) -> Bool {
        guard isOpen else { return false }
        switch key {
        case .next:
            selected = (selected + 1) % items.count
            render()
        case .previous:
            selected = (selected - 1 + items.count) % items.count
            render()
        case .accept:
            accept(selected)
        case .enter:
            // Soft items never take Enter: the popup closes, the key
            // makes the new line as usual.
            if result?.softMenu == true || selected < items.count && items[selected].kind.isSoft { close(); return false }
            accept(selected)
        case .dismiss:
            // A soft popup (words, closers) is passive: Esc closes it AND
            // reaches vim, leaving INSERT in one press. Otherwise the first
            // Esc closes the popup only; the next reaches vim.
            if let r = result, r.isSoft {
                suppressedFrom = r.from
                close()
                // Without vim, Esc would start AppKit's own completion.
                return textView?.controller?.vimEnabled != true
            }
            close()
        }
        return true
    }

    /// Accept row `i`: one minimal ranged edit of just the completion span.
    func accept(_ i: Int) {
        guard let tv = textView, let c = tv.controller, c.isEditable, let picked = result, i < picked.items.count else { close(); return }
        // Re-run the providers: a remote edit may have moved the span.
        let id = picked.items[i].id
        refresh(mayOpen: false, explicit: false)
        guard let r = result, let item = r.items.first(where: { $0.id == id }) else { close(); return }
        let plan = SuggestAcceptPlan.make(item, result: r, in: tv.string as NSString)
        close()
        if let plan { c.applyCompletion(plan) }
        // A `[[` snippet or a closed link label hands over to the pickers.
        if item.reopen { scheduleRefresh(mayOpen: true) }
    }

    func close() {
        result = nil
        selected = 0
        sessionView = nil
        sessionFull = false
        sessionExplicit = false
        host?.isHidden = true
    }

    // MARK: Popup

    private func render() {
        guard let tv = textView, let r = result else { return }
        let view = SuggestPopupView(items: r.items, selected: selected, section: r.section, theme: theme,
                                    onPick: { [weak self] i in self?.accept(i) })
        let host: NSHostingView<SuggestPopupView>
        if let h = self.host {
            h.rootView = view
            host = h
        } else {
            host = NSHostingView(rootView: view)
            self.host = host
        }
        // Above the Live Preview widget overlays.
        if host.superview !== tv || tv.subviews.last !== host { tv.addSubview(host, positioned: .above, relativeTo: nil) }
        host.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        let size = NSSize(width: SuggestPopupView.width, height: SuggestPopupView.height(rows: r.items.count, section: r.section != nil))
        let anchor = tv.cellRect(for: NSRange(location: r.from, length: 0))
            ?? NSRect(x: tv.textContainerOrigin.x, y: tv.textContainerOrigin.y, width: 1, height: 16)
        host.frame = Self.place(size: size, anchor: anchor, visible: tv.visibleRect.isEmpty ? tv.bounds : tv.visibleRect)
        host.isHidden = false
    }

    /// Below the caret line, or above it when it would leave the visible
    /// area and there is more room above; kept inside horizontally.
    static func place(size: NSSize, anchor: NSRect, visible: NSRect) -> NSRect {
        var y = anchor.maxY + 2
        if y + size.height > visible.maxY, anchor.minY - visible.minY > visible.maxY - anchor.maxY {
            y = anchor.minY - size.height - 2
        }
        var x = anchor.minX - 8
        x = min(x, visible.maxX - size.width - 4)
        x = max(x, visible.minX + 4)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}

extension VimController {
    /// Apply an accepted suggestion: one ranged edit (one undo step)
    /// through `applyProgrammaticEdit`, then the caret after the
    /// completion (insert mode / plain editing continues there).
    func applyCompletion(_ plan: SuggestAcceptPlan) {
        if let edit = plan.edit { applyProgrammaticEdit(edit) }
        if vimEnabled {
            revealUTF16Offset(plan.caret)
        } else {
            userMovedSelection(to: NSRange(location: plan.caret, length: 0))
            surface?.showSelection(NSRange(location: plan.caret, length: 0), scroll: true)
        }
    }
}
#endif
