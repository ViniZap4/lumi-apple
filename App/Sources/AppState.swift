import Foundation
import Observation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

/// What the user is doing with the active note — previewing or editing.
public enum NoteDisplayMode: Hashable, Sendable {
    case view
    case edit
}

@Observable
@MainActor
final class AppState {
    /// The theme on now: the saved choice over the system's appearance, the
    /// same in every window.
    var theme: LumiTheme { ThemeCenter.shared.theme(preferences.themeChoice) }

    /// Id of the open *local* book (folder session). Server books use
    /// `selectedRemoteVaultID`.
    var selectedVaultID: String?
    /// Path (vault-relative) of the currently selected note. Stored as a
    /// string so it survives across selection changes without holding a
    /// reference into the lazy folder tree. `nil` means no note open.
    var selectedNoteID: String?

    /// Currently selected note's lightweight handle. Set by tree row taps
    /// (or quick-switcher selection); read by the detail view to drive the
    /// editor load. Holding the entry here means the detail view doesn't
    /// have to scan the lazy tree to resolve a selection.
    var selectedEntry: NoteEntry?

    /// Read-vs-edit toggle for the currently open note. Lives on AppState
    /// so the global toolbar (RootView) and the note view share a single
    /// source of truth; opening a new note resets to `.view` so users
    /// always land in the preview pane first.
    var editorMode: NoteDisplayMode = .view

    /// What changes while you type (vim modes and statuses, pending
    /// keys) lives in its own store; the properties below forward to it.
    let editorStatus = EditorStatusStore()

    /// Live vim engine mode for the currently open note. Surfaced to the
    /// toolbar's VimModeBadge so the user sees NORMAL / INSERT / VISUAL /
    /// COMMAND from anywhere in the chrome.
    var liveVimMode: VimMode {
        get { editorStatus.liveVimMode }
        set { editorStatus.liveVimMode = newValue }
    }

    /// Live editor status (mode, pending keys, recording, leader maps) —
    /// drives the command legend and the status line.
    var liveVimStatus: VimStatus {
        get { editorStatus.liveVimStatus }
        set { editorStatus.liveVimStatus = newValue }
    }

    /// Keys pending in the explorer / reader keymap (`g`, `z`, a count),
    /// for the legend's which-key completions.
    var shellPending: String {
        get { editorStatus.shellPending }
        set { editorStatus.shellPending = newValue }
    }

    /// Notes scanned from the currently selected vault. Cached here so the
    /// detail view can resolve a selection by id without re-walking the disk.
    /// (Legacy field — the lazy tree replaces it for new flows but a few
    /// places still read it; cleanup pending.)
    var notes: [Note] = []

    /// Active vault session — keeps security-scoped access alive while a vault
    /// is selected. Nil when no vault is open.
    var session: VaultSession?

    /// Editor state of the primary pane's local note. It comes from the
    /// local document pool (`localDocs`), so a split pane on the same note
    /// edits the very same buffer.
    var editor = EditorState()

    /// The open book's settings (daily notes, templates folder, folder
    /// rules, task statuses): `.lumi/book.yaml` or the server's
    /// `GET /api/vaults/:vault/settings`. Mirrored into
    /// `OpsLive.activeBook` for planners and renderers.
    var bookSettings = BookDateSettings() {
        didSet {
            if ownsGlobals { OpsLive.activeBook = bookSettings }
            syncExplorerProjectFolders()
        }
    }
    /// The book `bookSettings` was read from; nil while nothing was read.
    var bookSettingsBook: String?
    /// Bumped when the open book's status registry changes (views that
    /// draw statuses re-render).
    var statusRegistryVersion = 0

    /// Every account this device is signed into, keyed by
    /// (server_url, username). One API client per account — there is no
    /// global "current session" (SPEC-LIVROS §2.2).
    let accounts: AccountsStore

    /// Device links with the TUI (SPEC-LIVROS §8.4): requests sessions
    /// the app lacks, and holds TUI requests for the user to approve.
    let linkBroker: DeviceLinkBroker

    /// Shared book registry (`~/.config/lumi/books.yaml`).
    let books: BooksRegistry

    /// Per-account feeds, catch-up and per-book sync status.
    let sync: BooksSyncEngine

    /// Presentation flags for the books UI.
    var showAddServer: Bool = false
    var showManageBooks: Bool = false
    /// The local book being linked to a server ("Ligar a um servidor…").
    var linkServerBook: Book?
    var showNewBook: Bool = false
    var showBookSwitcher: Bool = false
    /// Prefilled server for "Sign in" from a book row/status popover.
    var signInPrefill: AccountKey?
    /// The account the MFA settings row opens on (an enrolment-only
    /// sign-in, SPEC-ENTERPRISE §13.3); taken once by the row.
    var mfaFocusAccount: AccountKey?
    /// The "Aprovar login de dispositivo" sheet (LUMI-343,
    /// SPEC-ENTERPRISE §11.7): the palette command or `lumi://device`.
    var deviceApproval: DeviceApprovalModel?

    /// Active book id (mirrors `books.activeBookID`, set by selection).
    var activeBookID: String? { books.activeBookID }

    /// The account the open server book syncs through.
    var activeAccountKey: AccountKey? {
        guard selectedRemoteVaultID != nil else { return nil }
        return books.activeBook?.accountKey
    }

    var activeAccount: Account? {
        activeAccountKey.flatMap { accounts.account($0) }
    }

    /// Stable per-app-launch identity used as the `clientID` for
    /// presence broadcasts. Different devices for the same user need
    /// distinct clientIDs so peers see them as separate viewers, so
    /// this is a fresh UUID per launch — not derived from the user.
    /// Phase H slice 4.
    let clientID: UUID = UUID()

    /// Server-vault discovery cache (E.1.1). Populated on sign-in via
    /// `remoteVaultsStore.refresh()`; cleared on sign-out.
    let remoteVaultsStore: RemoteVaultsStore

