import CoreGraphics

/// Reading order of the controls inside a settings panel, for the explicit
/// keyboard handoff (Enter on a row hands the keyboard to its panel, Tab and
/// Shift-Tab move inside it). macOS only puts buttons, pop-ups and steppers
/// in the system key-view loop when "Full Keyboard Access" is on, so the
/// panels walk their own controls instead of asking the window for the next
/// key view.
public enum PanelFocusOrder {
    /// Indexes of `frames` (window coordinates, y grows downward) from the
    /// top row to the bottom one, left to right inside a row. Frames whose
    /// tops are within `rowTolerance` points share a row.
    public static func order(_ frames: [CGRect], rowTolerance: CGFloat = 6) -> [Int] {
        var idx = Array(frames.indices)
        idx.sort { a, b in
            let fa = frames[a], fb = frames[b]
            if abs(fa.minY - fb.minY) > rowTolerance { return fa.minY < fb.minY }
            return fa.minX == fb.minX ? a < b : fa.minX < fb.minX
        }
        return idx
    }

    /// The frames whose centre lies inside `container`.
    public static func inside(_ frames: [CGRect], container: CGRect) -> [Int] {
        frames.indices.filter { container.contains(CGPoint(x: frames[$0].midX, y: frames[$0].midY)) }
    }

    /// The position to focus after `current` in an ordered list of `count`
    /// controls, wrapping around; nil when there is nothing to focus. With no
    /// current control, forward starts at the first and backward at the last.
    public static func step(count: Int, current: Int?, backward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let c = current else { return backward ? count - 1 : 0 }
        return backward ? (c - 1 + count) % count : (c + 1) % count
    }
}
