#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of the date chips and external links (batch 1203
/// icons). PNGs land in `LUMI_RENDER_DIR` when set.
@Suite("Date icons and link icons (offscreen)", .serialized)
@MainActor
struct DateIconRenderTests {
    static func item(_ title: String, kind: String = "task", date: String = "", time: String = "", remind: String = "",
                     recurrence: String = "", overdue: Bool = false, done: Bool = false, order: Int) -> AgendaEntry {
        var it = Ops.AgendaItem()
        it.kind = GS(kind); it.note = "Projetos/Lançamento.md"; it.title = GS(title); it.date = GS(date); it.due = GS(date)
        it.time = GS(time); it.remind = GS(remind); it.recurrence = GS(recurrence); it.overdue = overdue; it.done = done
        it.order = order
        return AgendaEntry(item: it, bookID: "b1", bookName: "Trabalho")
    }

    static let today = "2026-12-03"

    static var chips: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Cartões").font(.caption.weight(.semibold))
            KanbanChips(meta: KanbanCardMeta.parse("Revisar tokens @{2026-12-01} @@{14:00} #p1 (@2026-12-01 09:30) 🔁 every week"), today: today)
            KanbanChips(meta: KanbanCardMeta.parse("Escrever docs @{2026-12-04} (@2026-12-04 08:00)"), today: today)
            KanbanChips(meta: KanbanCardMeta.parse("Sem prazo @@{16:30}"), today: today)
            Text("Agenda / Início Hoje").font(.caption.weight(.semibold))
            AgendaRow(entry: item("Pagar a fatura", date: "2026-12-01", remind: "2026-12-01 09:00", overdue: true, order: 1),
                      today: today, selected: false, actions: AgendaActions())
            AgendaRow(entry: item("Reunião semanal", date: "2026-12-03", time: "10:00", recurrence: "every week", order: 2),
                      today: today, selected: true, actions: AgendaActions())
            AgendaRow(entry: item("Ler o relatório", kind: "card", date: "2026-12-05", remind: "2026-12-05 18:00", order: 3),
                      today: today, selected: false, actions: AgendaActions())
            Text("Canvas").font(.caption.weight(.semibold))
            HStack(spacing: 4) {
                DateChip.chips(CanvasBoardModel.nodeDates("Entregar 📅 2026-12-02 ⏳ 2026-11-30 🔁 every month (@2026-12-02 10:00)"), today: today, theme: LumiTheme.tokyoNight.tokens)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static let linksText = """
    Leia a [documentação do Swift](https://www.swift.org/documentation/) e o \
    [blog](https://example.com/blog?id=1), ou veja <https://github.com/ViniZap4>. \
    Um link interno: [[Comece aqui]] e um código `https://nada.com`.
    """

    @Test("chips: board, agenda, canvas", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func dateChips(theme: LumiTheme) throws {
        let h = StructuredRenderTests.host(Self.chips.background(theme.tokens.background), theme: theme, size: NSSize(width: 640, height: 420))
        StructuredRenderTests.settle(h)
        try StructuredRenderTests.png(h, "mac-date-chips-\(theme.tokens.isDark ? "dark" : "light")")
    }

    static func linksView(_ theme: LumiTheme) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MarkdownReader(title: "Links", text: Self.linksText, readingWidth: 560, showsHeader: false)
                .frame(height: 150)
            CompactProse(text: Self.linksText)
                .frame(width: 300, alignment: .topLeading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.tokens.overlayBackground))
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.tokens.background)
    }

    /// The reader is a TextKit view that parses off the main actor: host
    /// it in a borderless window (never ordered front) and draw a few
    /// times while the parse lands.
    static func shoot<V: View>(_ view: V, theme: LumiTheme, size: NSSize, name: String) async throws {
        let root = view.environment(\.theme, theme.tokens).environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .frame(width: size.width, height: size.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.close() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 60_000_000)
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    @Test("links: reader paragraph and compact prose (globe fallback)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func links(theme: LumiTheme) async throws {
        try await Self.shoot(Self.linksView(theme), theme: theme, size: NSSize(width: 640, height: 340),
                             name: "mac-links-\(theme.tokens.isDark ? "dark" : "light")")
    }

    /// A stand-in favicon: a filled rounded square with a letter.
    static func stub(_ color: NSColor, _ letter: String) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in
            color.setFill()
            NSBezierPath(rect: r).fill()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: NSColor.white]
            let sz = (letter as NSString).size(withAttributes: a)
            (letter as NSString).draw(at: NSPoint(x: (r.width - sz.width) / 2, y: (r.height - sz.height) / 2), withAttributes: a)
            return true
        }
    }

    @Test("links: favicons from the book's server (stubbed source)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func linksWithFavicons(theme: LumiTheme) async throws {
        let center = FaviconCenter.shared
        center.source = FaviconSource(isFollowed: { _ in true }, kept: { _ in nil }) { _ in nil }
        defer { center.source = nil }
        center.setImage(Self.stub(.systemOrange, "S"), for: "www.swift.org")
        center.setImage(Self.stub(.black, "G"), for: "github.com")
        // example.com has none: the globe stays.
        try await Self.shoot(Self.linksView(theme), theme: theme, size: NSSize(width: 640, height: 340),
                             name: "mac-links-favicons-\(theme.tokens.isDark ? "dark" : "light")")
        #expect(center.image(for: "github.com") != nil)
        #expect(center.image(for: "example.com") == nil)
        center.enabled = false
        #expect(center.image(for: "github.com") == nil)
        center.enabled = true
    }

    @Test("DateIcon maps 1:1 to SF Symbols that exist")
    func mapping() {
        #expect(DateIcon.due.symbol == "calendar")
        #expect(DateIcon.recurrence.symbol == "arrow.triangle.2.circlepath")
        #expect(DateIcon.remind.symbol == "bell")
        #expect(DateIcon.scheduled.symbol == "hourglass")
        #expect(DateIcon.overdue.symbol == "calendar.badge.exclamationmark")
        for icon in DateIcon.allCases {
            #expect(NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil, "\(icon)")
        }
        #expect(Set(DateIcon.allCases.map(\.symbol)).count == DateIcon.allCases.count)
    }

    @Test("favicon attachment: fixed size, part of the link, skipped by copy")
    func attachment() {
        let style = MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens)
        let doc = MarkdownParser.parse("Veja [o site](https://github.com/x) e `https://nada.com` e [[Nota]].", baseURL: nil)
        let builder = MarkdownAttributedBuilder(style: style)
        let out = NSMutableAttributedString()
        for b in doc.blocks { out.append(builder.fragment(for: b)) }
        var favs: [FaviconAttachment] = []
        out.enumerateAttribute(.attachment, in: NSRange(location: 0, length: out.length)) { v, r, _ in
            if let f = v as? FaviconAttachment {
                favs.append(f)
                #expect(out.attribute(.link, at: r.location, effectiveRange: nil) as? URL == URL(string: "https://github.com/x"))
            }
        }
        #expect(favs.count == 1)
        #expect(favs.first?.host == "github.com")
        #expect(favs.first?.bounds.height == 14)
        #expect(!out.lumiCopyText(in: NSRange(location: 0, length: out.length)).contains("\u{FFFC}"))
    }
}
#endif