    /// Selection in the sidebar's "server" section. Independent of
    /// `selectedVaultID` (local) — selecting one clears the other so the
    /// detail panel doesn't conflict.
    var selectedRemoteVaultID: UUID?

    /// Slug id of the currently-open server-vault note. Set by tapping a
    /// row in `RemoteVaultDetailView.noteSection`; the content is fetched
    /// lazily into `remoteVaultsStore.openNoteContent`. Mirrors the local
    /// `selectedNoteID` for server notes. Independent of `selectedEntry`
    /// (which is local-vault only).
    var selectedRemoteNoteID: String?

    /// Editor state for the currently-open server note. Reused across
    /// notes — switching notes calls `load(_:)` to repopulate. Saves are
    /// PATCH calls (`LumiAPIClient.updateNote`) instead of atomic disk
    /// writes. Sibling of the local `editor`; the two are independent so
    /// dirty state can persist across local↔server vault switches.
    let remoteEditor = RemoteEditorState()

    /// View / edit toggle for the currently-open server note. Mirrors the
    /// local `editorMode` for server notes. Reset to `.view` on every
    /// note open so users land in preview first.
    var remoteEditorMode: NoteDisplayMode = .view

    /// Persisted user preferences (vim nav, jj/jk mappings, etc.). Read by
    /// views that gate features on user opt-in.
    let preferences: LumiPreferences

    /// This window's slice of the app (SPEC-NAVEGACAO §5): the first
    /// window is the primary (it saves the layout, runs the watchers and
    /// the reminders); later ones share the process-wide services but own
    /// their layout, histories, panel, explorer and open note.
    @ObservationIgnored var isPrimaryWindow = true
    /// Where this window started (calm start, a note, a loose file).
    @ObservationIgnored var windowSeed: WindowSeed = .calm
    #if canImport(AppKit)
    @ObservationIgnored weak var hostWindow: NSWindow?
    #endif

    /// Whether the Settings sheet is presented. Lives on AppState so the
    /// Cmd+, keyboard shortcut (defined on the App-level Scene) and the
    /// toolbar button share state without dueling `@State` containers.
    var showSettings: Bool = false
    /// The open settings screen's model: its keys go to the status bar.
    var settingsScreen: SettingsScreenModel?
    /// A settings deep link waiting for the screen (`:settings ia`,
    /// `lumi://settings/editor.vim`); the tick re-triggers an open screen.
    var settingsLink: SettingsUI.Link?
    var settingsLinkTick = 0
    /// Bumped when values changed behind the screen (palette, file watcher).
    var settingsRevision = 0
    /// "Criar token de agente" asked from the screen or the palette.
    var aiTokenCreatePending = false
    @ObservationIgnored var settingsWatcher: SettingsFileWatcher?

    /// Column visibility for the navigation split. Default is
    /// `.detailOnly` so the app opens straight onto the home pane (ASCII
    /// logo + vault picker) like the TUI / web clients. Users can pop
    /// the sidebar open with the toolbar toggle or the standard
    /// ⌥⌘S shortcut.
    var columnVisibility: NavigationSplitViewVisibility = .detailOnly

    /// Bumped by `performYank()` whenever `y` or ⌘C fires in read mode.
    /// The read pane observes this via `.onChange` and runs a brief
    /// flash animation so the user gets visual confirmation of the copy
    /// (mirrors Neovim's `vim.highlight.on_yank()`). `nil` means no yank
    /// has fired yet — the read pane treats nil → non-nil as the first
    /// flash trigger.
    var yankFlashAt: Date?

    /// Shared scroll coordinator for the read pane. Living here (rather
    /// than only inside ReadModeScroll's @State) gives the App-init
    /// NSEvent monitor a stable target to call into, even when the
    /// view tree hasn't constructed ReadModeScroll yet.
    let readCoordinator = ReadModeCoordinator()
    /// Permanent NSEvent monitor for read-mode scroll keys. Installed
    /// during AppState init — which is App-struct @State init time —
    /// so we beat SwiftUI's sidebar / List typeahead monitors into the
    /// NSEvent dispatch order. Marked private; only its lifetime
    /// matters here.
    #if canImport(AppKit)
    #endif

    // MARK: Shell (explorer, palette, help, book settings)

