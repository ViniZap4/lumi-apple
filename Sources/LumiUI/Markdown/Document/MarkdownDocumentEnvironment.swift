import SwiftUI
import LumiKit

#if canImport(AppKit)
import AppKit
/// Scroll view hosting the read-mode document.
public typealias MarkdownPlatformScrollView = NSScrollView
#else
import UIKit
public typealias MarkdownPlatformScrollView = UIScrollView
#endif

/// Hands the reader's scroll view to the host (the app's read-mode
/// keyboard scroll controller) once it exists. The reader owns its
/// scroll view now — it is a TextKit document view, not SwiftUI content
/// wrapped in somebody else's `NSScrollView`.
public struct MarkdownScrollViewSink {
    public let attach: @MainActor (MarkdownPlatformScrollView) -> Void
    /// Asked once the reader lands in a window: may it take the keyboard?
    /// A split's new pane mounts after the shell already moved the focus
    /// to it (its focus call found no view), so the pane claims it here.
    /// Nil: the reader never grabs the keyboard by itself.
    public let shouldAutoFocus: (@MainActor () -> Bool)?

    public init(attach: @escaping @MainActor (MarkdownPlatformScrollView) -> Void,
                shouldAutoFocus: (@MainActor () -> Bool)? = nil) {
        self.attach = attach
        self.shouldAutoFocus = shouldAutoFocus
    }
}

public extension EnvironmentValues {
    /// See `MarkdownScrollViewSink`.
    @Entry var markdownScrollViewSink: MarkdownScrollViewSink? = nil
    /// iOS / visionOS: hardware-keyboard j/k/d/u/g/G/space scrolling in
    /// the read pane (macOS routes these through the app's key monitor).
    @Entry var markdownKeyboardScrolling: Bool = true
    /// "Divisor" (Settings → Aparência): how `---` draws in every
    /// reader below. Inject at the root next to `\.theme`; hosted
    /// roots (`NSHostingController`) forward it like the theme.
    @Entry var markdownHrStyle: MarkdownHrStyle = .line
}
