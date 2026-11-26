import Foundation

/// Modo zen (PHASE3-PROPOSAL §7): the reveal state machine for the
/// top-left hot corner, shared contract with the web
/// (`web-client/src/lib/zen.svelte.ts`).
///
/// Zen hides every bar and, on the Mac, the window's traffic lights.
/// The pointer entering the hot corner reveals the traffic lights and the
/// corner dock; once revealed, the dock's own strip keeps them; leaving
/// both hides them after `hideDelay`. Only the pointer reveals (there is
/// no keyboard input here at all), and turning zen off clears the reveal.
///
/// Pure and clock-free: the host feeds pointer positions (top-left
/// origin, points) and runs the returned effect — it owns the timer.
public struct ZenReveal: Sendable, Equatable {
    /// The hot corner, in points from the window's top-left.
    public static let hotCornerWidth: Double = 72
    public static let hotCornerHeight: Double = 40
    /// How long the revealed chrome lingers after the pointer leaves.
    public static let hideDelay: TimeInterval = 0.6
    /// Reduce Motion: the reveal / hide is an opacity dissolve this long.
    public static let reducedDissolve: TimeInterval = 0.09

    /// What the host must do after an input.
    public enum Effect: Sendable, Equatable {
        case none
        /// Show the chrome now (and cancel a pending hide).
        case reveal
        /// Start the hide timer (`hideDelay`), then call `hideTimerFired`.
        case scheduleHide
        /// Cancel a pending hide; the chrome stays.
        case cancelHide
        /// Hide the chrome now (zen turned off / on: no pending timer).
        case hideNow
    }

    public private(set) var isOn: Bool
    public private(set) var isRevealed = false
    public private(set) var hidePending = false

    public init(isOn: Bool = false) { self.isOn = isOn }

    /// Is the point inside the hot corner?
    public static func inHotCorner(x: Double, y: Double) -> Bool {
        x >= 0 && y >= 0 && x <= hotCornerWidth && y <= hotCornerHeight
    }

    /// Turn zen on or off. Either way the chrome starts hidden.
    @discardableResult
    public mutating func set(on: Bool) -> Effect {
        isOn = on
        let was = isRevealed || hidePending
        isRevealed = false
        hidePending = false
        return was ? .hideNow : .none
    }

    @discardableResult
    public mutating func toggle() -> Effect { set(on: !isOn) }

    /// The pointer moved to (x, y), top-left origin. `dockMaxX` is the
    /// right edge of the revealed corner dock (it keeps the reveal while
    /// the pointer is over it). nil = the pointer left the window.
    @discardableResult
    public mutating func pointer(x: Double?, y: Double?, dockMaxX: Double = 0) -> Effect {
        guard isOn else { return .none }
        let inside: Bool
        if let x, let y {
            inside = Self.inHotCorner(x: x, y: y)
                || (isRevealed && x >= 0 && y >= 0 && x <= max(dockMaxX, Self.hotCornerWidth) && y <= Self.hotCornerHeight)
        } else {
            inside = false
        }
        if inside {
            if !isRevealed {
                isRevealed = true
                hidePending = false
                return .reveal
            }
            if hidePending {
                hidePending = false
                return .cancelHide
            }
            return .none
        }
        if isRevealed, !hidePending {
            hidePending = true
            return .scheduleHide
        }
        return .none
    }

    /// The host's hide timer ran out.
    public mutating func hideTimerFired() {
        guard hidePending else { return }
        hidePending = false
        isRevealed = false
    }

    /// Bars that show: never in zen; the chrome dock only while revealed.
    public var showsBars: Bool { !isOn }
    public var showsWindowButtons: Bool { !isOn || isRevealed }
}