    /// Explorer for the open book (miller columns over the note tree).
    let explorer = ExplorerModel()
    /// Command palette (⌘K, `space`; `space ;` = command mode).
    var showPalette = false
    /// `space ;` opened the palette: commands rank before notes.
    var paletteCommandMode = false
    /// Text the palette opens with ("book ", "theme ").
    var paletteSeed = ""
    /// The palette lists only the themes ("Tema…").
    var paletteThemes = false
    /// Folder picker for "Link folder…".
    var showLinkFolder = false
    /// `?` keymap overlay.
    var showHelp = false
    /// Members / roles / invites / audit / rename / delete for the open book.
    var showBookSettings = false
    /// The book settings tab to open on ("Pastas" from the palette).
    var bookSettingsTab: BookSettingsTab = .general
    /// The template picker (SPEC-TEMPLATES §6.2), when open.
    var templatePicker: TemplatePickerRequest?
    /// Agenda / calendar of the open book (SPEC-DATES §7.3).
    let dates = DatesState()
    /// Panes showing Agenda / Calendário instead of their note.
    var paneSurfaces: [PaneLeafID: DatesSurfaceView.Tab] = [:]
    /// Cross-book panes (SPEC-PARTE2 §3.1): the note lists of the other
    /// books panes show (in memory only), their folder sessions (local
    /// books) and their account's stores (server books), kept while a
    /// pane needs them.
    @ObservationIgnored lazy var foreignNotes = ForeignNoteLists(fetch: { [weak self] book in
        guard let self else { return [] }
        return try await self.fetchForeignNotes(book)
    }, fetchSettings: { [weak self] book in
        guard let self else { throw CancellationError() }
        return try await self.fetchForeignSettings(book)
    })
    @ObservationIgnored var foreignSessions: [String: VaultSession] = [:]
    @ObservationIgnored var foreignStores: [String: RemoteVaultsStore] = [:]
    /// Folder watchers of cross-book panes' local books (outside edits).
    @ObservationIgnored var foreignWatchers: [String: BookFolderWatcher] = [:]
    /// Outside edits for readers to flash, by pooled buffer key (cleared
    /// a moment after they land).
    var readerFlashes: [String: MarkdownChangeFlash] = [:]
    @ObservationIgnored var readerFlashSeq = 0
    /// A project create dialog over the shell (no project pane in focus).
    var projectSheet: ProjectSheetModel?
    /// The Projeto note view per pane (Space P … switches its tab).
    @ObservationIgnored var projectPanes: [PaneLeafID: ProjectSheetModel] = [:]
    /// `Space P r` while the project note is still opening in the pane.
    @ObservationIgnored var pendingProjectTab: PendingProjectTab?
    /// `Space P c` while a v2 project note is still opening in the pane.
    @ObservationIgnored var pendingP2View: (path: String, view: P2ViewID)?
    /// Several projects, nothing to go by: the picker.
    var projectPicker: ProjectPickerRequest?
    /// The project last shown per book id (this launch).
    @ObservationIgnored var lastProjectPath: [String: String] = [:]
    /// Projects v2b: the issues of each project (by project.md path, then
    /// issue path) — the chips of its boards and the issue panel.
    var projectIssueIndex: [String: [String: PMIssue]] = [:]
    /// Bumped when an index changed (boards re-read their chips).
    var projectIssueRevision = 0
    @ObservationIgnored var projectIssueLoads: [String: Task<Void, Never>] = [:]
    /// The open local book's folder watch (edits from the TUI, `$EDITOR`,
    /// a file sync refresh the project chips and tabs).
    @ObservationIgnored var bookWatcher: BookFolderWatcher?
    /// Bound books' local folders kept in step with the server (LUMI-254);
    /// primary window only.
    @ObservationIgnored var folderMirrors: FolderMirrorHub?
    /// Local books' writes from the project surfaces, for "Desfazer" / `u`.
    @ObservationIgnored var localChangesets: [String: LocalProjectChangeset] = [:]
    /// The issue note a card just opened (its header morphs in).
    var issueMorphPath: String?
    /// The typed properties rows of an issue note that hold the keyboard
    /// (SPEC-PROPRIEDADES §9: `j`/`k`, `Enter`/`e`, `a`, `d d`, `Esc`).
    var propsFocus: PropsFocus?
    /// The "Vínculos" rows of an issue note that hold the keyboard (SPEC-PROJECTS §3.4).
    var issueLinksFocus: IssueLinksFocus?
    /// The conversation of each pane's note (SPEC-QUADRO-VIVO §10.5).
    var noteConversations: [PaneLeafID: NoteConversation] = [:]
    #if canImport(AppKit)
    /// The editor each pane's sheet took the keyboard from.
    @ObservationIgnored var sheetEditor: [PaneLeafID: SheetEditorRef] = [:]
    #endif
    /// Book members by vault (the `@` suggestions; one fetch per session).
    @ObservationIgnored var propMembers: [String: [String]] = [:]
    /// The calendar / agenda per pane: its cursor (the shared `dates`
    /// cursor follows the focused pane), and the "todos os livros" read.
    var paneCalendarCursors: [PaneLeafID: CalendarCursor] = [:]
    let calendarBooks = CalendarBooksState()
    /// Início (HOME.md): the launch screen across books.
    let inicio = InicioState()
    /// Recents across books on this device (Início; never synced).
    @ObservationIgnored let inicioRecents = InicioRecentsStore.shared
    /// A lumi:// link opened this launch: it wins over "Ao abrir o lumi".
    @ObservationIgnored var launchedByLink = false
    /// "Última nota aberta" at launch and deep links open the book as
    /// "Última nota, no mesmo estado" whatever "Ao abrir um livro" says.
    @ObservationIgnored var bookOpenOverride: BookOpenTarget?
    /// Local notifications for reminders (SPEC-DATES; Shell/Reminders.swift).
    @ObservationIgnored lazy var reminders = ReminderScheduler(app: self)
    /// Small transient message (bottom of the window). Never wraps per
    /// syllable: one or two lines, fixed max width.
    var toast: ShellToast?
    /// Toasts on screen, oldest first (they slide in and stack, max 3).
    var toasts: [ShellToast] = []
    /// Key → action reader for the explorer and reader.
    @ObservationIgnored var keymap = ShellKeymap()
    /// Modo zen (Shell/ZenMode.swift); observable on its own.
    @ObservationIgnored lazy var zen = ZenController(preferences: preferences)
    /// The mounted vim editor (task toggles from the split preview go
    /// through it so its buffer, view and CRDT stay one).
    @ObservationIgnored weak var activeEditor: VimController?
    /// Frames of everything hint mode can label (rows, note bar buttons).
    @ObservationIgnored let hintRegistry = HintRegistry()
    /// The key that started hint mode was `F` (open in a split).
    @ObservationIgnored var hintElsewhereKey = false
    /// Hint mode (`f` explorer / `F` anywhere): labels on screen.
    var hintSession: HintSession?
    /// Note bar: the title is being renamed inline.
    var renamingTitle = false

    // MARK: Panes (⌃h/j/k/l, ⌃w …)

    /// Pane with keyboard focus; nil = the main area. Resolved against
    /// what is on screen by `focusedPane`.
    var paneFocus: PaneID?
    /// For `⌃w p`.
    @ObservationIgnored var previousPane: PaneID?
    /// Keyboard cursor in the sidebar's book list.
    var sidebarCursor = 0
    /// ⌃h opened the hidden sidebar: leaving it closes it again.
    @ObservationIgnored var sidebarAutoShown = false
    /// The open editor's split (preview focus, keyboard reading).
    @ObservationIgnored weak var activeSplit: SplitScrollSync?
    /// Keyboard scrolling of the focused split preview.
    let previewCoordinator = ReadModeCoordinator()

