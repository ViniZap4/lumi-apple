import Foundation

// The conversations of one note (SPEC-QUADRO-VIVO §10.5): the state behind
// the conversation line, the sheet (list → thread) and the composer. One
// model serves the issue panel and the whole note; the host gives it the
// note's text, runs the `comment.*` ops and returns the keyboard on close.

/// The `comments` context (SPEC-KEYMAP §4.12): one key token in, a command
/// id out ("pending" while a chord is open, nil when the key is not ours).
public struct ConvKeys: Sendable {
    public private(set) var pending: [String] = []

    public init() {}

    static let chords: [[String]: String] = [["g", "g"]: "cursor.top", ["<Space>", "v", "c"]: "comment.sheet.toggle"]
    static let single: [String: String] = [
        "j": "cursor.down", "k": "cursor.up", "G": "cursor.bottom", "<CR>": "comment.expand", "l": "comment.expand",
        "h": "comment.back", "<BS>": "comment.back", "x": "comment.resolve.toggle", "r": "comment.reply", "C": "comment.new",
        "u": "history.undo", "f": "hints.start", "?": "help.open", "<Esc>": "comment.sheet.close",
    ]

    /// While the composer has the keyboard every key is text but send and Esc.
    public mutating func feed(_ tok: String, composer: Bool) -> String? {
        if composer {
            pending = []
            return ["<D-CR>": "comment.send", "<Esc>": "comment.compose.leave"][tok]
        }
        let seq = pending + [tok]
        if let c = Self.chords[seq] { pending = []; return c }
        if Self.chords.keys.contains(where: { $0.count > seq.count && Array($0.prefix(seq.count)) == seq }) {
            pending = seq
            return "pending"
        }
        pending = []
        return Self.single[tok]
    }

    /// A shell key stroke as this context's token (nil: not one it reads).
    public static func token(_ k: KeyStroke) -> String? {
        if k.option { return nil }
        switch k.special {
        case .enter?: return k.command ? "<D-CR>" : (k.control ? "<C-CR>" : "<CR>")
        case .escape?: return "<Esc>"
        case .backspace?: return "<BS>"
        case .down?: return "j"
        case .up?: return "k"
        case nil:
            guard !k.command, !k.control, let ch = k.chars else { return nil }
            return ch == " " ? "<Space>" : ch
        default: return nil
        }
    }
}

@MainActor
@Observable
public final class NoteConversation {
    public enum Level: Equatable, Sendable {
        case list
        case thread(String)
    }

    /// One row of the list: an open (or shown resolved) thread by its
    /// root, or the "N resolvidas" row.
    public enum Row: Hashable, Sendable {
        case thread(String)
        case resolved(Int)
    }

    public private(set) var path = ""
    public private(set) var comments: [QVComment] = []
    public private(set) var threads: [QVCommentThread] = []
    /// The callouts as written ("ver no arquivo").
    public private(set) var raw = ""

    public private(set) var isOpen = false
    public private(set) var level: Level = .list
    /// The list's cursor (kept while a thread is open).
    public private(set) var cursor = 0
    public private(set) var showResolved = false
    public private(set) var showRaw = false

    public private(set) var composing = false
    public var draft = "" {
        didSet {
            guard draft != oldValue else { return }
            if draft.last == "@" { mentionClosed = false; mentionCursor = 0 }
            persistSoon()
        }
    }
    /// The book's members, for `@` mentions.
    public var members: [String] = []
    public var mentionCursor = 0
    var mentionClosed = false
    /// The thread a reply goes to (nil: a new thread).
    public private(set) var replyTo: String?
    /// Bumped when an empty body is refused (the box shakes once).
    public private(set) var shake = 0
    /// The comment just sent (flashed once).
    public private(set) var fresh: String?
    /// The read marker behind the dot ("YYYY-MM-DD HH:MM"; nil: never opened).
    public private(set) var seen: String?

    public var me = ""
    public var canComment = false
    /// Comments whose header the ledger does not vouch for (`comment.list`
    /// `verified: false`, bound books): "não verificado".
    public var unverified: Set<String> = []
    /// The device's queue: a bound book's comments go through it (§10.2).
    public var unsent: UnsentCenter?

