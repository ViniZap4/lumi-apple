import SwiftUI
import LumiKit

/// A comment or issue the server does not have yet: quiet while it waits;
/// refused, it says why and offers to send it again or discard it.
struct UnsentRowView: View {
    let op: UnsentOp
    /// "de outra nota": the note it was written on.
    var elsewhere = false
    /// The book can be written now ("tentar de novo" shows).
    var canSend = true
    var hintPrefix: String?
    let retry: () -> Void
    let discard: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        HStack(alignment: .top, spacing: 8) {
            if op.kind == .comment {
                ConversationDisc(author: op.username, size: 18)
            } else {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(ramp.ink3).frame(width: 18, height: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if op.kind == .comment { Text("@" + op.username).foregroundStyle(ramp.ink1) }
                    if op.refused == nil {
                        Text(L("note.sheet.waiting")).foregroundStyle(ramp.ink3)
                    } else {
                        Text(L("note.sheet.refused")).foregroundStyle(theme.toneText("warning"))
                    }
                    if elsewhere, let path = op.path {
                        Text("· " + ((path as NSString).lastPathComponent as NSString).deletingPathExtension).foregroundStyle(ramp.ink3).lineLimit(1)
                    }
                }
                .font(.system(size: LumiType.xs))
                Text(op.text).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink2)
                    .lineLimit(op.refused == nil ? 2 : nil).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if op.refused == nil, let t = op.trouble, t.disk == true {
                    Text(t.reason).font(.system(size: LumiType.xs)).foregroundStyle(theme.toneText("warning")).fixedSize(horizontal: false, vertical: true)
                }
                if let why = op.refused {
                    Text(why).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        if canSend { button(L("note.sheet.retry"), "retry", retry) }
                        button(L("note.sheet.discard"), "discard", discard)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func button(_ title: String, _ id: String, _ run: @escaping () -> Void) -> some View {
        let b = Button(title, action: run).buttonStyle(.plain)
            .font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(theme.toneText("accent"))
        if let hintPrefix { b.lumiHintTarget("\(hintPrefix).unsent.\(op.id).\(id)", action: run) } else { b }
    }
}
