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
        /// Where the active column's rows sit (window space), to tell
        /// whether the cursor row is on screen.
        @ObservationIgnored var frames: [String: CGRect] = [:]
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
    // MARK: Faithful harness (LUMI-137)

    /// The App column as shipped: equatable rows, scroll-to-cursor, empty text.
    struct RealCol: View {
        var box: Box?
        @Environment(\.lumiDensity) private var density
        private var rowHeight: CGFloat { density.rowHeight }
        let entries: [ExplorerEntry]
        let cursor: Int
        let active: Bool
        @Namespace private var slab
        @Environment(\.theme) private var theme
        var body: some View {
            if entries.isEmpty {
                Text("empty").foregroundStyle(theme.textDim).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element.key) { i, e in
                                ExplorerRowLabel(name: e.name, isFolder: e.kind == .folder, count: e.count, isCursor: i == cursor,
                                                 active: active, isOpen: false, hidden: false, icon: nil)
                                    .equatable()
                                    .staggerIn(i, active: true)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
                                        if active { box?.frames[e.key] = f }
                                    }
                                    .id(e.key)
                            }
                        }
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .environment(\.lumiSlab, slab)
                        .animation(.easeInOut(duration: 0.2), value: cursor)
                    }
                    .scrollIndicators(.never)
                    .modifier(ExplorerCursorScroll(proxy: proxy, keys: entries.map(\.key), cursor: cursor, rowHeight: rowHeight))
                }
            }
        }
    }

    struct RealColumns: View {
        let box: Box
        @State private var forward = true
        var body: some View {
            let nav = box.nav
            let dir = nav.dir
            HStack(spacing: 0) {
                Group {
                    if nav.parent != nil {
                        RealCol(entries: nav.parentEntries, cursor: nav.parentCursor, active: false)
                    } else {
                        Text("book").frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .frame(width: 200)
                .lumiEnter(.travel(forward: forward), spring: .gentle, delay: 0.04, trigger: dir)
                ZStack(alignment: .topLeading) {
                    RealCol(box: box, entries: nav.entries, cursor: nav.cursor, active: true)
                        .id("current:" + dir)
                }
                .frame(width: 260)
                .lumiEnter(.travel(forward: forward), spring: .gentle, trigger: dir)
                Group {
                    if let cur = nav.current, cur.kind == .folder {
                        RealCol(entries: nav.previewEntries ?? [], cursor: nav.previewCursor, active: false)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity)
                .lumiEnter(MotionFrom(x: 10, opacity: 0), spring: .gentle, delay: 0.08, trigger: dir)
            }
            .clipped()
            .onChange(of: dir) { o, n in forward = n.count >= o.count }
        }
    }

    @Test("faithful columns: every step of a walk draws the middle column")
    func walk() throws {
        var notes: [ExplorerNote] = [ExplorerNote(id: "Comece aqui.md", path: "Comece aqui.md")]
        for n in 1...120 { notes.append(ExplorerNote(id: "i\(n)", path: "Issues/2026/12/LUMI-\(n) x.md")) }
        for n in 1...30 { notes.append(ExplorerNote(id: "d\(n)", path: "Documentação/Doc \(n).md")) }
        notes.append(ExplorerNote(id: "b", path: "Documentação/Briefs/Brief a.md"))
        notes.append(ExplorerNote(id: "p", path: "Projetos/a.md"))
        notes.append(ExplorerNote(id: "c", path: "Ciclos/c.md"))
        let tree = NoteTree.build(notes)
        var nav = MillerNav(tree: tree)
        nav.hiddenFolders = ["Issues", "Ciclos", "Releases"]
        let box = Box(nav)
        let size = NSSize(width: 900, height: 300)
        let h = StructuredRenderTests.host(RealColumns(box: box), theme: LumiTheme.tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        StructuredRenderTests.settle(h, 0.6)
        var step = 0
        func check(_ label: String) throws {
            StructuredRenderTests.settle(h, 0.35)
            let rep = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
            h.cacheDisplay(in: h.bounds, to: rep)
            let bg = rep.colorAt(x: rep.pixelsWide - 4, y: rep.pixelsHigh - 4) ?? .black
            let mid = Self.ink(rep, x0: 2 * 205, x1: 2 * 455, bg: bg)
            let right = Self.ink(rep, x0: 2 * 465, x1: 2 * 900, bg: bg)
            _ = right
            try StructuredRenderTests.png(h, "walk-\(step)")
            step += 1
            #expect(mid > 20, "middle column blank at \(label)")
        }
        try check("root")
        box.nav.reveal(noteID: "i100"); try check("reveal i100")
        _ = box.nav.left(); try check("h → 2026")
        _ = box.nav.left(); try check("h → Issues")
        _ = box.nav.left(); try check("h → root")
        box.nav.setCursor(box.nav.entries.firstIndex { $0.name == "Documentação" }!); try check("cursor Documentação")
        _ = box.nav.right(); try check("l → Documentação")
        box.nav.bottom(); try check("G")
        box.nav.top(); try check("gg")
        _ = box.nav.right(); try check("l → Briefs")
        _ = box.nav.left(); try check("h → Documentação")
        box.nav.bottom(); try check("G again")
        _ = box.nav.left(); try check("h → root")
        _ = box.nav.right(); try check("l → Documentação 2")
    }
    @Test("explorer columns, dark and light (PNGs with LUMI_RENDER_DIR)")
    func renders() throws {
        var notes: [ExplorerNote] = [ExplorerNote(id: "Comece aqui.md", path: "Comece aqui.md")]
        for n in 1...40 { notes.append(ExplorerNote(id: "i\(n)", path: "Issues/2026/12/LUMI-\(n) x.md")) }
        for n in 1...6 { notes.append(ExplorerNote(id: "d\(n)", path: "Documentação/Doc \(n).md")) }
        notes.append(ExplorerNote(id: "p", path: "Projetos/lumi-apple.md"))
        var nav = MillerNav(tree: NoteTree.build(notes))
        nav.hiddenFolders = ["Issues", "Ciclos", "Releases"]
        nav.reveal(noteID: "d3")
        let box = Box(nav)
        for (theme, tag) in [(LumiTheme.tokyoNight, "dark"), (LumiTheme.defaultLight, "light")] {
            try PanesRenderTests.render(RealColumns(box: box).environment(\.lumiMotionPolicy, .reduced),
                                        size: CGSize(width: 900, height: 360), theme: theme, name: "mb-explorer-\(tag)")
        }
        var root = MillerNav(tree: NoteTree.build(notes))
        root.hiddenFolders = ["Issues", "Ciclos", "Releases"]
        let rootBox = Box(root)
        try PanesRenderTests.render(RealColumns(box: rootBox).environment(\.lumiMotionPolicy, .reduced),
                                    size: CGSize(width: 900, height: 360), theme: .tokyoNight, name: "mb-explorer-root-dark")
    }

    @Test("the first placement centres a deep cursor row, clamped to the content")
    func initialOffset() {
        let f = ExplorerCursorScroll.initialOffset
        #expect(f(0, 120, 28, 4, 300) == 0)
        #expect(f(4, 120, 28, 4, 300) == 0)                 // near the top: no scroll
        let y = f(99, 120, 28, 4, 300)
        let rowTop = 4 + 99 * 28.0
        #expect(rowTop >= y && rowTop + 28 <= y + 300)       // row 100 on screen
        #expect(abs(f(119, 120, 28, 4, 300) - CGFloat(120 * 28 + 8 - 300)) < 0.5) // clamped at the end
        #expect(f(3, 4, 28, 4, 300) == 0)                    // shorter than the viewport
    }

}
#endif