    @ObservationIgnored var keys = ConvKeys()
    @ObservationIgnored let store: NoteStateStore?
    @ObservationIgnored public private(set) var key: NoteStateKey?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastUndo: String?

    /// Runs one `comment.*` op on a note (path, op, args); returns its undo token.
    @ObservationIgnored public var run: ((String, String, [(String, JV)]) async throws -> String?)?
    /// A new comment or reply on a bound book, as the text to queue: its
    /// account, book and note are read here, before any request (nil: a
    /// local book, `run` writes it at once).
    @ObservationIgnored public var queue: ((String, String, [(String, JV)]) throws -> UnsentOp?)?
    /// A queued comment of this note was accepted.
    @ObservationIgnored public var onSent: ((String) -> Void)?
    @ObservationIgnored public var undo: ((String) async -> Void)?
    /// A toast: text, warning.
    @ObservationIgnored public var onFlash: ((String, Bool) -> Void)?
    /// The sheet closed: the keyboard goes back where it came from.
    @ObservationIgnored public var onClose: (() -> Void)?
    /// `f` / `?` in the sheet (the shell's hint mode and help).
    @ObservationIgnored public var onShell: ((String) -> Void)?
    /// The sheet opened (the host checks the ledger: `comment.list`).
    @ObservationIgnored public var onOpen: (() -> Void)?
    /// A chord the sheet held and that then broke (`Space v x`): the
    /// host replays it where it would have gone.
    @ObservationIgnored public var onReplay: (([String]) -> Void)?
    /// While a broken chord is replayed the sheet takes no keys.
    @ObservationIgnored private var replaying = false

    public init(store: NoteStateStore? = .shared) { self.store = store }

    // MARK: binding

    /// Follow another note: its draft and read marker load, the sheet closes.
    public func bind(path: String, key: NoteStateKey?) {
        guard path != self.path || key != self.key else { return }
        flush()
        self.path = path
        self.key = key
        let s = key.flatMap { store?.load($0) } ?? NoteDeviceState()
        draft = s.draft
        replyTo = s.replyTo
        seen = s.seen
        unverified = []
        lastUndo = nil
        // the first visit here sets the baseline: later comments get the dot
        if seen == nil, key != nil {
            seen = NoteStateStore.minute()
            persist()
        }
        isOpen = false
        composing = false
        level = .list
        cursor = 0
        showResolved = false
        showRaw = false
        comments = []
        threads = []
        raw = ""
    }

    /// The note's text changed.
    public func update(text: String) {
        let (cs, ths) = QVComments.parse(text)
        comments = cs.filter { !$0.malformed }
        threads = ths
        let lines = text.components(separatedBy: "\n")
        raw = comments.map { c in
            let a = max(0, c.line - 1), b = min(lines.count, c.endLine)
            return a < b ? lines[a..<b].joined(separator: "\n") : ""
        }.joined(separator: "\n\n")
        cursor = min(cursor, max(0, rows.count - 1))
        if case let .thread(r) = level, !threads.contains(where: { $0.root == r }) { level = .list }
    }

    /// The LGPD wipe: drop the key and everything held in memory, so no
    /// later flush can write the state back (sign-out, revocation).
    public func forget() {
        saveTask?.cancel()
        saveTask = nil
        key = nil
        lastUndo = nil
        draft = ""
        replyTo = nil
        seen = nil
        if isOpen { close() }
    }

    /// The sheet reads the keyboard (open, the composer not typing).
    public var wantsKeys: Bool { isOpen && !composing && !replaying }

    // MARK: derived

    public var conv: NoteLine.Conv {
        var i = NoteLine.ConvInput(me: me, lastSeen: seen, draft: !composing && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                   canComment: canComment, threads: NoteLine.threads(comments, threads))
        let mine = queued
        i.refused = mine.count { $0.refused != nil }
        i.pending = mine.count - i.refused
        return NoteLine.summarise(i)
    }

    /// Comments of this note the server does not have yet, oldest first.
    public var queued: [UnsentOp] { bookQueue.filter { $0.path == path } }

    /// Refused comments of the book's other notes: their note may be gone,
    /// so every sheet of the book shows them.
    public var refusedElsewhere: [UnsentOp] { bookQueue.filter { $0.path != path && $0.refused != nil } }

