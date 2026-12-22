import SwiftUI
import LumiKit

/// The human decision for an agent write (SPEC-AI §6.3, §6.4): who asks
/// (the token name), where (book, notes), what (op names), why (reasons)
/// and how long is left. "Aprovar" is a plain button with no keyboard
/// shortcut and no focus ring — only a pointer click reaches it, and only
/// once it is armed; "Recusar" is the cancel action (Escape).
public struct AIConfirmationCard: View {
    public let request: AIConfirmationRequest
    public let bookName: String
    public let noteTitles: [String]
    public let secondsLeft: Int
    public let canApprove: Bool
    public let busy: Bool
    public let queued: Int
    public let error: String?
    public let onApprove: () -> Void
    public let onDeny: () -> Void

    @Environment(\.theme) private var theme

    public init(request: AIConfirmationRequest, bookName: String, noteTitles: [String], secondsLeft: Int,
                canApprove: Bool, busy: Bool, queued: Int, error: String?,
                onApprove: @escaping () -> Void, onDeny: @escaping () -> Void) {
        self.request = request
        self.bookName = bookName
        self.noteTitles = noteTitles
        self.secondsLeft = secondsLeft
        self.canApprove = canApprove
        self.busy = busy
        self.queued = queued
        self.error = error
        self.onApprove = onApprove
        self.onDeny = onDeny
    }

    private var destructive: Bool { request.reasons.contains("destructive") }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Hairline()
            facts
            if !request.reasonLabels.isEmpty { reasons }
            if let error {
                Text(error)
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.toneText("danger"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(20)
        .frame(width: 460, alignment: .leading)
        .background(ElevatedSurface(radius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("ai.confirm.a11y"))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: destructive ? "exclamationmark.triangle.fill" : "sparkles")
                .foregroundStyle(destructive ? theme.warning : theme.primary)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("ai.confirm.title"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.text)
                Text(L("ai.confirm.asks", request.tokenName))
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.text.opacity(0.7))
            }
            Spacer(minLength: 8)
            Text(Self.countdown(secondsLeft))
                .font(ShellFont.chromeBold.monospacedDigit())
                .foregroundStyle(secondsLeft <= 20 ? theme.toneText("warning") : theme.text.opacity(0.7))
                .accessibilityLabel(L("ai.confirm.expires_in", secondsLeft))
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            fact(L("ai.confirm.fact.book"), bookName)
            fact(noteTitles.count == 1 ? L("ai.confirm.fact.note") : L("ai.confirm.fact.notes"), noteTitles.isEmpty ? "—" : Self.list(noteTitles, max: 4))
            fact(L("ai.confirm.fact.ops"), request.ops.isEmpty ? "—" : Self.list(request.ops, max: 6), mono: true)
        }
    }

    private func fact(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(ShellFont.chrome)
                .foregroundStyle(theme.text.opacity(0.6))
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(mono ? ShellFont.chrome : .system(size: 13))
                .foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var reasons: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(request.reasonLabels, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(theme.warning).frame(width: 5, height: 5)
                    Text(line)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.text.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.warning.opacity(0.08)))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if queued > 0 {
                Text(L("ai.confirm.queued", queued))
                    .font(ShellFont.small)
                    .foregroundStyle(theme.text.opacity(0.6))
            }
            Spacer()
            Button(L("ai.confirm.deny"), action: onDeny)
                .keyboardShortcut(.cancelAction)
                .disabled(busy)
            // No .keyboardShortcut and no focus: Return / Space never reach it.
            Button(action: onApprove) {
                Text(busy ? L("ai.confirm.sending") : L("ai.confirm.approve"))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .foregroundStyle(canApprove ? Color.white : theme.text.opacity(0.45))
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(canApprove ? (destructive ? theme.error : theme.primary) : theme.border.opacity(0.4))
                    )
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .disabled(!canApprove || busy)
            .help(L("ai.confirm.click_help"))
        }
    }

    static func countdown(_ s: Int) -> String {
        String(format: "%d:%02d", max(0, s) / 60, max(0, s) % 60)
    }

    static func list(_ items: [String], max n: Int) -> String {
        items.count <= n ? items.joined(separator: ", ") : items.prefix(n).joined(separator: ", ") + L("ai.confirm.and_more", items.count - n)
    }
}
