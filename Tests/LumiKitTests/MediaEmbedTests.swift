import Testing
import Foundation
@testable import LumiKit

@Suite("Embed size and alignment: parsing")
struct MediaEmbedParseTests {
    private func media(_ md: String, base: URL? = URL(fileURLWithPath: "/book/notes/")) -> MediaReference? {
        guard case let .media(ref)? = MarkdownParser.parse(md, baseURL: base).blocks.first else { return nil }
        return ref
    }

    @Test("size fields: W, WxH, %, %xH, zero sides, clamps; anything else is not a size")
    func sizes() {
        #expect(MediaSize.parse("400") == MediaSize(width: .px(400)))
        #expect(MediaSize.parse("640x360") == MediaSize(width: .px(640), height: .px(360)))
        #expect(MediaSize.parse("100%x800") == MediaSize(width: .percent(100), height: .px(800)))
        #expect(MediaSize.parse("50%") == MediaSize(width: .percent(50)))
        #expect(MediaSize.parse(" 300 ") == MediaSize(width: .px(300)))
        #expect(MediaSize.parse("0") == MediaSize(width: nil))
        #expect(MediaSize.parse("0x300") == MediaSize(width: nil, height: .px(300)))
        #expect(MediaSize.parse("150%") == MediaSize(width: .percent(100)))
        #expect(MediaSize.parse("99999999999999999999x123456") == MediaSize(width: .px(10000), height: .px(10000)))
        #expect(MediaSize.parse("0400") == MediaSize(width: .px(400)))
        for bad in ["", "x", "400px", "-4", "4x", "x4", "1x2x3", "foto", "4.5", "400X300"] {
            #expect(MediaSize.parse(bad) == nil, "\(bad)")
        }
        #expect(MediaSize(width: .percent(100), height: .px(800)).description == "100%x800")
    }

    struct V: Sendable, CustomStringConvertible {
        let id: String, md: String, kind: MediaKind, alt: String?
        let width: MediaLength?, height: MediaLength?, align: MediaAlign?
        init(_ id: String, _ md: String, _ kind: MediaKind, _ alt: String?, _ width: MediaLength?, _ height: MediaLength?, _ align: MediaAlign?) {
            (self.id, self.md, self.kind, self.alt, self.width, self.height, self.align) = (id, md, kind, alt, width, height, align)
        }
        var description: String { id }
    }