    private var bookQueue: [UnsentOp] {
        guard let unsent, let key, let vault = UUID(uuidString: key.book) else { return [] }
        return unsent.items(key.account, vault: vault, kind: .comment)
    }

    /// Queued comments the list shows: new threads, and replies whose
    /// thread is gone.
    public var queuedAlone: [UnsentOp] { queued.filter { q in q.re.map { thread($0) == nil } ?? true } }
    public func queued(in t: QVCommentThread) -> [UnsentOp] { queued.filter { q in q.re.map { thread($0)?.root == t.root } ?? false } }

    /// "tentar de novo" / "descartar" on a refused comment.
    public func retry(_ q: UnsentOp) {
        guard let unsent else { return }
        Task { await unsent.retry(q.id) }
    }
    public func discard(_ q: UnsentOp) { unsent?.discard(q.id) }

    public func comment(_ id: String) -> QVComment? { comments.first { $0.id == id } }
    public func thread(_ root: String) -> QVCommentThread? { threads.first { $0.root == root || $0.replies.contains(root) } }

    /// A thread's comments in file order.
    public func messages(_ t: QVCommentThread) -> [QVComment] {
        ((t.rootMissing ? [] : [t.root]) + t.replies).compactMap(comment)
    }

    /// The thread's latest activity.
    public func lastAt(_ t: QVCommentThread) -> String { messages(t).map(\.at).max() ?? "" }

    public var rows: [Row] {
        let open = threads.filter { !$0.resolved }.enumerated()
            .sorted { lastAt($0.element) != lastAt($1.element) ? lastAt($0.element) > lastAt($1.element) : $0.offset > $1.offset }
            .map { Row.thread($0.element.root) }
        let res = threads.filter(\.resolved)
        guard !res.isEmpty else { return open }
        return open + [.resolved(res.count)] + (showResolved ? res.map { .thread($0.root) } : [])
    }

    /// The thread the keys act on: the open one, else the list's cursor.
    public var target: QVCommentThread? {
        if case let .thread(r) = level { return thread(r) }
        let rs = rows
        guard rs.indices.contains(cursor), case let .thread(r) = rs[cursor] else { return nil }
        return thread(r)
    }

    // MARK: the sheet

    /// `Space v c`, `Enter` on the line, its click or hint: the sheet opens
    /// on the list (`compose`: with the composer, `C`); the read marker
    /// moves to now.
    public func open(compose: Bool = false, reply: String? = nil) {
        if !isOpen { onOpen?() }
        isOpen = true
        seen = NoteStateStore.minute()
        persist()
        if let reply { level = .thread(thread(reply)?.root ?? reply) }
        if compose || reply != nil { beginCompose(reply: reply.map { thread($0)?.root ?? $0 }) }
    }

    public func close() {
        guard isOpen else { return }
        if composing { leaveComposer() }
        isOpen = false
        level = .list
        keys = ConvKeys()
        onClose?()
    }

    public func toggle() { if isOpen { close() } else { open() } }

    public func toggleRaw() { showRaw.toggle() }

    /// A click on a list row.
    public func tap(_ i: Int) {
        cursor = i
        expand()
    }

    /// One key with the sheet focused (context `comments`). True: consumed.
    @discardableResult
    public func handle(_ tok: String) -> Bool {
        guard isOpen, !replaying else { return false }
        let held = keys.pending
        guard let cmd = keys.feed(tok, composer: composing) else {
            // a chord this context held broke: it goes where it would have gone
            guard !held.isEmpty, let onReplay else { return false }
            replaying = true
            onReplay(held + [tok])
            replaying = false
            return true
        }
        switch cmd {
        case "pending": break
        case "cursor.down": step(1)
        case "cursor.up": step(-1)
        case "cursor.top": if case .list = level { cursor = 0 }
        case "cursor.bottom": if case .list = level { cursor = max(0, rows.count - 1) }
        case "comment.expand": expand()
        case "comment.back": back()
        case "comment.resolve.toggle": resolveToggle()
        case "comment.reply": if let t = target { beginCompose(reply: t.root) }
        case "comment.new": beginCompose(reply: nil)
        case "history.undo": undoLast()
        case "hints.start", "help.open":
            guard let onShell else { return false }   // the shell's own `f` / `?`
            onShell(cmd)
        case "comment.sheet.close", "comment.sheet.toggle": close()
        case "comment.send": send()
        case "comment.compose.leave": leaveComposer()
        default: return false
        }
        return true
    }

