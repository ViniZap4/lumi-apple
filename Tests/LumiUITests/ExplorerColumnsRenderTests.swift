#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Miller columns over the lumi-projeto shard folders (`Issues/2026/12`):
/// every column draws its rows after each `l` (owner bug 2026-12-07: the
/// middle column stayed empty). The harness mirrors App's ExplorerColumns
/// (columns, enter motion keyed on the folder, stagger, cursor slab).
@Suite("Explorer columns over nested folders (offscreen)", .serialized)
@MainActor
struct ExplorerColumnsRenderTests {
    @Observable @MainActor final class Box { var nav: MillerNav
        init(_ n: MillerNav) { nav = n } }

    struct Col: View {
        let entries: [ExplorerEntry]
        let cursor: Int
        let active: Bool
        @Namespace private var slab
        @Environment(\.theme) private var theme
        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.key) { i, e in
                            ExplorerRowLabel(name: e.name, isFolder: e.kind == .folder, count: e.count, isCursor: i == cursor,
                                             active: active, isOpen: false, hidden: false, icon: nil)
                                .id(e.key)
                                .staggerIn(i, active: true)
                        }
                    }
                    .environment(\.lumiSlab, slab)
                    .animation(.easeInOut(duration: 0.2), value: cursor)
                }
                .onAppear { if cursor >= 0, cursor < entries.count { proxy.scrollTo(entries[cursor].key, anchor: nil) } }
            }
        }
    }

    struct Columns: View {
        let box: Box
        @State private var forward = true
        var body: some View {
            let nav = box.nav
            let dir = nav.dir
            HStack(spacing: 0) {
                Col(entries: nav.parentEntries, cursor: nav.parentCursor, active: false)
                    .frame(width: 200)
                    .lumiEnter(.travel(forward: forward), spring: .gentle, delay: 0.04, trigger: dir)
                Col(entries: nav.entries, cursor: nav.cursor, active: true)
                    .frame(width: 260)
                    .lumiEnter(.travel(forward: forward), spring: .gentle, trigger: dir)
                Col(entries: nav.previewEntries ?? [], cursor: nav.previewCursor, active: false)
                    .frame(maxWidth: .infinity)
            }
            .clipped()
            .onChange(of: dir) { o, n in forward = n.count >= o.count }
        }
    }

    /// Dark-pixel census of a region, to tell blank from drawn.
    static func ink(_ rep: NSBitmapImageRep, x0: Int, x1: Int, bg: NSColor) -> Int {
        var n = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: x0, to: min(x1, rep.pixelsWide), by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let b = bg.usingColorSpace(.sRGB) else { continue }
                if abs(c.redComponent - b.redComponent) + abs(c.greenComponent - b.greenComponent) + abs(c.blueComponent - b.blueComponent) > 0.25 { n += 1 }
            }
        }
        return n
    }

    @Test("middle column draws after l into Issues, then Issues/2026")
    func nested() throws {
        var notes: [ExplorerNote] = [ExplorerNote(id: "Comece aqui.md", path: "Comece aqui.md")]
        for n in 1...3 { notes.append(ExplorerNote(id: "i\(n)", path: "Issues/2026/12/LUMI-\(n) x.md")) }
        notes.append(ExplorerNote(id: "p", path: "Projetos/a.md"))
        let tree = NoteTree.build(notes, extraFolders: ["Issues", "Issues/2026", "Issues/2026/12", "Projetos"])
        let box = Box(MillerNav(tree: tree))
        let size = NSSize(width: 900, height: 300)
        let theme = LumiTheme.tokyoNight
        let h = StructuredRenderTests.host(Columns(box: box), theme: theme, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        StructuredRenderTests.settle(h, 0.6)
        func census(_ label: String) throws -> Int {
            StructuredRenderTests.settle(h, 1.0)
            let rep = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
            h.cacheDisplay(in: h.bounds, to: rep)
            let bg = rep.colorAt(x: rep.pixelsWide - 4, y: rep.pixelsHigh - 4) ?? .black
            let mid = Self.ink(rep, x0: 2 * 210, x1: 2 * 450, bg: bg)
            print("CENSUS", label, "middle ink", mid)
            return mid
        }
        let i = box.nav.entries.firstIndex { $0.name == "Issues" }!
        box.nav.setCursor(i)
        _ = try census("root")
        _ = box.nav.right()
        #expect(try census("Issues") > 20, "middle column blank in Issues")
        _ = box.nav.right()
        #expect(try census("Issues/2026") > 20, "middle column blank in Issues/2026")
    }
}
#endif
