import Foundation

/// The `Space` leader tree (SPEC-KEYMAP §3.1) as far as the palette runs
/// it: Space opens the palette, and a fresh query that is exactly a
/// sequence below runs its command at once (web `leaderCommand`). The
/// editor reaches the same commands through its `<Space>n…` maps
/// (`:lumi nk`).
public enum LeaderCommand: String, CaseIterable, Sendable {
    /// `Space n n`: new note (the explorer's `a` prompt).
    case newNote = "nn"
    /// `Space n k`: new Kanban board (the `a` prompt in board mode).
    case newBoard = "nk"
    /// `Space y h`: copy a link to the heading at / above the caret
    /// (`[[nota#Título]]`).
    case copyHeadingLink = "yh"
    /// `Space y b`: copy a link to the caret's block (`[[nota#^id]]`),
    /// adding the `^id` when it has none.
    case copyBlockLink = "yb"

    /// `Space d a`: the book's agenda (SPEC-DATES §7.3).
    case agenda = "da"
    /// `Space d c`: the book's calendar.
    case calendar = "dc"
    /// `Space d h`: today's daily note ("Hoje", daily.open).
    case today = "dh"
    /// `Space n d`: today's daily note (SPEC-KEYMAP §3.1 "new daily").
    case newDaily = "nd"

    /// `Space n t`: "Nova nota a partir de modelo…" (SPEC-TEMPLATES §6.2).
    case newFromTemplate = "nt"
    /// `Space i t`: "Inserir modelo…" at the editor's caret.
    case insertTemplate = "it"
    /// `Space t n`: "Transformar tarefa em nota" (the caret's task).
    case promoteTask = "tn"
    /// `Space t t`: toggle the caret's task (SPEC-KEYMAP §3.1).
    case toggleTask = "tt"

    /// `Space g h`: back to Início (HOME.md, owner 2026-12-03); also
    /// `:inicio` and the palette's "Início".
    case goHome = "gh"

    /// Commands that only read (no note.create needed to run them).
    public var readOnly: Bool {
        self == .agenda || self == .calendar || self == .today || self == .newDaily || self == .copyHeadingLink || self == .goHome
    }

    /// Needs the focused editor's caret (`Space i t`, `t n`, `t t`).
    public var editorOnly: Bool { self == .insertTemplate || self == .promoteTask || self == .toggleTask }

    /// Needs `note.create` (the palette runs the others with `note.edit`
    /// or less; their handlers check the rest).
    public var needsCreate: Bool { !readOnly && self != .insertTemplate && self != .toggleTask }

    /// Runs with no book open (Início is not a book's).
    public var needsBook: Bool { self != .goHome }

    /// Key hint for palette rows and menus.
    public var hint: String { "␣" + rawValue }

    /// The command a fresh palette query names, if any.
    public static func forPaletteQuery(_ query: String) -> LeaderCommand? {
        query.count >= 2 ? LeaderCommand(rawValue: query) : nil
    }
}
