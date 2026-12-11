import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

// The panel's body is the note (SPEC-QUADRO-VIVO §11): the same live
// editor the app uses for notes (Live Preview, the vim engine and keymap,
// ranged edits, the user's own undo), mounted in place. The app hands the
// panels its editor settings (`panelEditorConfig`) and, for a note issue,
// an editor bound to the note's own document (`panelNoteEditor`: the live
// session or the local buffer). Without a host the panels fall back to
// the rendered body.

/// The app's editor settings, as the panel editors use them.
public struct PanelEditorConfig {
    public var vimEnabled: Bool
    public var options: VimEditorOptions
    public var vimrc: ParsedVimrc?
    public var blockCursor: Bool
    public var jjEscape: Bool
    /// Live Preview (the panel never shows raw Source unless the host asks).
    public var presentation: EditorPresentation
    /// ⌘-click / `gf` on a Live link inside the panel.
    public var onOpenLink: ((LiveLink) -> Void)?
    /// The pointer over / off a Live link (window-content rect): the app's
    /// hover card, with its delay and lifecycle (SPEC-PARTE2 §4.1).
    public var onHoverLink: ((LiveLink?, CGRect) -> Void)?
    /// `K` in the editor: the hover card of the link under the cursor
    /// (nil: no link there).
    public var onKeyHover: ((LinkAt?) -> Void)?
    /// Other ex / host commands from the editor (`:settings`, …).
    public var onHostCommand: ((String) -> Void)?

    public init(vimEnabled: Bool = true, options: VimEditorOptions = VimEditorOptions(), vimrc: ParsedVimrc? = nil,
                blockCursor: Bool = true, jjEscape: Bool = false,
                presentation: EditorPresentation = .live(LivePreviewOptions(scale: 0.94, readingWidth: 2000)),
                onOpenLink: ((LiveLink) -> Void)? = nil, onHoverLink: ((LiveLink?, CGRect) -> Void)? = nil,
                onKeyHover: ((LinkAt?) -> Void)? = nil, onHostCommand: ((String) -> Void)? = nil) {
        self.vimEnabled = vimEnabled
        self.options = options
        self.vimrc = vimrc
        self.blockCursor = blockCursor
        self.jjEscape = jjEscape
        self.presentation = presentation
        self.onOpenLink = onOpenLink
        self.onHoverLink = onHoverLink
        self.onKeyHover = onKeyHover
        self.onHostCommand = onHostCommand
    }
}

/// What a panel's body editor reports to its panel.
public struct PanelEditorHooks {
    /// The editor took the keyboard (a click in it, `focusToken`).
    public var focused: () -> Void
    /// The editor gave the keyboard up (a click elsewhere).
    public var blurred: () -> Void
    /// `Esc` in idle normal mode: the keyboard goes back to the panel rows.
    public var leave: () -> Void
    /// `Ctrl-w …` inside the body (`z` full screen, `P` close, a direction
    /// leaves the body). True = handled.
    public var paneCommand: (PaneCommand) -> Bool
    /// The note's whole text after a change (header, timeline follow it).
    public var text: (String) -> Void
    /// Bumped by the panel to move the keyboard into the editor.
    public var focusToken: Int

    public init(focused: @escaping () -> Void, blurred: @escaping () -> Void, leave: @escaping () -> Void,
                paneCommand: @escaping (PaneCommand) -> Bool, text: @escaping (String) -> Void, focusToken: Int) {
        self.focused = focused
        self.blurred = blurred
        self.leave = leave
        self.paneCommand = paneCommand
        self.text = text
        self.focusToken = focusToken
    }
}

/// A note issue's body editor, built by the host over the note's document.
public struct PanelNoteEditorRequest {
    public let path: String
    public let hooks: PanelEditorHooks
    public let config: PanelEditorConfig
}

public struct PanelNoteEditorFactory {
    public let make: @MainActor (PanelNoteEditorRequest) -> AnyView
    public init(make: @escaping @MainActor (PanelNoteEditorRequest) -> AnyView) { self.make = make }
}

