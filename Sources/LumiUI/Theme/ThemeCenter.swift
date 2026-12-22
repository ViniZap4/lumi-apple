import SwiftUI
import Observation
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// The theme every window draws with: the person's choice (one for dark,
/// one for light, and the mode) over the system's appearance. One per app,
/// so a change reaches all windows at once.
@Observable
@MainActor
public final class ThemeCenter {
    public static let shared = ThemeCenter()

    /// The system's own appearance, not a window's: a window pinned to a
    /// theme's polarity must not hide a change of the system.
    public private(set) var systemIsDark = true
    #if canImport(AppKit)
    @ObservationIgnored private var observation: NSKeyValueObservation?
    #endif
    @ObservationIgnored private var cache: [String: LumiTheme] = [:]

    /// The themes to choose from: the person's and lumi's.
    public let library: ThemeLibrary

    public init(library: ThemeLibrary = .shared) {
        self.library = library
        #if canImport(AppKit)
        // The first frame, before the app object exists.
        systemIsDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        #endif
    }

    /// Start following the system (idempotent; once the app is running).
    public func follow() {
        #if canImport(AppKit)
        guard observation == nil, let app = NSApp else { return }
        systemIsDark = Self.isDark(app.effectiveAppearance)
        observation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            // AppKit changes it on the main thread.
            MainActor.assumeIsolated {
                self?.systemChanged(isDark: Self.isDark(NSApp.effectiveAppearance))
            }
        }
        #endif
    }

    public func systemChanged(isDark: Bool) {
        if systemIsDark != isDark { systemIsDark = isDark }
    }

    #if canImport(AppKit)
    static func isDark(_ a: NSAppearance) -> Bool { a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    #endif

    /// The theme one setting names, or its default with the id that is
    /// `missing` on this device.
    public func picked(_ choice: ThemeChoice, _ a: ThemeInfo.Appearance) -> (theme: ThemeInfo, missing: String?) {
        choice.theme(a, lookup: library.theme)
    }

    public func theme(_ choice: ThemeChoice) -> LumiTheme {
        let info = picked(choice, choice.active(systemIsDark: systemIsDark)).theme
        if let hit = cache[info.id], hit.info == info, ThemeFiles.same(hit.info.id, info.id) { return hit }
        let t = LumiTheme(info)
        cache[info.id] = t
        return t
    }
}
