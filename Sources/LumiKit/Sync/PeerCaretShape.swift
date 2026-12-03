import Foundation

/// A collaborator's editing mode as published in awareness (`mode`,
/// CRDT-CLIENT-PROTOCOL §4.5; web `lib/presence-shape.ts`). Missing or
/// unknown values are `.none`: older clients draw a line caret.
public enum PeerMode: String, Sendable, Hashable, CaseIterable {
    case normal, insert, visual, replace, none

    /// The awareness field value (`nil` / non-string / unknown → none).
    public init(awareness value: Any?) {
        guard let s = value as? String, let m = PeerMode(rawValue: s) else {
            self = .none
            return
        }
        self = m
    }

    /// The mode the local editor publishes.
    public init(vim mode: VimMode?, vimEnabled: Bool) {
        guard vimEnabled, let mode else {
            self = .none
            return
        }
        switch mode {
        case .normal, .commandLine: self = .normal
        case .insert: self = .insert
        case .replace: self = .replace
        case .visual: self = .visual
        }
    }

    public var shape: PeerCaretShape {
        switch self {
        case .normal, .visual: .block
        case .replace: .underline
        case .insert, .none: .bar
        }
    }
}

public enum PeerCaretShape: String, Sendable, Hashable {
    case block, bar, underline
}

/// Where a peer's caret is drawn: a block / underline covers the
/// character starting at `at` (one space wide when `eol`).
public struct PeerCaretCell: Sendable, Equatable {
    public var shape: PeerCaretShape
    public var at: Int
    public var eol: Bool

    public init(shape: PeerCaretShape, at: Int, eol: Bool) {
        self.shape = shape
        self.at = at
        self.eol = eol
    }

    /// `anchor` / `head` are the peer's resolved selection (UTF-16,
    /// positions between characters, as y-codemirror publishes it). A
    /// forward visual selection includes the character under the vim
    /// cursor, so its block sits on `head - 1`. Never splits a
    /// surrogate pair.
    public init(mode: PeerMode, anchor: Int, head: Int, text: NSString) {
        let shape = mode.shape
        guard shape != .bar else {
            self.init(shape: shape, at: head, eol: false)
            return
        }
        let length = text.length
        var at = mode == .visual && head > anchor ? head - 1 : head
        at = max(0, min(at, length))
        if at > 0, at < length,
           UTF16.isTrailSurrogate(text.character(at: at)), UTF16.isLeadSurrogate(text.character(at: at - 1)) {
            at -= 1
        }
        let eol = at >= length || text.character(at: at) == 10
        self.init(shape: shape, at: at, eol: eol)
    }
}

/// A document that carries the local user's caret and mode to peers
/// (NoteSyncSession over awareness; split panes forward to it).
@MainActor
public protocol PresencePublishing: AnyObject {
    /// The local selection (UTF-16 `anchor` / `head`, y-codemirror
    /// semantics) and editing mode. Throttled by the implementation.
    func publishPresence(anchor: Int, head: Int, mode: PeerMode)
}
