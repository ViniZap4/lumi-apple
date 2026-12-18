#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The settings screen redesign (owner 2026-12-18): a full view in the
/// window, the UI sans for every piece of chrome, sentence case, a calm
/// list of rows with hairlines (no cards), the source as quiet text, no
/// truncated section names. Renders General and Appearance at 2x in
/// pt-BR and English (PNGs in the scratchpad: settings2-*.png).
@Suite("Settings screen (offscreen, 2x)", .serialized)
@MainActor
struct SettingsScreenRenderTests {
    final class Access: SettingsAccess {
        func value(_ id: String) -> SettingValue { SettingsRegistry.shared.byID[id]?.defaultValue ?? .string("") }
        func set(_ id: String, _ value: SettingValue) -> Bool { true }
    }

    /// Mirrors App's SettingsSheet with the same LumiUI pieces.
    struct Screen: View {
        let model: SettingsScreenModel
        @Environment(\.theme) private var theme
        var body: some View {
            SettingsSplit {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSidebarHead(close: {})
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(theme.textDim)
                        Text(L("settings.screen.search_placeholder")).font(.system(size: 13)).foregroundStyle(theme.textDim)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(theme.border, lineWidth: 0.5))
                    .padding(.horizontal, 10).padding(.bottom, 10)
                    VStack(spacing: 2) {
                        ForEach(Array(model.sections.enumerated()), id: \.element) { i, s in
                            SettingsSectionItem(icon: SettingsSectionItem.icon(s), label: model.sectionLabel(s),
                                                count: model.nonDefaultCount(s), selected: i == model.sectionIndex, focused: false)
                        }
                    }
                    .padding(.horizontal, 8)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(theme.overlayBackground.opacity(0.4))
            } content: {
                ScrollView {
                    SettingsContentStack {
                        SettingsSectionTitle(model.currentSection.map(model.sectionLabel) ?? "")
                        ForEach(Array(model.optionIDs.enumerated()), id: \.element) { i, id in
                            if let row = model.registry.byID[id] {
                                SettingsStandardRow(model: model, row: row, index: i, showSection: false, runAction: { _ in }) {
                                    Text(L("settings.screen.book_row")).font(.caption).foregroundStyle(theme.textDim)
                                }
                            }
                        }
                    }
                }
            }
            .background(theme.background)
        }
    }

    static let outDir: URL = {
        let scratch = URL(fileURLWithPath: "/private/tmp/claude-501/s/054369440633/scratchpad")
        return FileManager.default.fileExists(atPath: scratch.path) ? scratch : FileManager.default.temporaryDirectory
    }()

    func render(section: String, lang: ResolvedLanguage) throws -> SettingsScreenModel {
        var kept: SettingsScreenModel!
        try L10n.$override.withValue(lang) {
            let code = lang.rawValue
            let model = SettingsScreenModel(access: Access(), lang: { code })
            kept = model
            if let i = model.sections.firstIndex(of: section) { model.selectSection(i) }
            let size = NSSize(width: 1120, height: 760)
            let host = NSHostingView(rootView: Screen(model: model).environment(\.theme, LumiTheme.tokyoNight.tokens)
                .frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            host.layoutSubtreeIfNeeded()
            // 2x, whatever the screen
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            let tag = lang == .en ? "en" : "pt"
            try rep.representation(using: .png, properties: [:])?
                .write(to: Self.outDir.appendingPathComponent("settings2-\(section)-\(tag).png"))
        }
        return kept
    }

    @Test("General and Appearance render in both languages; section names fit unclipped",
          arguments: ["general", "appearance"], [ResolvedLanguage.en, .ptBR])
    func screen(section: String, lang: ResolvedLanguage) throws {
        let model = try render(section: section, lang: lang)
        #expect(model.currentSection == section)
        #expect(!model.optionIDs.isEmpty)
        // the sidebar is wide enough for every section name on one line
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        try L10n.$override.withValue(lang) {
            for s in model.sections {
                let w = (model.sectionLabel(s) as NSString).size(withAttributes: [.font: font]).width
                #expect(w + 16 + 10 + 16 + 24 <= SettingsMetrics.sidebarMax, "\(s) “\(model.sectionLabel(s))” is \(w) pt")
            }
            _ = try #require(Optional(model))
        }
    }
}
#endif