    /// `j` / `k`: the list's cursor; in a thread, the next / previous thread.
    func step(_ d: Int) {
        let rs = rows
        guard !rs.isEmpty else { return }
        switch level {
        case .list:
            cursor = min(max(0, cursor + d), rs.count - 1)
        case let .thread(root):
            let ts = rs.compactMap { if case let .thread(r) = $0 { return r } else { return nil } }
            guard let i = ts.firstIndex(of: root) else { return }
            let j = min(max(0, i + d), ts.count - 1)
            level = .thread(ts[j])
            if let k = rs.firstIndex(of: .thread(ts[j])) { cursor = k }
        }
    }

    /// `Enter` / `l`: open the thread under the cursor, or show / hide the resolved ones.
    public func expand() {
        guard case .list = level else { return }
        let rs = rows
        guard rs.indices.contains(cursor) else { return }
        switch rs[cursor] {
        case let .thread(r): level = .thread(r)
        case .resolved: showResolved.toggle()
        }
    }

    /// `h` / `Backspace` / `‹`: back to the list, its cursor kept.
    public func back() { level = .list }

    /// `x`: resolve or reopen the thread.
    public func resolveToggle() {
        guard let t = target else { return }
        perform(t.resolved ? "comment.reopen" : "comment.resolve", [("id", .str(GS(t.root)))],
                toast: L(t.resolved ? "projects2.comment.reopened" : "projects2.comment.resolved"))
    }

    // MARK: the composer

    /// `C` (a new thread) or `r` (a reply): the composer opens at the foot.
    public func beginCompose(reply: String?) {
        guard canComment else { onFlash?(L("projects2.toast.read_only"), true); return }
        isOpen = true
        if let reply { replyTo = reply } else if !composing { replyTo = nil }
        composing = true
        persistSoon()
    }

    /// `×` on "respondendo a": the draft becomes a new thread.
    public func dropReply() {
        replyTo = nil
        persistSoon()
    }

    /// `Esc` in the composer: it leaves, the draft stays.
    public func leaveComposer() {
        composing = false
        flush()
    }

    /// `⌘⏎`: `comment.add` / `comment.reply`; an empty body shakes the box.
    public func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { shake += 1; return }
        let id = QVComments.nextID(comments)
        let re = replyTo
        var args: [(String, JV)] = [("body", .str(GS(body)))]
        if let re { args.append(("re", .str(GS(re)))) }
        let op = re == nil ? "comment.add" : "comment.reply"
        let at = path, home = key
        if let queue, let unsent {
            do {
                if let q = try queue(at, op, args) {
                    try unsent.add(q)   // on disk: now the composer may let go of it
                    composing = false
                    drop(body)
                    Task { @MainActor [weak self] in
                        let how = await unsent.submit(q)
                        self?.settled(q, how, here: { $0.path == at && $0.key == home }, next: id)
                    }
                    return
                }
            } catch {
                onFlash?(ProjectError.message(error, fallback: L("sync.unsent.not_kept")), true)
                return
            }
        }
        composing = false
        flush()
        // the draft goes only once the write landed; a failure keeps it
        perform(op, args, toast: L("projects2.comment.sent")) { [weak self] in
            guard let self else { return }
            guard self.path == at, self.key == home else {
                // the pane moved on: that note's stored draft, not this one's
                if let home { self.store?.clearDraft(home, ifIs: body) }
                return
            }
            self.drop(body)
            self.level = .thread(re ?? id)
            self.fresh = id
        }
    }

    /// The draft was discarded in the list of unsent texts.
    public func discardDraft() {
        composing = false
        draft = ""
        replyTo = nil
        flush()
    }

    /// The composer's text is somewhere safe now.
    private func drop(_ body: String) {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == body { draft = "" }
        replyTo = nil
        flush()
    }

    private func settled(_ q: UnsentOp, _ how: UnsentCenter.Outcome, here: (NoteConversation) -> Bool, next: String) {
        switch how {
        case let .sent(result, changeset):
            onSent?(q.path ?? "")
            if here(self) {
                let id = result?["id"]?.s.str ?? next
                lastUndo = changeset
                level = .thread(q.re ?? id)
                fresh = id
            }
            onFlash?(L("projects2.comment.sent"), false)
        case .waiting: onFlash?(L("note.compose.waiting"), true)
        case let .notWritten(why): onFlash?(why, true)
        case let .refused(why): onFlash?(L("note.compose.refused", why), true)
        case .gone: break
        }
    }

    public func clearFresh() { fresh = nil }

    func undoLast() {
        guard let token = lastUndo, let undo else { return }
        lastUndo = nil
        Task { await undo(token) }
    }

    func perform(_ op: String, _ args: [(String, JV)], toast: String, done: (() -> Void)? = nil) {
        guard let run, !path.isEmpty else { return }
        let path = path, key = key   // the note it was written for, even if the pane moves on
        Task { @MainActor [weak self] in
            do {
                let token = try await run(path, op, args)
                if let self, self.path == path, self.key == key { self.lastUndo = token }
                done?()
                self?.onFlash?(toast, false)
            } catch {
                self?.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true)
            }
        }
    }

    // MARK: persistence (per device, D4)

    /// Saved 300 ms after typing stops, and at once on leave / inactive.
    func persistSoon() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    /// Write the draft now (blur, scene inactive, another note).
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        persist()
    }

    /// Write the draft now. False: it is only here.
    public func saved() -> Bool {
        flush()
        guard let key, let store, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return store.load(key).draft == draft
    }

    func persist() {
        guard let key, let store else { return }
        let d = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draft
        store.save(key, NoteDeviceState(draft: d, replyTo: d.isEmpty ? nil : replyTo, seen: seen, path: d.isEmpty ? nil : path))
    }
}

