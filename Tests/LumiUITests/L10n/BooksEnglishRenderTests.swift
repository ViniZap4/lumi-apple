#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// i18n: the book backdrop, shelf and switcher rendered in English
/// offscreen (ImageRenderer). PNGs land in LUMI_RENDER_DIR when set.
@Suite("Books views in English", .serialized)
@MainActor
struct BooksEnglishRenderTests {
    static let size = CGSize(width: 900, height: 560)

    func render<V: View>(_ view: V, name: String) throws -> NSImage {
        let theme = LumiTheme.tokyoNight
        let root = view
            .environment(\.theme, theme.tokens)
            .environment(\.lumiMotion, false)
            .environment(\.lumiMotionPolicy, .reduced)
            .environment(\.locale, L10n.locale)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(theme.tokens.background)
        let r = ImageRenderer(content: root)
        r.scale = 2
        let image = try #require(r.nsImage)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"], let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: dir)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try png.write(to: url.appendingPathComponent(name + ".png"))
        }
        return image
    }

    @Test func backdropInEnglish() throws {
        try L10n.$override.withValue(.en) {
            #expect(BookBackdropView.ways.map(\.2) == ["explorer", "home", "books", "commands", "shortcuts"])
            #expect(BookBackdropView.ways.map(\.1) == ["-", "Esc", "gb", "␣", "?"])
            let t = LumiTheme.tokyoNight.tokens
            let empty = BookBackdropInfo(name: "Drafts", statusLabel: BookSyncStatus.upToDate.label, statusColor: t.info, notes: 0)
            let image = try render(BookBackdropView(empty, onWay: { _ in }), name: "en-book-backdrop-empty")
            #expect(image.size.width > 0)
            let info = BookBackdropInfo(name: "Work", statusLabel: BookSyncStatus.syncing.label, statusColor: t.info, notes: 12)
            _ = try render(BookBackdropView(info, onWay: { _ in }), name: "en-book-backdrop")
        }
        // Back to pt-BR outside the override.
        #expect(BookBackdropView.ways.map(\.2).first == "explorador")
    }

    @Test func shelfInEnglish() throws {
        try L10n.$override.withValue(.en) {
            let t = LumiTheme.tokyoNight.tokens
            let books = [
                ShelfBook(id: "w", name: "Work", isLocal: false, noteCount: 128, lastNote: "Plan", number: 1, isOpen: true,
                          statusLabel: BookSyncStatus.upToDate.label, statusColor: t.info, syncing: false),
                ShelfBook(id: "h", name: "Home", isLocal: true, noteCount: 1, lastNote: nil, number: 2, isOpen: false,
                          statusLabel: BookSyncStatus.local.label, statusColor: t.ramp.ink3, syncing: false),
            ]
            let view = BooksShelfView(accounts: [ShelfAccount(id: "local", user: "", host: "", isLocal: true, signedIn: true, books: books)],
                                      cursor: BooksShelf.Cursor(level: .books, account: 0, book: 0),
                                      onPick: { _ in }, onOpen: { _ in })
            let image = try render(view, name: "en-books-shelf")
            #expect(image.size.width > 0)
        }
    }
}
#endif
