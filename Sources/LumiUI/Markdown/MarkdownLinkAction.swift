import SwiftUI
import LumiKit

/// Closure the markdown renderer hands link clicks to. Returns `true` if
/// the caller fully handled the URL (no system fallback); `false` to let
/// AppKit/UIKit open the URL via the normal channel (https → browser,
/// mailto → mail, etc.).
///
/// Defaults to "I don't handle this; system, take it." so any view that
/// doesn't explicitly install a handler still works for external links.
public struct MarkdownLinkAction: Sendable {
    public let handle: @MainActor @Sendable (URL) -> Bool

    public init(handle: @escaping @MainActor @Sendable (URL) -> Bool) {
        self.handle = handle
    }

    public static let systemDefault = MarkdownLinkAction { _ in false }
}

public struct MarkdownLinkActionKey: EnvironmentKey {
    public static let defaultValue: MarkdownLinkAction = .systemDefault
}

public extension EnvironmentValues {
    /// Per-render link-click handler. The reader (`NoteDetailView`)
    /// installs an action that intercepts `file://*.md` URLs and
    /// re-routes them to the in-app note loader; everything else
    /// returns false so the system takes over.
    var markdownLinkAction: MarkdownLinkAction {
        get { self[MarkdownLinkActionKey.self] }
        set { self[MarkdownLinkActionKey.self] = newValue }
    }
}

/// Link hover hook for rendered notes (SPEC-PARTE2 §4 hover preview).
/// Called with the hovered link's URL and its rect in window-content
/// coordinates (top-left origin), and with `nil` when the pointer left
/// the link. Return `true` to take the hover (the plain path tooltip is
/// then not shown).
public struct MarkdownLinkHover {
    public let handle: @MainActor (URL?, CGRect) -> Bool

    public init(handle: @escaping @MainActor (URL?, CGRect) -> Bool) {
        self.handle = handle
    }
}

public extension EnvironmentValues {
    @Entry var markdownLinkHover: MarkdownLinkHover? = nil
}

/// A quiet warning on a note link (CONTRACT links §1: an ambiguous
/// wikilink — "Ambíguo: 2 notas com este nome — converter em link
/// explícito"). The reader asks with the rendered URL, the Live Preview
/// editor with the link's href; nil = no notice. Never blocks: the link
/// still opens the note the resolver picked.
public struct MarkdownLinkNotice {
    public let url: @MainActor (URL) -> String?
    public let href: @MainActor (String) -> String?

    public init(url: @escaping @MainActor (URL) -> String?, href: @escaping @MainActor (String) -> String?) {
        self.url = url
        self.href = href
    }
}

public extension EnvironmentValues {
    @Entry var markdownLinkNotice: MarkdownLinkNotice? = nil
}

public extension NSAttributedString.Key {
    /// The notice text of a decorated link (tooltip / hover card).
    static let lumiLinkNotice = NSAttributedString.Key("lumi.link.notice")
}

/// The reader's status picker (right-click on a task marker,
/// SPEC-PROJECTS §2.3): the host applies `change` to the task as it was
/// drawn (like `onToggleTask`). nil = no picker.
public struct MarkdownTaskStatusAction {
    public let apply: @MainActor (DrawnTask, TaskStatusChange) -> Void
    public init(apply: @escaping @MainActor (DrawnTask, TaskStatusChange) -> Void) { self.apply = apply }
}

public extension EnvironmentValues {
    @Entry var markdownTaskStatus: MarkdownTaskStatusAction? = nil
    /// The status registry of the note's book when it is not the open
    /// book (a cross-book pane, SPEC-PARTE2 §3.1): the reader parses,
    /// draws and offers statuses with it. nil = the open book's.
    @Entry var markdownStatuses: [TaskStatus]? = nil
    /// A change that arrived from outside (a local note edited by the TUI,
    /// `$EDITOR`, a sync) for the reader to flash once its text renders
    /// (DESIGN-LANGUAGE remote-edit flash). nil = none.
    @Entry var markdownChangeFlash: MarkdownChangeFlash? = nil
}

/// What the reader flashes after an outside change: `text` is the note
/// text the change produced (the flash waits until the reader renders
/// exactly it), `lines` the 0-based source lines it touched, `id` makes
/// each change flash once.
public struct MarkdownChangeFlash: Equatable, Sendable {
    public var id: Int
    public var text: String
    public var lines: ClosedRange<Int>
    public init(id: Int, text: String, lines: ClosedRange<Int>) {
        self.id = id
        self.text = text
        self.lines = lines
    }
}

/// A double-click in a rendered note (the panel body, PANELREAD): where
/// it landed, for the host to open the editor with its caret there. nil =
/// the usual word selection.
public struct MarkdownDoubleClick {
    public let handle: @MainActor (PanelClickSpot) -> Void
    /// A single click anywhere (a link still follows, a checkbox cycles).
    public let click: (@MainActor () -> Void)?
    public init(handle: @escaping @MainActor (PanelClickSpot) -> Void, click: (@MainActor () -> Void)? = nil) {
        self.handle = handle
        self.click = click
    }
}

public extension EnvironmentValues {
    @Entry var markdownDoubleClick: MarkdownDoubleClick? = nil
    /// The reader takes the editor's 12 pt insets (a panel body) instead
    /// of the reading column's gutter.
    @Entry var markdownReaderCompactInsets = false
}
