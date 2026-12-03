import SwiftUI
import LumiKit

/// The preview before lumi rewrites links (CONTRACT links §3, §4): the
/// converter's count and the links it leaves alone, or a move's
/// "Atualizar N links em M notas" (on by default; off = plain move).
/// ⏎ confirms, Esc cancels.
public struct LinksPreviewView: View {
    let title: String
    let summary: String
    let skipped: [LinkSkip]
    let toggle: String?
    let confirm: String
    let onConfirm: (Bool) -> Void
    let onCancel: () -> Void
    @State private var toggleOn: Bool
    @Environment(\.theme) private var theme

    public init(title: String, summary: String, skipped: [LinkSkip] = [], toggle: String? = nil, toggleOn: Bool = true,
                confirm: String, onConfirm: @escaping (Bool) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.summary = summary
        self.skipped = skipped
        self.toggle = toggle
        self.confirm = confirm
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _toggleOn = State(initialValue: toggleOn)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.text)
            Text(summary)
                .font(ShellFont.chrome)
                .foregroundStyle(theme.textDim)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if let toggle {
                Toggle(isOn: $toggleOn) {
                    Text(toggle).font(.system(size: 12.5)).foregroundStyle(theme.text)
                }
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif
            }
            if !skipped.isEmpty { skippedList }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancelar", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirm) { onConfirm(toggleOn) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .background(theme.background)
    }

    private var skippedList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(skipped.count == 1 ? "1 link fica como está" : "\(skipped.count) links ficam como estão")
                .font(ShellFont.small)
                .foregroundStyle(theme.warning)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(skipped.prefix(200).enumerated()), id: \.offset) { _, s in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(s.text)
                                .font(ShellFont.small)
                                .foregroundStyle(theme.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("\(NoteTree.stem(s.note)):\(s.line) · \(s.reasonPT)")
                                .font(ShellFont.small)
                                .foregroundStyle(theme.textDim)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.text.opacity(0.04)))
    }
}
