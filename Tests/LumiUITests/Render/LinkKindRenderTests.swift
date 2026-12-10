#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Internal link kind icons (SPEC-CORES-TIPOS §8) in the reader and Live
/// Preview: which links get one, the unresolved style, nothing on the
/// cursor line, in code, on embeds or externals. Offscreen PNGs of a
/// reader page with mixed links when LUMI_RENDER_DIR is set.
@Suite("Link kind icons (reader + Live)", .serialized)
@MainActor
struct LinkKindRenderTests {
    static let note = """
    # Links por tipo

    Projeto [[Web]], issue [[LUMI-12 Login|o bug do login]], ciclo [[2026-12]], quadro [[Casa]] e canvas [[Mapa]].

    Diário [[2026-12-10]], anexo [o manual](anexos/manual.pdf), pasta [Projetos](Projetos/) e [[Rascunho]] (ambíguo).

    Sem destino: [[Nota que não existe]] · externo [lumi.app](https://lumi.app) · `[[em código]]` · âncora [[#Riscos]].

    - [ ] revisar [[Web#Riscos|os riscos do Web]] antes da [release](Releases/v1.md)
    """

    static let paths = [
        "Início.md", "Projetos/Web.md", "Issues/LUMI-12 Login.md", "Ciclos/2026-12.md", "Casa.md", "Mapa.canvas",
        "Diário/2026-12-10.md", "Ideias/Rascunho.md", "Arquivo/Rascunho.md", "Releases/v1.md",
    ]

    static let learned: [String: KindStyle.Learned] = [
        "Projetos/Web.md": .init(icon: "project", tone: "primary"),
        "Issues/LUMI-12 Login.md": .init(icon: "issue.bug", tone: "danger"),
        "Ciclos/2026-12.md": .init(icon: "cycle", tone: LumiIcon.cycle.tone),
        "Casa.md": .init(icon: "board", tone: LumiIcon.board.tone),
        "Releases/v1.md": .init(icon: "release", tone: LumiIcon.release.tone),
    ]

    @MainActor final class IndexBox { var index = LinkKindIndex(paths: LinkKindRenderTests.paths) }

    /// The app's hook, in miniature: the reader's `[x](x.md)` rewrite is
    /// told apart by the wiki targets written in the note.
    static func hook(text: String = note, from: String = "Início.md", tones: Bool = true) -> MarkdownLinkKinds {
        let box = IndexBox()
        let targets = LinkRouting.wikiTargetList(in: text)
        func decide(_ raw: String, _ wiki: Bool) -> KindStyle.LinkIcon? {
            let r = box.index.resolve(raw, wiki: wiki, from: from)
            return KindStyle.linkIcon(raw: raw, wiki: wiki, from: from, resolution: r, book: KindStyle.Book(dailyFolder: "Diário"),
                                      learned: r.flatMap { learned[$0.path] }, kindTones: tones)
        }
        return MarkdownLinkKinds(key: "test|\(from)|\(tones)", url: { url in
            guard url.scheme == nil else { return nil }
            let href = url.absoluteString
            let file = (href.removingPercentEncoding ?? href).components(separatedBy: "#")[0]
            let name = file.hasSuffix(".md") ? String(file.dropLast(3)) : file
            if let t = targets.first(where: { $0.lowercased() == name.lowercased() }) { return decide(t, true) }
            return decide(href, false)
        }, href: { decide($0, $1) })
    }

    // MARK: Reader

    func readerStorage(_ hook: MarkdownLinkKinds?) throws -> NSTextStorage {
        let c = MarkdownDocumentController()
        c.update(header: nil, document: MarkdownParser.parse(Self.note),
                 style: MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens, linkKinds: hook),
                 readingWidth: 640, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
        return try #require(c.textView.textStorage)
    }

