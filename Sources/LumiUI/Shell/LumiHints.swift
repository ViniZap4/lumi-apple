import SwiftUI

// Hint mode (`f` / `F`) for LumiUI views: the app's HintRegistry lives in
// the app target, so a LumiUI view (Início) registers its clickable
// things through this environment hook instead. Without a registrar
// (previews, renders, iOS) `.lumiHint` does nothing.

/// Where hint targets go: the coordinate space their frames are measured
/// in, and the registry's set / remove.
public struct LumiHintRegistrar {
    public let space: String
    public let set: @MainActor (String, CGRect, @escaping @MainActor () -> Void) -> Void
    public let remove: @MainActor (String) -> Void

    public init(space: String, set: @escaping @MainActor (String, CGRect, @escaping @MainActor () -> Void) -> Void,
                remove: @escaping @MainActor (String) -> Void) {
        self.space = space
        self.set = set
        self.remove = remove
    }
}

private struct LumiHintRegistrarKey: EnvironmentKey {
    static var defaultValue: LumiHintRegistrar? { nil }
}

public extension EnvironmentValues {
    var lumiHints: LumiHintRegistrar? {
        get { self[LumiHintRegistrarKey.self] }
        set { self[LumiHintRegistrarKey.self] = newValue }
    }
}

public extension View {
    /// Register this view as a hint-mode target (`f` / `F`).
    func lumiHint(_ id: String, action: @escaping @MainActor () -> Void) -> some View {
        modifier(LumiHintModifier(id: id, action: action))
    }
}

private struct LumiHintModifier: ViewModifier {
    let id: String
    let action: @MainActor () -> Void
    @Environment(\.lumiHints) private var hints

    func body(content: Content) -> some View {
        if let hints {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(hints.space)) } action: { frame in
                    hints.set(id, frame, action)
                }
                .onDisappear { hints.remove(id) }
        } else {
            content
        }
    }
}
