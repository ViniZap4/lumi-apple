import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

// Independent windows (SPEC-NAVEGACAO §5). Every window owns an AppState
// slice: its layout, pane histories, panel, explorer, current book and
// open note. What is process-wide stays shared: accounts, sessions,
// preferences, the sync engine, the AI queue and the pane layout store.
//
// Audit of what the single shared AppState used to mirror between windows:
//   - noteLayout / paneHistory / panel / explorer / selected note / open
//     book (all per-window now);
//   - `PaneLayoutStore.shared` + `BookMemoryStore.shared`: persistence is
//     done by the primary window only (`persistLayout` / `noteOpened`);
//   - globals set by the last writer: `OpsLive.activeBook`,
//     `TransclusionCenter.shared.source`, `DatesHooks`, `TemplateHooks`,
//     the attachment source. They are re-pointed at the key window
//     (`AppState.installGlobalHooks`);
//   - one `NSEvent` key monitor for the process, which resolves the
//     AppState of `event.window` (here), not one monitor per state.

/// How a window starts.
enum WindowSeed: Equatable {
    /// Início, no book picked yet.
    case calm
    /// That book's calm home with the explorer auto-opened.
    case book(String)
    /// A note of a book, opened directly.
    case note(book: String, path: String)
    /// A loose file / folder (SPEC-NAVEGACAO §7): a bookless window.
    case looseFile(URL)
    case looseFolder(URL)
}

@MainActor
final class AppWindows {
    static let shared = AppWindows()

    /// Held strongly: the first window's state is the app's own.
    private(set) var primary: AppState?
    private var primaryClaimed = false
    private var states: [WeakState] = []
    /// What the next window to appear starts as.
    var pendingSeed: WindowSeed?
    /// Offline notes that cannot be read, said once.
    var toldUnread: Set<String> = []
    /// Recovered texts put off in any window, closed ones included.
    var putOffTexts: Set<UUID> = []
    /// Set by the root scene: `openWindow(id:)`.
    var opener: (() -> Void)?
    #if canImport(AppKit)
    private var keyRouter: KeyRouter?
    #endif

    private struct WeakState { weak var state: AppState? }

    var all: [AppState] { states.compactMap(\.state) }

    /// Recovered texts asked about already: never twice in a session.
    var askedTexts: Set<UUID> { all.reduce(putOffTexts) { $0.union($1.recovery.asked) } }

    /// The window the person is looking at (a prompt goes there).
    var front: AppState? {
        #if canImport(AppKit)
        return all.first { $0.hostWindow?.isKeyWindow == true } ?? all.first { $0.hostWindow?.isVisible == true } ?? primary
        #else
        return primary
        #endif
    }

    /// The app's first state, created when the app starts (the menu bar
    /// needs one before any window exists).
    @discardableResult
    func createPrimary() -> AppState {
        if let primary { return primary }
        let s = AppState()
        primary = s
        states.append(WeakState(state: s))
        return s
    }

    /// The state a new window's root view owns: the first window gets the
    /// primary, later ones a state of their own.
    func makeState() -> AppState {
        let seed = pendingSeed
        pendingSeed = nil
        if !primaryClaimed {
            primaryClaimed = true
            return createPrimary()
        }
        let s = AppState(sharing: createPrimary())
        s.windowSeed = seed ?? .calm
        states.append(WeakState(state: s))
        return s
    }

    func installKeyRouter() {
        #if canImport(AppKit)
        if keyRouter == nil { keyRouter = KeyRouter() }
        #endif
    }

    #if canImport(AppKit)
    func state(for window: NSWindow?) -> AppState? {
        guard let window else { return nil }
        return all.first { $0.hostWindow === window }
    }
    #endif

    /// Open another window (the opener is the SwiftUI `openWindow` action).
    func openWindow(_ seed: WindowSeed) {
        pendingSeed = seed
        opener?()
    }
}

#if canImport(AppKit)
/// Gives a window's AppState its `NSWindow` (key routing, key tracking).
struct WindowAccessor: NSViewRepresentable {
    let state: AppState

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { [weak v, weak state] in
            guard let v, let state, let w = v.window else { return }
            state.hostWindow = w
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak state] _ in
                MainActor.assumeIsolated { state?.windowBecameKey() }
            }
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if nsView.window != nil, state.hostWindow == nil { state.hostWindow = nsView.window }
    }
}
#endif

extension AppState {
    /// Process-wide hooks follow the key window (they assume one book).
    func installGlobalHooks() {
        installTransclusionSource()
        installAttachmentSource()
        OpsLive.activeBook = bookSettings
        DatesHooks.onReminderSet = { [weak self] in self?.reminders.requestPermissionIfNeeded() }
        TemplateHooks.onPromoteCard = { [weak self] in self?.promoteCardFromBoard($0) }
        CardPanelHooks.onCreateLinkedNote = { [weak self] req, done in
            if let self { self.createLinkedNote(req, done: done) } else { done(nil) }
        }
    }

    func windowBecameKey() {
        installGlobalHooks()
    }

    /// Only the primary window writes the per-book layout and last-note
    /// memory: a second window cannot clobber them.
    var savesLayout: Bool { isPrimaryWindow && ephemeralBook == nil }
}

extension AppState {
    /// "Ao abrir um livro": a secondary window always starts calm (the
    /// book's root with the explorer), never from the saved layout or the
    /// last note (SPEC-NAVEGACAO §5.1).
    var bookOpenTarget: BookOpenTarget {
        isPrimaryWindow ? (bookOpenOverride ?? preferences.onBookOpen) : (bookOpenOverride ?? .root)
    }

    /// This window may write the process-wide singletons (the key window).
    var ownsGlobals: Bool {
        #if canImport(AppKit)
        return isPrimaryWindow && hostWindow == nil || hostWindow?.isKeyWindow == true
        #else
        return true
        #endif
    }
}

// MARK: Menu bar

/// The window in front, for the menu commands (the scene's commands live
/// above every window).
struct LumiWindowStateKey: FocusedValueKey {
    typealias Value = AppState
}

extension FocusedValues {
    var lumiWindowState: AppState? {
        get { self[LumiWindowStateKey.self] }
        set { self[LumiWindowStateKey.self] = newValue }
    }
}