    /// The block-embed cases of `spec/vectors/lfm/embeds-size.json`
    /// (LFM 1.1, SPEC-LFM §3.14), asserted on the LumiKit AST. Not covered
    /// here (no Apple adapter yet; see the report): inline img / inline
    /// wikilink sizes (the inline AST has no size), the table idiom, src
    /// percent-encoding and the pdf `#page` fragment.
    static let vectors: [V] = [
        V("es-wiki-width", "![[foto.png|400]]", .image, "foto.png", .px(400), nil, nil),
        V("es-wiki-width-center", "![[foto.png|400|center]]", .image, "foto.png", .px(400), nil, .center),
        V("es-wiki-align-first", "![[foto.png|center|400]]", .image, "foto.png", .px(400), nil, .center),
        V("es-wiki-only-align", "![[foto.png|right]]", .image, "foto.png", nil, nil, .right),
        V("es-wiki-left-kept", "![[foto.png|left]]", .image, "foto.png", nil, nil, .left),
        V("es-wiki-alias-size", "![[foto.png|praia|400]]", .image, "praia", .px(400), nil, nil),
        V("es-wiki-size-middle", "![[foto.png|400|praia]]", .image, "400|praia", nil, nil, nil),
        V("es-wiki-double-size", "![[foto.png|300|400]]", .image, "300", .px(400), nil, nil),
        V("es-wiki-two-aligns", "![[foto.png|left|right]]", .image, "left", nil, nil, .right),
        V("es-wiki-align-case", "![[foto.png|CENTER]]", .image, "foto.png", nil, nil, .center),
        V("es-wiki-spaces", "![[foto.png| 400 | center ]]", .image, "foto.png", .px(400), nil, .center),
        V("es-wiki-upper-ext", "![[FOTO.PNG|200]]", .image, "FOTO.PNG", .px(200), nil, nil),
        V("es-wiki-video", "![[aula.mp4|640x360|left]]", .video, "aula.mp4", .px(640), .px(360), .left),
        V("es-wiki-video-plain", "![[aula.webm]]", .video, "aula.webm", nil, nil, nil),
        V("es-wiki-audio", "![[podcast.mp3|300x50|right]]", .audio, "podcast.mp3", .px(300), nil, .right),
        V("es-wiki-pdf-percent", "![[manual.pdf|100%x800]]", .pdf, "manual.pdf", .percent(100), .px(800), nil),
        V("es-wiki-pdf-page", "![[manual.pdf#page=3|80%]]", .pdf, "manual.pdf", .percent(80), nil, nil),
        V("es-wiki-encoded", "![[foto da praia.jpg|praia|50%]]", .image, "praia", .percent(50), nil, nil),
        V("es-note-size", "![[Plano|50%|center]]", .markdown, nil, .percent(50), nil, .center),
        V("es-note-heading-alias", "![[Plano#Riscos|riscos|400]]", .markdown, nil, .px(400), nil, nil),
        V("es-zero", "![[foto.png|0]]", .image, "foto.png", nil, nil, nil),
        V("es-zero-width", "![[foto.png|0x300]]", .image, "foto.png", nil, .px(300), nil),
        V("es-zero-percent", "![[foto.png|0%]]", .image, "foto.png", nil, nil, nil),
        V("es-leading-zero", "![[foto.png|0400]]", .image, "foto.png", .px(400), nil, nil),
        V("es-not-size-abc", "![[foto.png|abc]]", .image, "abc", nil, nil, nil),
        V("es-not-size-trailing-x", "![[foto.png|400x]]", .image, "400x", nil, nil, nil),
        V("es-not-size-leading-x", "![[foto.png|x300]]", .image, "x300", nil, nil, nil),
        V("es-not-size-px", "![[foto.png|400px]]", .image, "400px", nil, nil, nil),
        V("es-not-size-upper-x", "![[foto.png|400X300]]", .image, "400X300", nil, nil, nil),
        V("es-clamp-px", "![[foto.png|99999999999999999999x123456]]", .image, "foto.png", .px(10000), .px(10000), nil),
        V("es-clamp-percent", "![[foto.png|150%]]", .image, "foto.png", .percent(100), nil, nil),
        V("es-escaped-pipe-alias", "![[foto.png|a\\|b|400]]", .image, "a|b", .px(400), nil, nil),
        V("es-escaped-pipe-not-param", "![[foto.png|a\\|400]]", .image, "a|400", nil, nil, nil),
        V("es-md-size-align", "![Diagrama|600|right](https://exemplo.com/d.png)", .image, "Diagrama", .px(600), nil, .right),
        V("es-md-empty-alt", "![|400](a.png)", .image, "", .px(400), nil, nil),
        V("es-md-title", "![a|300](a.png \"Legenda\")", .image, "a", .px(300), nil, nil),
        V("es-md-alt-pipe", "![a|b](x.png)", .image, "a|b", nil, nil, nil),
        V("es-md-escaped-pipe", "![a\\|400](x.png)", .image, "a|400", nil, nil, nil),
        V("es-md-youtube", "![|560|center](https://youtu.be/abc123)", .youtube(videoID: "abc123"), nil, .px(560), nil, .center),
        V("es-md-vimeo", "![v|640x360](https://vimeo.com/76979871)", .vimeo(videoID: "76979871"), nil, .px(640), .px(360), nil),
        V("es-md-video", "![aula|720](aula.mp4)", .video, "aula", .px(720), nil, nil),
        V("es-md-audio", "![](som.ogg)", .audio, "", nil, nil, nil),
        V("es-md-pdf-url", "![manual|100%x800](https://exemplo.com/m.pdf?x=1)", .pdf, "manual", .percent(100), .px(800), nil),
    ]

