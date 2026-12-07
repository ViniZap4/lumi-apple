import SwiftUI
import LumiKit

#if canImport(AppKit)
import AppKit

/// One NSEvent monitor for every shell key (explorer + reader).
///
/// Installed at App init, before SwiftUI builds its own monitors (List
/// typeahead etc.), so it sees keys first and the sidebar never beeps on
/// `j`. It only acts on the main window when no text input owns the
/// keyboard: an editable `NSText` first responder (the vim editor, the
/// palette / prompt fields, sign-in forms) and every sheet or popover get
/// their keys untouched. What a key does is decided by `ShellKeymap` via
/// `AppState.handleShellKey`. One router for the process: it resolves the
/// AppState of the event's window (`AppWindows`), so every window routes
/// its own keys (SPEC-NAVEGACAO §5).
@MainActor
final class KeyRouter {
    nonisolated(unsafe) private var token: Any?
    nonisolated(unsafe) private var mouseToken: Any?
    nonisolated(unsafe) private var otherMouseToken: Any?

    init() {
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) ?? event
        }
        // A click focuses the pane under it. Editors report their own
        // focus (first responder); this covers readers. Observes only —
        // never consumes.
        mouseToken = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.mouseDown(event)
            return event
        }
        // Mouse buttons 4 / 5: back / forward in the pane under the pointer
        // (else the focused one), SPEC-NAVEGACAO §1.4.
        otherMouseToken = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            self?.otherMouseDown(event) ?? event
        }
    }

    deinit {
        if let token { NSEvent.removeMonitor(token) }
        if let mouseToken { NSEvent.removeMonitor(mouseToken) }
        if let otherMouseToken { NSEvent.removeMonitor(otherMouseToken) }
    }

    private func otherMouseDown(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window, window.sheetParent == nil, !(window is NSPanel),
              let appState = AppWindows.shared.state(for: window), event.buttonNumber == 3 || event.buttonNumber == 4
        else { return event }
        let leaf = appState.paneUnderClick(event.locationInWindow, in: window) ?? appState.navLeaf
        appState.navMove(event.buttonNumber == 3 ? -1 : 1, leaf: leaf)
        return nil
    }

    /// Click-to-focus (SPEC-PARTE2 §3). The pane under the click (exact
    /// AppKit geometry) is focused before the view handles the click —
    /// the click itself is never consumed, so it also places the caret /
    /// follows the link / selects the card. Once the click was handled,
    /// the keyboard is moved into the pane if nothing there took it.
    private func mouseDown(_ event: NSEvent) {
        guard let window = event.window, window.sheetParent == nil, !(window is NSPanel),
              let appState = AppWindows.shared.state(for: window),
              let leaf = appState.paneUnderClick(event.locationInWindow, in: window) else { return }
        appState.paneMouseDown(leaf)
        // After the event is dispatched (a text view's mouse-down runs its
        // own tracking loop until mouse-up, so this sees its result).
        DispatchQueue.main.async { [weak appState, weak window] in
            guard let appState, let window else { return }
            appState.paneClickSettled(leaf, in: window)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window, window.isKeyWindow, window.sheetParent == nil,
              window.attachedSheet == nil, !(window is NSPanel),
              window.className.contains("Popover") == false,
              let appState = AppWindows.shared.state(for: window)
        else { return event }
        // An AI confirmation on screen (SPEC-AI §6.3): no key approves.
        // Return / Enter / Space are swallowed everywhere (editor
        // included); Escape is "Recusar".
        if let pending = appState.aiConfirmations.current {
            let key: AIConfirmationQueue.Key? = switch event.keyCode {
            case 36: .return
            case 76: .enter
            case 49: .space
            case 53: .escape
            default: nil
            }
            if let key {
                if appState.aiConfirmations.handleKey(key) == .deny {
                    Task { await appState.aiConfirmations.deny(pending.id) }
                }
                return nil
            }
        }
        // The `ga` menu, an AI proposal or the consent question on screen
        // (SPEC-KEYMAP AI proposal): their keys win over the editor's.
        let ai = appState.inAppAI
        if (ai.menuTarget != nil || ai.suggestion != nil || ai.consentAsk != nil), !ai.editingInstruction,
           !event.modifierFlags.contains(.command), let stroke = KeyStroke(event: event) {
            return appState.handleInAppAIKey(stroke) ? nil : event
        }
        // ⌘⇧H: hint mode from anywhere, the editor in insert included
        // (SPEC-NAVEGACAO §3.1), so typing never locks the chrome out.
        let early = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if early.contains(.command), early.contains(.shift), !early.contains(.option), !early.contains(.control),
           event.charactersIgnoringModifiers?.lowercased() == "h" {
            appState.startHints()
            return nil
        }
        if let text = window.firstResponder as? NSText, text.isEditable { return event }

        // ⌘C in the reader also flashes the yank highlight; the copy
        // itself still runs through the responder chain.
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) {
            if event.charactersIgnoringModifiers?.lowercased() == "c", appState.surface == .reader {
                appState.yankFlashAt = Date()
            }
            return event
        }

        guard let stroke = KeyStroke(event: event) else { return event }
        return appState.handleShellKey(stroke) ? nil : event
    }
}

extension KeyStroke {
    init?(event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let control = mods.contains(.control)
        let command = mods.contains(.command)
        let option = mods.contains(.option)
        let special: Special?
        switch event.keyCode {
        case 125: special = .down
        case 126: special = .up
        case 123: special = .left
        case 124: special = .right
        case 36, 76: special = .enter
        case 53: special = .escape
        case 51: special = .backspace
        case 48: special = .tab
        case 116: special = .pageUp
        case 121: special = .pageDown
        case 115: special = .home
        case 119: special = .end
        case 109 where mods.contains(.shift): special = .menu
        default: special = nil
        }
        if let special {
            self.init(nil, special: special, control: control, command: command, option: option)
            return
        }
        var chars: String?
        if control {
            // ⌃letter: charactersIgnoringModifiers can be empty or a
            // control code depending on the layout; map 0x01…0x1A back.
            if let s = event.charactersIgnoringModifiers?.lowercased(), s.count == 1, s.unicodeScalars.first.map({ $0.value >= 0x20 }) == true {
                chars = s
            } else if let v = event.characters?.unicodeScalars.first?.value, v >= 0x01, v <= 0x1A,
                      let scalar = Unicode.Scalar(v + 0x60) {
                chars = String(scalar)
            }
        } else {
            chars = event.characters
        }
        guard let chars, !chars.isEmpty else { return nil }
        self.init(chars, control: control, command: command, option: option)
    }
}
#endif

extension KeyStroke {
    /// SwiftUI hardware-keyboard press (iOS / iPadOS / visionOS).
    init?(press: KeyPress) {
        let special: Special?
        switch press.key {
        case .downArrow: special = .down
        case .upArrow: special = .up
        case .leftArrow: special = .left
        case .rightArrow: special = .right
        case .return: special = .enter
        case .escape: special = .escape
        case .delete: special = .backspace
        case .tab: special = .tab
        case .pageUp: special = .pageUp
        case .pageDown: special = .pageDown
        case .home: special = .home
        case .end: special = .end
        default: special = nil
        }
        let control = press.modifiers.contains(.control)
        let command = press.modifiers.contains(.command)
        let option = press.modifiers.contains(.option)
        if let special {
            self.init(nil, special: special, control: control, command: command, option: option)
            return
        }
        guard !press.characters.isEmpty else { return nil }
        self.init(control ? press.characters.lowercased() : press.characters, control: control, command: command, option: option)
    }
}
