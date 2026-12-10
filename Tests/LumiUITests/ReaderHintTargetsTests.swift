#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-139 / LUMI-204: `f` in a rendered note must label every link kind
/// that is on screen (text links, wikilinks, links in lists, callouts and
/// table cells), and never claim "no targets" on a note that has links.
@Suite("Reader hint targets", .serialized)
@MainActor
struct ReaderHintTargetsTests {
    final class Box { var scroll: NSScrollView? }

    static let top = """
    # Links

    Um [externo](https://example.com/a), um [relativo](outra.md) e um [[Wiki Nota]].

    - item com [lista](lista.md)
    - outro com [[Wiki Lista]]

    > [!note] Aviso
    > Dentro do callout: [callout](callout.md) e [[Wiki Callout]].

    | Coluna | Outra |
    | --- | --- |
    | [celula](celula.md) | [[Wiki Celula]] |

    """

    static var long: String {
        top + (0..<80).map { "Parágrafo de enchimento número \($0) com texto suficiente para ocupar linhas." }.joined(separator: "\n\n")
            + "\n\nAbaixo da dobra: [fundo](fundo.md)\n"
    }

    func targets(_ text: String, expected: Int = 9, height: CGFloat = 700) async throws -> [MarkdownHintTarget] {
        _ = NSApplication.shared
        let box = Box()
        let root = MarkdownReader(title: "", text: text, onInAppLink: { _ in true }, showsHeader: false)
            .environment(\.markdownScrollViewSink, MarkdownScrollViewSink(attach: { box.scroll = $0 }))
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: 800, height: height)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 800, height: height)
        window.contentView = host
        defer { window.close() }
        var found: [MarkdownHintTarget] = []
        // Generous: the full parallel run starves the main actor; the loop
        // still exits as soon as the targets are there.
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            host.layoutSubtreeIfNeeded()
            found = MarkdownReading.hintTargets(in: box.scroll)
            if found.count >= expected { break }
        }
        return found
    }

    @Test("every link kind on screen gets a target (text, wikilink, list, callout, table cell)")
    func allKinds() async throws {
        let t = try await targets(Self.top)
        // external, relative, wiki, list, wiki list, callout, wiki callout, cell, wiki cell
        #expect(t.filter { $0.kind == .link }.count == 9, "got \(t.count)")
    }

    @Test("a long note: visible links are labelled, links below the fold are not")
    func longNote() async throws {
        let t = try await targets(Self.long, expected: 5, height: 500)
        #expect(t.count >= 5)
        #expect(t.count < 12)
    }
}
#endif
