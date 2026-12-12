import SwiftUI
import LumiKit

// The conversation line (SPEC-QUADRO-VIVO §10.5): one line pinned to the
// bottom of the note column, the small size in ink3, 28 pt, no box. The
// new-activity dot leads it; then the open count, the latest activity,
// resolved, pending and the draft (`NoteLine.summarise`). A narrow line
// drops the resolved count, then the latest activity. With nothing to say
// there is no line: only `comentar · C`, while the pointer is over the
// column's bottom edge, the row is focused or hint mode is on.

public struct ConversationLineView: View {
    let conversation: NoteConversation
    var focused = false
    var hintID: String?
    /// Open the sheet (the empty hint: with the composer).
    let tap: () -> Void

    public init(conversation: NoteConversation, focused: Bool = false, hintID: String? = nil, tap: @escaping () -> Void) {
        self.conversation = conversation
        self.focused = focused
        self.hintID = hintID
        self.tap = tap
    }

    @Environment(\.theme) private var theme
    @State private var hover = false

    public var body: some View {
        let c = conversation.conv
        let ramp = theme.ramp
        let parts = NoteLine.parts(c, relative: { P2CommentTime.relative($0) })
        let line = HStack(spacing: 0) {
            if c.show {
                if c.unread {
                    Circle().fill(theme.accent).frame(width: 6, height: 6).padding(.trailing, 8)
                        .help(L("note.conv.unread"))
                }
                // drops: the resolved count (1), then the latest activity (2)
                ViewThatFits(in: .horizontal) {
                    joined(parts)
                    joined(parts.filter { $0.drop != 1 })
                    joined(parts.filter { $0.drop == nil })
                }
            } else if c.hint {
                Text(L("note.conv.hint")).opacity(hover || focused ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: LumiType.xs).monospacedDigit())
        .foregroundStyle(hover || focused ? ramp.ink2 : ramp.ink3)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused ? ramp.accentWash : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .onHover { hover = $0 }
        .help(L("note.conv.help"))
        if c.show || c.hint, let hintID { line.lumiHintTarget(hintID, action: tap) } else { line }
    }

    private func joined(_ parts: [(text: String, drop: Int?)]) -> some View {
        parts.enumerated().reduce(Text("")) { acc, e in
            let t = e.offset > 0 ? acc + Text(" · ").foregroundStyle(theme.ramp.ink3.opacity(0.55)) : acc
            let isDraft = e.element.text == L("note.conv.draft")
            return t + Text(e.element.text).italic(isDraft)
        }
        .fixedSize()
    }
}
