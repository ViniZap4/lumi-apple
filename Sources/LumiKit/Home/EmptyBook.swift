import Foundation

// "No dead ends" (SPEC-PARTE2 §2, HOME2): a book with no note in view is
// never blank. Whenever the shell *arrives* at an open book with nothing
// in its primary pane — the book opened on nothing, the last note or pane
// closed, a deep link or Início item whose note is gone, a cross-book
// hand-off that found nothing, the agenda closed, a server book that
// finished loading — the floating explorer comes up at the right folder.
// Closing the explorer on purpose (Esc) leaves the quiet backdrop, which
// is not a new arrival, so it never bounces back open.

/// What the shell shows of the open book, as the guard needs it.
public struct EmptyBookSnapshot: Equatable, Sendable {
    /// The open book (nil: none, Início fills the window).
    public var bookID: String?
    /// Início covers the book.
    public var inicio: Bool
    /// A note is open in the primary pane.
    public var noteOpen: Bool
    /// The primary pane shows a surface instead (agenda / calendar).
    public var surface: Bool
    /// The book can show anything (its folder is reachable / the server
    /// lists it); false shows "livro indisponível", which is not blank.
    public var available: Bool
    /// A server book's note list is still loading: wait for it.
    public var loading: Bool
    /// The floating explorer is up.
    public var explorerShown: Bool
    /// Something modal has the keyboard (palette, help, a sheet).
    public var modal: Bool

    public init(bookID: String?, inicio: Bool = false, noteOpen: Bool = false, surface: Bool = false,
                available: Bool = true, loading: Bool = false, explorerShown: Bool = false, modal: Bool = false) {
        self.bookID = bookID
        self.inicio = inicio
        self.noteOpen = noteOpen
        self.surface = surface
        self.available = available
        self.loading = loading
        self.explorerShown = explorerShown
        self.modal = modal
    }

    /// An open, reachable book with nothing in view.
    public var isEmpty: Bool { bookID != nil && !inicio && !noteOpen && !surface && available }
}

/// Watches the shell's snapshots and says when to bring the explorer up.
public struct EmptyBookGuard: Sendable {
    /// Why the book came to show nothing (where the explorer opens).
    public enum Reason: Equatable, Sendable {
        /// The book was entered (opened, left Início, became reachable):
        /// "Ao abrir um livro" decides the folder (root / last folder).
        case entered
        /// A note, pane or surface closed in the same book: the explorer
        /// stays where it is (the closed note's row).
        case closed
    }

    public enum Action: Equatable, Sendable {
        case none
        case explore(Reason)
    }

    private var last: EmptyBookSnapshot?
    private var pending: Reason?

    public init() {}

    /// Whether an arrival is waiting (loading, a modal up).
    public var isPending: Bool { pending != nil }

    /// Feed every change of the snapshot; `.explore` means open the
    /// explorer now.
    public mutating func step(_ s: EmptyBookSnapshot) -> Action {
        defer { last = s }
        guard s.isEmpty else {
            pending = nil
            return .none
        }
        if let prev = last, prev.isEmpty, prev.bookID == s.bookID {
            // Still the same empty book: only a waiting arrival matters.
        } else {
            let entered = last.map { $0.bookID != s.bookID || $0.inicio || !$0.available } ?? true
            pending = entered ? .entered : .closed
        }
        guard let reason = pending else { return .none }
        if s.explorerShown {
            // Something already brought it up (the book's own opening).
            pending = nil
            return .none
        }
        if s.loading || s.modal { return .none }
        pending = nil
        return .explore(reason)
    }
}