    /// `icon@link text` for every kind icon in reading order.
    func readerIcons(_ storage: NSTextStorage) -> [String] {
        var out: [String] = []
        let ns = storage.string as NSString
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            guard let a = v as? LinkKindAttachment else { return }
            var lr = NSRange()
            _ = storage.attribute(.link, at: NSMaxRange(r), longestEffectiveRange: &lr, in: NSRange(location: NSMaxRange(r), length: storage.length - NSMaxRange(r)))
            let icon = a.hook.url(a.url)
            out.append("\(icon?.icon ?? "-")/\(icon?.tone ?? "-")@" + ns.substring(with: lr).replacingOccurrences(of: "\u{2060}", with: ""))
        }
        return out
    }

    @Test("reader: an icon before each internal link, none for externals, code, anchors")
    func reader() throws {
        let storage = try readerStorage(Self.hook())
        #expect(readerIcons(storage) == [
            "project/primary@Web", "issue.bug/danger@o bug do login", "cycle/\(LumiIcon.cycle.tone)@2026-12",
            "board/\(LumiIcon.board.tone)@Casa", "canvas/\(LumiIcon.canvas.tone)@Mapa",
            "note.daily/\(LumiIcon.noteDaily.tone)@2026-12-10", "attachment.pdf/muted@o manual", "folder/muted@Projetos",
            "note/link@Rascunho", "link.note/muted@Nota que não existe",
            "project/primary@os riscos do Web", "release/\(LumiIcon.release.tone)@release",
        ])
        // The unresolved link is quiet: ink-3 text, dashed hairline.
        let ns = storage.string as NSString
        let at = ns.range(of: "Nota que não existe")
        #expect(storage.attribute(.lumiLinkUnresolved, at: at.location, effectiveRange: nil) as? Bool == true)
        let style = storage.attribute(.underlineStyle, at: at.location, effectiveRange: nil) as? Int ?? 0
        #expect(style & NSUnderlineStyle.patternDash.rawValue != 0)
        #expect(storage.attribute(.lumiLinkUnresolved, at: ns.range(of: "Web").location, effectiveRange: nil) == nil)
        // Copy skips the icon (and its word joiner).
        #expect(storage.lumiCopyText(in: NSRange(location: 0, length: storage.length)).contains("Projeto Web, issue o bug do login"))
        #expect(readerIcons(try readerStorage(nil)).isEmpty, "setting off: no icons")
    }

    @Test("reader: colours by kind off keeps the icon in the link colour")
    func tonesOff() throws {
        let icons = readerIcons(try readerStorage(Self.hook(tones: false)))
        #expect(icons.first == "project/link@Web")
        #expect(icons.allSatisfy { $0.contains("/link@") || $0.contains("/muted@") })
    }

    // MARK: Live Preview

    @Test("Live: icons off the cursor line only; embeds and code get none")
    func live() throws {
        let text = "[[Web]] na linha do cursor\n\nveja [[Web]], [[LUMI-12 Login|o bug]] e [a release](Releases/v1.md)\n\n`[[Web]]` e ![[Web]] e [[Sumiu]]\n"
        let (view, _, _) = ParityRenderTests.editor(text, theme: .tokyoNight, size: NSSize(width: 700, height: 300))
        view.linkKinds = Self.hook(text: text)
        view.applyPresentation(.live(LivePreviewOptions(readingWidth: 680)), theme: LumiTheme.tokyoNight.tokens)
        let storage = try #require(view.textStorage)
        var found: [(Int, String)] = []
        storage.enumerateAttribute(.lumiLinkKind, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            if let b = v as? LiveLinkKindBox { found.append((r.location, b.icon.icon + (b.icon.style == .unresolved ? "?" : ""))) }
        }
        let ns = text as NSString
        let line2 = ns.range(of: "veja").location
        #expect(found.map(\.1) == ["project", "issue.bug", "release", "link.note?"])
        #expect(found.allSatisfy { $0.0 >= line2 }, "nothing on the cursor line")
        // The icon rides on the hidden `[[`, whose kern reserves its box.
        let anchor = try #require(found.first?.0)
        #expect(ns.substring(with: NSRange(location: anchor, length: 1)) == "[")
        let kern = storage.attribute(.kern, at: anchor, effectiveRange: nil) as? CGFloat ?? 0
        #expect(kern > 10)
        #expect(view.string == text, "attributes only, never characters")
    }

    // MARK: Renders

    struct Reader: NSViewRepresentable {
        let hook: MarkdownLinkKinds
        @Environment(\.theme) private var theme

        func makeNSView(context: Context) -> PanesRenderTests.RenderReader.Box {
            let box = PanesRenderTests.RenderReader.Box()
            let c = MarkdownDocumentController()
            box.controller = c
            box.addSubview(c.scrollView)
            let theme = self.theme, hook = self.hook
            box.configure = { c, size in
                c.update(header: MarkdownHeader(title: "Início", tags: []), document: MarkdownParser.parse(LinkKindRenderTests.note),
                         style: MarkdownRenderStyle(theme: theme, scale: 0.92, tasksInteractive: true, linkKinds: hook),
                         readingWidth: min(640, size.width - 40), linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
                c.textView.sizeToFit()
            }
            return box
        }

        func updateNSView(_ nsView: PanesRenderTests.RenderReader.Box, context: Context) { nsView.needsLayout = true }
    }

    @Test("reader page with mixed links, dark + light")
    func render() throws {
        for (theme, n) in PanesRenderTests.themes {
            try PanesRenderTests.render(Reader(hook: Self.hook()), size: CGSize(width: 760, height: 420), theme: theme,
                                        name: "mac-linkicons-\(n)", settle: 1.0)
            let text = "# Live\n\n" + Self.note.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
            let (view, _, scroll) = ParityRenderTests.editor(text, theme: theme, size: NSSize(width: 760, height: 420))
            view.linkKinds = Self.hook(text: text)
            view.applyPresentation(.live(LivePreviewOptions(scale: 0.92, readingWidth: 640)), theme: theme.tokens)
            LivePreviewEditorTests.settle(view)
            guard ParityRenderTests.dir != nil else { continue }
            try ParityRenderTests.png(scroll, "mac-linkicons-live-\(n)", background: NSColor(theme.tokens.background))
        }
    }
}
#endif
