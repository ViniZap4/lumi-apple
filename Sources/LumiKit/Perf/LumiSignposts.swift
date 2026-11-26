import Foundation
import os

/// Signpost intervals for the performance budgets (docs/PERF-BUDGETS.md
/// in the umbrella repo). They show up in Instruments (Points of
/// Interest / os_signpost, subsystem `com.vinizap.lumi`, category
/// `perf`) and in `xctrace` recordings, and cost one branch when no
/// tool is recording.
///
/// Intervals:
/// - `note.open`: open request -> the note view's first frame
///   (budget p75 <= 120 ms with a replica present);
/// - `keystroke.layout`: key down -> the edit applied and laid out
///   (budget p95 <= 8.3 ms at 20 KB, p99 <= 16 ms at 200 KB);
/// - `explorer.open`: `-` -> the floating explorer's first frame
///   (budget first frame <= 16 ms at 10k entries).
///
/// No note content or path is ever attached (LGPD): metadata is limited
/// to sizes and counts.
public enum LumiSignposts {
    public static let subsystem = "com.vinizap.lumi"
    public static let category = "perf"
    public static let signposter = OSSignposter(subsystem: subsystem, category: category)

    /// Whether a tool is recording; skip building metadata otherwise.
    public static var isEnabled: Bool { signposter.isEnabled }

    /// Runs `body` inside a signpost interval named `name`.
    @inlinable
    public static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        guard signposter.isEnabled else { return try body() }
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, state) }
        return try body()
    }

    /// Begins an interval that ends on the next turn of the main queue,
    /// i.e. after this turn's SwiftUI update, TextKit layout and Core
    /// Animation commit: "until the result is on screen" for work that
    /// is synchronous on the main thread (local note open, a keystroke,
    /// the explorer appearing). `size` is an optional magnitude (bytes,
    /// entries) recorded with the interval.
    @MainActor
    public static func untilNextFrame(_ name: StaticString, size: Int? = nil) {
        guard signposter.isEnabled else { return }
        let id = signposter.makeSignpostID()
        let state: OSSignpostIntervalState
        if let size {
            state = signposter.beginInterval(name, id: id, "size=\(size, privacy: .public)")
        } else {
            state = signposter.beginInterval(name, id: id)
        }
        DispatchQueue.main.async {
            signposter.endInterval(name, state)
        }
    }
}
