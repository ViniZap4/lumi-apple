#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The dates surfaces in English (agenda, calendar month / week, the
/// day's date chips). Always renders offscreen (no window); PNGs only
/// with LUMI_RENDER_DIR.
@Suite("Dates in English", .serialized)
@MainActor
struct DatesEnglishRenderTests {
    func surface(_ tab: DatesSurfaceView.Tab, _ mode: CalendarMode, list: Bool) throws -> some View {
        let all = try DatesRenderTests.entries()
        let today = DatesRenderTests.today
        let shown = list ? all.filter { !$0.item.done && $0.item.kind != "daily" || $0.item.kind == "daily" && $0.day == today } : all
        return DatesSurfaceView(entries: shown, today: today, title: L("dates.agenda.title", "Examples"), tab: .constant(tab), mode: .constant(mode),
                                anchor: .constant(today), selection: .constant(nil),
                                actions: AgendaActions(), onToday: {}, onClose: {})
    }

    /// Renders through NSHostingView with the language pinned for the
    /// whole layout pass; returns the bitmap size.
    func render<V: View>(_ view: V, size: CGSize, name: String) throws -> CGSize {
        try L10n.$override.withValue(.en) {
            let host = NSHostingView(rootView: view
                .environment(\.theme, LumiTheme.tokyoNight.tokens)
                .environment(\.lumiMotion, false)
                .environment(\.locale, L10n.locale(for: .en))
                .frame(width: size.width, height: size.height)
                .background(LumiTheme.tokyoNight.tokens.background))
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: .darkAqua)
            host.layoutSubtreeIfNeeded()
            let deadline = Date().addingTimeInterval(0.6)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.layoutSubtreeIfNeeded()
            }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            if let dir = ParityRenderTests.dir {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name + ".png"))
            }
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
    }

    @Test func agendaAndCalendar() throws {
        let a = try render(try L10n.$override.withValue(.en) { try surface(.agenda, .month, list: true) },
                           size: CGSize(width: 900, height: 760), name: "mac-agenda-en")
        #expect(a.width > 0)
        let m = try render(try L10n.$override.withValue(.en) { try surface(.calendar, .month, list: false) },
                           size: CGSize(width: 980, height: 700), name: "mac-calendar-month-en")
        #expect(m.height > 0)
        _ = try render(try L10n.$override.withValue(.en) { try surface(.calendar, .week, list: false) },
                       size: CGSize(width: 980, height: 520), name: "mac-calendar-week-en")
        L10n.$override.withValue(.en) {
            #expect(CalendarMode.month.title == "Month")
            #expect(DateIcon.remind.label == "reminder")
        }
    }
}
#endif
