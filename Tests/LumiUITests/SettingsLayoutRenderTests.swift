#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
@testable import LumiUI

/// LUMI-198: the Settings layout at a narrow and a wide window. Controls
/// stay inside the content column (toggle present, nothing clipped), the
/// sidebar keeps its min width and long values truncate.
@Suite("Settings layout (offscreen)", .serialized)
@MainActor
struct SettingsLayoutRenderTests {
    struct Frames: PreferenceKey {
        static let defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue()) { $1 }
        }
    }

    static func tag(_ name: String) -> some ViewModifier { Tag(name: name) }
    struct Tag: ViewModifier {
        let name: String
        func body(content: Content) -> some View {
            content.background(GeometryReader { g in
                Color.clear.preference(key: Frames.self, value: [name: g.frame(in: .named("root"))])
            })
        }
    }

    struct Sheet: View {
        let onFrames: ([String: CGRect]) -> Void
        var body: some View {
            SettingsSplit {
                VStack(alignment: .leading) {
                    Text("Appearance and the rest of a long name").lineLimit(1).truncationMode(.tail)
                }.padding(8)
                .modifier(SettingsLayoutRenderTests.Tag(name: "sidebar"))
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(["Show hidden", "Explorer preview", "Show project folders"], id: \.self) { name in
                        SettingsRowLayout {
                            VStack(alignment: .leading) {
                                Text(name).font(.body.weight(.semibold))
                                Text("Shows hidden files and a much longer explanation that has to wrap instead of pushing the switch away.")
                                    .font(.caption)
                            }
                        } control: {
                            Toggle("", isOn: .constant(true)).labelsHidden().toggleStyle(.switch)
                                .modifier(SettingsLayoutRenderTests.Tag(name: "toggle:" + name))
                        }
                        .padding(14)
                    }
                    SettingsRowLayout {
                        Text("Markdown path")
                    } control: {
                        Text("Markdown — explicit path with a very long value that must truncate in the middle")
                            .lineLimit(1).truncationMode(.middle)
                            .modifier(SettingsLayoutRenderTests.Tag(name: "value"))
                    }
                    .padding(14)
                }
                .modifier(SettingsLayoutRenderTests.Tag(name: "content"))
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(Frames.self, perform: onFrames)
        }
    }

    func frames(width: CGFloat) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        let host = NSHostingView(rootView: Sheet { out = $0 })
        host.frame = NSRect(x: 0, y: 0, width: width, height: 500)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
        return out
    }

    @Test("toggles render inside the window at narrow and wide widths", arguments: [CGFloat(480), 560, 900])
    func toggles(width: CGFloat) {
        let f = frames(width: width)
        for name in ["Show hidden", "Explorer preview", "Show project folders"] {
            let t = f["toggle:" + name]
            #expect(t != nil && t!.width > 20, "toggle \(name) missing at \(width)")
            if let t { #expect(t.maxX <= width + 0.5, "toggle \(name) clipped at \(width): \(t)") }
        }
        if let v = f["value"] { #expect(v.maxX <= width + 0.5, "value clipped at \(width): \(v)") }
        if let s = f["sidebar"] { #expect(s.minX >= 0 && s.width >= SettingsMetrics.sidebarMin - 0.5) }
        if let c = f["content"] { #expect(c.maxX <= width + 0.5) }
    }
}
#endif
