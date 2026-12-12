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
    /// `Space v p`: open / close the note's properties grid
    /// (`issue.props.toggle`, SPEC-QUADRO-VIVO §11.1).
    case issueProps = "vp"
    /// `Space v c`: the note's conversation sheet (`comment.sheet.toggle`, §10.5).
    case comments = "vc"
    /// `Space t n`: "Transformar tarefa em nota" (the caret's task).
    case promoteTask = "tn"
    /// `Space t t`: toggle the caret's task (SPEC-KEYMAP §3.1).
    case toggleTask = "tt"

    /// `Space g h`: back to Início (HOME.md, owner 2026-12-03); also
    /// `:inicio` and the palette's "Início".
    case goHome = "gh"

    /// `Space P p/b/l/s/r/i/g`: the project sheet (SPEC-PROJECTS §4;
    /// capital P because `Space p` is the split preview).
    case project = "Pp"
    case projectBacklog = "Pb"
    case projectPlan = "Pl"
    case projectSprint = "Ps"
    case projectRoadmap = "Pr"
    case projectIssues = "Pi"
    case projectReports = "Pg"
    /// `Space P o p/b/s/r/i/g`: the same, in a vertical split.
    case projectSplit = "Pop"
    case projectBacklogSplit = "Pob"
    case projectSprintSplit = "Pos"
    case projectRoadmapSplit = "Por"
    case projectIssuesSplit = "Poi"
    case projectReportsSplit = "Pog"
    /// `Space n p/s/m/e/i`: new project / sprint / milestone / epic / issue.
    case newProject = "np"
    case newSprint = "ns"
    case newMilestone = "nm"
    case newEpic = "ne"
    case newIssue = "ni"

    /// `Space a a/s/d/c/k/r`: the Mac's AI (SPEC-AI R2, SPEC-KEYMAP §3.1):
    /// ask (the conversation panel), summarize the note, document (the
    /// selection, else the note, reorganised as a proposal to accept),
    /// canvas from the selection (a new `.canvas` beside the note), cards
    /// from the selection, review (the panel asked for a critique; the
    /// note is not changed).
    case aiAsk = "aa"
    case aiSummarize = "as"
    case aiDocument = "ad"
    case aiCanvas = "ac"
    case aiCards = "ak"
    case aiReview = "ar"

    /// `Space [` / `Space ]`: back / forward in the pane's history
    /// (SPEC-NAVEGACAO §1.4).
    case navBack = "["
    case navForward = "]"
    /// `Space h` / `Space H` (the editor's hint mode; `f`/`F` are vim's).
    case hints = "h"
    case hintsSplit = "H"
    /// `Space w N` / `Space w T`: a new window, the pane's note in one.
    case windowNew = "wN"
    case windowNote = "wT"

    public var isAI: Bool { [.aiAsk, .aiSummarize, .aiDocument, .aiCanvas, .aiCards, .aiReview].contains(self) }

    /// The project sheet's view, for `Space P …`.
    public var projectView: (view: String, plan: Bool)? {
        switch self {
        case .project: return ("home", false)
        case .projectBacklog: return ("backlog", false)
        case .projectPlan: return ("backlog", true)
        case .projectSprint: return ("sprint", false)
        case .projectRoadmap: return ("roadmap", false)
        case .projectIssues: return ("issues", false)
        case .projectReports: return ("reports", false)
        case .projectSplit: return ("home", false)
        case .projectBacklogSplit: return ("backlog", false)
        case .projectSprintSplit: return ("sprint", false)
        case .projectRoadmapSplit: return ("roadmap", false)
        case .projectIssuesSplit: return ("issues", false)
        case .projectReportsSplit: return ("reports", false)
        default: return nil
        }
    }

    /// `Space P o …`: open the project tab in a vertical split.
    public var projectSplitOpen: Bool { rawValue.hasPrefix("Po") }

    /// The create dialog, for `Space n p/s/m/e/i`.
    public var projectCreate: String? {
        switch self {
        case .newProject: return "project"
        case .newSprint: return "sprint"
        case .newMilestone: return "milestone"
        case .newEpic: return "epic"
        case .newIssue: return "issue"
        default: return nil
        }
    }

    /// Commands that only read (no note.create needed to run them).
    public var readOnly: Bool {
        isNavigation || self == .issueProps || self == .comments || self == .agenda || self == .calendar || self == .today || self == .newDaily || self == .copyHeadingLink || self == .goHome
            || projectView != nil || self == .aiAsk || self == .aiSummarize || self == .aiReview
    }

    /// Navigation, hints and windows: no note.create, no book needed.
    public var isNavigation: Bool {
        [.navBack, .navForward, .hints, .hintsSplit, .windowNew, .windowNote].contains(self)
    }

    /// Needs the focused editor's caret (`Space i t`, `t n`, `t t`).
    public var editorOnly: Bool { self == .insertTemplate || self == .promoteTask || self == .toggleTask || self == .aiCards }

    /// Needs `note.create` (the palette runs the others with `note.edit`
    /// or less; their handlers check the rest).
    public var needsCreate: Bool {
        !readOnly && self != .insertTemplate && self != .toggleTask && self != .aiCards && self != .aiDocument
    }

    /// Runs with no book open (Início is not a book's).
    public var needsBook: Bool { self != .goHome && !isNavigation }

    /// Key hint for palette rows and menus.
    public var hint: String { "␣" + rawValue }

    /// The command a fresh palette query names, if any.
    public static func forPaletteQuery(_ query: String) -> LeaderCommand? {
        // `[` / `]` are one key: the palette runs them on the first letter.
        // `h` / `H` stay searches (they are the editor's leader maps only).
        if query == "[" || query == "]" { return LeaderCommand(rawValue: query) }
        guard query.count >= 2, let c = LeaderCommand(rawValue: query) else { return nil }
        return c

    }
}
