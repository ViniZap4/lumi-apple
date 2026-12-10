import Foundation
import Testing
@testable import LumiKit

/// Internal link kind icons (SPEC-CORES-TIPOS §8): where a link goes
/// (wikilinks by shortest path, markdown links exact, folders and
/// attachments by path) and the icon it leads with, upgraded by kinds the
/// index learned.
@Suite("Link kind icons")
struct LinkKindIndexTests {
    static let paths = [
        "Início.md", "Projetos/Web.md", "Issues/LUMI-12 Login.md", "Ideias/Rascunho.md", "Arquivo/Rascunho.md",
        "Mapa.canvas", "Diário/2026-12-10.md",
    ]

    func decide(_ raw: String, wiki: Bool, from: String = "Início.md", learned: [String: KindStyle.Learned] = [:],
                kindTones: Bool = true, icons: Bool = true) -> KindStyle.LinkIcon? {
        var index = LinkKindIndex(paths: Self.paths, titles: ["login quebra": "Issues/LUMI-12 Login.md"])
        let r = index.resolve(raw, wiki: wiki, from: from)
        return KindStyle.linkIcon(raw: raw, wiki: wiki, from: from, resolution: r, book: KindStyle.Book(dailyFolder: "Diário"),
                                  learned: r.flatMap { learned[$0.path] }, linkKindIcons: icons, kindTones: kindTones)
    }

    @Test("wikilinks resolve by shortest path; markdown links are exact")
    func resolution() {
        var index = LinkKindIndex(paths: Self.paths)
        #expect(index.resolve("Web", wiki: true, from: "Início.md")?.path == "Projetos/Web.md")
        #expect(index.resolve("Web#Riscos|o web", wiki: true, from: "Início.md")?.path == "Projetos/Web.md")
        #expect(index.resolve("Web.md", wiki: false, from: "Início.md") == nil, "markdown: no shortest-path search")
        #expect(index.resolve("Projetos/Web.md", wiki: false, from: "Início.md")?.path == "Projetos/Web.md")
        #expect(index.resolve("../Projetos/Web.md#x", wiki: false, from: "Ideias/Rascunho.md")?.path == "Projetos/Web.md")
        #expect(index.resolve("/Mapa", wiki: false, from: "Ideias/Rascunho.md")?.path == "Mapa.canvas")
        #expect(index.resolve("Rascunho", wiki: true, from: "Início.md")?.ambiguous == true)
        #expect(index.resolve("Rascunho", wiki: true, from: "Ideias/x.md")?.path == "Ideias/Rascunho.md")
        #expect(index.resolve("Projetos/", wiki: false, from: "Início.md")?.isDir == true)
        #expect(index.resolve("Projetos", wiki: false, from: "Início.md")?.isDir == true)
        #expect(index.resolve("anexos/manual.pdf", wiki: false, from: "Início.md")?.path == "anexos/manual.pdf")
        #expect(index.resolve("foto.png", wiki: true, from: "Início.md")?.path == "foto.png")
        #expect(index.resolve("Nada", wiki: true, from: "Início.md") == nil)
        #expect(index.resolve("nada.md", wiki: false, from: "Início.md") == nil)
    }

    @Test("the §8.2 decision table")
    func decisions() {
        // Resolved note, path-only kind (not learned yet): the link colour.
        #expect(decide("Web", wiki: true) == .init(icon: "note", tone: "link", style: .normal))
        // Learned kinds swap in place.
        let learned = ["Projetos/Web.md": KindStyle.Learned(icon: "project", tone: "primary"),
                       "Issues/LUMI-12 Login.md": KindStyle.Learned(icon: "issue.bug", tone: "danger")]
        #expect(decide("Web", wiki: true, learned: learned) == .init(icon: "project", tone: "primary", style: .normal))
        #expect(decide("Issues/LUMI-12%20Login.md", wiki: false, learned: learned) == .init(icon: "issue.bug", tone: "danger", style: .normal))
        // Colours by kind off: the icon stays, in the link colour.
        #expect(decide("Web", wiki: true, learned: learned, kindTones: false)?.tone == "link")
        // Title fallback.
        #expect(decide("Login quebra", wiki: true, learned: learned)?.icon == "issue.bug")
        // Path kinds: daily, canvas, attachment, folder.
        #expect(decide("2026-12-10", wiki: true)?.icon == "note.daily")
        #expect(decide("Mapa", wiki: true)?.icon == "canvas")
        #expect(decide("anexos/manual.pdf", wiki: false)?.tone == "muted")
        #expect(decide("Projetos/", wiki: false)?.icon == "folder")
        // Ambiguous keeps the picked target's icon, with LFM's warning style.
        #expect(decide("Rascunho", wiki: true)?.style == .ambiguous)
        // Unresolved: quiet.
        #expect(decide("Nada", wiki: true) == .init(icon: "link.note", tone: "muted", style: .unresolved))
        #expect(decide("nada.md", wiki: false)?.style == .unresolved)
    }

    @Test("no icon: same note, anchors, externals, setting off")
    func none() {
        #expect(decide("#Título", wiki: true) == nil)
        #expect(decide("#titulo", wiki: false) == nil)
        #expect(decide("Início", wiki: true) == nil)
        #expect(decide("Início.md#x", wiki: false) == nil)
        #expect(decide("https://lumi.app", wiki: false) == nil)
        #expect(decide("mailto:a@b.c", wiki: false) == nil)
        #expect(decide("lumi://open?book=x", wiki: false) == nil)
        #expect(decide("Web", wiki: true, icons: false) == nil)
    }

    @Test("one memoised resolve per (folder, target)")
    func memo() {
        var index = LinkKindIndex(paths: Self.paths)
        _ = index.resolve("Web", wiki: true, from: "Ideias/a.md")
        _ = index.resolve("Web", wiki: true, from: "Ideias/b.md")
        _ = index.resolve("Web", wiki: false, from: "Ideias/b.md")
        #expect(index.memo.count == 2)
        // 500 links over a 5k-note book stay cheap once warm.
        var big = LinkKindIndex(paths: (0..<5000).map { "pasta\($0 % 50)/nota \($0).md" })
        let clock = ContinuousClock()
        _ = (0..<500).map { big.resolve("nota \($0)", wiki: true, from: "pasta1/x.md") }
        let warm = clock.measure { for i in 0..<500 { _ = big.resolve("nota \(i)", wiki: true, from: "pasta1/x.md") } }
        #expect(warm < .milliseconds(20))
    }
}
