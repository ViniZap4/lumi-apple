import Foundation
import Observation

/// User-tunable behavior preferences. Persisted to `~/.config/lumi/apple.yaml`
/// via `PreferencesStore` so the file is human-readable and lives alongside
/// the TUI's `config.yaml` (separate file, shared directory — see
/// `ConfigPaths`). UI binds to the shared instance via
/// `@Environment(\.lumiPreferences)` or by stashing one inside an
/// `@Observable` AppState.
///
/// Defaults aim at "smart and unobtrusive": vim-mode features default ON for
/// users who installed lumi (the product's identity is vim-friendly), but
/// every toggle is reachable from the Settings sheet so the choice is
/// reversible.
///
/// Migration: on first construction the store auto-migrates pre-existing
/// `UserDefaults` values (older lumi-apple builds wrote there) into the new
/// yaml file. The migration is one-way and idempotent.
@Observable
@MainActor
public final class LumiPreferences {
    /// j/k move selection, h/l collapse/expand or open, Enter opens. Applies
    /// to the note list when the list (or its enclosing column) has focus.
    public var vimNavigationInList: Bool {
        didSet { store.set(Keys.vimNavInList, vimNavigationInList) }
    }

    /// While typing in insert mode, a `j` followed immediately by another `j`
    /// exits insert mode (deleting the buffered `j`). Common vim plugin.
    public var jjEscapeMapping: Bool {
        didSet { store.set(Keys.jjEscape, jjEscapeMapping) }
    }

    /// In read (view) mode, `j` scrolls down a line and `k` scrolls up.
    /// Mirrors the vim feel without making the read pane an actual editor.
    public var jkScrollInView: Bool {
        didSet { store.set(Keys.jkScroll, jkScrollInView) }
    }

    /// What mode a freshly-opened note lands in.
    public var defaultOpenMode: DefaultOpenMode {
        didSet { store.set(Keys.defaultOpenMode, defaultOpenMode.rawValue) }
    }
    public enum DefaultOpenMode: String, CaseIterable, Identifiable, Sendable {
        case view, edit
        public var id: String { rawValue }
        public var label: String { self == .view ? L("prefs.open_mode.view") : L("prefs.open_mode.edit") }
    }

    /// "Ao abrir o lumi" (HOME.md, owner 2026-12-03): Início (default)
    /// or the last opened note. Same key as the TUI's `config.yaml`
    /// (`on_launch: home|last`). Deep links always open their target.
    public var onLaunch: LaunchTarget {
        didSet { store.set(Keys.onLaunch, onLaunch.rawValue) }
    }

    /// "Ao abrir um livro" (HOME.md): the root navigation (default), the
    /// last note's folder, or the last note in its saved layout. Same key
    /// as the TUI's `config.yaml` (`on_book_open`).
    public var onBookOpen: BookOpenTarget {
        didSet { store.set(Keys.onBookOpen, onBookOpen.rawValue) }
    }

    /// How the editor shows a note: Live Preview (default, web parity)
    /// or Source. Remembered: whatever the user picks last sticks.
    public var editMode: EditMode {
        didSet { store.set(Keys.editMode, editMode.rawValue) }
    }
    public enum EditMode: String, CaseIterable, Identifiable, Sendable {
        case live, source
        public var id: String { rawValue }
        public var label: String { self == .live ? L("prefs.edit_mode.live") : L("prefs.edit_mode.source") }
    }

    /// App-level Reduce Motion (on top of the system setting): no
    /// transforms or fades, only instant state changes (SPEC-PARTE2 §1).
    public var reduceMotion: Bool {
        didSet {
            store.set(Keys.reduceMotion, reduceMotion)
            if reduceMotion, motionLevel != .reduced { motionLevel = .reduced }
            if !reduceMotion, motionLevel == .reduced { motionLevel = .full }
        }
    }

    /// "Movimento: completo | suave | reduzido". `reduced` keeps
    /// `reduceMotion` in sync (older builds read that key).
    public var motionLevel: MotionLevel {
        didSet {
            store.set(Keys.motionLevel, motionLevel.rawValue)
            let reduced = motionLevel == .reduced
            if reduceMotion != reduced { reduceMotion = reduced }
        }
    }

    /// "Largura de leitura": drives `readingWidth`.
    public var readingMeasure: ReadingMeasure {
        didSet {
            store.set(Keys.readingMeasure, readingMeasure.rawValue)
            if readingWidth != readingMeasure.points { readingWidth = readingMeasure.points }
        }
    }

    /// "Densidade" of the explorer and lists.
    public var density: ShellDensity {
        didSet { store.set(Keys.density, density.rawValue) }
    }

    /// "Divisor": how `---` draws (calm hairline by default).
    public var hrStyle: MarkdownHrStyle {
        didSet { store.set(Keys.hrStyle, hrStyle.rawValue) }
    }

