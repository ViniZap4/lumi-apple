#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-198: the Settings sheet at 480, 560, 720 and 1000 pt. The harness
/// mirrors App's SettingsSheet (split, content stack in a scroll view, the
/// real registry rows through `SettingsStandardRow`, the theme extra row,
/// footer). Nothing is clipped, every row shows its label, a label beside
/// its control keeps `labelMin` (else the control stacks under it), and the
/// sidebar keeps a readable width. PNGs land in the scratchpad (or the
/// temp dir) for a look.
@Suite("Settings layout (offscreen)", .serialized)
@MainActor
struct SettingsLayoutRenderTests {
    struct Frames: PreferenceKey {
        static let defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue()) { $1 }
        }
    }

    struct Tag: ViewModifier {
        let name: String
        func body(content: Content) -> some View {
            content.background(GeometryReader { g in
                Color.clear.preference(key: Frames.self, value: [name: g.frame(in: .named("root"))])
            })
        }
    }

    final class Access: SettingsAccess {
        var vals: [String: SettingValue] = [:]
        func value(_ id: String) -> SettingValue { vals[id] ?? SettingsRegistry.shared.byID[id]?.defaultValue ?? .string("") }
        func set(_ id: String, _ value: SettingValue) -> Bool { vals[id] = value; return true }
    }

    /// A registry enum row with tags on its label and control: the same
    /// building blocks SettingsStandardRow uses.
    struct ProbeRow: View {
        let model: SettingsScreenModel
        let row: SettingRow
        var body: some View {
            let vals = row.values.listValue ?? []
            SettingsRowLayout {
                SettingsRowLabel(title: Text(model.label(row)), help: model.help(row), badge: L("settings.screen.source.device"))
                    .modifier(Tag(name: "label:" + row.id))
            } control: {
                Picker("", selection: .constant(0)) {
                    ForEach(Array(vals.enumerated()), id: \.offset) { i, v in Text(SettingsLabels.label(row, v)).tag(i) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .modifier(Tag(name: "control:" + row.id))
            }
            .settingsCard()
        }
    }

    struct Sheet: View {
        let model: SettingsScreenModel
        let probes: [SettingRow]
        let onFrames: ([String: CGRect]) -> Void
        @Environment(\.theme) private var theme

        var body: some View {
            VStack(spacing: 0) {
                SettingsSplit {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.sections, id: \.self) { s in
                            HStack(spacing: 10) {
                                Image(systemName: "house").frame(width: 18)
                                Text(model.sectionLabel(s)).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 0)
                                Text("2").font(.system(.caption, design: .monospaced))
                            }
                            .padding(.horizontal, 12)
                        }
                    }
                    .padding(.vertical, 16).padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.overlayBackground)
                    .modifier(Tag(name: "sidebar"))
                } content: {
                    ScrollView {
                        SettingsContentStack {
                            Text("general").font(.system(.title2, design: .monospaced).weight(.semibold))
                            ForEach(Array(model.optionIDs.enumerated()), id: \.element) { i, id in
                                if let row = model.registry.byID[id] {
                                    SettingsStandardRow(model: model, row: row, index: i, showSection: false, runAction: { _ in }) {
                                        Text("book")
                                    }
                                    .modifier(Tag(name: "card:" + id))
                                }
                            }
                            ForEach(probes, id: \.id) { row in
                                ProbeRow(model: model, row: row).modifier(Tag(name: "probe:" + row.id))
                            }
                            // The theme extra row.
                            SettingsRowLayout {
                                SettingsRowLabel(title: Text(L("settings.appearance.theme")), help: L("settings.appearance.theme.detail"), badge: nil)
                            } control: {
                                Picker("", selection: .constant(LumiTheme.tokyoNight)) {
                                    ForEach(LumiTheme.allCases) { t in Text(t.rawValue).tag(t) }
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            .settingsCard()
                            .modifier(Tag(name: "card:x.theme"))
                        }
                    }
                }
                Divider()
                Text("l change · R default · / search")
                    .font(.system(.caption, design: .monospaced))
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: SettingsMetrics.minSheetWidth, minHeight: 480)
            .background(theme.background)
            .coordinateSpace(name: "root")
            .onPreferenceChange(Frames.self, perform: onFrames)
        }
    }

    static let outDir: URL = {
        let scratch = URL(fileURLWithPath: "/private/tmp/claude-501/s/054369440633/scratchpad")
        return FileManager.default.fileExists(atPath: scratch.path) ? scratch : FileManager.default.temporaryDirectory
    }()

    func render(width: CGFloat) throws -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        try L10n.$override.withValue(.en) {
            let model = SettingsScreenModel(access: Access(), lang: { "en" })
            let reg = SettingsRegistry.shared
            // The rows the owner saw squeezed, with their real values.
            let probes = ["general.on-book-open", "general.language"].compactMap { reg.byID[$0] }
            let root = Sheet(model: model, probes: probes) { out = $0 }
                .environment(\.theme, LumiTheme.tokyoNight.tokens)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 1100)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?
                    .write(to: Self.outDir.appendingPathComponent("settings-\(Int(width)).png"))
            }
        }
        return out
    }

    @Test("nothing clipped, every label readable", arguments: [CGFloat(480), 560, 720, 1000])
    func layout(width: CGFloat) throws {
        let f = try render(width: width)
        let cards = f.filter { $0.key.hasPrefix("card:") || $0.key.hasPrefix("probe:") }
        #expect(cards.count >= 6, "rows missing at \(width): \(f.keys.sorted())")
        for (k, r) in cards {
            #expect(r.minX >= 0 && r.maxX <= width + 0.5, "\(k) clipped at \(width): \(r)")
        }
        for id in ["general.on-book-open", "general.language"] {
            guard let l = f["label:" + id], let c = f["control:" + id], let card = f["probe:" + id] else {
                Issue.record("probe \(id) missing at \(width)"); continue
            }
            #expect(c.maxX <= card.maxX + 0.5 && c.minX >= card.minX - 0.5, "\(id) control outside its card at \(width)")
            let stacked = c.minY >= l.maxY - 0.5
            if stacked {
                #expect(l.width >= card.width - 2 * SettingsMetrics.cardPadding - 1, "\(id) stacked label not full width at \(width)")
            } else {
                #expect(l.width >= SettingsRowStack.labelMin - 0.5, "\(id) label squeezed to \(l.width) at \(width)")
                #expect(l.maxX <= c.minX, "\(id) label overlaps control at \(width)")
            }
        }
        let side = try #require(f["sidebar"])
        #expect(side.width >= SettingsMetrics.sidebarMin - 0.5 && side.width <= SettingsMetrics.sidebarMax + 0.5)
        // Wide sheets put the control beside the label.
        if width >= 1000, let l = f["label:general.language"], let c = f["control:general.language"] {
            #expect(c.minX > l.maxX, "control should sit beside the label at \(width)")
        }
    }

    @Test("ideal sheet width is bounded (the sheet opens at a sane size)")
    func ideal() {
        let model = SettingsScreenModel(access: Access(), lang: { "en" })
        let host = NSHostingView(rootView: Sheet(model: model, probes: [], onFrames: { _ in })
            .environment(\.theme, LumiTheme.tokyoNight.tokens))
        let fit = host.fittingSize
        #expect(fit.width <= SettingsMetrics.idealSheetWidth + 1, "fitting \(fit)")
        #expect(fit.width >= SettingsMetrics.minSheetWidth - 0.5)
    }
}
#endif
