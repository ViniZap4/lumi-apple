import Testing
import Foundation
import CoreGraphics
@testable import LumiKit

/// Batch 2026-12-02 follow-up #2: image / media file nodes, the "Imagem"
/// picker's attachment list and upload, and a drop that uploads then adds
/// file nodes in ONE transaction.
@Suite("Canvas attachments (batch 1202 follow-up)")
@MainActor
struct CanvasAttachmentTests {
    static let empty = "{\n\t\"nodes\":[],\n\t\"edges\":[]\n}"

    func model(_ text: String = empty) -> (CanvasBoardModel, MemoryLiveText, () -> Int) {
        let lt = MemoryLiveText(text)
        let m = CanvasBoardModel(doc: lt)
        var n = 0
        m.newID = { n += 1; return "new\(n)" }
        m.setSize(CGSize(width: 1000, height: 700))
        m.setViewport(CanvasViewport(x: 500, y: 350, zoom: 1))
        final class Box: @unchecked Sendable { var n = 0 }
        let writes = Box()
        let sub = lt.subscribe { if !$0 { writes.n += 1 } }
        _ = Unmanaged.passRetained(sub)
        return (m, lt, { writes.n })
    }

    @Test("images and media are files, never previewed as notes")
    func kinds() {
        #expect(CanvasBoardModel.isImagePath("anexos/Foto.PNG") && !CanvasBoardModel.isMediaPath("anexos/Foto.PNG"))
        #expect(CanvasBoardModel.isMediaPath("aula.mp4") && CanvasBoardModel.isMediaPath("x.pdf") && CanvasBoardModel.isMediaPath("a.m4a"))
        #expect(!CanvasBoardModel.isMediaPath("nota.md"))
        #expect(CanvasBoardModel.droppable("foto.jpg") && CanvasBoardModel.droppable("aula.mov") && !CanvasBoardModel.droppable("x.svg"))
        let text = #"{"nodes":[{"id":"a","type":"file","file":"aula.mp4","x":0,"y":0,"width":300,"height":100},{"id":"b","type":"file","file":"f.png","x":0,"y":200,"width":300,"height":100}],"edges":[]}"#
        let (m, _, _) = model(text)
        var asked: [String] = []
        m.loadNote = { asked.append($0); return nil }
        m.refreshPreviews()
        #expect(asked.isEmpty && m.previews.isEmpty)
    }

    @Test("several files at a point: one transaction, one undo step, centred and cascading, selected")
    func addFiles() throws {
        let (m, lt, writes) = model()
        #expect(m.addFiles(["attachments/a.png", "attachments/aula.mp4"], at: CGPoint(x: 100, y: 50)))
        #expect(writes() == 1)
        let nodes = try #require(Canvas.parse(lt.read()).parsed?.nodes)
        #expect(nodes.count == 2)
        #expect(nodes[0].type == .file && nodes[0].file == "attachments/a.png")
        #expect(nodes[0].x == -100 && nodes[0].y == -100 && nodes[0].width == 400 && nodes[0].height == 300)
        #expect(nodes[1].file == "attachments/aula.mp4" && nodes[1].width == 320 && nodes[1].height == 120)
        #expect(nodes[1].x == 100 - 160 + 40 && nodes[1].y == 50 - 60 + 40)
        #expect(m.selection == ["new1", "new2"])
        lt.undo()
        #expect(lt.read() == Self.empty)
    }

    @Test("a drop uploads each file, then adds the ones that landed at the drop point in one transaction")
    func uploadAndAdd() async throws {
        let (m, lt, writes) = model()
        var sent: [String] = []
        m.upload = { name, data in
            sent.append(name)
            #expect(!data.isEmpty)
            return name == "grande.png" ? nil : "attachments/" + name
        }
        let drop = CGPoint(x: 600, y: 400) // screen
        await m.uploadAndAdd([("foto.png", Data([1])), ("grande.png", Data([2])), ("b.jpg", Data([3]))], at: m.world(drop))
        #expect(sent == ["foto.png", "grande.png", "b.jpg"])
        #expect(m.uploading == 0)
        #expect(writes() == 1)
        let nodes = try #require(Canvas.parse(lt.read()).parsed?.nodes)
        #expect(nodes.map(\.file) == ["attachments/foto.png", "attachments/b.jpg"])
        let w = m.world(drop)
        #expect(nodes[0].x == w.x - 200 && nodes[0].y == w.y - 150)
    }

    @Test("without an upload path, or read-only, nothing is sent or written")
    func refused() async {
        let (m, lt, writes) = model()
        await m.uploadAndAdd([("foto.png", Data([1]))], at: .zero)
        #expect(writes() == 0)
        var sent = 0
        m.upload = { _, _ in sent += 1; return "attachments/x.png" }
        m.readOnly = true
        await m.uploadAndAdd([("foto.png", Data([1]))], at: .zero)
        #expect(sent == 0 && writes() == 0 && lt.read() == Self.empty)
    }

    @Test("the image picker lists the book's images when it opens; picking adds a file node")
    func picker() async throws {
        let (m, lt, _) = model()
        m.loadImages = { ["attachments/b.png", "notas/x.md", "attachments/a.jpg", "aula.mp4"] }
        m.add(.image)
        for _ in 0..<50 where m.images.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(m.images.map(\.path) == ["attachments/a.jpg", "attachments/b.png"])
        #expect(m.pickList.count == 2)
        m.pick(m.pickList[1])
        let nodes = try #require(Canvas.parse(lt.read()).parsed?.nodes)
        #expect(nodes.first?.file == "attachments/b.png" && nodes.first?.type == .file)
    }
}