    /// "Mostrar ícones de sites nos links": a favicon (from the book's
    /// server) before external links; off → a generic globe.
    public var showLinkFavicons: Bool {
        didSet { store.set(Keys.showLinkFavicons, showLinkFavicons) }
    }

    /// Where a note's open properties grid sits (`issue_props`,
    /// SPEC-QUADRO-VIVO §11.1): `line` (in place of the line; the
    /// default) or `lateral` (a right rail in a wide whole note).
    public var issueProps: String {
        didSet { store.set(Keys.issueProps, issueProps) }
    }

    /// The properties grid is open (`Space v p`), per device and per
    /// context: the issue panel, and a whole note (`props_open_panel`,
    /// `props_open_note`). Closed by default.
    public var propsOpenPanel: Bool {
        didSet { store.set(Keys.propsOpenPanel, propsOpenPanel) }
    }
    public var propsOpenNote: Bool {
        didSet { store.set(Keys.propsOpenNote, propsOpenNote) }
    }

    /// `appearance.kind-tones` "Cores por tipo" (SPEC-CORES-TIPOS §11):
    /// kind icons take their kind's tone; off, the row's colour.
    /// Registry-only row: stored in `settings.yaml` under its id.
    public var kindTones: Bool {
        didSet { store.settings.set(Keys.kindTonesID, .bool(kindTones)) }
    }

    /// `appearance.link-kind-icons` "Ícones nos links internos" (§8, §11):
    /// internal links lead with the kind icon of their target.
    /// Registry-only row: stored in `settings.yaml` under its id.
    public var linkKindIcons: Bool {
        didSet { store.settings.set(Keys.linkKindIconsID, .bool(linkKindIcons)) }
    }

    /// Show gutter line numbers in the vim editor.
    public var showLineNumbers: Bool {
        didSet { store.set(Keys.showLineNumbers, showLineNumbers) }
    }

    /// Show relative line numbers (vim's `relativenumber`) instead of absolute.
    public var relativeLineNumbers: Bool {
        didSet { store.set(Keys.relativeLineNumbers, relativeLineNumbers) }
    }

    /// Show the line numbers in Live Preview too (Source always does).
    public var lineNumbersInLive: Bool {
        didSet { store.set(Keys.lineNumbersInLive, lineNumbersInLive) }
    }

    /// Editor suggestions (links, tags, callouts, fences, frontmatter)
    /// while typing in Source.
    public var suggestInSource: Bool {
        didSet { store.set(Keys.suggestInSource, suggestInSource) }
    }

    /// Editor suggestions while typing in Live Preview.
    public var suggestInLive: Bool {
        didSet { store.set(Keys.suggestInLive, suggestInLive) }
    }

    /// Suggestions v2 sub-toggles (both presentations): words already
    /// used, `/` snippets, closing an opened marker.
    public var suggestWords: Bool {
        didSet { store.set(Keys.suggestWords, suggestWords) }
    }

    public var suggestSnippets: Bool {
        didSet { store.set(Keys.suggestSnippets, suggestSnippets) }
    }

    public var suggestClosers: Bool {
        didSet { store.set(Keys.suggestClosers, suggestClosers) }
    }

    /// Font size for the editor and read pane, in points. Clamped 11…22.
    public var editorFontSize: Double {
        didSet {
            let clamped = max(11, min(22, editorFontSize))
            if clamped != editorFontSize {
                editorFontSize = clamped
                return
            }
            store.set(Keys.editorFontSize, editorFontSize)
        }
    }

    /// Hard cap on how many body lines the three-column browser's preview
    /// pane renders.
    public var previewLines: Int {
        didSet {
            let clamped = [5, 10, 15, 20].min { abs($0 - previewLines) < abs($1 - previewLines) }!  // registry enum
            if clamped != previewLines {
                previewLines = clamped
                return
            }
            store.set(Keys.previewLines, previewLines)
        }
    }

    /// Render the vim normal-mode cursor as a tinted block (default).
    /// Disable to keep just the slim caret like a regular text field.
    public var vimBlockCursor: Bool {
        didSet { store.set(Keys.vimBlockCursor, vimBlockCursor) }
    }

    /// Apply markdown syntax color in the editor.
    public var editorSyntaxColor: Bool {
        didSet { store.set(Keys.editorSyntaxColor, editorSyntaxColor) }
    }

    /// Display the contextual keybinds bar at the bottom of the window.
    /// Off matches a chrome-light reading mode; on mirrors what TUI / web
    /// show by default.
    public var showKeybindsBar: Bool {
        didSet { store.set(Keys.showKeybindsBar, showKeybindsBar) }
    }

    /// Modo zen: no bars at all and hidden traffic lights; the top-left
    /// hot corner reveals them (ZenReveal). Per device.
    public var zenMode: Bool {
        didSet { store.set(Keys.zenMode, zenMode) }
    }

