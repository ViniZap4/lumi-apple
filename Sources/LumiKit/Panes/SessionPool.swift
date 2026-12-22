import Foundation

/// Something the pool can share and tear down.
@MainActor
public protocol PoolableSession: AnyObject {
    /// False once the session stopped for good (destroyed, fatal close,
    /// lineage conflict): it is never handed out again.
    var isPoolUsable: Bool { get }
    func destroy()
}

/// Shared sessions for panes (SPEC-PARTE2 §3: "each pane has its own
/// live session; two panes on the same note share one session/doc").
/// Port of the web's `session-pool.ts`.
///
/// Reference counted per key (book + note). `release(_:defer:)` keeps
/// the last reference alive for a short grace so a pane hand-off (close a
/// split, promote a pane, switch the view) picks the session up again
/// without reconnecting or reloading.
@MainActor
public final class SessionPool<Key: Hashable, Session: PoolableSession> {
    public static var defaultGrace: TimeInterval { 1.5 }

    private struct Entry {
        let session: Session
        var refs: Int
        var timer: AnyObject?
    }

    private var entries: [Key: Entry] = [:]
    private let grace: TimeInterval
    private let timers: HoverTimers

    public init(grace: TimeInterval = SessionPool.defaultGrace, timers: HoverTimers = MainQueueHoverTimers()) {
        self.grace = grace
        self.timers = timers
    }

    /// The live session for `key`, if any (no reference taken).
    public func peek(_ key: Key) -> Session? {
        guard let e = entries[key], e.session.isPoolUsable else { return nil }
        return e.session
    }

    /// Take a reference on the session for `key`, building one when
    /// there is none (or the pooled one stopped).
    @discardableResult
    public func acquire(_ key: Key, make: () -> Session) -> Session {
        if var e = entries[key] {
            if e.session.isPoolUsable {
                if let t = e.timer { timers.cancel(t) }
                e.timer = nil
                e.refs += 1
                entries[key] = e
                return e.session
            }
            // A dead session stays with whoever holds it; the pool forgets it.
            if let t = e.timer { timers.cancel(t) }
            entries[key] = nil
        }
        let s = make()
        entries[key] = Entry(session: s, refs: 1, timer: nil)
        return s
    }

    public func refCount(_ key: Key) -> Int { entries[key]?.refs ?? 0 }

    /// Every key with a pooled session.
    public var keys: [Key] { Array(entries.keys) }

    /// Drop a reference. The last one destroys the session — after the
    /// grace when `defer` (and the session is still usable). A session
    /// that was given another key is found by itself; one the pool does
    /// not know (it was replaced) is destroyed directly.
    public func release(_ named: Key, session: Session? = nil, defer deferred: Bool = false) {
        let known = session == nil || entries[named]?.session === session
        guard let key = known ? named : entries.first(where: { $0.value.session === session })?.key, var e = entries[key] else {
            session?.destroy()
            return
        }
        if e.refs > 1 {
            e.refs -= 1
            entries[key] = e
            return
        }
        e.refs = 0
        if deferred, e.session.isPoolUsable {
            if let t = e.timer { timers.cancel(t) }
            let s = e.session
            e.timer = timers.schedule(grace) { [weak self] in
                guard let self, let cur = self.entries[key], cur.session === s, cur.refs == 0 else { return }
                self.entries[key] = nil
                s.destroy()
            }
            entries[key] = e
        } else {
            entries[key] = nil
            e.session.destroy()
        }
    }

    /// What `key` names is `new` now (a note that moved); nil: nothing the
    /// pool can name. Held, the session answers to `new` alone, and its
    /// holders let go of it as before; closed and in its grace, it goes.
    public func rename(_ key: Key, to new: Key?) {
        guard new != key, let e = entries.removeValue(forKey: key) else { return }
        if let t = e.timer { timers.cancel(t) }
        guard e.refs > 0 else { return e.session.destroy() }
        guard let new else { return }
        // A session of something that was called `new` before.
        if let old = entries[new] {
            if let t = old.timer { timers.cancel(t) }
            if old.refs == 0 { old.session.destroy() }
        }
        entries[new] = e
    }

    /// Destroy everything (sign out, book switch).
    public func clear() {
        let all = entries.values
        entries = [:]
        for e in all {
            if let t = e.timer { timers.cancel(t) }
            e.session.destroy()
        }
    }

    /// Destroy the sessions whose key matches (an account's books).
    public func clear(where match: (Key) -> Bool) {
        for (k, e) in entries where match(k) {
            if let t = e.timer { timers.cancel(t) }
            entries[k] = nil
            e.session.destroy()
        }
    }
}

/// Process-wide pools of local note sessions, one per book root, so the
/// same local note open in two windows shares ONE buffer and saves once
/// (SPEC-NAVEGACAO §5: no window clobbers another's edits).
@MainActor
public final class SharedSessionPools<Session: PoolableSession> {
    private var pools: [String: SessionPool<String, Session>] = [:]
    private var users: [String: Int] = [:]

    public init() {}

    /// The pool of `root` (symlinks resolved), created on first use.
    public func pool(forRoot root: String) -> SessionPool<String, Session> {
        let key = Self.canonical(root)
        if let p = pools[key] { return p }
        let p = SessionPool<String, Session>()
        pools[key] = p
        return p
    }

    /// A window starts / stops using `root`'s pool.
    public func join(root: String) { users[Self.canonical(root), default: 0] += 1 }

    /// Returns true when it was the last window on that root (the caller
    /// may then clear the pool).
    @discardableResult
    public func leave(root: String) -> Bool {
        let key = Self.canonical(root)
        let n = max(0, (users[key] ?? 0) - 1)
        users[key] = n == 0 ? nil : n
        return n == 0
    }

    public func sharers(root: String) -> Int { users[Self.canonical(root)] ?? 0 }

    static func canonical(_ root: String) -> String {
        URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
