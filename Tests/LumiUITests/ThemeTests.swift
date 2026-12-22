import Foundation
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

@Suite("LumiTheme: the catalogue on the Mac")
@MainActor
struct LumiThemeTests {
    @Test("every built-in has its tokens; dark and light cover them all")
    func all() {
        #expect(LumiTheme.allCases.count == 73)
        #expect(LumiTheme.darkThemes.count == 41 && LumiTheme.lightThemes.count == 32)
        for t in LumiTheme.allCases {
            #expect(t.tokens.name == t.id && t.tokens.logoColors.count == 6)
            #expect(t.tokens.isDark == (t.info.appearance == .dark))
        }
        #expect(LumiTheme.defaultDark.id == ThemeCatalog.defaultID(.dark) && LumiTheme.defaultLight.id == ThemeCatalog.defaultID(.light))
        #expect(LumiTheme.builtin("nope") == nil)
    }

    @Test("success is the theme's own, never a system colour or primary by default")
    func success() {
        for t in LumiTheme.allCases {
            #expect(t.tokens.success == Color(t.info.colors[.success]))
            #expect(t.tokens.toneSlot("success") == t.tokens.success)
        }
    }

    @Test("inks hold DESIGN-LANGUAGE §2.4 in every theme")
    func inks() {
        for t in LumiTheme.allCases {
            let r = t.tokens.ramp, page = RGB.of(t.tokens.background)
            for (n, c, floor) in [("ink1", r.ink1, 4.5), ("ink2", r.ink2, 4.5), ("ink3", r.ink3, 3.0), ("ink4", r.ink4, 2.2)] {
                #expect(OKLab.contrast(RGB.of(c), page) >= floor - 0.02, "\(t.id) \(n)")
            }
        }
    }

    @Test("a tone as text holds 4.5:1; strong differs from the plain tone")
    func toneText() {
        for t in LumiTheme.allCases {
            for tone in ["primary", "secondary", "accent", "success", "warning", "danger", "info", "danger-strong", "1", "6"] {
                #expect(OKLab.contrast(RGB.of(t.tokens.toneText(tone)), RGB.of(t.tokens.background)) >= 4.48, "\(t.id) \(tone)")
            }
            #expect(t.tokens.toneSlot("danger-strong") != t.tokens.toneSlot("danger"))
        }
    }

    @Test("a window pinned to a theme's appearance leaves the app's alone")
    func pinnedWindow() {
        let app = NSApplication.shared, before = app.effectiveAppearance.name
        for scheme in [ColorScheme.dark, .light] {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: Color.clear.preferredColorScheme(scheme))
            w.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            #expect(app.appearance == nil && app.effectiveAppearance.name == before)
            w.close()
        }
    }

    @Test("every window follows one choice, and the system at once")
    func center() {
        let c = ThemeCenter()
        c.systemChanged(isDark: true)
        #expect(c.theme(ThemeChoice()).id == LumiTheme.defaultDark.id)
        var seen = 0
        // Two windows drawing the same choice.
        for _ in 0..<2 { withObservationTracking { _ = c.theme(ThemeChoice()) } onChange: { MainActor.assumeIsolated { seen += 1 } } }
        c.systemChanged(isDark: false)
        #expect(seen == 2 && c.theme(ThemeChoice()).id == LumiTheme.defaultLight.id)
        #expect(c.theme(ThemeChoice(mode: .dark, dark: "dracula")).id == "dracula")
        // The real signal: the app's appearance, not a window's.
        let app = NSApplication.shared, before = app.appearance
        defer { app.appearance = before }
        app.appearance = NSAppearance(named: .darkAqua)
        c.follow()
        #expect(c.systemIsDark)
        app.appearance = NSAppearance(named: .aqua)
        #expect(!c.systemIsDark && c.theme(ThemeChoice()).id == LumiTheme.defaultLight.id)
        #expect(ThemeCenter.isDark(NSAppearance(named: .darkAqua)!) && !ThemeCenter.isDark(NSAppearance(named: .aqua)!))
    }
}
