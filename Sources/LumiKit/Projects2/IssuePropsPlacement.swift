import Foundation

/// Where a note's open properties grid sits (SPEC-QUADRO-VIVO §11.1,
/// SPEC-PROPRIEDADES §7). Closed, the properties are always one quiet line
/// under the title. Open (`Space v p`), the grid replaces the line in
/// place (`line`, the default), or, with `lateral`, sits in a 280 pt right
/// rail when the note is a whole note wide enough: a pane at least
/// `paneRailMinWidth`, or the full-screen panel at least `zoomRailMinWidth`.
/// The docked / floating panel never shows the rail.
///
/// Stored per device as `issue_props` in `apple.yaml` (Ajustes →
/// Aparência → Propriedades da nota). Older values (`rail`, `top`) read
/// as the default.
public enum IssuePropsPlacement: String, CaseIterable, Sendable {
    case line, lateral

    public static let paneRailMinWidth: Double = 1100
    public static let zoomRailMinWidth: Double = 720

    public init(stored: String?) { self = stored == "lateral" ? .lateral : .line }

    /// `inPanel`: the issue panel (docked / floating); `zoomed`: that panel
    /// in full screen; `width`: the surface's width in pt.
    public func rail(inPanel: Bool, zoomed: Bool, width: Double) -> Bool {
        guard self == .lateral else { return false }
        if inPanel { return zoomed && width >= Self.zoomRailMinWidth }
        return width >= Self.paneRailMinWidth
    }

    /// The other placement (the settings row cycles on `l` / Enter).
    public var next: IssuePropsPlacement { self == .line ? .lateral : .line }

    public var label: String { L("settings.issue_props." + rawValue) }
}
