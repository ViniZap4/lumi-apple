import SwiftUI
import LumiKit
import LumiUI

/// The confirmation panel over the whole window (SPEC-AI §6.3): a scrim
/// that takes clicks, the card, a live countdown. One request at a time;
/// the rest wait in the queue.
struct AIConfirmationOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let queue = appState.aiConfirmations
        ZStack {
            if let r = queue.current {
                Color.black.opacity(theme.isDark ? 0.42 : 0.2)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .transition(appState.transition(.opacity))
                TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                    AIConfirmationCard(
                        request: r,
                        bookName: appState.aiBookName(r.vaultID),
                        noteTitles: r.notes.map { appState.aiNoteTitle(vaultID: r.vaultID, noteID: $0) ?? $0 },
                        secondsLeft: queue.secondsLeft(r, now: ctx.date),
                        canApprove: queue.canApprove(r.id, now: ctx.date),
                        busy: queue.busy == r.id,
                        queued: queue.queuedCount,
                        error: queue.lastError,
                        onApprove: { Task { await queue.approve(r.id) } },
                        onDeny: { Task { await queue.deny(r.id) } }
                    )
                }
                .id(r.id)
                .onAppear { queue.markShown(r.id) }
                .onKeyPress(keys: [.return, .space]) { _ in .handled }
                .lumiEnter(.overlay(from: .top), spring: .bouncy)
                .transition(appState.transition(.opacity))
            }
        }
        .animation(appState.animation(.standard), value: queue.current?.id)
    }
}

/// The member-visible notice in a shared book with AI on (SPEC-AI §4.1):
/// one calm line above the content, with the way to the book settings.
struct AIBookBanner: View {
    let text: String
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 10.5))
                .foregroundStyle(theme.primary.opacity(0.8))
            Text(text)
                .font(ShellFont.chrome)
                .foregroundStyle(theme.text.opacity(0.72))
                .lineLimit(1)
                .truncationMode(.tail)
            Button("Ajustes do livro") { appState.showBookSettings = true }
                .buttonStyle(.borderless)
                .font(ShellFont.chrome)
                .foregroundStyle(theme.accent)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 24)
        .background(theme.primary.opacity(0.05))
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityElement(children: .combine)
    }
}

/// "IA neste livro" in the book settings. Every member sees the state;
/// only `vault.manage` changes it.
struct AIBookPolicySection: View {
    let vault: RemoteVault
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var view: AIPolicyView?
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?
    @State private var unsupported = false

    /// nil = "Padrão".
    private enum Choice: Hashable { case standard, policy(AIPolicy) }

    var body: some View {
        if !unsupported {
            VStack(alignment: .leading, spacing: 10) {
                Text("IA neste livro")
                    .font(.system(.headline, design: .monospaced))
                    .foregroundStyle(theme.text)
                if let view {
                    content(view)
                } else if loading {
                    ProgressView().controlSize(.small)
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(theme.error)
                }
            }
            .task(id: vault.id) { await load() }
        }
    }

    @ViewBuilder
    private func content(_ v: AIPolicyView) -> some View {
        Text(v.effective.explanation)
            .font(.callout)
            .foregroundStyle(theme.text.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true)
        if let who = v.setByUsername, v.policy != nil {
            Text("Definida por \(who)\(v.setAt.map { " em " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "").")
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.6))
        } else {
            Text(AIRules.defaultLabel(shared: v.shared))
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.6))
        }
        if canManage {
            Picker("Política", selection: Binding(
                get: { v.policy.map(Choice.policy) ?? .standard },
                set: { choice in Task { await save(choice) } }
            )) {
                Text(AIRules.defaultLabel(shared: v.shared)).tag(Choice.standard)
                ForEach(AIPolicy.allCases) { p in Text(p.label).tag(Choice.policy(p)) }
            }
            .pickerStyle(.radioGroup)
            .disabled(saving)
            if v.shared {
                Text("Em livros compartilhados, todos os membros veem um aviso enquanto a IA estiver ativada. Cada pessoa ainda precisa dar o próprio consentimento.")
                    .font(.caption)
                    .foregroundStyle(theme.text.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("Só quem administra o livro (vault.manage) muda esta opção.")
                .font(.caption)
                .foregroundStyle(theme.text.opacity(0.6))
        }
    }

    private var canManage: Bool {
        guard let account = appState.activeAccount else { return false }
        let me = appState.remoteVaultsStore.members.first { $0.username == account.username }
        return AIRules.canManagePolicy(capabilities: me?.capabilities)
    }

    private var client: LumiAPIClient? {
        appState.activeAccountKey.flatMap { appState.accounts.client(for: $0) }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        guard let client else { return }
        do {
            let v = try await client.aiPolicy(vaultID: vault.id)
            view = v
            if let book = appState.books.book(vaultID: vault.id.uuidString.lowercased()) { appState.aiPolicies[book.id] = v }
        } catch {
            if case .server(404, _, _) = error { unsupported = true } else { self.error = appState.describe(error) }
        }
    }

    private func save(_ choice: Choice) async {
        guard let client else { return }
        saving = true
        error = nil
        defer { saving = false }
        let policy: AIPolicy? = if case .policy(let p) = choice { p } else { nil }
        do {
            let v = try await client.setAIPolicy(vaultID: vault.id, policy: policy)
            view = v
            if let book = appState.books.book(vaultID: vault.id.uuidString.lowercased()) { appState.aiPolicies[book.id] = v }
        } catch {
            self.error = appState.describe(error)
        }
    }
}