public extension EnvironmentValues {
    /// The app's editor settings for the panels' body editors.
    @Entry var panelEditorConfig: PanelEditorConfig = PanelEditorConfig()
    /// The host's note editor for an issue panel (nil: the rendered body).
    @Entry var panelNoteEditor: PanelNoteEditorFactory? = nil
}

/// The live editor as a panel body: over a collaborative document (a
/// note's window, `PanelBodyDocument`) or a local text (a card's
/// description). It never grabs the keyboard by itself; the panel moves
/// it in (`focusToken`) and `Esc` / `Ctrl-w` hand it back.
public struct PanelBodyEditorView: View {
    private enum Source {
        case document(CollaborativeDocument)
        case text(Binding<String>)
    }

    private let source: Source
    let config: PanelEditorConfig
    let hooks: PanelEditorHooks
    @State private var box = ControllerBox()

    public init(document: CollaborativeDocument, config: PanelEditorConfig, hooks: PanelEditorHooks) {
        source = .document(document)
        self.config = config
        self.hooks = hooks
    }

    public init(text: Binding<String>, config: PanelEditorConfig, hooks: PanelEditorHooks) {
        source = .text(text)
        self.config = config
        self.hooks = hooks
    }

    public var body: some View {
        editor
            .environment(\.vimControllerSink) { [box, hooks] c in
                box.controller = c
                Self.wire(c, hooks: hooks)
            }
            .onChange(of: hooks.focusToken) { _, _ in
                box.controller.map { Self.wire($0, hooks: hooks) }
                box.controller?.focusTextView()
            }
            .onAppear {
                // the panel opened with the keyboard meant for the body
                if hooks.focusToken > 0 { DispatchQueue.main.async { box.controller?.focusTextView() } }
            }
    }

    @ViewBuilder
    private var editor: some View {
        switch source {
        case let .document(doc):
            VimEditor(document: doc, vimEnabled: config.vimEnabled, onEffect: effect, jjEscapeEnabled: config.jjEscape,
                      options: config.options, vimrc: config.vimrc, blockCursor: config.blockCursor)
                .presentation(config.presentation, onOpenLink: config.onOpenLink)
                .onHoverLink(config.onHoverLink)
        case let .text(binding):
            if config.vimEnabled {
                VimEditor(text: binding, onEffect: effect, jjEscapeEnabled: config.jjEscape, options: config.options, vimrc: config.vimrc,
                          blockCursor: config.blockCursor)
                    .presentation(config.presentation, onOpenLink: config.onOpenLink)
                    .onHoverLink(config.onHoverLink)
            } else {
                PlainTextEditor(text: binding)
            }
        }
    }

    /// `K` (`:hover`) and the other host commands of the editor.
    private var effect: (VimEffect) -> Void {
        let box = box, config = config
        return { e in
            guard case let .host(command) = e else { return }
            if command == "hover" { config.onKeyHover?(box.controller?.linkUnderCursor) } else { config.onHostCommand?(command) }
        }
    }

    /// The controller's hooks: never auto-focus, report focus, `Esc` and
    /// `Ctrl-w` to the panel.
    @MainActor
    static func wire(_ c: VimController, hooks: PanelEditorHooks) {
        c.shouldAutoFocus = { false }
        c.onFocus = hooks.focused
        c.onBlur = hooks.blurred
        c.onIdleEscape = {
            hooks.leave()
            resignEditor()
            return true
        }
        c.onPaneCommand = { cmd in
            let handled = hooks.paneCommand(cmd)
            if handled, case .move = cmd { resignEditor() }
            return handled
        }
    }

    /// The keyboard leaves the text view (the shell routes keys again).
    @MainActor
    static func resignEditor() {
        #if canImport(AppKit)
        if let w = NSApp?.keyWindow, let t = w.firstResponder as? NSText, t.isEditable { w.makeFirstResponder(nil) }
        #endif
    }

    @MainActor
    final class ControllerBox {
        weak var controller: VimController?
    }
}
