#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Attachments (#18): images load through the book's source (token +
/// cache on a server book), a missing file is a calm chip; a pasted image
/// uploads and lands as ONE ranged insert of `![[attachments/…]]`.
/// Suites that swap the shared `AttachmentCenter.shared.source` run their
/// source-dependent tests one at a time (suites run in parallel).
@MainActor
enum AttachmentSourceGate {
    private static var busy = false
    static func run(_ body: () async throws -> Void) async rethrows {
        while busy { try? await Task.sleep(nanoseconds: 10_000_000) }
        busy = true
        defer { busy = false }
        try await body()
    }
}

@Suite("Attachments in the reader and the editor", .serialized)
@MainActor
struct AttachmentRenderTests {
    static func png(_ size: NSSize) -> Data {
        let img = NSImage(size: size, flipped: false) { r in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: r, angle: 35)
            let s = NSAttributedString(string: "foto.png", attributes: [.font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: NSColor.white])
            s.draw(at: NSPoint(x: 24, y: 24))
            return true
        }
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    /// In a borderless window that is never shown (`.task` needs one).
    static func windowRender<V: View>(_ view: V, size: CGSize, theme: LumiTheme, name: String) async throws {
        let root = view.environment(\.theme, theme.tokens).environment(\.lumiMotion, false)
            .frame(width: size.width, height: size.height).background(theme.tokens.background)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        window.contentView = host
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            host.layoutSubtreeIfNeeded()
        }
        defer { window.close() }
        guard let dir = ParityRenderTests.dir else { return }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }

    @Test("anchor: an upload lands after the text it was dropped behind, even after edits before it")
    func anchor() {
        let a = UploadAnchor.at(11, in: "olá mundo, " as NSString)
        #expect(a.resolve(in: "olá mundo, " as NSString) == 11)
        #expect(a.resolve(in: "Oi. olá mundo, fim" as NSString) == 15)
        #expect(a.resolve(in: "" as NSString) == 0)
    }

    @Test("paste of an image: placeholder, then one ranged insert; one undo step")
    func pasteUploads() async throws {
        let (view, c, _) = EditorSuggestTests.make("antes  depois")
        c.setFileName("Projetos/lumi/nota.md")
        var uploaded: [String] = []
        view.attachmentUploader = EditorAttachmentUploader { name, data in
            uploaded.append(name)
            try? await Task.sleep(nanoseconds: 50_000_000)
            return "attachments/" + name
        }
        let pb = NSPasteboard(name: NSPasteboard.Name("lumi-test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setData(Self.png(NSSize(width: 8, height: 8)), forType: .png)
        #expect(view.handleAttachmentTransfer(pb, at: 6))
        #expect(view.uploadPlaceholders.count == 1)
        #expect(c.buffer.text == "antes  depois", "nothing enters the text while uploading")
        // The upload lands through a main-actor task. In a full run every
        // UI suite shares the main thread (~110 s of render and run-loop
        // pumping) and this wait measured over 20 s: a bound past the
        // whole run, left as soon as the embed lands.
        let deadline = Date().addingTimeInterval(180)
        while view.uploadPlaceholders.count > 0 || !c.buffer.text.contains("![") {
            guard Date() < deadline else { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let name = try #require(uploaded.first)
        #expect(name.hasPrefix("colado-") && name.hasSuffix(".png"))
        // LUMI-337: a markdown image relative to the note, never `![[…]]`.
        #expect(c.buffer.text == "antes ![\(name)](../../attachments/\(name)) depois")
        #expect(view.uploadPlaceholders.isEmpty)
        EditorSuggestTests.type(c, view, "u")
        #expect(c.buffer.text == "antes  depois")
        pb.releaseGlobally()
    }

    @Test("LUMI-337: two files at one spot stay apart, and an old ![[…]] in the note is left as it was")
    func pasteKeepsOldEmbeds() async throws {
        let (view, c, _) = EditorSuggestTests.make("![[antiga.png|400]]\nver")
        c.setFileName("nota.md")
        view.attachmentUploader = EditorAttachmentUploader { name, _ in "attachments/" + name }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-337-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = ["a.png", "b c.pdf"].map { dir.appendingPathComponent($0) }
        for f in files { try Data([1]).write(to: f) }
        let pb = NSPasteboard(name: NSPasteboard.Name("lumi-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects(files as [NSURL])
        #expect(view.handleAttachmentTransfer(pb, at: (c.buffer.text as NSString).length))
        let deadline = Date().addingTimeInterval(180)
        while !(c.buffer.text.contains("a.png)") && c.buffer.text.contains("b c.pdf>)")), !view.uploadPlaceholders.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let text = c.buffer.text
        #expect(text.hasPrefix("![[antiga.png|400]]\nver "))
        let rest = text.dropFirst("![[antiga.png|400]]\nver ".count)
        let a = "![a.png](attachments/a.png)", b = "![b c.pdf](<attachments/b c.pdf>)"
        #expect(rest == a + " " + b || rest == b + " " + a, "\(rest)")
    }

    @Test("a text paste is not an attachment")
    func textPaste() {
        let (view, _, _) = EditorSuggestTests.make("")
        view.attachmentUploader = EditorAttachmentUploader { _, _ in nil }
        let pb = NSPasteboard(name: NSPasteboard.Name("lumi-test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString("texto", forType: .string)
        #expect(!view.handleAttachmentTransfer(pb, at: 0))
        pb.releaseGlobally()
    }

    @Test("reader: image from the source, missing chip, dark + light")
    func render() async throws { try await AttachmentSourceGate.run { try await renderGated() } }

    func renderGated() async throws {
        let data = Self.png(NSSize(width: 640, height: 260))
        AttachmentCenter.shared.source = AttachmentSource(root: nil) { written, note in
            if AttachmentRef.resolve(written, notePath: note, files: ["attachments/foto.png"]) != nil { return .data(data, ext: "png") }
            return .missing(written)
        }
        defer { AttachmentCenter.shared.source = nil }
        for theme in [LumiTheme.tokyoNight, .tokyoDay] {
            let view = VStack(alignment: .leading, spacing: 18) {
                Text("![[foto.png]]").font(.system(.caption, design: .monospaced)).foregroundStyle(theme.tokens.textDim)
                MediaView(reference: MediaReference(url: URL(string: "foto.png")!, alt: "foto", kind: .image))
                Text("![[diagrama.png]]").font(.system(.caption, design: .monospaced)).foregroundStyle(theme.tokens.textDim)
                MediaView(reference: MediaReference(url: URL(string: "diagrama.png")!, alt: "diagrama", kind: .image))
            }
            .padding(24)
            .environment(\.markdownEmbedHost, "Comece aqui.md")
            try await Self.windowRender(view, size: CGSize(width: 720, height: 460), theme: theme,
                                  name: "mac-attachments-\(theme.tokens.isDark ? "dark" : "light")")
        }
    }
}
#endif
