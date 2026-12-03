import SwiftUI
import LumiKit

/// The conversation panel (`gA`, `Space a a`): the note's or the book's
/// conversation with the model. Every tool call is a visible row (what,
/// where, status); a write that needs a person shows the approval inline
/// (local books) or points at the confirmation overlay (server books);
/// "Parar" cancels at any time.
public struct AIConversationPanel: View {
    public let conversation: AIConversation
    public let approval: AIInlineApproval?
    public let providerLabel: String
    @Binding public var draft: String
    public let onSend: () -> Void
    public let onClose: () -> Void
    public let onUndoAll: (() -> Void)?
    @Environment(\.theme) private var theme

    public init(conversation: AIConversation, approval: AIInlineApproval?, providerLabel: String, draft: Binding<String>,
                onSend: @escaping () -> Void, onClose: @escaping () -> Void, onUndoAll: (() -> Void)? = nil) {
        self.conversation = conversation
        self.approval = approval
        self.providerLabel = providerLabel
        self._draft = draft
        self.onSend = onSend
        self.onClose = onClose
        self.onUndoAll = onUndoAll
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if conversation.tainted, conversation.access == .write {
                notice("Livro compartilhado: toda alteração da IA pede a sua aprovação.", icon: "person.2.fill", color: theme.warning)
            }
            if conversation.access == .read {
                notice("A IA só pode ler este livro.", icon: "eye", color: theme.info)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if conversation.entries.isEmpty { empty }
                        ForEach(conversation.entries) { e in entry(e).id(e.id) }
                        if let approval, let wait = approval.pending { approvalCard(approval, wait) }
                    }
                    .padding(12)
                }
                .onChange(of: conversation.entries.count) { _, _ in
                    if let last = conversation.entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Hairline()
            input
        }
        .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
        .background(theme.overlayBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversa com a IA")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(theme.primary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text).lineLimit(1)
                Text("\(conversation.bookName) · \(providerLabel)").font(ShellFont.small).foregroundStyle(theme.textDim).lineLimit(1)
            }
            Spacer(minLength: 6)
            if conversation.isRunning {
                Text("\(conversation.toolCalls)/\(AIConversation.maxToolCalls)")
                    .font(ShellFont.small).foregroundStyle(theme.textDim)
                    .help("Chamadas de ferramenta nesta resposta")
            }
            if let onUndoAll, !conversation.changesets.isEmpty {
                Button("Desfazer alterações da IA", action: onUndoAll).controlSize(.small)
            }
            Button(action: onClose) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textDim)
                .help("Fechar (a conversa para)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var title: String {
        switch conversation.scope {
        case .note(_, let t): return "IA · \(t)"
        case .book: return "IA · livro inteiro"
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pergunte sobre \(conversationScopeNoun), peça um resumo ou uma alteração.")
                .font(.system(size: 13)).foregroundStyle(theme.textDim)
            Text("A IA lê as notas com as ferramentas do lumi e mostra cada passo aqui.")
                .font(.system(size: 12)).foregroundStyle(theme.textDim.opacity(0.8))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var conversationScopeNoun: String {
        if case .note = conversation.scope { return "esta nota" }
        return "este livro"
    }

    private func notice(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.system(size: 12)).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(color.opacity(0.08))
    }

    @ViewBuilder private func entry(_ e: AIConversationEntry) -> some View {
        switch e.kind {
        case .user(let t):
            HStack {
                Spacer(minLength: 40)
                Text(t)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.primary.opacity(0.14)))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        case let .assistant(t, streaming):
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(t)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if streaming { ProgressView().controlSize(.mini) }
            }
        case .tool(let a):
            toolRow(a)
        case let .notice(t, warning):
            Text(t).font(.system(size: 12)).foregroundStyle(warning ? theme.warning : theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toolRow(_ a: AIToolActivity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                statusIcon(a.status)
                Text(a.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(theme.text)
                Text(a.op).font(ShellFont.small).foregroundStyle(theme.textDim)
                if a.destructive { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(theme.warning) }
                Spacer(minLength: 0)
                Text(statusLabel(a.status)).font(ShellFont.small).foregroundStyle(statusColor(a.status))
            }
            if !a.detail.isEmpty {
                Text(a.detail).font(ShellFont.small).foregroundStyle(theme.textDim).lineLimit(2)
            }
            if case let .awaitingApproval(w) = a.status, w.confirmationID != nil {
                Text("Aprove ou recuse no pedido de confirmação do lumi.")
                    .font(.system(size: 11.5)).foregroundStyle(theme.warning)
            }
            if case let .failed(m) = a.status { Text(m).font(.system(size: 11.5)).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true) }
            if case let .refused(m) = a.status { Text(m).font(.system(size: 11.5)).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(theme.border.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func statusIcon(_ s: AIToolActivity.Status) -> some View {
        switch s {
        case .running: ProgressView().controlSize(.mini).frame(width: 14)
        case .awaitingApproval: Image(systemName: "hand.raised.fill").foregroundStyle(theme.warning).frame(width: 14)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.primary).frame(width: 14)
        case .failed, .refused: Image(systemName: "xmark.octagon.fill").foregroundStyle(theme.error).frame(width: 14)
        case .denied, .cancelled: Image(systemName: "minus.circle").foregroundStyle(theme.textDim).frame(width: 14)
        }
    }

    private func statusLabel(_ s: AIToolActivity.Status) -> String {
        switch s {
        case .running: return "rodando"
        case .awaitingApproval: return "aguardando você"
        case .ok(let t): return t
        case .failed: return "falhou"
        case .refused: return "bloqueado"
        case .denied: return "recusado"
        case .cancelled: return "cancelado"
        }
    }

    private func statusColor(_ s: AIToolActivity.Status) -> Color {
        switch s {
        case .awaitingApproval, .failed, .refused: return theme.warning
        default: return theme.textDim
        }
    }

    /// Local books: the person decides here. Same rules as the overlay:
    /// click-only, armed after a beat, no key approves.
    private func approvalCard(_ approval: AIInlineApproval, _ wait: AIApprovalWait) -> some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { ctx in
            let armed = approval.canApprove(now: ctx.date)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning)
                    Text("A IA quer alterar suas notas").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
                }
                ForEach(AIConfirmationRequest.labels(reasons: wait.reasons, addsRemoteURLs: wait.addsRemoteURLs), id: \.self) {
                    Text("• " + $0).font(.system(size: 12)).foregroundStyle(theme.text.opacity(0.85))
                }
                HStack {
                    Spacer()
                    Button("Recusar") { approval.deny() }.keyboardShortcut(.cancelAction)
                    Button { approval.approve() } label: {
                        Text("Aprovar")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 5)
                            .foregroundStyle(armed ? Color.white : theme.text.opacity(0.45))
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(armed ? theme.error : theme.border.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .focusEffectDisabled()
                    .disabled(!armed)
                    .help("Clique para aprovar (o teclado não aprova)")
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.warning.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.warning.opacity(0.5)))
        }
    }

    private var input: some View {
        HStack(spacing: 8) {
            TextField(conversation.isRunning ? "A IA está trabalhando…" : "Pergunte ou peça algo", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...5)
                .disabled(conversation.isRunning)
                .onSubmit(onSend)
            if conversation.isRunning {
                Button("Parar") { conversation.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .help("Cancelar (⌘.)")
            } else {
                Button(action: onSend) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(draft.trimmingCharacters(in: .whitespaces).isEmpty ? theme.textDim : theme.primary)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
    }
}
