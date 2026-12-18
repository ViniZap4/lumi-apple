import Foundation
import Testing
@testable import LumiKit

/// The "Vínculos" section of the floating issue panel (SPEC-PROJECTS §3.4):
/// rows per link, `Enter` opens through the host only, `y` copies, `a`
/// pastes (refusals stay in the box and write nothing), `e` retitles,
/// `d d` removes; each write is one op with its undo token.
@MainActor
@Suite("Projects2: issue links in the panel")
struct P2PanelLinksTests {
    static let path = "Issues/LUMI-345.md"
    static let issue = """
    ---
    lumi: issue
    key: LUMI-345
    title: Vínculos externos
    type: task
    status: doing
    projects: ["[[Projetos/mac]]"]
    links:
      - "https://forge.example/acme/app/pull/12"
      - "javascript:alert(1)"
    ---
    Corpo.
    """

    static func open() async throws -> (P2ViewModel, MemoryProjectBackend) {
        let cfg = P2Config.parseYAML(P2PanelKeysTests.yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            path: issue,
        ], today: "2026-12-17")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        vm.click(path)
        vm.openPanel()
        for _ in 0..<100 where vm.panelMeta == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        return (vm, mem)
    }

    static func wait(_ mem: MemoryProjectBackend, _ f: (String) -> Bool) async throws {
        for _ in 0..<200 where !f(mem.texts[path] ?? "") { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test("no link: no links row even with the grid open; + propriedade → links opens the box")
    func emptyIssueHasNoLinksRow() async throws {
        let cfg = P2Config.parseYAML(P2PanelKeysTests.yaml)
        let bare = Self.issue.replacingOccurrences(of: "links:\n  - \"https://forge.example/acme/app/pull/12\"\n  - \"javascript:alert(1)\"\n", with: "")
        #expect(!bare.contains("links:"))
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            Self.path: bare,
        ], today: "2026-12-17")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        vm.click(Self.path)
        vm.openPanel()
        for _ in 0..<100 where vm.panelMeta == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        vm.setPanelGrid(true)
        #expect(vm.panelLinkItems.isEmpty)
        #expect(!vm.panelRows.contains(.links))
        vm.propAddKey("links")
        #expect(vm.linkBox != nil)
        #expect(vm.panelRows.contains(.links))
        vm.cancelLinkBox()
        #expect(!vm.panelRows.contains(.links))
    }

    @Test("links are rows after the properties; invalid items are inert")
    func rowsAndOpen() async throws {
        let (vm, _) = try await Self.open()
        let items = vm.panelLinkItems
        #expect(items.count == 2)
        #expect(items[0].link?.kind == .pr && items[0].link?.label == "acme/app#12")
        #expect(items[1].link == nil)
        #expect(vm.panelRows.contains(.link(0)) && vm.panelRows.contains(.link(1)))
        // the grid never shows `links` as a property row
        #expect(!vm.panelGridRows.contains { $0.key == "links" })
        var opened: [URL] = []
        var flashes: [String] = []
        vm.onOpenExternal = { opened.append($0) }
        vm.onFlash = { t, _, _ in flashes.append(t) }
        vm.panelRowClicked(.link(0))
        #expect(vm.resolve("<CR>")?.command == "link.item.open")
        vm.handleKey("<CR>")
        #expect(opened == [URL(string: "https://forge.example/acme/app/pull/12")!])
        // the inert item never opens
        vm.panelRowClicked(.link(1))
        vm.handleKey("<CR>")
        #expect(opened.count == 1)
        #expect(flashes.last == L("links.issue.invalid_item"))
        var copied: [String] = []
        vm.onCopyText = { copied.append($0) }
        vm.panelRowClicked(.link(0))
        vm.handleKey("y")
        #expect(copied == ["https://forge.example/acme/app/pull/12"])
    }

    @Test("a pastes; a refusal stays in the box and writes nothing; Enter adds one link")
    func add() async throws {
        let (vm, mem) = try await Self.open()
        let before = mem.texts[Self.path]
        vm.panelRowClicked(.link(0))
        vm.handleKey("a")
        #expect(vm.linkBox == IssueLinkBox())
        vm.linkBox?.url = "http://ci.example/runs/1"
        vm.submitLinkBox()
        #expect(vm.linkBox?.error == .scheme)
        vm.linkBox?.url = "https://ci.example/runs/1?token=abc"
        vm.submitLinkBox()
        #expect(vm.linkBox?.error == .credentials)
        #expect(mem.texts[Self.path] == before)
        var tokens: [String?] = []
        vm.onFlash = { _, _, t in tokens.append(t) }
        vm.linkBox?.url = "HTTPS://CI.example/runs/1"
        vm.linkBox?.title = "Build log"
        vm.submitLinkBox()
        try await Self.wait(mem) { $0.contains("Build log") }
        #expect(mem.texts[Self.path]?.contains(#"  - "[Build log](https://ci.example/runs/1)""#) == true)
        #expect(vm.linkBox == nil)
        #expect(vm.panelLinkItems.count == 3)
        #expect(tokens.last != nil)   // "Desfazer" on the toast
    }

    @Test("e retitles in place; d d removes, an invalid item too")
    func retitleRemove() async throws {
        let (vm, mem) = try await Self.open()
        vm.panelRowClicked(.link(0))
        vm.handleKey("e")
        #expect(vm.linkBox?.retitle == 0 && vm.linkBox?.titleFocused == true)
        vm.linkBox?.title = "Exportar PDF"
        vm.submitLinkBox()
        try await Self.wait(mem) { $0.contains("Exportar PDF") }
        #expect(mem.texts[Self.path]?.contains(#"[Exportar PDF](https://forge.example/acme/app/pull/12)"#) == true)
        vm.panelRowClicked(.link(1))
        vm.handleKey("d"); vm.handleKey("d")
        try await Self.wait(mem) { !$0.contains("javascript:") }
        #expect(mem.texts[Self.path]?.contains("javascript:") == false)
        vm.panelRowClicked(.link(0))
        vm.handleKey("d"); vm.handleKey("d")
        try await Self.wait(mem) { !$0.contains("links:") }
        #expect(mem.texts[Self.path]?.contains("links:") == false)
    }

    @Test("adding the key links from the property box opens the links box")
    func fromPropAdd() async throws {
        let (vm, _) = try await Self.open()
        vm.beginPropAdd()
        vm.propAddKey("links")
        #expect(vm.propEdit == nil && vm.linkBox != nil)
    }

    @Test("the box validates before any round trip")
    func boxCall() {
        #expect(IssueLinkBox(url: "ftp://x.example/").call(path: "a.md") == .failure(IssueLinkRefusal(reason: .scheme)))
        #expect(IssueLinkBox(url: "https://x.example/", title: "a\u{2028}b").call(path: "a.md") == .failure(IssueLinkRefusal(reason: .title)))
        guard case let .success(c) = IssueLinkBox(url: " https://X.example ").call(path: "a.md") else { Issue.record("refused"); return }
        #expect(c.op == "issue.link.add" && c.note == "a.md")
        #expect(c.args["url"]?.s == "https://x.example/" && c.args["title"] == nil)
        guard case let .success(r) = IssueLinkBox(url: "https://x.example/", title: "", retitle: 0).call(path: "a.md") else { return }
        #expect(r.args["title"]?.s == "")   // a retitle with no title clears it
    }

    @Test("palette link.item.add: the panel issue, else the cursor issue; none = refused")
    func paletteLinkAdd() async throws {
        // the issue open in the panel gets the paste box
        let (vm, _) = try await Self.open()
        #expect(vm.paletteLinkAdd())
        #expect(vm.panelOpen && vm.panelPath == Self.path && vm.linkBox == IssueLinkBox())
        // an issue under the cursor with the panel closed: the panel opens with the box
        vm.closePanel()
        vm.click(Self.path)
        #expect(!vm.panelOpen)
        #expect(vm.paletteLinkAdd())
        #expect(vm.panelOpen && vm.panelPath == Self.path && vm.linkBox == IssueLinkBox())
        // no issue here: refused, nothing opens
        let cfg = P2Config.parseYAML(P2PanelKeysTests.yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
        ], today: "2026-12-17")
        mem.p2 = cfg
        let empty = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        await empty.reload()
        empty.setView(.board)
        #expect(!empty.paletteLinkAdd())
        #expect(!empty.panelOpen && empty.linkBox == nil)
        // the shell's notice and the entry's title exist in both languages
        #expect(L("palette.link_add.no_issue") != "palette.link_add.no_issue")
        #expect(L("palette.cmd.issue_link_add") == "Issue: vincular link externo")
    }

    @Test("the link row keys", arguments: [("<CR>", "link.item.open"), ("y", "link.item.copy"), ("e", "link.item.retitle"), ("a", "link.item.add")])
    func keymap(_ k: String, _ cmd: String) {
        let km = P2Keymap()
        #expect(km.feed(k, ownedOnly: true, panel: true, inPanel: true, row: "link")?.command == cmd)
        let d = P2Keymap()
        #expect(d.feed("d", ownedOnly: true, panel: true, inPanel: true, row: "link")?.command == "pending")
        #expect(d.feed("d", ownedOnly: true, panel: true, inPanel: true, row: "link")?.command == "link.item.remove")
    }
}
