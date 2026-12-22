import SwiftUI

public extension View {
    /// Esc in a field or a small panel. iOS has no exit command: there it
    /// is the Esc of a hardware keyboard.
    @ViewBuilder
    func lumiOnExit(perform action: (() -> Void)?) -> some View {
        #if os(macOS)
        onExitCommand(perform: action)
        #else
        onKeyPress(.escape) {
            guard let action else { return .ignored }
            action()
            return .handled
        }
        #endif
    }

    /// A few exclusive choices, all on screen.
    @ViewBuilder
    func lumiRadioPicker() -> some View {
        #if os(macOS)
        pickerStyle(.radioGroup)
        #else
        pickerStyle(.inline)
        #endif
    }

    /// ⌘-click, where there is a pointer with modifiers.
    @ViewBuilder
    func lumiOnCommandClick(perform action: @escaping () -> Void) -> some View {
        #if os(macOS)
        simultaneousGesture(TapGesture().modifiers(.command).onEnded(action))
        #else
        self
        #endif
    }
}
