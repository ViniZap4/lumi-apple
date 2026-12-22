import SwiftUI
import LumiKit

/// Sobre: where the colours of the built-in themes come from, and the
/// licence notices that travel with them. The notices stay as written.
public struct ThemeCreditsView: View {
    @Binding var open: Bool
    @Environment(\.theme) private var theme

    public init(open: Binding<Bool>) { _open = open }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsRowLayout {
                SettingsRowLabel(title: Text(L("settings.credits.title")), help: L("settings.credits.help"), badge: nil)
            } control: {
                Button(L(open ? "settings.credits.hide" : "settings.credits.show")) { open.toggle() }
            }
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(ThemeCatalog.creditRows.enumerated()), id: \.offset) { _, c in row(c) }
                }
                Text(L("settings.credits.licenses")).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    Text(ThemeCatalog.licenses).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.textDim)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .frame(height: 260)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.ramp.surface1))
            }
        }
    }

    private func row(_ c: ThemeCatalog.Credit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(c.themes).font(.system(size: 12.5, weight: .medium)).foregroundStyle(theme.text)
            Text(c.author + " · " + c.license).font(.system(size: 11.5)).foregroundStyle(theme.textDim)
            if let u = c.source {
                Link(u.absoluteString, destination: u).font(.system(size: 11.5)).foregroundStyle(theme.toneText("accent"))
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