    @Test("embeds-size vectors (block embeds)", arguments: vectors)
    func vector(_ v: V) throws {
        let ref = try #require(media(v.md), "\(v.id): not a block embed")
        #expect(ref.kind == v.kind, "\(v.id)")
        if let alt = v.alt { #expect(ref.alt == alt, "\(v.id)") }
        #expect(ref.display.width == v.width, "\(v.id) width")
        #expect(ref.display.height == v.height, "\(v.id) height")
        #expect(ref.display.align == v.align, "\(v.id) align")
    }

    @Test("inline embeds stay inline; alt loses the run; no parameters in code or plain wikilinks")
    func inlineAndCode() {
        let a = MarkdownParser.parse("texto ![a|200](a.png) fim")
        guard case let .paragraph(inline)? = a.blocks.first else { Issue.record("inline"); return }
        #expect(inline.contains { if case let .image(_, alt) = $0 { return alt == "a" }; return false })
        let b = MarkdownParser.parse("veja ![b|200x100|center](b.png) aqui")
        guard case let .paragraph(inline2)? = b.blocks.first else { Issue.record("inline"); return }
        #expect(inline2.contains { if case let .image(_, alt) = $0 { return alt == "b" }; return false })
        guard case let .codeBlock(_, code)? = MarkdownParser.parse("```\n![[foto.png|400|center]]\n```").blocks.first else {
            Issue.record("fence"); return
        }
        #expect(code == "![[foto.png|400|center]]\n" || code == "![[foto.png|400|center]]")
        guard case let .paragraph(p)? = MarkdownParser.parse("[[Nota|400]]").blocks.first else { Issue.record("wikilink"); return }
        #expect(MarkdownParser.plainText(p) == "400")
    }

    @Test("![[foto.png|400|center]] → image, 400 px, centred, alt = target")
    func wikiImage() throws {
        let ref = try #require(media("![[foto.png|400|center]]"))
        #expect(ref.kind == .image)
        #expect(ref.url.path == "/book/notes/foto.png")
        #expect(ref.alt == "foto.png")
        #expect(ref.display == MediaDisplay(size: MediaSize(width: .px(400)), align: .center))
    }

    @Test("![[aula.mp4|640x360|left]] → video")
    func wikiVideo() throws {
        let ref = try #require(media("![[aula.mp4|640x360|left]]"))
        #expect(ref.kind == .video)
        #expect(ref.display == MediaDisplay(size: MediaSize(width: .px(640), height: .px(360)), align: .left))
    }

    @Test("![[manual.pdf|100%x800]] → pdf, no alignment")
    func wikiPDF() throws {
        let ref = try #require(media("![[manual.pdf|100%x800]]"))
        #expect(ref.kind == .pdf)
        #expect(ref.display == MediaDisplay(size: MediaSize(width: .percent(100), height: .px(800))))
    }

    @Test("audio kinds")
    func audio() throws {
        for ext in ["mp3", "wav", "ogg", "m4a", "flac"] {
            let ref = try #require(media("![[som.\(ext)|300]]"))
            #expect(ref.kind == .audio)
        }
        #expect(try #require(media("![[clip.ogv]]")).kind == .video)
        #expect(try #require(media("![[a.avif]]")).kind == .image)
    }

    @Test("wikilink alias: the fields before the run")
    func alias() throws {
        let a = try #require(media("![[foto.png|Minha foto|300|right]]"))
        #expect(a.alt == "Minha foto")
        #expect(a.display == MediaDisplay(size: MediaSize(width: .px(300)), align: .right))
        let b = try #require(media("![[foto.png|right|300|Minha foto|outra]]"))
        #expect(b.alt == "right|300|Minha foto|outra" && b.display.isEmpty)
        let c = try #require(media("![[foto.png|Legenda]]"))
        #expect(c.alt == "Legenda" && c.display.isEmpty)
    }

    @Test("![alt|600|right](url): alt before the first pipe")
    func markdownForm() throws {
        let ref = try #require(media("![Diagrama|600|right](https://exemplo.com/d.png)"))
        #expect(ref.kind == .image)
        #expect(ref.alt == "Diagrama")
        #expect(ref.url.absoluteString == "https://exemplo.com/d.png")
        #expect(ref.display == MediaDisplay(size: MediaSize(width: .px(600)), align: .right))
    }

    @Test("![|560|center](youtube) → youtube embed with size")
    func youtube() throws {
        let ref = try #require(media("![|560|center](https://youtu.be/abc123)"))
        #expect(ref.kind == .youtube(videoID: "abc123"))
        #expect(ref.alt.isEmpty)
        #expect(ref.display == MediaDisplay(size: MediaSize(width: .px(560)), align: .center))
    }

    @Test("note transclusion keeps .md and carries the size")
    func noteEmbed() throws {
        let ref = try #require(media("![[Plano|400]]"))
        #expect(ref.kind == .markdown)
        #expect(ref.url.lastPathComponent == "Plano.md")
        #expect(ref.display.size == MediaSize(width: .px(400)))
    }

    @Test("no fields: unchanged behaviour")
    func plain() throws {
        let ref = try #require(media("![Gato](cat.png)"))
        #expect(ref.alt == "Gato" && ref.display.isEmpty)
        #expect(try #require(media("![[foto.png]]")).kind == .image)
    }

    @Test("inline image alt drops the fields")
    func inlineAlt() {
        let doc = MarkdownParser.parse("texto ![Gato|200](cat.png) fim")
        guard case let .paragraph(inline)? = doc.blocks.first else { Issue.record("no paragraph"); return }
        #expect(inline.contains { if case let .image(_, alt) = $0 { return alt == "Gato" }; return false })
    }

    @Test("layout box: width, percent, alignment, clamped to the measure")
    func box() {
        let d = MediaDisplay(size: MediaSize(width: .px(400)), align: .right)
        #expect(d.box(available: 700) == (300, 400))
        #expect(MediaDisplay(size: MediaSize(width: .px(400)), align: .left).box(available: 700) == (0, 400))
        #expect(MediaDisplay(size: MediaSize(width: .px(400))).box(available: 700) == (150, 400))
        #expect(MediaDisplay(size: MediaSize(width: .px(1400)), align: .center).box(available: 700) == (0, 700))
        #expect(MediaDisplay(size: MediaSize(width: .percent(50)), align: .center).box(available: 700) == (175, 350))
        #expect(MediaDisplay.none.box(available: 700) == (0, 700))
    }
}

@Suite("Embed size and alignment: edit planner")
struct MediaEmbedPlannerTests {
    private func apply(_ line: String, _ change: MediaEmbedChange) -> String? {
        guard let e = MediaEmbedPlanner.plan(line: line, change: change) else { return nil }
        var chars = Array(line)
        chars.replaceSubrange(e.range, with: Array(e.replacement))
        return String(chars)
    }

