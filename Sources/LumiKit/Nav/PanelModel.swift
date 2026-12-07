import Foundation

/// Which side the floating panel docks to (SPEC-NAVEGACAO §4.2).
public enum PanelDock: String, Sendable, CaseIterable {
    case left, right

    /// Persisted setting (`panel.dock`, per device).
    public static func parse(_ raw: String?) -> PanelDock { PanelDock(rawValue: raw ?? "") ?? .right }
}

/// Geometry of the floating panel: 38 % of the window, 360…560 pt, and the
/// pane area keeps at least 320 pt (below it the panel overlays instead of
/// shrinking it); under 640 pt wide it is a bottom sheet.
public enum PanelLayout {
    public static let minWidth = 360.0
    public static let maxWidth = 560.0
    public static let minPaneArea = 320.0
    public static let narrow = 640.0
    public static let cornerRadius = 12.0

    public enum Placement: Equatable, Sendable {
        case side(width: Double)
        case bottomSheet
    }

    /// `remembered`: the width the user dragged to (clamped), if any.
    public static func placement(windowWidth: Double, remembered: Double? = nil) -> Placement {
        guard windowWidth >= narrow else { return .bottomSheet }
        let ideal = remembered ?? windowWidth * 0.38
        return .side(width: min(maxWidth, max(minWidth, ideal)))
    }

    /// The panel never reflows the panes: it overlays them. True when the
    /// pane area left beside it is below the minimum, so the panel is
    /// drawn over content instead of reserving room.
    public static func overlaysContent(windowWidth: Double, panelWidth: Double) -> Bool {
        windowWidth - panelWidth < minPaneArea
    }

    /// Dropping the header across the midline flips the dock.
    public static func dock(afterDragTo x: Double, windowWidth: Double) -> PanelDock { x < windowWidth / 2 ? .left : .right }
}
