import Foundation

/// The read-only REST body a split pane shows while its live session for
/// a server note connects (SPEC-PARTE2 §3, CRDT protocol §2.2.3).
///
/// A pane is reused when another note is put in it (explorer `Enter`, a
/// link followed "here", the palette): the previous note's body must not
/// stay on screen under the new title, and a slower fetch for the
/// previous note must never land after the new one's (owner report
/// 2026-12-01, "quando troca de página ele não troca de primeira").
/// Every `begin` starts a new generation; only its token's result lands,
/// and the text is only handed out for the note it belongs to.
public struct PaneRestPreview: Equatable, Sendable {
    public private(set) var key: String?
    private var text: String?
    private var error: String?
    private var generation = 0

    public init() {}

    /// A note binds to the pane: forget the old note's body and error.
    /// Returns the token its fetch presents to `deliver` / `fail`.
    public mutating func begin(_ key: String) -> Int {
        generation &+= 1
        self.key = key
        text = nil
        error = nil
        return generation
    }

    /// The pane let go of its note (unbind): pending fetches go stale.
    public mutating func reset() {
        generation &+= 1
        key = nil
        text = nil
        error = nil
    }

    /// A fetch finished. False (and ignored) when it is stale.
    @discardableResult
    public mutating func deliver(_ token: Int, text: String) -> Bool {
        guard token == generation else { return false }
        self.text = text
        error = nil
        return true
    }

    /// A fetch failed. False (and ignored) when it is stale.
    @discardableResult
    public mutating func fail(_ token: Int, error: String) -> Bool {
        guard token == generation else { return false }
        self.error = error
        return true
    }

    /// The body for note `key`, if it is the bound note's and arrived.
    public func text(for key: String) -> String? { key == self.key ? text : nil }

    /// The fetch error for note `key`, if it is the bound note's.
    public func error(for key: String) -> String? { key == self.key ? error : nil }
}
