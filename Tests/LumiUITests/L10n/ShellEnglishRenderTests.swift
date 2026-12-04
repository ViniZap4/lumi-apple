#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Shell surfaces rendered offscreen in English (legend line, links
/// prompt, zoom badge, explorer row actions). PNGs only when
/// LUMI_RENDER_DIR is set; nothing opens a window.
@Suite("Shell in English (renders)", .serialized)
@MainActor
struct ShellEnglishRenderTests {
    private func shot<V: View>(_ view: V, _ size: CGSize, _ name: String) throws {
        let root = view
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotion, false)
            .environment(\.locale, L10n.locale)
            .frame(width: size.width, height: size.height)
            .background(LumiTheme.tokyoNight.tokens.background)
        let r = ImageRenderer(content: root)
        r.scale = 2
        let image = try #require(r.nsImage)
        #expect(image.size.width == size.width)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("en-" + name + ".png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }

    @Test func legendAndPromptInEnglish() throws {
        try L10n.$override.withValue(.en) {
            let items = CommandLegend.shellItems(.reader)
            #expect(items.first?.label == "scroll")
            try shot(LegendLine(items: items, stat: L("shell.status.words", 12)), CGSize(width: 900, height: 28), "legend-reader")
            try shot(LinksPreviewView(title: L("links.move.title", L("links.move.move"), "Q3 plan"), summary: "plans/q3.md → archive/q3.md",
                                      toggle: L("links.move.toggle", L("links.count.links", 3), L("links.count.notes", 2)),
                                      confirm: L("links.move.move"), onConfirm: { _ in }, onCancel: {}),
                     CGSize(width: 480, height: 220), "links-prompt")
            try shot(HStack { ZoomBadge(); PaneZoomButton(zoomed: true) {}; ExplorerRowActions(onOpen: {}, onRight: {}, onBelow: {}) },
                     CGSize(width: 240, height: 32), "zoom-badge")
            #expect(ExplorerRowActions.items.map(\.help) == ["Open (⏎)", "Open right (⌃v)", "Open below (⌃s)"])
        }
    }
}
#endif