    // MARK: Note area layout

    /// The note area's pane tree (one note pane, optionally with its
    /// split preview). Remembered per book on this device.
    var noteLayout = PaneTree()
    /// Pane-local back / forward history (SPEC-NAVEGACAO §1), memory only.
    var paneHistory: [PaneLeafID: NavHistory] = [:]
    @ObservationIgnored var navApplying = false
    /// A loose folder / file's book: never in `books.yaml`, never saved
    /// (SPEC-NAVEGACAO §7).
    var ephemeralBook: Book?
    /// The loose file this bookless window shows (nil: a book or a loose folder).
    var looseFile: LooseFile.Info?
    @ObservationIgnored var looseFormat = LooseFile.Format(bom: false, crlf: false)
    /// The v2 project views mounted in panes (the panel's keys and docking).
    @ObservationIgnored var p2Models: [PaneLeafID: P2ViewModel] = [:] {
        didSet {
            let leaves = Set(p2Models.keys)
            if leaves != contextLegendLeaves { contextLegendLeaves = leaves }
        }
    }
    /// The panes whose own keys lead the status bar (a mounted project
    /// view). Observed, unlike `p2Models`, so the legend refreshes when a
    /// project pane registers or leaves.
    private(set) var contextLegendLeaves: Set<PaneLeafID> = []
    /// "início do histórico" / "fim do histórico" for 1.2 s.
    var navNotice: String?
    @ObservationIgnored var navNoticeToken = 0
    @ObservationIgnored let layoutStore = PaneLayoutStore.shared

    // MARK: Splits (SPEC-PARTE2 §2–§4)

    /// A secondary note pane has the keyboard. nil = the primary pane (or
    /// the sidebar, per `paneFocus`).
    var secondaryFocus: PaneLeafID?
    /// Vim status of each secondary pane's editor (status line, legend).
    /// Reads every pane; per-pane views use `editorStatus.pane(_:)`.
    var paneVim: [PaneLeafID: VimStatus] {
        get { editorStatus.allPanes }
        set { editorStatus.allPanes = newValue }
    }
    /// Mounted editors of secondary panes.
    @ObservationIgnored var paneEditors: [PaneLeafID: WeakVimController] = [:]
    /// Caret offset for the next Source editor a pane mounts (canvas
    /// "Abrir Source" on a JSON error).
    @ObservationIgnored var pendingSourceJumps: [PaneLeafID: Int] = [:]
    /// Keyboard scrolling of secondary readers.
    @ObservationIgnored var paneReaders: [PaneLeafID: ReadModeCoordinator] = [:]
    /// Pane frames in window coordinates (a click focuses the pane).
    @ObservationIgnored var paneGlobalFrames: [PaneLeafID: CGRect] = [:]
    #if os(macOS)
    /// Exact AppKit geometry of the mounted panes (click-to-focus).
    @ObservationIgnored let paneProbes = PaneProbeRegistry()
    #endif
    /// Learned note kinds (kanban frontmatter) by book path.
    var noteKindCache: [String: NoteKind] = [:]
    /// Learned per-type icons (project, issue by type, cycle, release…)
    /// by book path, read from the same cached head as the kind.
    var noteIconCache: [String: LumiIcon] = [:]
    /// The tone of a learned kind (SPEC-CORES-TIPOS §4/§5), by book path;
    /// absent = the icon's default tone.
    var noteToneCache: [String: String] = [:]
    @ObservationIgnored var noteKindPending: Set<String> = []
    /// Paths whose kind came with the note list's `meta` (it wins over
    /// what the index learned elsewhere, LUMI-273).
    @ObservationIgnored var serverKindPaths: Set<String> = []
    /// Bound books whose projects index was read once for the kind index.
    @ObservationIgnored var kindProbedVaults: Set<UUID> = []
    /// The open folder style picker (`s` on a folder, SPEC-CORES-TIPOS
    /// §7.5); its list previews live on every folder surface.
    var folderPick: FolderStylePick?
    /// The picker opened for someone without `vault.manage`: it shows the
    /// style and why it cannot change.
    var folderPickReadOnly = false
    var folderPickSaving = false
    /// The last folder move whose styles are following it.
    @ObservationIgnored var folderFollow: Task<Void, Never>?
    /// The open board / canvas is in Edit (not Reading) — SPEC-PARTE2 §5a.
    var structuredEditing = false
    /// A note row from the explorer is being dragged (its path).
    var noteDrag: String?
    @ObservationIgnored var noteDragWatch: Task<Void, Never>?
    /// Where that drag would land: pane and zone (edge highlight).
    var paneDrop: PaneDropTarget?
    /// For `⌃w p` across panes.
    @ObservationIgnored var previousSlot: FocusSlot?
    /// Local notes open in panes: one `EditorState` per note, shared.
    /// Shared across windows per book root: the same local note in two
    /// windows is one buffer (`SharedSessionPools`).
    @ObservationIgnored static let sharedLocalDocs = SharedSessionPools<EditorState>()
    @ObservationIgnored private let detachedDocs = SessionPool<String, EditorState>()
    @ObservationIgnored private var docsRoot: String?
    var localDocs: SessionPool<String, EditorState> {
        if let root = docsRoot { return Self.sharedLocalDocs.pool(forRoot: root) }
        return detachedDocs
    }
    /// Book switch / close: this window leaves the old root's pool; only
    /// the last window on it clears the documents.
    func resetLocalDocs() {
        if let root = docsRoot {
            if Self.sharedLocalDocs.leave(root: root) { Self.sharedLocalDocs.pool(forRoot: root).clear() }
            docsRoot = nil
        }
        detachedDocs.clear()
    }
    /// Book index behind editor suggestions (`AppState+Suggest`).
    @ObservationIgnored let suggestStore = SuggestIndexStore()
    /// One fan-out per live session so several editors can share it.
    @ObservationIgnored var fanouts: [ObjectIdentifier: DocumentFanout] = [:]
    /// Each mounted editor's handle on its fan-out (held strongly here:
    /// editors hold their document weakly).
    @ObservationIgnored var fanoutViews: [String: DocumentFanout.View] = [:]
    /// Key handlers of the boards / canvases on screen, per pane, owned
    /// by the host that registered them: a swap (Reading ⇄ Edit, another
    /// note) mounts the new host before the old one leaves.
    /// True while a view replays keys to the shell (its sink is skipped).
    @ObservationIgnored var shellSinkBypass = false
    @ObservationIgnored var structuredKeySinks = OwnedSlots<PaneLeafID, (StructuredKey) -> Bool>()
    /// Session handles structured hosts hold (released with the host).
    @ObservationIgnored var noteViewHandles: [String: NoteViewSession] = [:]

