import SwiftUI
import LumiKit

/// The `ga` menu (SPEC-KEYMAP `ai.operator`): six actions on the
/// selection, each with its letter and its position (1–6). Keys are
/// handled by the host; the rows are clickable.
public struct AIActionMenu: View {
    public let providerLabel: String
    public let selectionChars: Int
    public let onPick: (AISelectionAction) -> Void
    @Environment(\.theme) private var theme

    public init(providerLabel: String, selectionChars: Int, onPick: @escaping (AISelectionAction) -> Void) {
        self.providerLabel = providerLabel
        self.selectionChars = selectionChars
        self.onPick = onPick
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(theme.primary)
                Text(L("ai.suggest.title")).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
                Spacer(minLength: 8)
                Text(L("ai.suggest.chars", selectionChars)).font(ShellFont.small).foregroundStyle(theme.textDim)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Hairline()
            ForEach(Array(AISelectionAction.menu.enumerated()), id: \.element) { i, a in
                Button { onPick(a) } label: {
                    HStack(spacing: 10) {
                        Text(String(a.key))
                            .font(ShellFont.chromeBold)
                            .foregroundStyle(theme.primary)
                            .frame(width: 18, height: 18)
                            .background(RoundedRectangle(cornerRadius: 4).fill(theme.primary.opacity(0.12)))
                        Image(systemName: a.symbol).frame(width: 16).foregroundStyle(theme.textDim)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.label).font(.system(size: 13)).foregroundStyle(theme.text)
                            Text(a.hint).font(.system(size: 11)).foregroundStyle(theme.textDim)
                        }
                        Spacer(minLength: 6)
                        Text("\(i + 1)").font(ShellFont.small).foregroundStyle(theme.textDim.opacity(0.7))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Hairline()
            Text(L("ai.suggest.footer", providerLabel))
                .font(ShellFont.small)
                .foregroundStyle(theme.textDim)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .frame(width: 320)
        .background(ElevatedSurface(radius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("ai.suggest.menu_a11y"))
    }
}

/// The proposal under review: streaming text, then the inline diff
/// (removed struck through, added highlighted, the focused hunk ringed).
/// Keys (SPEC-KEYMAP AI proposal): Enter / a accept all, s accept hunk,
/// X reject hunk, ]h [h move, r retry, e edit instruction, Esc reject.
public struct AISuggestionCard: View {
    public let suggestion: AISuggestion
    public let providerLabel: String
    public let onAccept: () -> Void
    public let onReject: () -> Void
    public let onInsertBelow: (() -> Void)?
    @Environment(\.theme) private var theme

    public init(suggestion: AISuggestion, providerLabel: String, onAccept: @escaping () -> Void,
                onReject: @escaping () -> Void, onInsertBelow: (() -> Void)? = nil) {
        self.suggestion = suggestion
        self.providerLabel = providerLabel
        self.onAccept = onAccept
        self.onReject = onReject
        self.onInsertBelow = onInsertBelow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 260)
            footer
        }
        .padding(14)
        .frame(width: 520, alignment: .leading)
        .background(ElevatedSurface(radius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("ai.suggest.a11y"))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: suggestion.action.symbol).foregroundStyle(theme.primary)
            Text(suggestion.action.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
            if let i = suggestion.instruction, !i.isEmpty {
                Text("“\(i)”").font(.system(size: 12)).foregroundStyle(theme.textDim).lineLimit(1)
            }
            Spacer(minLength: 8)
            if suggestion.isStreaming {
                ProgressView().controlSize(.small)
                if let p = suggestion.progress {
                    Text("\(p.done)/\(p.total)").font(ShellFont.small).foregroundStyle(theme.textDim)
                }
            }
            Text(providerLabel).font(ShellFont.small).foregroundStyle(theme.textDim)
        }
    }

    @ViewBuilder private var content: some View {
        switch suggestion.phase {
        case .failed(let msg):
            Text(msg).font(.system(size: 13)).foregroundStyle(theme.toneText("warning")).fixedSize(horizontal: false, vertical: true)
        case .streaming:
            Text(suggestion.proposal.isEmpty ? L("ai.suggest.thinking") : suggestion.proposal)
                .font(.system(size: 13.5))
                .foregroundStyle(suggestion.proposal.isEmpty ? theme.textDim : theme.text)
                .fixedSize(horizontal: false, vertical: true)
        case .ready:
            if suggestion.action.apply == .replace {
                diffText.fixedSize(horizontal: false, vertical: true)
            } else {
                Text(suggestion.proposal)
                    .font(.system(size: 13.5))
                    .foregroundStyle(theme.text)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.primary.opacity(0.08)))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    /// Removed and added runs in one flowing text.
    private var diffText: Text {
        let hunks = suggestion.hunks.filter { !suggestion.acceptedOne.contains($0.id) }
        var out = Text("")
        for seg in AIDiff.segments(old: suggestion.original, hunks: hunks) {
            switch seg {
            case .same(let t):
                out = Text("\(out)\(Text(t).foregroundColor(theme.text))")
            case let .removed(t, h):
                let rejected = suggestion.rejected.contains(h)
                let piece = Text(t)
                    .foregroundColor(rejected ? theme.text : theme.toneText("danger"))
                    .strikethrough(!rejected, color: theme.error)
                    .underline(h == suggestion.focusedHunk && !rejected, color: theme.primary)
                out = Text("\(out)\(piece)")
            case let .added(t, h):
                if suggestion.rejected.contains(h) { continue }
                let piece = Text(t)
                    .foregroundColor(Color(hex: theme.isDark ? "#9ece6a" : "#33635c"))
                    .bold()
                    .underline(h == suggestion.focusedHunk, color: theme.primary)
                out = Text("\(out)\(piece)")
            }
        }
        return out.font(.system(size: 13.5))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(legend).font(ShellFont.small).foregroundStyle(theme.textDim).lineLimit(2)
            Spacer(minLength: 8)
            Button(L("ai.suggest.discard"), action: onReject).keyboardShortcut(.cancelAction)
            if suggestion.action.apply == .answer {
                if let onInsertBelow { Button(L("ai.suggest.insert_below"), action: onInsertBelow).disabled(suggestion.phase != .ready) }
            } else {
                Button(action: onAccept) { Text(suggestion.action.apply == .replace ? L("ai.suggest.accept") : L("ai.suggest.insert")).fontWeight(.semibold) }
                    .disabled(suggestion.phase != .ready)
            }
        }
    }

    private var legend: String {
        switch suggestion.action.apply {
        case .replace: return L("ai.suggest.keys.replace")
        case .insertAfter: return L("ai.suggest.keys.insert")
        case .answer: return L("ai.suggest.keys.answer")
        }
    }
}
