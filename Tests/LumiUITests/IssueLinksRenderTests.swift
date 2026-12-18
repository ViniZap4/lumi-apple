#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-345: the "Vínculos" section offscreen (SPEC-PROJECTS §3.4): commit,
/// PR, repo and page chips with lumi's own icons, an inert invalid item,
/// the paste box with a refusal line, and the floating panel with links.
/// PNGs land in `LUMI_RENDER_DIR` (issue-links-*).
@Suite("Issue links (offscreen)", .serialized)
@MainActor
struct IssueLinksRenderTests {
    static let links: [String] = [
        "https://forge.example/acme/app/pull/12",
        "https://forge.example/acme/app/commit/0123456789abcdef0123456789abcdef01234567",
        "https://git.example/grp/app.git",
        "[Build log](https://ci.example/runs/981)",
        "https://docs.example/guide/a/b?x=1#h",
        "javascript:alert(1)",
    ]

    static func png(_ view: some View, size: CGSize, theme: LumiTheme, name: String) throws -> NSImage {
        let root = view
            .environment(\.theme, theme.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(theme.tokens.background)
        let r = ImageRenderer(content: root)
        r.scale = 2
        let image = try #require(r.nsImage)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] {
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        return image
    }

    @Test("chips by kind, an inert item, the cursor and the paste box with a refusal", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func section(theme: LumiTheme) throws {
        let items = IssueLinks.read(.strs(Self.links.map { GS($0) }))
        #expect(items.map { $0.link?.kind } == [.pr, .commit, .repo, .url, .url, nil])
        #expect(IssueLinksSection.accessibilityName(items[0].link!) == "Pull request, acme/app#12")
        let tag = theme.tokens.isDark ? "dark" : "light"
        let box = IssueLinkBox(url: "http://ci.example/runs/1", error: .scheme)
        let view = IssueLinksSection(items: items, cursor: 1, canWrite: true, box: .constant(box), hintPrefix: "t",
                                     open: { _ in }, focus: { _ in }, add: {}, submit: {}, cancel: {})
            .padding(12)
        let img = try Self.png(view, size: CGSize(width: 380, height: 300), theme: theme, name: "issue-links-section-\(tag)")
        #expect(img.size.width == 380)
        let empty = IssueLinksSection(items: [], cursor: nil, canWrite: true, box: .constant(IssueLinkBox()), hintPrefix: "t",
                                      open: { _ in }, focus: { _ in }, add: {}, submit: {}, cancel: {})
            .padding(12)
        _ = try Self.png(empty, size: CGSize(width: 380, height: 80), theme: theme, name: "issue-links-empty-\(tag)")
    }

    @Test("no link: the section never shows; the box shows it")
    func emptySectionNeverShows() {
        #expect(!IssueLinksSection.shows(items: 0, boxOpen: false))
        #expect(IssueLinksSection.shows(items: 0, boxOpen: true))
        #expect(IssueLinksSection.shows(items: 2, boxOpen: false))
    }

    @Test("the keys hint shows only while the section has the keyboard")
    func keysHintOnlyWhenFocused() {
        #expect(IssueLinksSection.keysHint(focused: false, boxOpen: false) == nil)
        #expect(IssueLinksSection.keysHint(focused: true, boxOpen: true) == nil)
        #expect(IssueLinksSection.keysHint(focused: true, boxOpen: false) == "Enter abre · y copia · e título · dd remove · a adiciona")
        L10n.$override.withValue(.en) {
            #expect(IssueLinksSection.keysHint(focused: false, boxOpen: false) == nil)
            #expect(IssueLinksSection.keysHint(focused: true, boxOpen: false)?.hasPrefix("Enter opens") == true)
        }
    }

    @Test("+ propriedade offers links first on an issue only")
    func addKeyOffersLinks() {
        #expect(PropRows.addSuggestions(present: [], schema: nil, bookKeys: ["tags": 3], issue: true).first == "links")
        #expect(!PropRows.addSuggestions(present: [], schema: nil, bookKeys: ["tags": 3]).contains("links"))
    }

    @Test("English copy", arguments: [LumiTheme.tokyoDay])
    func english(theme: LumiTheme) throws {
        try L10n.$override.withValue(.en) {
            let l = try #require(IssueLinks.of("https://forge.example/acme/app/commit/abcdef1"))
            #expect(IssueLinksSection.accessibilityName(l) == "Commit, acme/app@abcdef1")
            #expect(IssueLinks.Reason.credentials.message == "Links with a password or token are not saved")
            let view = IssueLinksSection(items: IssueLinks.read(.strs(Self.links.map { GS($0) })), cursor: 0, canWrite: true,
                                         box: .constant(IssueLinkBox(url: "https://a.example/?token=x", error: .credentials)),
                                         hintPrefix: "t", open: { _ in }, focus: { _ in }, add: {}, submit: {}, cancel: {})
                .padding(12)
            _ = try Self.png(view, size: CGSize(width: 380, height: 300), theme: theme, name: "issue-links-section-en")
        }
    }

    @Test("the floating panel shows Vínculos after the properties", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func panel(theme: LumiTheme) async throws {
        let cfg = P2Config.parseYAML(P2PanelRenderFixture.yaml)
        var texts = P2PanelRenderFixture.texts
        let note = try #require(texts["Issues/LUMI-271.md"])
        let block = "links:\n" + Self.links.map { "  - \"\($0)\"\n" }.joined()
        texts["Issues/LUMI-271.md"] = note.replacingOccurrences(of: "trail:\n", with: block + "trail:\n")
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        vm.click("Issues/LUMI-271.md")
        let tag = theme.tokens.isDark ? "dark" : "light"
        let h = P2FlowRenderTests.host(vm, theme: theme, size: NSSize(width: 1280, height: 980))
        P2ProjectRenderTests.settle(h)
        vm.handleKey("<Tab>")
        for _ in 0..<100 where vm.panelLinkItems.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(vm.panelLinkItems.count == Self.links.count)
        vm.panelRowClicked(.link(0))
        vm.handleKey("j")
        #expect(vm.panelCurrentRow == .link(1))
        try await Task.sleep(for: .milliseconds(200))
        P2ProjectRenderTests.settle(h)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "issue-links-panel-\(tag)")
    }
}
#endif