    /// The floating explorer (`-`, `<leader>e`, `:explore`) — the only
    /// navigation inside a book (SPEC-PARTE2 §2).
    var showFloatingExplorer = false
    /// The book switcher under the chip (`gb`, a click on the chip, `h`
    /// at the explorer's root); nil while closed.
    var bookSwitcher: BookSwitcher?
    /// The chip's frame in the shell's hint space (the dropdown hangs
    /// under it).
    var bookChipFrame: CGRect = .zero
    @ObservationIgnored let chipProbe = ChipProbeHandle()
    /// Last known note count per book (shown in the book switcher).
    var bookNoteCounts: [String: Int] = [:]
    /// "No dead ends": brings the explorer up whenever the open book
    /// arrives at showing nothing (AppState+EmptyBook).
    @ObservationIgnored var emptyBookGuard = EmptyBookGuard()
    /// The server book whose note list `selectBook` is still loading.
    var bookLoading: String?
    @ObservationIgnored var floatingReturnSlot: FocusSlot?
    /// Last opened note and recents, per book, on this device.
    @ObservationIgnored let bookMemory = BookMemoryStore.shared
    /// Shared-element open: the explorer row the note grows from (shell
    /// coordinates) — drawn as a morphing ghost for one transition.
    var openMorph: OpenMorph?
    /// Shell-space frames of the rows of the floating explorer.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    /// Bumped on every remote change to the open book (sync dot pulse).
    var remotePulse = 0

    /// The hover link preview card.
    var hoverCard: HoverCardState?
    @ObservationIgnored var hoverIntentStore: HoverIntent<HoverRequest>?
    @ObservationIgnored let hoverCoordinator = ReadModeCoordinator()
    @ObservationIgnored var hoverReturnSlot: FocusSlot?
    @ObservationIgnored var hoverPendingCtrlW = false
    /// Scroll travelled outside the card since it showed (§4.1 rule 3).
    @ObservationIgnored var hoverScrollAccum: CGFloat = 0
    /// The heading / block the shown hover card's link names.
    @ObservationIgnored var hoverAnchor: String?
    /// The hovered note's full text (links inside the card resolve
    /// against it).
    @ObservationIgnored var hoverRawText: String?
    /// The open book's link index (ambiguous-wikilink notices).
    @ObservationIgnored var linkBookIndex: LinkBookIndex?
    /// Link kind resolution per book ("" = the open book), with the
    /// revision that names its path list (SPEC-CORES-TIPOS §8).
    @ObservationIgnored var linkKindIndexes: [String: (rev: Int, index: LinkKindIndex)] = [:]
    @ObservationIgnored var linkKindRev = 0
    @ObservationIgnored var linkKindsPostPending = false
    /// The hover card whose heading / block target was already scrolled
    /// to (once per card).
    @ObservationIgnored var hoverRevealed: UUID?
    /// Size of the shell the card is placed in (the overlay reports it).
    @ObservationIgnored var hoverShellSize: CGSize = CGSize(width: 1200, height: 800)

    // MARK: Offline

    /// Sign out / remove account while offline edits are pending.
    var accountActionPrompt: AccountActionPrompt?
    /// Offline texts that could not be synced (access ended, upload failed):
    /// export or discard.
    var recovery = RecoveryQueue()
    var unreadPrompt: UnreadPrompt?
    var withheldPrompt: WithheldPrompt?
    var switchPrompt: SwitchPrompt?
    var bookLeavePrompt: BookLeavePrompt?
    /// The theme credits in Sobre are open.
    var showThemeCredits = false
    /// "Adicionar tema…": choosing the file, then what it holds, shown
    /// before anything is saved.
    var showThemeImporter = false
    var themeDraft: ThemeDraft?
    /// "Textos não enviados" over the panes (nil: closed).
    var unsentList: UnsentListModel?
    /// The link converter / note.move preview (CONTRACT links §3, §4).
    var linksPrompt: LinksPrompt?

    // MARK: AI agents (SPEC-AI: confirmations, book policy banner)

    /// Agent writes waiting for this person (`ai.confirm`).
    let aiConfirmations: AIConfirmationQueue
    /// Comments and captured issues not sent yet, of every account.
    let unsent: UnsentCenter
    @ObservationIgnored var unsentTicker: Task<Void, Never>?
    /// The Mac's own AI (SPEC-AI R2): settings, `ga`, the panel.
    let inAppAI = InAppAI()
    /// Book policy per book id (bound books), for the banner.
    var aiPolicies: [String: AIPolicyView] = [:]
    @ObservationIgnored var aiTicker: Task<Void, Never>?