// MARK: mentions (§10.5: `@` opens the book's members)

extension NoteConversation {
    /// The `@word` being typed at the end of the draft ("" right after `@`).
    public var mentionQuery: String? {
        guard composing, let at = draft.lastIndex(of: "@") else { return nil }
        let word = draft[draft.index(after: at)...]
        guard word.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else { return nil }
        if at > draft.startIndex, !draft[draft.index(before: at)].isWhitespace { return nil }
        return String(word)
    }

    /// The members the query matches (the shared fuzzy matcher, at most 8);
    /// empty when nothing matches, which closes the list.
    public var mentions: [String] {
        guard !mentionClosed, let q = mentionQuery else { return [] }
        if q.isEmpty { return Array(members.prefix(8)) }
        return members.compactMap { m in FuzzyMatch.score(q, m).map { (m, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }

    /// `↓` / `↑` / `Ctrl-n` / `Ctrl-p` in the list.
    public func moveMention(_ d: Int) {
        let n = mentions.count
        guard n > 0 else { return }
        mentionCursor = (mentionCursor + d + n) % n
    }

    /// `Tab` / `Enter`: `@username ` replaces the typed word.
    public func acceptMention() {
        let m = mentions
        guard !m.isEmpty, let at = draft.lastIndex(of: "@") else { return }
        draft = String(draft[..<at]) + "@" + m[min(mentionCursor, m.count - 1)] + " "
        mentionCursor = 0
    }

    /// `Esc` closes only the list (until the next `@`).
    public func closeMention() { mentionClosed = true }
}

// MARK: the verification ledger (§10.5, bound books)

extension NoteConversation {
    /// The ids `comment.list` marks `verified: false`, wherever they sit
    /// in its result (threads and their comments).
    public static func unverifiedIDs(_ result: JV?) -> Set<String> {
        var out = Set<String>()
        func walk(_ v: JV) {
            if v.isObj {
                if let id = v["id"], id.isStr, let ok = v["verified"], ok.kind == .bool, !ok.b { out.insert(id.s.str) }
                for kv in v.obj { walk(kv.v) }
            } else if v.isArr {
                v.arr.forEach(walk)
            }
        }
        if let result { walk(result) }
        return out
    }

    /// Ask the ledger once per open (the host runs `comment.list`).
    public func verify(_ list: @escaping (String) async -> JV?) {
        let path = path
        Task { @MainActor [weak self] in
            let r = await list(path)
            guard let self, self.path == path else { return }
            self.unverified = Self.unverifiedIDs(r)
        }
    }
}
