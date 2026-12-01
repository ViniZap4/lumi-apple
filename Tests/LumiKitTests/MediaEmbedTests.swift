import Testing
import Foundation
@testable import LumiKit

@Suite("Embed size and alignment: parsing")
struct MediaEmbedParseTests {
    private func media(_ md: String, base: URL? = URL(fileURLWithPath: "/book/notes/")) -> MediaReference? {
        guard case let .media(ref)? = MarkdownParser.parse(md, baseURL: base).blocks.first else { return nil }
        return ref
    }

    @Test("size fields: W, WxH, %, %xH; anything else is not a size")
    func sizes() {
        #expect(MediaSize.parse("400") == MediaSize(width: .px(400)))
        #expect(MediaSize.parse("640x360") == MediaSize(width: .px(640), height: .px(360)))
        #expect(MediaSize.parse("100%x800") == MediaSize(width: .percent(100), height: .px(800)))
        #expect(MediaSize.parse("50%") == MediaSize(width: .percent(50)))
        #expect(MediaSize.parse(" 300 ") == MediaSize(width: .px(300)))
        for bad in ["", "x", "0", "400px", "101%", "-4", "4x", "x4", "1x2x3", "foto", "4.5"] {
            #expect(MediaSize.parse(bad) == nil, "\(bad)")
        }
        #expect(MediaSize(width: .percent(100), height: .px(800)).description == "100%x800")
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

    @Test("wikilink alias: the first field that is neither size nor alignment, in any position")
    func alias() throws {
        let a = try #require(media("![[foto.png|Minha foto|300|right]]"))
        #expect(a.alt == "Minha foto")
        #expect(a.display == MediaDisplay(size: MediaSize(width: .px(300)), align: .right))
        let b = try #require(media("![[foto.png|right|300|Minha foto|outra]]"))
        #expect(b.alt == "Minha foto")
        #expect(b.display == MediaDisplay(size: MediaSize(width: .px(300)), align: .right))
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

    @Test("resize drag: snapped to 10, clamped, keeps a px aspect ratio")
    func resized() {
        #expect(MediaEmbedPlanner.resized(nil, toWidth: 403, available: 700) == MediaSize(width: .px(400)))
        #expect(MediaEmbedPlanner.resized(nil, toWidth: 2, available: 700) == MediaSize(width: .px(10)))
        #expect(MediaEmbedPlanner.resized(nil, toWidth: 900, available: 705) == MediaSize(width: .px(700)))
        #expect(MediaEmbedPlanner.resized(MediaSize(width: .px(640), height: .px(360)), toWidth: 320, available: 700)
            == MediaSize(width: .px(320), height: .px(180)))
        #expect(MediaEmbedPlanner.resized(MediaSize(width: .percent(100), height: .px(800)), toWidth: 300, available: 700)
            == MediaSize(width: .px(300)))
    }
}