    /// `parent`: another window's state whose accounts, books, sync engine,
    /// preferences and AI queue this window shares (a new window never
    /// mirrors it: layout, histories, panel and the open note are its own).
    init(sharing parent: AppState? = nil) {
        let accounts = parent?.accounts ?? AccountsStore()
        let books = parent?.books ?? BooksRegistry(bookmarks: SwiftDataBookmarkStore(context: LumiApp.sharedContainer.mainContext))
        self.accounts = accounts
        self.linkBroker = parent?.linkBroker ?? DeviceLinkBroker(store: accounts)
        self.books = books
        self.sync = parent?.sync ?? BooksSyncEngine(accounts: accounts, registry: books)
        self.preferences = parent?.preferences ?? LumiPreferences()
        self.isPrimaryWindow = parent == nil
        self.unsent = parent?.unsent ?? UnsentCenter(store: .shared)
        // Decisions go out with the account's own session (client kind
        // apple), never with an agent token.
        self.aiConfirmations = parent?.aiConfirmations ?? AIConfirmationQueue { key, id, approve in
            guard let client = accounts.client(for: key) else { throw LumiAPIError.unauthorized }
            return try await client.decideAIConfirmation(id: id, approve: approve)
        }
        // Placeholder client until a bound book selects its account's.
        self.remoteVaultsStore = RemoteVaultsStore(client: LumiAPIClient())
        // Offline editing of server books: per-note replicas on disk
        // (only where a local CRDT exists).
        if LumiCRDT.isSupported { remoteVaultsStore.replicaStore = .shared }
        #if canImport(AppKit)
        // Silence the system beep app-wide. Method-swizzles
        // NSResponder.noResponderFor(_:) to a no-op so AppKit's
        // responder-chain dead-end doesn't ring NSBeep. The previous
        // attempts (NSEvent monitor returning nil) were racing
        // SwiftUI's internal monitors that beeped *before* yielding.
        BeepSilencer.install()
        AppWindows.shared.installKeyRouter()
        #endif
        if parent == nil {
            startSettingsWatcher()
            // Before the first frame, which draws with the person's theme.
            ThemeCenter.shared.library.start(using: Set([preferences.themeDark, preferences.themeLight].compactMap(\.self)))
        }
        tellTextsSetAside(by: remoteVaultsStore)
        hidesWaiting(in: remoteVaultsStore)
        explorer.onRecovery = { [weak self] back, stuck in
            let text = (back.isEmpty ? [] : [L("links.move.recovered", back.joined(separator: ", "))])
                + (stuck.isEmpty ? [] : [L("links.move.not_recovered", stuck.joined(separator: ", "))])
            self?.showToast(text.joined(separator: " "), tone: stuck.isEmpty ? .info : .warning)
        }
        NoteViewHooks.registerBuiltIns()
        // Kick the math/diagram render service awake at launch so the
        // hidden KaTeX/Mermaid WebView finishes loading scripts in
        // the background while the user navigates. By the time the
        // first math note opens, the service is ready to render
        // immediately instead of paying ~150–300 ms of script-load
        // latency on the first request.
        MathRenderService.shared.prewarm()
    }

    // MARK: Books

    /// Load accounts, import legacy vaults once, reconcile and start feeds.
    /// Called once at launch from RootView.
    func bootstrapBooks(legacyRecords: [LegacyVaultSnapshot]) async {
        guard isPrimaryWindow else {
            await bootstrapSecondaryWindow()
            return
        }
        books.importIfNeeded(records: legacyRecords)
        books.reload()
        // before the accounts: one may have left while the app was closed
        wireOfflineHooks()
        accounts.load()
        startSharedLogin()
        books.startWatching()
        sweepTraces()
        startUnsent()
        wireAI()
        installGlobalHooks()
        // The feed's catch-up reaches every window (each has its own stores).
        sync.knownNotes = { bookID in
            AppWindows.shared.all.reduce(into: []) { $0.formUnion($1.knownNotes(bookID)) }
        }
        sync.lastSeen = { bookID in
            AppWindows.shared.all.reduce(into: [:]) { $0.merge($1.lastSeen(bookID)) { $0.joined($1) } }
        }
        sync.onNotesChanged = { [weak self] bookID, outcome in
            for window in AppWindows.shared.all { window.notesChanged(bookID, outcome) }
            self?.folderMirrors?.trigger(bookID)
        }
        sync.onFoldersChanged = { [weak self] bookID in self?.folderMirrors?.foldersChanged(bookID) }
        startFolderMirrors()
        sync.hideWaiting(withheld: (remoteVaultsStore.replicaStore ?? .shared).withheldKeys())
        reminders.start()
        await finishLaunch()
    }

    /// The notes of a book that this window lists, holds open or keeps offline.
    func knownNotes(_ bookID: String) -> Set<String> {
        guard let book = books.book(bookID), let vault = book.vaultUUID else { return [] }
        return stores(of: bookID).reduce(into: []) { $0.formUnion($1.knownNotes(account: book.accountKey, vaultID: vault)) }
    }

    /// When the notes that this window knows of were last there.
    func lastSeen(_ bookID: String) -> [String: NoteSeen] {
        guard let book = books.book(bookID), let vault = book.vaultUUID else { return [:] }
        return stores(of: bookID).reduce(into: [:]) { $0.merge($1.lastSeen(account: book.accountKey, vaultID: vault)) { $0.joined($1) } }
    }

    /// The stores of this window that may hold notes of a book: the open
    /// book's, and the one of its panes beside another book.
    func stores(of bookID: String) -> [RemoteVaultsStore] {
        [remoteVaultsStore] + (foreignStores[bookID].map { [$0] } ?? [])
    }

    /// What waits for the server's answer is in no list of the store.
    func hidesWaiting(in store: RemoteVaultsStore) {
        store.waitingNotes = { [weak self] vault in
            guard let self, let book = self.books.book(vaultID: vault.uuidString.lowercased()) else { return [] }
            return self.sync.waitingNotes(book.id)
        }
        store.bookSeq = { [weak self] vault in
            guard let self, let book = self.books.book(vaultID: vault.uuidString.lowercased()) else { return nil }
            let at = self.sync.cursor(book.id)
            return at > 0 ? at : nil
        }
    }