    /// Master switch for vim mode in the edit pane. When off the editor
    /// behaves like a regular text field (system shortcuts, no modal
    /// states, Writing Tools enabled). When on the vim engine drives
    /// every keystroke as before.
    public var vimEnabled: Bool {
        didSet { store.set(Keys.vimEnabled, vimEnabled) }
    }

    /// Animate note-content transitions (open / switch / scroll mode
    /// toggle). Off matches a "snappy IDE" feel; on adds a brief opacity
    /// fade so context shifts are visually obvious.
    public var contentAnimations: Bool {
        didSet { store.set(Keys.contentAnimations, contentAnimations) }
    }

    /// Body font for the read pane. Editor stays monospace.
    public var readingFontFamily: ReadingFontFamily {
        didSet { store.set(Keys.readingFontFamily, readingFontFamily.rawValue) }
    }
    public enum ReadingFontFamily: String, CaseIterable, Identifiable, Sendable {
        case system, serif, monospace
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .system: return L("prefs.font.system")
            case .serif: return L("prefs.font.serif")
            case .monospace: return L("prefs.font.mono")
            }
        }
    }

    /// Scale factor applied to read-mode typography. 1.0 = default; the UI
    /// exposes presets via the toolbar (Small / Default / Large / X-Large).
    /// Clamped to a sane range so it never breaks layout.
    public var readingScale: Double {
        didSet {
            let clamped = max(0.8, min(1.4, readingScale))  // registry range (appearance.reading-scale)
            if clamped != readingScale {
                readingScale = clamped
                return
            }
            store.set(Keys.readingScale, readingScale)
        }
    }

    /// Maximum body width (in pt) for the read pane. Lets users pick a
    /// narrow newspaper-column measure or a wider editor-style layout.
    /// Clamped 520…1100, or `ReadingMeasure.fullWidth` (fill the pane).
    public var readingWidth: Double {
        didSet {
            let clamped = readingWidth >= ReadingMeasure.fullWidth ? ReadingMeasure.fullWidth : max(520, min(1100, readingWidth))
            if clamped != readingWidth {
                readingWidth = clamped
                return
            }
            store.set(Keys.readingWidth, readingWidth)
        }
    }

    /// How the active theme is chosen: always the dark one, always
    /// the light one, or whichever the system asks for.
    public var themeMode: ThemeMode {
        didSet { if !store.set(Keys.themeMode, themeMode.rawValue) { themeSaveFailed = true } }
    }
    /// `appearance.theme-dark` / `-light`: the ids chosen for each
    /// appearance; nil while the person never chose. Registry rows with no
    /// `apple.yaml` key, stored in `settings.yaml` (shared with the terminal).
    public var themeDark: String? {
        didSet { storeTheme(Keys.themeDarkID, themeDark) }
    }
    public var themeLight: String? {
        didSet { storeTheme(Keys.themeLightID, themeLight) }
    }
    private func storeTheme(_ id: String, _ v: String?) {
        // Only an explicit act writes the row: adopting what the file says
        // must not write it back (SPEC-THEMES §8.0).
        guard Self.storedTheme(store, id).map(ExactText.init) != v.map(ExactText.init) else { return }
        let saved = if let v { store.settings.set(id, .string(v)) } else { store.settings.unset(id) }
        if !saved { themeSaveFailed = true }
    }
    /// A theme choice did not reach `settings.yaml`: it holds until the app
    /// closes. Read it with `takeThemeSaveFailed()` after a pick.
    @ObservationIgnored private var themeSaveFailed = false

    /// Whether the last pick was not saved; clears the mark.
    public func takeThemeSaveFailed() -> Bool {
        defer { themeSaveFailed = false }
        return themeSaveFailed
    }
    private static func storedTheme(_ store: PreferencesStore, _ id: String) -> String? {
        guard store.settings.isSet(id), let v = store.settings.value(id).stringValue, !v.isEmpty else { return nil }
        return v
    }

    /// The ids the two theme settings name, in use and as saved (another
    /// app may just have written the file). A theme being added never gets
    /// one of them (SPEC-THEMES §8.1).
    public var namedThemes: Set<String> {
        let rows = [Keys.themeDarkID, Keys.themeLightID]
        let saved = SettingsStore.read(store.settings.fileURL, .shared).file.settings
        return Set(([themeDark, themeLight] + rows.map { Self.storedTheme(store, $0) } + rows.map { saved[$0]?.stringValue }).compactMap(\.self))
    }

    /// The three theme settings as one choice.
    public var themeChoice: ThemeChoice {
        get { ThemeChoice(mode: themeMode, dark: themeDark, light: themeLight) }
        set {
            if themeDark != newValue.dark { themeDark = newValue.dark }
            if themeLight != newValue.light { themeLight = newValue.light }
            if themeMode != newValue.mode { themeMode = newValue.mode }
        }
    }

    /// "Desfazer" after a theme was chosen: back to `before`, "never chose"
    /// included. False: another one was chosen meanwhile, so it stays.
    @discardableResult
    public func undoTheme(from now: ThemeChoice, to before: ThemeChoice) -> Bool {
        guard themeChoice == now else { return false }
        themeChoice = before
        return true
    }

    public enum ThemeMode: String, CaseIterable, Identifiable, Sendable {
        case auto, dark, light
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .auto: return L("prefs.theme_mode.auto")
            case .dark: return L("prefs.theme_mode.dark")
            case .light: return L("prefs.theme_mode.light")
            }
        }
    }

    /// Insert-mode key sequences that act as `<Esc>` (`jk`, `ff`, …).
    /// Same rules as the web client (`EscapeSequences.validate`).
    public var escapeSequences: [String] {
        didSet {
            let clean = EscapeSequences.sanitize(escapeSequences)
            if clean != escapeSequences {
                escapeSequences = clean
                return
            }
            store.set(Keys.escapeSequences, EscapeSequences.encode(escapeSequences))
        }
    }

    /// Milliseconds the vim engine waits for the next key of an escape
    /// sequence. Clamped 100…1000 (web parity).
    public var escapeTimeoutMs: Int {
        didSet {
            let clamped = EscapeSequences.clampTimeout(escapeTimeoutMs)
            if clamped != escapeTimeoutMs {
                escapeTimeoutMs = clamped
                return
            }
            store.set(Keys.escapeTimeout, escapeTimeoutMs)
        }
    }

    /// Soft-wrap long lines in the editor (off = horizontal scroll).
    public var lineWrapping: Bool {
        didSet { store.set(Keys.lineWrapping, lineWrapping) }
    }

    /// Explorer: show dot-files and dot-folders (`.` toggles).
    public var explorerShowHidden: Bool {
        didSet { store.set(Keys.explorerShowHidden, explorerShowHidden) }
    }

    /// Explorer: list the Issues / Ciclos / Releases folders of a
    /// projects-v2 book (`books.explorer.show-project-folders`, off by
    /// default; they stay reachable through search, links and the
    /// project views).
    public var explorerShowProjectFolders: Bool

    /// Explorer: show the preview column (`zp` toggles).
    public var explorerShowPreview: Bool {
        didSet { store.set(Keys.explorerShowPreview, explorerShowPreview) }
    }

    /// Source mode: rendered preview beside the editor (`\p`,
    /// `:preview split`). Off by default, like the web.
    public var splitPreview: Bool {
        didSet { store.set(Keys.splitPreview, splitPreview) }
    }

    /// `⌃h ⌃j ⌃k ⌃l` move focus between panes (sidebar, explorer /
    /// reader / editor, split preview) — vim-tmux-navigator. In the
    /// editor only in normal / visual mode and only when no `.vimrc`
    /// mapping claims the key; `⌃w h/j/k/l` always works.
    public var ctrlHJKLPanes: Bool {
        didSet { store.set(Keys.ctrlHJKLPanes, ctrlHJKLPanes) }
    }

    /// Hovering a note link for ~350 ms shows a preview card
    /// (SPEC-PARTE2 §4). `K` still opens it from the keyboard.
    public var hoverPreviews: Bool {
        didSet { store.set(Keys.hoverPreviews, hoverPreviews) }
    }

    /// Local notifications for reminders (`(@date time)`, SPEC-DATES
    /// §2) of the books on this device. On by default; permission is
    /// asked only when the user first sets a reminder.
    public var remindersEnabled: Bool {
        didSet { store.set(Keys.remindersEnabled, remindersEnabled) }
    }

    /// Leaving the focused split preview puts the editor cursor on the
    /// source line at the top of the preview (the editor viewport follows
    /// the preview's scroll). Off by default (web parity).
    public var previewReturnMovesCursor: Bool {
        didSet { store.set(Keys.previewReturnMovesCursor, previewReturnMovesCursor) }
    }

    /// Split preview: the editor's share of the width (0.25…0.75).
    public var splitPreviewRatio: Double {
        didSet {
            let clamped = ScrollSync.clampRatio(splitPreviewRatio)
            if clamped != splitPreviewRatio {
                splitPreviewRatio = clamped
                return
            }
            store.set(Keys.splitPreviewRatio, splitPreviewRatio)
        }
    }

    /// "Formato dos links": what every link lumi writes looks like
    /// (`[[` accept, `Space y h`/`y b`, drag a note, card promote, canvas).
    /// Markdown (explicit relative path) by default; wiki is Obsidian style.
    /// Same key as the TUI's `config.yaml` (`link_format`).
    public var linkFormat: LinkFormat {
        didSet { store.set(Keys.linkFormat, linkFormat.rawValue) }
    }

    /// "Idioma / Language": automatic (follows the system) or pinned.
    /// Same key and values as the TUI's `config.yaml` (`language`).
    /// Applied live: `L10n` reads it on every lookup and the root view
    /// re-renders on change.
    public var language: LumiLanguage {
        didSet {
            store.set(Keys.language, language.rawValue)
            L10n.preference = language
        }
    }

    /// Per-device `.vimrc` — the safe subset (mappings, leader, a few
    /// `set` options), parsed and never executed (`Vimrc`). Saved to
    /// `~/.config/lumi/apple.vimrc`; editors pick up `parsedVimrc`.
    public var vimrc: String {
        didSet {
            let clean = Vimrc.sanitize(vimrc)
            if clean != vimrc {
                vimrc = clean
                return
            }
            parsedVimrc = Vimrc.parse(vimrc)
            let url = store.vimrcURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(vimrc.utf8).write(to: url, options: .atomic)
        }
    }

    /// `vimrc`, parsed (diagnostics per line, mappings, options).
    public private(set) var parsedVimrc: ParsedVimrc

    private let store: PreferencesStore

    public init(store: PreferencesStore = .shared) {
        self.store = store
        Self.migrateFromUserDefaultsIfNeeded(into: store)
        self.vimNavigationInList = store.bool(Keys.vimNavInList) ?? true
        self.jjEscapeMapping = store.bool(Keys.jjEscape) ?? true
        self.jkScrollInView = store.bool(Keys.jkScroll) ?? true
        let raw = store.string(Keys.defaultOpenMode) ?? DefaultOpenMode.view.rawValue
        self.defaultOpenMode = DefaultOpenMode(rawValue: raw) ?? .view
        self.editMode = EditMode(rawValue: store.string(Keys.editMode) ?? "") ?? .live
        self.onLaunch = LaunchTarget.parse(store.string(Keys.onLaunch))
        self.onBookOpen = BookOpenTarget.parse(store.string(Keys.onBookOpen))
        self.reduceMotion = store.bool(Keys.reduceMotion) ?? false
        self.showLineNumbers = store.bool(Keys.showLineNumbers) ?? false
        self.relativeLineNumbers = store.bool(Keys.relativeLineNumbers) ?? false
        self.lineNumbersInLive = store.bool(Keys.lineNumbersInLive) ?? true
        self.suggestInSource = store.bool(Keys.suggestInSource) ?? true
        self.suggestInLive = store.bool(Keys.suggestInLive) ?? true
        self.suggestWords = store.bool(Keys.suggestWords) ?? true
        self.suggestSnippets = store.bool(Keys.suggestSnippets) ?? true
        self.suggestClosers = store.bool(Keys.suggestClosers) ?? true
        self.editorFontSize = store.double(Keys.editorFontSize) ?? 14
        self.previewLines = store.int(Keys.previewLines) ?? 20
        self.vimBlockCursor = store.bool(Keys.vimBlockCursor) ?? true
        self.editorSyntaxColor = store.bool(Keys.editorSyntaxColor) ?? true
        self.showKeybindsBar = store.bool(Keys.showKeybindsBar) ?? true
        self.zenMode = store.bool(Keys.zenMode) ?? false
        self.vimEnabled = store.bool(Keys.vimEnabled) ?? true
        self.contentAnimations = store.bool(Keys.contentAnimations) ?? true
        let rawFamily = store.string(Keys.readingFontFamily) ?? ReadingFontFamily.system.rawValue
        self.readingFontFamily = ReadingFontFamily(rawValue: rawFamily) ?? .system
        self.readingScale = store.double(Keys.readingScale) ?? 1.0
        let measure = store.string(Keys.readingMeasure).flatMap(ReadingMeasure.init(rawValue:))
            ?? store.double(Keys.readingWidth).map(ReadingMeasure.nearest(to:))
            ?? .medium
        self.readingMeasure = measure
        self.readingWidth = measure.points
        self.density = ShellDensity(rawValue: store.string(Keys.density) ?? "") ?? .comfortable
        self.hrStyle = MarkdownHrStyle(rawValue: store.string(Keys.hrStyle) ?? "") ?? .line
        self.showLinkFavicons = store.bool(Keys.showLinkFavicons) ?? true
        self.issueProps = IssuePropsPlacement(stored: store.string(Keys.issueProps)).rawValue
        self.propsOpenPanel = store.bool(Keys.propsOpenPanel) ?? false
        self.propsOpenNote = store.bool(Keys.propsOpenNote) ?? false
        self.kindTones = store.settings.value(Keys.kindTonesID) != .bool(false)
        self.linkKindIcons = store.settings.value(Keys.linkKindIconsID) != .bool(false)
        var level = MotionLevel(rawValue: store.string(Keys.motionLevel) ?? "") ?? .full
        if (store.bool(Keys.reduceMotion) ?? false) && level == .full { level = .reduced }
        self.motionLevel = level
        self.escapeSequences = EscapeSequences.decode(store.string(Keys.escapeSequences))
        self.escapeTimeoutMs = EscapeSequences.clampTimeout(store.int(Keys.escapeTimeout) ?? EscapeSequences.defaultTimeoutMs)
        self.lineWrapping = store.bool(Keys.lineWrapping) ?? true
        self.explorerShowHidden = store.bool(Keys.explorerShowHidden) ?? false
        self.explorerShowProjectFolders = store.settings.value(Keys.showProjectFoldersID) == .bool(true)
        self.explorerShowPreview = store.bool(Keys.explorerShowPreview) ?? true
        self.splitPreview = store.bool(Keys.splitPreview) ?? false
        self.splitPreviewRatio = ScrollSync.clampRatio(store.double(Keys.splitPreviewRatio) ?? 0.5)
        self.ctrlHJKLPanes = store.bool(Keys.ctrlHJKLPanes) ?? true
        self.hoverPreviews = store.bool(Keys.hoverPreviews) ?? true
        self.remindersEnabled = store.bool(Keys.remindersEnabled) ?? true
        self.previewReturnMovesCursor = store.bool(Keys.previewReturnMovesCursor) ?? false
        self.linkFormat = LinkFormat(rawValue: store.string(Keys.linkFormat) ?? "") ?? .markdown
        let language = LumiLanguage.parse(store.string(Keys.language))
        self.language = language
        L10n.preference = language
        let rawTheme = store.string(Keys.themeMode) ?? ThemeMode.auto.rawValue
        self.themeMode = ThemeMode(rawValue: rawTheme) ?? .auto
        self.themeDark = Self.storedTheme(store, Keys.themeDarkID)
        self.themeLight = Self.storedTheme(store, Keys.themeLightID)
        let rc = (try? String(contentsOf: store.vimrcURL, encoding: .utf8)).map(Vimrc.sanitize) ?? ""
        self.vimrc = rc
        self.parsedVimrc = Vimrc.parse(rc)
    }

    /// Re-reads every preference from the store and applies what changed
    /// (the settings screen wrote an id, or the TUI rewrote `settings.yaml`).
    /// Only differing values are assigned, so unchanged ones never rewrite
    /// the files.
    public func reloadFromStore() {
        store.settings.reload()
        func adopt<T: Equatable>(_ kp: ReferenceWritableKeyPath<LumiPreferences, T>, _ v: T) {
            if self[keyPath: kp] != v { self[keyPath: kp] = v }
        }
        adopt(\.vimNavigationInList, store.bool(Keys.vimNavInList) ?? true)
        adopt(\.jjEscapeMapping, store.bool(Keys.jjEscape) ?? true)
        adopt(\.jkScrollInView, store.bool(Keys.jkScroll) ?? true)
        adopt(\.defaultOpenMode, DefaultOpenMode(rawValue: store.string(Keys.defaultOpenMode) ?? "") ?? .view)
        adopt(\.editMode, EditMode(rawValue: store.string(Keys.editMode) ?? "") ?? .live)
        adopt(\.onLaunch, LaunchTarget.parse(store.string(Keys.onLaunch)))
        adopt(\.onBookOpen, BookOpenTarget.parse(store.string(Keys.onBookOpen)))
        adopt(\.showLineNumbers, store.bool(Keys.showLineNumbers) ?? false)
        adopt(\.relativeLineNumbers, store.bool(Keys.relativeLineNumbers) ?? false)
        adopt(\.lineNumbersInLive, store.bool(Keys.lineNumbersInLive) ?? true)
        adopt(\.suggestInSource, store.bool(Keys.suggestInSource) ?? true)
        adopt(\.suggestInLive, store.bool(Keys.suggestInLive) ?? true)
        adopt(\.suggestWords, store.bool(Keys.suggestWords) ?? true)
        adopt(\.suggestSnippets, store.bool(Keys.suggestSnippets) ?? true)
        adopt(\.suggestClosers, store.bool(Keys.suggestClosers) ?? true)
        adopt(\.editorFontSize, store.double(Keys.editorFontSize) ?? 14)
        adopt(\.previewLines, store.int(Keys.previewLines) ?? 20)
        adopt(\.vimBlockCursor, store.bool(Keys.vimBlockCursor) ?? true)
        adopt(\.editorSyntaxColor, store.bool(Keys.editorSyntaxColor) ?? true)
        adopt(\.showKeybindsBar, store.bool(Keys.showKeybindsBar) ?? true)
        adopt(\.zenMode, store.bool(Keys.zenMode) ?? false)
        adopt(\.vimEnabled, store.bool(Keys.vimEnabled) ?? true)
        adopt(\.contentAnimations, store.bool(Keys.contentAnimations) ?? true)
        adopt(\.readingFontFamily, ReadingFontFamily(rawValue: store.string(Keys.readingFontFamily) ?? "") ?? .system)
        adopt(\.readingScale, store.double(Keys.readingScale) ?? 1.0)
        if let m = store.string(Keys.readingMeasure).flatMap(ReadingMeasure.init(rawValue:)) { adopt(\.readingMeasure, m) }
        adopt(\.density, ShellDensity(rawValue: store.string(Keys.density) ?? "") ?? .comfortable)
        adopt(\.hrStyle, MarkdownHrStyle(rawValue: store.string(Keys.hrStyle) ?? "") ?? .line)
        adopt(\.showLinkFavicons, store.bool(Keys.showLinkFavicons) ?? true)
        adopt(\.issueProps, IssuePropsPlacement(stored: store.string(Keys.issueProps)).rawValue)
        adopt(\.propsOpenPanel, store.bool(Keys.propsOpenPanel) ?? false)
        adopt(\.propsOpenNote, store.bool(Keys.propsOpenNote) ?? false)
        adopt(\.kindTones, store.settings.value(Keys.kindTonesID) != .bool(false))
        adopt(\.linkKindIcons, store.settings.value(Keys.linkKindIconsID) != .bool(false))
        var level = MotionLevel(rawValue: store.string(Keys.motionLevel) ?? "") ?? .full
        let reduce = store.bool(Keys.reduceMotion) ?? false
        if reduce && level == .full { level = .reduced }
        adopt(\.motionLevel, level)
        adopt(\.escapeSequences, EscapeSequences.decode(store.string(Keys.escapeSequences)))
        adopt(\.escapeTimeoutMs, EscapeSequences.clampTimeout(store.int(Keys.escapeTimeout) ?? EscapeSequences.defaultTimeoutMs))
        adopt(\.lineWrapping, store.bool(Keys.lineWrapping) ?? true)
        adopt(\.explorerShowHidden, store.bool(Keys.explorerShowHidden) ?? false)
        adopt(\.explorerShowProjectFolders, store.settings.value(Keys.showProjectFoldersID) == .bool(true))
        adopt(\.explorerShowPreview, store.bool(Keys.explorerShowPreview) ?? true)
        adopt(\.splitPreview, store.bool(Keys.splitPreview) ?? false)
        adopt(\.splitPreviewRatio, ScrollSync.clampRatio(store.double(Keys.splitPreviewRatio) ?? 0.5))
        adopt(\.ctrlHJKLPanes, store.bool(Keys.ctrlHJKLPanes) ?? true)
        adopt(\.hoverPreviews, store.bool(Keys.hoverPreviews) ?? true)
        adopt(\.remindersEnabled, store.bool(Keys.remindersEnabled) ?? true)
        adopt(\.previewReturnMovesCursor, store.bool(Keys.previewReturnMovesCursor) ?? false)
        adopt(\.linkFormat, LinkFormat(rawValue: store.string(Keys.linkFormat) ?? "") ?? .markdown)
        let lang = LumiLanguage.parse(store.string(Keys.language))
        if language != lang { language = lang }
        adopt(\.themeMode, ThemeMode(rawValue: store.string(Keys.themeMode) ?? "") ?? .auto)
        adopt(\.themeDark, Self.storedTheme(store, Keys.themeDarkID))
        adopt(\.themeLight, Self.storedTheme(store, Keys.themeLightID))
    }

    /// One-shot migration of legacy `UserDefaults` values into the yaml
    /// store. Runs at most once per process; subsequent calls no-op via the
    /// store's "already-loaded" guard. Old defaults are left intact so a
    /// downgrade to a pre-yaml build doesn't lose user settings.
    private static func migrateFromUserDefaultsIfNeeded(into store: PreferencesStore) {
        let defaults = UserDefaults.standard
        var migrated: [String: String] = [:]
        func copy(_ legacyKey: String, _ targetKey: String, transform: (Any) -> String? = { "\($0)" }) {
            guard let any = defaults.object(forKey: legacyKey), let v = transform(any) else { return }
            migrated[targetKey] = v
        }
        copy(LegacyKeys.vimNavInList, Keys.vimNavInList)
        copy(LegacyKeys.jjEscape, Keys.jjEscape)
        copy(LegacyKeys.jkScroll, Keys.jkScroll)
        copy(LegacyKeys.defaultOpenMode, Keys.defaultOpenMode)
        copy(LegacyKeys.showLineNumbers, Keys.showLineNumbers)
        copy(LegacyKeys.relativeLineNumbers, Keys.relativeLineNumbers)
        copy(LegacyKeys.editorFontSize, Keys.editorFontSize)
        copy(LegacyKeys.previewLines, Keys.previewLines)
        copy(LegacyKeys.vimBlockCursor, Keys.vimBlockCursor)
        copy(LegacyKeys.editorSyntaxColor, Keys.editorSyntaxColor)
        copy(LegacyKeys.showKeybindsBar, Keys.showKeybindsBar)
        copy(LegacyKeys.themeMode, Keys.themeMode)
        copy(LegacyKeys.readingScale, Keys.readingScale)
        copy(LegacyKeys.readingWidth, Keys.readingWidth)
        copy(LegacyKeys.vimEnabled, Keys.vimEnabled)
        copy(LegacyKeys.contentAnimations, Keys.contentAnimations)
        copy(LegacyKeys.readingFontFamily, Keys.readingFontFamily)
        store.bootstrap(migrated)
    }

    private enum Keys {
        static let vimNavInList = "vim_navigation_in_list"
        static let jjEscape = "jj_escape_mapping"
        static let jkScroll = "jk_scroll_in_view"
        static let defaultOpenMode = "default_open_mode"
        static let showLineNumbers = "show_line_numbers"
        static let relativeLineNumbers = "relative_line_numbers"
        static let lineNumbersInLive = "line_numbers_in_live"
        static let suggestInSource = "suggest_in_source"
        static let suggestInLive = "suggest_in_live"
        static let suggestWords = "suggest_words"
        static let suggestSnippets = "suggest_snippets"
        static let suggestClosers = "suggest_closers"
        static let editorFontSize = "editor_font_size"
        static let previewLines = "preview_lines"
        static let vimBlockCursor = "vim_block_cursor"
        static let editorSyntaxColor = "editor_syntax_color"
        static let showKeybindsBar = "show_keybinds_bar"
        static let zenMode = "zen_mode"
        static let themeMode = "theme_mode"
        static let readingScale = "reading_scale"
        static let readingWidth = "reading_width"
        static let vimEnabled = "vim_enabled"
        static let contentAnimations = "content_animations"
        static let readingFontFamily = "reading_font_family"
        static let escapeSequences = "escape_sequences"
        static let escapeTimeout = "escape_timeout_ms"
        static let lineWrapping = "line_wrapping"
        static let explorerShowHidden = "explorer_show_hidden"
        /// A registry id (settings.yaml), not an `apple.yaml` key.
        static let showProjectFoldersID = "books.explorer.show-project-folders"
        static let explorerShowPreview = "explorer_show_preview"
        static let splitPreview = "split_preview"
        static let splitPreviewRatio = "split_preview_ratio"
        static let ctrlHJKLPanes = "ctrl_hjkl_panes"
        static let hoverPreviews = "hover_previews"
        static let remindersEnabled = "reminders_enabled"
        static let previewReturnMovesCursor = "preview_return_moves_cursor"
        static let editMode = "edit_mode"
        static let reduceMotion = "reduce_motion"
        static let motionLevel = "motion_level"
        static let readingMeasure = "reading_measure"
        static let density = "density"
        static let hrStyle = "hr_style"
        static let showLinkFavicons = "link_favicons"
        static let issueProps = "issue_props"
        static let propsOpenPanel = "props_open_panel"
        static let propsOpenNote = "props_open_note"
        /// SPEC-CORES-TIPOS §11 registry rows with no `apple.yaml` key.
        static let kindTonesID = "appearance.kind-tones"
        static let themeDarkID = "appearance.theme-dark"
        static let themeLightID = "appearance.theme-light"
        static let linkKindIconsID = "appearance.link-kind-icons"
        static let linkFormat = "link_format"
        static let onLaunch = "on_launch"
        static let onBookOpen = "on_book_open"
        static let language = "language"
    }

    /// UserDefaults keys used by builds <= F.36. Kept here only for the
    /// one-shot migration in `init`. Do not write to these.
    private enum LegacyKeys {
        static let vimNavInList = "lumi.pref.vimNavInList.v1"
        static let jjEscape = "lumi.pref.jjEscape.v1"
        static let jkScroll = "lumi.pref.jkScroll.v1"
        static let defaultOpenMode = "lumi.pref.defaultOpenMode.v1"
        static let showLineNumbers = "lumi.pref.showLineNumbers.v1"
        static let relativeLineNumbers = "lumi.pref.relativeLineNumbers.v1"
        static let editorFontSize = "lumi.pref.editorFontSize.v1"
        static let previewLines = "lumi.pref.previewLines.v1"
        static let vimBlockCursor = "lumi.pref.vimBlockCursor.v1"
        static let editorSyntaxColor = "lumi.pref.editorSyntaxColor.v1"
        static let showKeybindsBar = "lumi.pref.showKeybindsBar.v1"
        static let themeMode = "lumi.pref.themeMode.v1"
        static let readingScale = "lumi.pref.readingScale.v1"
        static let readingWidth = "lumi.pref.readingWidth.v1"
        static let vimEnabled = "lumi.pref.vimEnabled.v1"
        static let contentAnimations = "lumi.pref.contentAnimations.v1"
        static let readingFontFamily = "lumi.pref.readingFontFamily.v1"
    }
}
