#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Batch 2026-12-02 follow-up #1: links in Kanban cards and canvas text
/// nodes report hover (the hover card) and are followed by the host with
/// the shared resolver from the board's path.
@Suite("Links in board cards and canvas nodes", .serialized)
@MainActor
struct StructuredLinksTests {
    /// The card text as the board renders it (the parser rewrites
    /// `[[Texto e citações#Citações]]` to a relative `.md` link).
    static let card = "Ler [[Texto e citações#Citações]] e [[Blocos reutilizáveis#^resumo|o resumo]]"

    @Test("the wiki link renders as a relative URL the shared resolver maps from the board's path")
    func resolves() throws {
        let doc = MarkdownParser.parse(Self.card)
        guard case let .paragraph(inline)? = doc.blocks.first else { Issue.record("no paragraph"); return }
        let attr = InlineRenderer.render(inline, theme: LumiTheme.tokyoNight.tokens)
        let urls = attr.runs.compactMap(\.link)
        #expect(urls.count == 2)
        let notes = [
            ExplorerNote(id: "a", path: "Formatação/Texto e citações.md", title: "Texto e citações"),
            ExplorerNote(id: "b", path: "Componentes/Blocos reutilizáveis.md", title: "Blocos reutilizáveis"),
            ExplorerNote(id: "q", path: "Quadros/Sprint.md", title: "Sprint"),
        ]
        // Markdown hrefs are exact (CONTRACT links §1); the host maps a
        // rendered wikilink back to the `[[…]]` written in the card and
        // resolves that with the wiki rules (AppState.classifyLink).
        func classify(_ url: URL) -> LinkTarget {
            let file = LinkRouting.rawFile(url.absoluteString)
            let stem = NoteTree.stem(file)
            let target = LinkRouting.wikiTargetList(in: Self.card).first { NoteTree.baseName($0) == stem } ?? file
            return LinkRouting.classify(notes, from: "Quadros/Sprint.md", href: target, wiki: true)
        }
        let first = try #require(urls.first)
        guard case let .note(n) = classify(first) else {
            Issue.record("not a note: \(first)"); return
        }
        #expect(n.path == "Formatação/Texto e citações.md")
        #expect(LinkRouting.anchor(of: first.absoluteString) == "Citações")
        let second = try #require(urls.last)
        guard case let .note(m) = classify(second) else {
            Issue.record("not a note: \(second)"); return
        }
        #expect(m.path == "Componentes/Blocos reutilizáveis.md")
        #expect(LinkRouting.anchor(of: second.absoluteString) == "^resumo")
    }

    @Test("tracked text: link runs are tagged (no .link left), the text is unchanged")
    func segmented() throws {
        var a = AttributedString("Ler ")
        var l = AttributedString("Texto")
        l.link = URL(string: "Texto.md")
        a += l + AttributedString(" fim")
        // The view builds; its runs carry LinkMark, not .link (the host
        // follows the click — no double open through openURL).
        _ = LinkTrackingText.segmented(a)
        let box = LinkRunBox()
        box.runs = [(URL(string: "Texto.md")!, CGRect(x: 20, y: 0, width: 30, height: 14)),
                    (URL(string: "Texto.md")!, CGRect(x: 0, y: 16, width: 12, height: 14))]
        #expect(box.link(at: CGPoint(x: 25, y: 7))?.url.absoluteString == "Texto.md")
        #expect(box.link(at: CGPoint(x: 25, y: 7))?.rect == CGRect(x: 20, y: 0, width: 30, height: 14), "one line only")
        #expect(box.link(at: CGPoint(x: 80, y: 7)) == nil)
    }

    @Test("the renderer records where each link lands; hover and click route through StructuredLinks")
    func tracksAndRoutes() async throws {
        let doc = MarkdownParser.parse(Self.card)
        guard case let .paragraph(inline)? = doc.blocks.first else { Issue.record("no paragraph"); return }
        let attr = InlineRenderer.render(inline, theme: LumiTheme.tokyoNight.tokens)
        let box = LinkRunBox()
        var hovered: [URL?] = []
        let hook = MarkdownLinkHover { url, _ in hovered.append(url); return true }
        let view = LinkTrackingText(attributed: attr, hover: hook, box: box)
            .font(.system(size: 14)).frame(width: 260, alignment: .leading).padding(10)
        let host = NSHostingView(rootView: view.environment(\.theme, LumiTheme.tokyoNight.tokens))
        host.frame = NSRect(x: 0, y: 0, width: 280, height: 90)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        let deadline = Date().addingTimeInterval(3)
        while box.runs.isEmpty, Date() < deadline {
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: rep)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let runs = box.runs
        #expect(Set(runs.map(\.url.absoluteString)).count == 2)
        let first = try #require(runs.first)
        #expect(first.rect.width > 20 && first.rect.minX > 10, "after \"Ler \"")
        #expect(box.link(at: CGPoint(x: first.rect.midX, y: first.rect.midY))?.url == first.url)

        // The host side: hover remembers the link, a click follows it.
        let links = StructuredLinks()
        var opened: [URL] = []
        links.open = { opened.append($0) }
        links.hover = hook
        #expect(!links.click(), "nothing hovered: the click is the card's")
        _ = links.tracker.handle(first.url, first.rect)
        #expect(links.hovered == first.url && hovered.last == first.url)
        #expect(links.click())
        #expect(opened == [first.url])
        _ = links.tracker.handle(nil, .zero)
        #expect(links.hovered == nil && !links.click())
    }
}
#endif