    @Test("syntax spans")
    func spans() throws {
        let s = try #require(MediaEmbedSyntax.find(in: "x ![[foto.png|400|center]] y"))
        #expect(s.form == .wikilink)
        #expect(s.range == 2..<26)
        #expect(s.sizeField == 13..<17)
        #expect(s.alignField == 17..<24)
        #expect(s.fieldsEnd == 24)
        let m = try #require(MediaEmbedSyntax.find(in: "![Diagrama|600|right](https://e.com/d(1).png)"))
        #expect(m.form == .markdown)
        #expect(m.range.upperBound == 45)
        #expect(m.display == MediaDisplay(size: MediaSize(width: .px(600)), align: .right))
        #expect(MediaEmbedSyntax.find(in: "no embed [[x]] here") == nil)
    }

    @Test("replace an existing size: only the value changes")
    func replaceSize() throws {
        let e = try #require(MediaEmbedPlanner.plan(line: "![[foto.png|400|center]]", change: .size(MediaSize(width: .px(640)))))
        #expect(e.range == 12..<15 && e.replacement == "640")
        #expect(apply("![Diagrama|600|right](https://e.com/d.png)", .size(MediaSize(width: .percent(100)))) == "![Diagrama|100%|right](https://e.com/d.png)")
    }

    @Test("insert a size: before the alignment, else at the end of the fields")
    func insertSize() {
        #expect(apply("![[foto.png|center]]", .size(MediaSize(width: .px(400)))) == "![[foto.png|400|center]]")
        #expect(apply("![[foto.png]]", .size(MediaSize(width: .px(400)))) == "![[foto.png|400]]")
        #expect(apply("![Gato](cat.png)", .size(MediaSize(width: .px(240)))) == "![Gato|240](cat.png)")
        #expect(apply("![](https://youtu.be/x)", .size(MediaSize(width: .px(560)))) == "![|560](https://youtu.be/x)")
        let e = MediaEmbedPlanner.plan(line: "![[foto.png]]", change: .size(MediaSize(width: .px(400))))
        #expect(e?.range == 11..<11)
    }

    @Test("alignment: replace, insert, remove")
    func align() {
        #expect(apply("![[foto.png|400|center]]", .align(.right)) == "![[foto.png|400|right]]")
        #expect(apply("![[foto.png|400]]", .align(.left)) == "![[foto.png|400|left]]")
        #expect(apply("![Gato|200](cat.png)", .align(.center)) == "![Gato|200|center](cat.png)")
        #expect(apply("![[foto.png|400|center]]", .align(nil)) == "![[foto.png|400]]")
    }

