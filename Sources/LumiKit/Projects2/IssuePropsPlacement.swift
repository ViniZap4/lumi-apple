import Foundation

/// Where an issue shows its properties (SPEC-QUADRO-VIVO §11,
/// SPEC-PROPRIEDADES §9.1). Two contexts:
///
/// - `panel`: the issue panel (docked or floating) is already a side
///   column, so the properties are **always** the compact top line
///   (wrapping chips), never a second column. `Space v p` there folds /
///   unfolds the secondary properties (`z a`).
/// - `full` ("nota inteira"): the issue open as a whole note: the panel in
///   full screen (`Ctrl-w z`) or a pane at least `paneRailMinWidth` wide.
///   Here the preference applies: a right side rail (the default,
///   GitHub-like) or the top line. `Space v p` hides / shows them.
///
/// The preference is stored per device as `issue_props` in `apple.yaml`
/// ("Ajustes → Aparência → Propriedades da issue", or the rail's button);
/// it only ever applies to the `full` context.
public enum IssuePropsPlacement: String, CaseIterable, Sendable {
    case rail, top

    /// A pane at least this wide (pt) is a whole note: the rail is allowed.
    public static let paneRailMinWidth: Double = 1100
    /// A full-screen panel narrower than this (a small window) keeps the
    /// top line.
    public static let zoomRailMinWidth: Double = 720

    /// The stored value, read leniently: anything but `top` is the rail.
    public init(stored: String?) { self = stored == "top" ? .top : .rail }

    /// The context an issue is shown in.
    public enum Context: String, Sendable {
        case panel, full
    }

    /// `inPanel`: the issue panel (docked / floating); `zoomed`: that
    /// panel in full screen; `width`: the surface's width in pt.
    public static func context(inPanel: Bool, zoomed: Bool, width: Double) -> Context {
        if inPanel { return zoomed && width >= zoomRailMinWidth ? .full : .panel }
        return width >= paneRailMinWidth ? .full : .panel
    }

    /// What a surface shows for this preference: the rail only in the
    /// `full` context with the rail preferred; the top line otherwise.
    public func effective(_ context: Context) -> IssuePropsPlacement {
        context == .full && self == .rail ? .rail : .top
    }

    /// A pane `width` pt wide (not the panel).
    public func effective(width: Double) -> IssuePropsPlacement {
        effective(Self.context(inPanel: false, zoomed: false, width: width))
    }

    /// The other placement (the settings row cycles on `l` / Enter).
    public var next: IssuePropsPlacement { self == .rail ? .top : .rail }

    /// The settings row's value label.
    public var label: String {
        switch self {
        case .rail: return L("settings.issue_props.rail")
        case .top: return L("settings.issue_props.top")
        }
    }
}