    /// One book's notes changed on the feed: this window's stores follow.
    func notesChanged(_ bookID: String, _ outcome: CatchUpOutcome?) {
        guard let book = books.book(bookID), let vault = book.vaultUUID else { return }
        // A cross-book pane of that book refreshes its list (§3.1).
        crossBookNotesChanged(bookID)
        if bookID == openBook?.id {
            remotePulse &+= 1
            transclusionsMayHaveChanged()
        }
        // Notes hidden by a folder rule leave first (SPEC-ENTERPRISE §8.8).
        let accessPass = outcome.map { $0.foldersChanged || !$0.accessChanges.isEmpty || !$0.replaced.isEmpty || !$0.waiting.isEmpty || !$0.closing.isEmpty } ?? false
        let pathsByID = accessPass && remoteVaultsStore.selectedVaultID == vault
            ? Dictionary(remoteVaultsStore.notes.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a }) : [:]
        var lost = Set<String>(), stillOpen = Set<String>(), stillWithheld = Set<String>()
        for store in stores(of: bookID) {
            lost.formUnion(store.applyAccessChanges(outcome, account: book.accountKey, vaultID: vault))
            stillOpen.formUnion(store.stillOpen)
            // A later one may have moved what an earlier one could not.
            stillWithheld = store.stillWithheld
        }
        if !(stillOpen.isEmpty && stillWithheld.isEmpty) { sync.notDone(bookID, open: stillOpen, withheld: stillWithheld) }
        if !lost.isEmpty {
            refreshPendingReplicas()
            showToast(L("sync.access.notes_hidden", lost.count), tone: .warning)
        }
        // ...one nobody can say anything about yet goes too, and what was
        // written in it is kept.
        let unseen = outcome.map { $0.waiting.union($0.closing) } ?? []
        if !unseen.isEmpty { refreshPendingReplicas() }
        // Once, however many windows had it open: the last one knows of all.
        let all = AppWindows.shared.all
        if all.last === self, outcome?.restored != true, let closing = outcome?.closing, !closing.isEmpty {
            let open = all.reduce(into: Set<String>()) { for store in $1.stores(of: bookID) { $0.formUnion(store.stillOpen) } }
            let n = closing.subtracting(open).count
            if n > 0 { (AppWindows.shared.front ?? self).showToast(L("sync.access.notes_waiting", n), tone: .warning) }
        }
        // The server went back to a backup: nothing left this device, and
        // what it lacks is in the list, to send one by one.
        if outcome?.restored == true {
            refreshPendingReplicas()
            reloadUnsentList()
            if all.last === self {
                let n = (remoteVaultsStore.replicaStore ?? .shared).pending(account: book.accountKey, vaultID: vault).count { sync.lackingNotes(bookID).contains($0.key.noteID) }
                let front = AppWindows.shared.front ?? self
                front.showToast(L("sync.restored.notice", n), tone: .warning, action: n > 0 ? unsentListAction : nil)
            }
        }
        // ...and are simply absent from Início's recents too
        if accessPass {
            let keeping = outcome?.foldersChanged == true ? outcome.flatMap { o in
                o.fullList.map { Set($0.map(\.path)).union(o.unsure.compactMap { pathsByID[$0] }) }
            } : nil
            inicioRecents.forgetHidden(book: bookID, paths: Set(lost.union(unseen).compactMap { pathsByID[$0] }), keeping: keeping)
            if inicioVisible { reloadInicio() }
        }
        // a rule changed: the locks follow (`vault.updated{fields:["folders"]}`)
        if outcome?.foldersChanged == true, remoteVaultsStore.selectedVaultID == vault {
            Task { await remoteVaultsStore.reloadFolderRules(vaultID: vault) }
        }
        Task { await remoteVaultsStore.applyCatchUp(outcome, vaultID: vault) }
        // Dates: the open agenda and the reminder plan follow the feed.
        if bookID == openBook?.id, dates.isOpen { reloadAgenda(soon: true) }
        if inicioVisible {
            let cache = inicio.cache
            Task { await cache.invalidate(bookID) }
            loadInicioToday(soon: true)
        }
        if isPrimaryWindow { reminders.replanSoon() }
    }

    /// A window other than the first (SPEC-NAVEGACAO §5): the services are
    /// running already; this one only starts where its seed says.
    func bootstrapSecondaryWindow() async {
        wireAI()
        installGlobalHooks()
        switch windowSeed {
        case .calm:
            showInicio()
        case let .book(id):
            if let book = books.book(id) { await selectBook(book, markOpened: false) } else { showInicio() }
        case let .note(id, path):
            if let book = books.book(id) {
                await selectBook(book, markOpened: false, explore: false)
                if !openNote(atPath: path, edit: false) { openFloatingExplorer() }
            } else {
                showInicio()
            }
        case let .looseFile(url):
            openLooseFile(url)
        case let .looseFolder(url):
            openLooseFolder(url)
        }
    }

    /// First window: where the app opens.
    private func finishLaunch() async {
        // "Ao abrir o lumi" (HOME.md): Início by default; a deep link that
        // arrived first keeps its target.
        if launchedByLink {
            // handleOpenURL already opened the book / note.
        } else if preferences.onLaunch == .home {
            showInicio()
        } else if let active = books.activeBook {
            bookOpenOverride = .lastNote
            await selectBook(active, markOpened: false)
            bookOpenOverride = nil
        } else {
            showInicio()
        }
        await sync.syncAccounts()
        syncFolderMirrors()
    }

    /// Accounts changed (sign in/out/remove): restart feeds and reconcile.
    func accountsChanged() async {
        await sync.syncAccounts()
        sendUnsent()
        syncFolderMirrors()
        // Cross-book panes of a signed-out account close (§3.1).
        syncCrossBookPanes()
        // Início on screen (HOME.md): no book opens behind it on its own.
        if !inicio.shown, let active = books.activeBook, active.kind == .bound, selectedRemoteVaultID == nil {
            await selectBook(active, markOpened: false)
        }
    }

    /// Open a book: local → folder session; bound → server vault through
    /// its own account's client.
    func selectBook(_ book: Book, markOpened: Bool = true, explore: Bool = true) async {
        hideInicio()
        bookLoading = nil
        if editor.isDirty { editor.save() }
        selectedNoteID = nil
        selectedEntry = nil
        // Every pane's document belongs to the old book: save and drop.
        editor = EditorState()
        resetLocalDocs()
        fanouts = [:]
        fanoutViews = [:]
        hoverIntentStore?.hide()
        if showFloatingExplorer { showFloatingExplorer = false }
        if selectedRemoteNoteID != nil {
            remoteVaultsStore.closeOpenNote()
            remoteEditor.reset()
            selectedRemoteNoteID = nil
        }
        keymap.reset()
        explorer.prompt = nil
        explorer.pendingDelete = nil
        if book.id != ephemeralBook?.id {
            ephemeralBook = nil
            looseFile = nil
            if markOpened { books.setActive(book.id) } else if books.activeBookID == nil { books.setActive(book.id) }
        }
        restoreLayout(for: book)

        switch book.kind {
        case .local:
            selectedRemoteVaultID = nil
            guard let session = VaultSession.open(book: book, bookmark: books.bookmarks.bookmark(for: book.id)) else {
                setSession(nil)
                explorer.reset()
                selectedVaultID = book.id // shows the "folder unavailable" state
                return
            }
            setSession(session)
            selectedVaultID = book.id
            syncCrossBookPanes()
            explorer.openLocal(root: session.rootURL, showHidden: preferences.explorerShowHidden)
            attachmentBookChanged()
            refreshBookSettings()
            showLastNoteOrHome(book, explore: explore)
        case .bound:
            setSession(nil)
            selectedVaultID = nil
            selectedRemoteVaultID = book.vaultUUID
            sync.openEditor = nil
            syncCrossBookPanes()
            guard let key = book.accountKey, accounts.state(key).isSignedIn,
                  let client = accounts.client(for: key), let vault = book.vaultUUID else {
                explorer.reset()
                remoteVaultsStore.clear()
                return
            }
            // Until the list is in, the backdrop says it is loading and
            // the explorer waits (the book's opening decides after).
            bookLoading = book.id
            defer {
                if bookLoading == book.id { bookLoading = nil }
                if openBook?.id == book.id, !isNoteOpen, !inicio.shown { showLastNoteOrHome(book, explore: explore) }
            }
            explorer.openRemote(vaultID: vault)
            folderMirrors?.trigger(book.id)
            attachmentBookChanged()
            Task { [weak self] in await self?.refreshAIPolicy(book) }
            remoteVaultsStore.setClient(client, account: key)
            refreshBookSettings()
            await remoteVaultsStore.refresh()
            await remoteVaultsStore.selectVault(vault)
            // The explorer needs the whole tree, not the first page.
            var pages = 0
            while remoteVaultsStore.notesHasMore, remoteVaultsStore.selectedVaultID == vault, pages < 200 {
                await remoteVaultsStore.loadMoreNotes()
                pages += 1
            }
            explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
            if !remoteVaultsStore.isOffline, remoteVaultsStore.selectedVaultID == vault {
                // Back online: push closed notes' offline edits and upload
                // conflict copies.
                let store = remoteVaultsStore
                Task { [weak self] in
                    await store.uploadRecoveredNotes()
                    await store.flushPendingReplicas()
                    self?.refreshPendingReplicas()
                }
            }
            refreshPendingReplicas()
        }
    }

    /// ⌃⌘1–9: n is 1-based, in switcher order.
    func selectBook(number n: Int) {
        let list = books.shortcutBooks
        guard n >= 1, n <= list.count else { return }
        let book = list[n - 1]
        Task { await selectBook(book) }
    }

    /// The registry row for whatever is open now.
    var openBook: Book? {
        if let id = selectedVaultID { return books.book(id) ?? (ephemeralBook?.id == id ? ephemeralBook : nil) }
        if let remote = selectedRemoteVaultID { return books.book(vaultID: remote.uuidString.lowercased()) }
        return nil
    }

    /// Keep the sync engine informed of the open note's CRDT phase.
    func publishEditorPhase() {
        refreshPendingReplicas()
        guard let book = openBook, book.kind == .bound, selectedRemoteNoteID != nil else {
            sync.openEditor = nil
            return
        }
        let phase = remoteVaultsStore.openNotePhase
        let pending = remoteVaultsStore.openSession?.hasPendingLocalChanges ?? remoteEditor.isDirty
        sync.openEditor = (book.id, EditorSnapshot(phase: phase, pending: pending && phase != .live))
    }

    /// Replace the active session, closing the previous one to release scope.
    func setSession(_ new: VaultSession?) {
        session?.close()
        session = new
        if let root = new?.rootURL.path, root != docsRoot {
            resetLocalDocs()
            docsRoot = root
            Self.sharedLocalDocs.join(root: root)
        }
        watchLocalBook(new?.rootURL)
    }

    /// Copy the current text selection to the pasteboard and trigger the
    /// read-mode yank flash. Driven by the `y` and ⌘C bindings installed
    /// by `ReadKeyMonitor` when read mode is active. Routes through
    /// `NSApp.sendAction(copy:)` so the standard responder-chain copy
    /// path runs (it picks up the active `.textSelection(.enabled)` Text
    /// view's selection — same code path Cmd-C in any other AppKit text
    /// view uses).
    func performYank() {
        #if canImport(AppKit)
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        #endif
        yankFlashAt = Date()
    }
}