    @Test("original size removes the field with its pipe")
    func original() {
        #expect(apply("![[foto.png|Legenda|400|center]]", .size(nil)) == "![[foto.png|Legenda|center]]")
        #expect(apply("![[foto.png|640x360]]", .size(nil)) == "![[foto.png]]")
    }

    @Test("only the parameter run is edited (SPEC-LFM §3.14)")
    func runOnly() {
        // `400|praia` is alias text, not a size: a size is appended.
        #expect(apply("![[foto.png|400|praia]]", .size(MediaSize(width: .px(300)))) == "![[foto.png|400|praia|300]]")
        // Free order inside the run: replace in place.
        #expect(apply("![[foto.png|center|400]]", .size(MediaSize(width: .px(640)))) == "![[foto.png|center|640]]")
        #expect(apply("![[foto.png|center|400]]", .align(.left)) == "![[foto.png|left|400]]")
        // Escaped pipes are alias text.
        #expect(apply("![[foto.png|a\\|400]]", .size(MediaSize(width: .px(200)))) == "![[foto.png|a\\|400|200]]")
        #expect(apply("![a\\|b|300](x.png)", .align(.right)) == "![a\\|b|300|right](x.png)")
        // A zero size is a field: clearing removes it.
        #expect(apply("![[foto.png|0|left]]", .size(nil)) == "![[foto.png|left]]")
    }

    @Test("no-op changes produce no edit")
    func noop() {
        #expect(MediaEmbedPlanner.plan(line: "![[foto.png|400|center]]", change: .size(MediaSize(width: .px(400)))) == nil)
        #expect(MediaEmbedPlanner.plan(line: "![[foto.png|400|center]]", change: .align(.center)) == nil)
        #expect(MediaEmbedPlanner.plan(line: "![[foto.png]]", change: .size(nil)) == nil)
        #expect(MediaEmbedPlanner.plan(line: "plain text", change: .align(.left)) == nil)
    }

    @Test("UTF-16 offsets for the text view / CRDT path")
    func utf16() throws {
        let line = "🎉 ![[ação.png|400]]"
        let e = try #require(MediaEmbedPlanner.plan(line: line, change: .size(MediaSize(width: .px(500)))))
        let t = e.textEdit(line: line, lineStart: 10)
        let ns = line as NSString
        #expect(ns.substring(with: NSRange(location: t.location - 10, length: t.length)) == "400")
        #expect(t.replacement == "500")
    }

    @Test("resize drag: snapped to 10, clamped to 40…measure, keeps a px aspect ratio")
    func resized() {
        #expect(MediaEmbedPlanner.resized(nil, toWidth: 403, available: 700) == MediaSize(width: .px(400)))
        #expect(MediaEmbedPlanner.resized(nil, toWidth: 2, available: 700) == MediaSize(width: .px(40)))
        #expect(MediaEmbedPlanner.resized(nil, toWidth: 900, available: 705) == MediaSize(width: .px(700)))
        #expect(MediaEmbedPlanner.resized(MediaSize(width: .px(640), height: .px(360)), toWidth: 320, available: 700)
            == MediaSize(width: .px(320), height: .px(180)))
        #expect(MediaEmbedPlanner.resized(MediaSize(width: .percent(100), height: .px(800)), toWidth: 300, available: 700)
            == MediaSize(width: .px(300)))
        #expect(MediaEmbedPlanner.resized(MediaSize(width: nil, height: .px(300)), toWidth: 300, available: 700)
            == MediaSize(width: .px(300), height: .px(300)))
    }

    @Test(":imgsize / :imgalign arguments match the web (sizeArg / alignArg)")
    func arguments() {
        #expect(MediaEmbedChange.sizeArgument("400") == .size(MediaSize(width: .px(400))))
        #expect(MediaEmbedChange.sizeArgument("m") == .size(MediaSize(width: .px(400))))
        #expect(MediaEmbedChange.sizeArgument("G") == .size(MediaSize(width: .px(640))))
        #expect(MediaEmbedChange.sizeArgument("full") == .size(MediaSize(width: .percent(100))))
        for orig in ["orig", "original", "none", "0"] { #expect(MediaEmbedChange.sizeArgument(orig) == .size(nil)) }
        #expect(MediaEmbedChange.sizeArgument("huge") == nil)
        #expect(MediaEmbedChange.alignArgument("Center") == .align(.center))
        #expect(MediaEmbedChange.alignArgument("padrão") == .align(nil))
        #expect(MediaEmbedChange.alignArgument("middle") == nil)
    }
}
