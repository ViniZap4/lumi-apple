import SwiftUI
import LumiKit
import LumiUI

/// The `ga` menu, the proposal under review and the consent question,
/// over the window. With the Mac's AI off none of them can appear (their
/// state is only ever set when `inAppAI.isOn`).
struct InAppAIOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let ai = appState.inAppAI
        ZStack(alignment: .bottom) {
            if let target = ai.menuTarget {
                scrim { ai.menuTarget = nil }
                AIActionMenu(providerLabel: ai.settings.provider.label, selectionChars: target.text.count) { action in
                    appState.startAISuggestion(action)
                }
                .padding(.bottom, 80)
                .lumiEnter(.overlay(from: .bottom), spring: .bouncy)
            }
            if let s = ai.suggestion {
                VStack(spacing: 8) {
                    if ai.editingInstruction { instructionField(s) }
                    AISuggestionCard(suggestion: s, providerLabel: ai.settings.provider.label,
                                     onAccept: { appState.acceptAISuggestion() },
                                     onReject: { appState.dismissAISuggestion() },
                                     onInsertBelow: { appState.acceptAISuggestion(insertBelow: true) })
                }
                .padding(.bottom, 56)
                .lumiEnter(.overlay(from: .bottom), spring: .bouncy)
            }
            if let ask = ai.consentAsk {
                scrim { appState.answerAIConsent(nil) }
                AIConsentPrompt(provider: ask.provider, bookName: ask.bookName) { appState.answerAIConsent($0) }
                    .frame(maxHeight: .infinity, alignment: .center)
            }
        }
        .animation(appState.animation(.standard), value: ai.menuTarget != nil)
        .animation(appState.animation(.standard), value: ai.suggestion != nil)
    }

    private func scrim(_ tap: @escaping () -> Void) -> some View {
        Color.black.opacity(theme.isDark ? 0.25 : 0.1)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: tap)
    }

    /// `e`: a new instruction for the same selection.
    private func instructionField(_ s: AISuggestion) -> some View {
        @Bindable var ai = appState.inAppAI
        return TextField(L("ai.inapp.instruction_placeholder"), text: $ai.instructionDraft)
            .textFieldStyle(.roundedBorder)
            .frame(width: 520)
            .onSubmit {
                ai.editingInstruction = false
                s.edit(instruction: ai.instructionDraft)
                ai.instructionDraft = ""
            }
            .onExitCommand { ai.editingInstruction = false }
    }
}

/// The conversation panel, docked at the trailing edge.
struct InAppAIPanelHost: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var ai = appState.inAppAI
        if let c = ai.conversation {
            AIConversationPanel(conversation: c, approval: ai.approval, providerLabel: ai.settings.provider.label,
                                draft: $ai.draft,
                                onSend: { appState.sendAIDraft() },
                                onClose: { appState.closeAIPanel() },
                                onUndoAll: c.book.kind == .bound ? { appState.undoAIConversation() } : nil)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 8)
                .padding(.trailing, 8)
                .shadow(radius: 12)
                .lumiEnter(.overlay(from: .trailing), spring: .bouncy)
        }
    }
}

/// Preferences → IA: the Mac's own AI, above the agents section.
struct InAppAISettingsSection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var ai = appState.inAppAI
        VStack(alignment: .leading, spacing: 10) {
            Text(L("ai.inapp.on_this_mac")).font(.system(size: 15, weight: .semibold)).foregroundStyle(theme.text)
            AIInAppSettingsView(settings: $ai.settings, availability: ai.availability, appleOffered: ai.appleOffered,
                                anthropicKeyMasked: ai.maskedKey,
                                onSaveKey: { raw in
                                    let p = AIAnthropicKey.save(raw, in: ai.secrets)
                                    ai.keyRevision += 1
                                    Task { await ai.refreshAvailability() }
                                    return p
                                },
                                onClearKey: {
                                    AIAnthropicKey.clear(ai.secrets)
                                    ai.keyRevision += 1
                                    Task { await ai.refreshAvailability() }
                                },
                                onRefresh: { Task { await ai.refreshAvailability() } })
        }
        .task(id: "\(ai.settings.provider.rawValue)|\(ai.settings.ollamaURL)|\(ai.settings.ollamaModel)") {
            await ai.refreshAvailability()
        }
    }
}
