import Foundation
import Observation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// The Mac's own AI (docs/SPEC-AI.md runtime R2). Off until the person
// turns it on in Ajustes → IA; then:
// - `ga` (editor visual / `gaa` / `gaiw`, reader selection) → the menu →
//   a proposal the person accepts (one `ai:mac` undo step) or discards;
// - `gA` / `Space a a` / the palette → the conversation panel, with lumi's
//   ops as tools (server books through the Mac's own `lpk_`, runtime mac;
//   local books in-process), destructive or tainted writes held for a
//   person;
// - the optional helpers.
// Every path goes through the book gate (policy, sealed) and the consent
// ledger before any note text reaches a model.

/// What `ga` acts on.
struct AISelectionTarget {
    /// UTF-16 range in `text`; nil when the reader selection could not be
    /// placed in the note source (the proposal is then read-only).
    let range: NSRange?
    let text: String
    /// The note text the range is relative to (editor buffer or note body).
    let base: String
    weak var editor: VimController?
}

@Observable
@MainActor
final class InAppAI {
    var settings: AIInAppSettings {
        didSet { if settings != oldValue { try? settings.save() } }
    }
    var availability: [AIProviderKind: AIAvailability] = [:]
    /// The open `ga` menu and what it acts on.
    var menuTarget: AISelectionTarget?
    var suggestion: AISuggestion?
    @ObservationIgnored var suggestionTarget: AISelectionTarget?
    var conversation: AIConversation?
    let approval = AIInlineApproval()
    var draft = ""
    /// The consent question on screen.
    var consentAsk: (provider: AIProviderKind, bookName: String)?
    @ObservationIgnored var consentContinuation: CheckedContinuation<AIConsentScope?, Never>?
    /// "Só desta vez" for local books (memory only, one hour).
    @ObservationIgnored var localOnce: [String: Date] = [:]
    @ObservationIgnored var notConfiguredShown = false
    @ObservationIgnored let secrets: AISecretStore = KeychainAISecretStore()
    /// Bumped when the Anthropic key changes (the settings row re-reads it).
    var keyRevision = 0
    /// `e` on a proposal: the instruction field is open.
    var editingInstruction = false
    var instructionDraft = ""
    /// First key of `]h` / `[h`.
    @ObservationIgnored var bracket: String?
    /// An accept is on its way to the server: further accepts wait.
    @ObservationIgnored var committing = false
    /// Changesets of accepted proposals that already offered their undo
    /// (the feed's `ai.changeset` for them stays quiet).
    @ObservationIgnored var ownChangesets: Set<String> = []

    init() {
        settings = AIInAppSettings.load()
    }

    var isOn: Bool { settings.enabled }

    /// The provider for the current settings, or a pt-BR reason.
    func makeProvider() -> Result<any AIModelProvider, AIProviderError> {
        switch settings.provider {
        case .apple:
            return .success(AppleFoundationProvider())
        case .ollama:
            guard let p = OllamaProvider(baseURL: settings.ollamaURL, model: settings.ollamaModel) else {
                return .failure(.notConfigured("O Ollama precisa de um endereço deste Mac (localhost)."))
            }
            return .success(p)
        case .anthropic:
            let store = secrets
            return .success(AnthropicProvider(key: { AIAnthropicKey.read(store) }))
        }
    }

    /// Apple is offered unless this Mac can never run it.
    var appleOffered: Bool {
        guard AppleFoundationProvider.isCompiled else { return false }
        if case let .unavailable(r)? = availability[.apple], r.contains("não é compatível") { return false }
        return true
    }

    func refreshAvailability() async {
        var out: [AIProviderKind: AIAvailability] = [:]
        out[.apple] = AppleFoundationProvider.currentAvailability()
        if let o = OllamaProvider(baseURL: settings.ollamaURL, model: settings.ollamaModel) {
            out[.ollama] = await o.availability()
        } else {
            out[.ollama] = .unavailable("Só endereços deste Mac (localhost / 127.0.0.1).")
        }
        out[.anthropic] = AIAnthropicKey.read(secrets) == nil
            ? .unavailable("Cole a sua chave da Anthropic abaixo para usar este provedor.") : .available
        availability = out
        if settings.provider == .apple, !appleOffered { settings.provider = .ollama }
    }

    var maskedKey: String? {
        _ = keyRevision
        return AIAnthropicKey.masked(AIAnthropicKey.read(secrets))
    }
}

// MARK: - AppState

extension AppState {
    /// `ga`, `gaa`, `gaiw`, `gA` from the editor (vim host commands).
    func performAIHost(_ command: String) {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        switch command {
        case "ai-ask":
            openAIPanel(note: true)
        case "ai-selection", "ai-line":
            guard let editor = paneEditor(focusedLeaf) ?? activeEditor else { return }
            var r = editor.selectionUTF16Range
            if command == "ai-line" || r.length == 0 {
                r = (editor.buffer.text as NSString).lineRange(for: NSRange(location: editor.cursorUTF16Offset, length: 0))
            }
            openAIMenu(editor: editor, range: r)
        default:
            if command.hasPrefix("ai-object "), let editor = paneEditor(focusedLeaf) ?? activeEditor {
                let ns = editor.buffer.text as NSString
                let at = editor.cursorUTF16Offset
                let r = command.hasSuffix("ip") || command.hasSuffix("is")
                    ? Self.paragraphRange(ns, at: at) : Self.wordRange(ns, at: at, big: command.hasSuffix("iW"))
                openAIMenu(editor: editor, range: r)
            }
        }
    }

    /// `ga` in the reader / split preview: the selected rendered text,
    /// placed in the note source when it occurs there exactly once.
    func aiFromReader() {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        #if canImport(AppKit)
        let view = focusedSecondary.flatMap { paneReaders[$0]?.scrollView } ?? readCoordinator.scrollView
        guard let tv = view?.documentView as? NSTextView, tv.selectedRange().length > 0 else {
            showToast("Selecione um trecho para usar a IA (ou gA para conversar sobre a nota).", tone: .info)
            return
        }
        let selected = (tv.string as NSString).substring(with: tv.selectedRange())
        let base = openNoteText
        let r = AISuggestion.locate(selected, in: base, near: NSRange(location: 0, length: 0))
            .map { NSRange(location: $0, length: (selected as NSString).length) }
        inAppAI.menuTarget = AISelectionTarget(range: r, text: selected, base: base, editor: nil)
        #endif
    }

    func aiNotConfigured() {
        guard !inAppAI.notConfiguredShown else { return }
        inAppAI.notConfiguredShown = true
        showToast("IA não configurada · :settings ia", tone: .info, action: ShellToast.Action(title: "Ajustes") { [weak self] in
            self?.showSettings = true
        })
    }

    private func openAIMenu(editor: VimController, range: NSRange) {
        let ns = editor.buffer.text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length else { return }
        inAppAI.menuTarget = AISelectionTarget(range: range, text: ns.substring(with: range), base: editor.buffer.text, editor: editor)
    }

    static func wordRange(_ ns: NSString, at: Int, big: Bool) -> NSRange {
        let set: CharacterSet = big ? CharacterSet.whitespacesAndNewlines.inverted : .alphanumerics
        var s = min(at, ns.length), e = s
        func ok(_ i: Int) -> Bool { UnicodeScalar(ns.character(at: i)).map { set.contains($0) } ?? true }
        while s > 0, ok(s - 1) { s -= 1 }
        while e < ns.length, ok(e) { e += 1 }
        return NSRange(location: s, length: e - s)
    }

    static func paragraphRange(_ ns: NSString, at: Int) -> NSRange {
        let parts = ns.components(separatedBy: "\n\n")
        var pos = 0
        for p in parts {
            let len = (p as NSString).length
            if at <= pos + len { return NSRange(location: pos, length: len) }
            pos += len + 2
        }
        return NSRange(location: 0, length: ns.length)
    }

    // MARK: Gate + consent

    /// The book as the AI gate sees it (fetches the policy of a bound book
    /// when it is not known yet).
    func aiBookContext(_ book: Book) async -> AIBookContext {
        if book.kind == .local {
            return AIBookContext(id: book.id, kind: .local, sealedCloudOverride: inAppAI.settings.sealedOverride(bookID: book.id))
        }
        if aiPolicies[book.id] == nil { await refreshAIPolicy(book) }
        return AIBookContext(id: book.id, kind: .bound, vaultID: book.vaultID, policy: aiPolicies[book.id],
                             sealedCloudOverride: inAppAI.settings.sealedOverride(bookID: book.id))
    }

    /// Everything that must hold before note text reaches `provider`:
    /// provider ready, book ceiling, consent (asked when missing).
    func aiGate(_ provider: any AIModelProvider) async -> (AIBookContext, AIAccess)? {
        guard let book = openBook else { return nil }
        let avail = await provider.availability()
        if case let .unavailable(why) = avail {
            showToast(why, tone: .warning)
            return nil
        }
        let ctx = await aiBookContext(book)
        let gate = AIInAppGate.evaluate(ctx, provider: provider.kind)
        guard let access = gate.access else {
            showToast(gate.reasonPT ?? "A IA não pode usar este livro.", tone: .warning)
            return nil
        }
        guard await aiConsent(book, provider.kind) else { return nil }
        return (ctx, access)
    }

    /// The consent ledger (server books) or the device (local books).
    func aiConsent(_ book: Book, _ provider: AIProviderKind) async -> Bool {
        var state: AIConsentState
        var client: LumiAPIClient?
        if book.kind == .bound {
            guard let key = book.accountKey, let c = accounts.client(for: key) else {
                showToast("Entre na conta deste livro para usar a IA.", tone: .warning)
                return false
            }
            client = c
            do {
                state = AIInAppGate.consent(rows: try await c.listAIConsents(), provider: provider, vaultID: book.vaultID)
            } catch {
                showToast("Não foi possível ler os seus consentimentos de IA.", tone: .warning)
                return false
            }
        } else {
            state = AIInAppGate.consent(rows: inAppAI.settings.localConsentRows(bookID: book.id), provider: provider, vaultID: book.id)
            if state == .required, let once = inAppAI.localOnce[book.id + "|" + provider.wire], once > Date() { state = .allowed }
        }
        switch state {
        case .allowed: return true
        case .denied:
            showToast("Você recusou o uso de IA (\(provider.label)) neste livro. Mude em Ajustes → IA.", tone: .info)
            return false
        case .required:
            guard let scope = await askAIConsent(provider, bookName: book.name) else { return false }
            if let client, let vault = book.vaultUUID {
                _ = try? await client.setAIConsent(provider: provider.wire, vaultID: vault, scope: scope)
            } else if scope == .once {
                inAppAI.localOnce[book.id + "|" + provider.wire] = Date().addingTimeInterval(3_600)
            } else {
                inAppAI.settings.setLocalConsent(bookID: book.id, provider: provider, scope: scope)
            }
            return scope != .never
        }
    }

    private func askAIConsent(_ provider: AIProviderKind, bookName: String) async -> AIConsentScope? {
        inAppAI.consentContinuation?.resume(returning: nil)
        return await withCheckedContinuation { c in
            inAppAI.consentContinuation = c
            inAppAI.consentAsk = (provider, bookName)
        }
    }

    func answerAIConsent(_ scope: AIConsentScope?) {
        let c = inAppAI.consentContinuation
        inAppAI.consentContinuation = nil
        inAppAI.consentAsk = nil
        c?.resume(returning: scope)
    }

    // MARK: ga → proposal

    func startAISuggestion(_ action: AISelectionAction, instruction: String? = nil) {
        guard let target = inAppAI.menuTarget else { return }
        inAppAI.menuTarget = nil
        let provider: any AIModelProvider
        switch inAppAI.makeProvider() {
        case .success(let p): provider = p
        case .failure(let e): showToast(e.messagePT, tone: .warning); return
        }
        Task { @MainActor [weak self] in
            guard let self, await self.aiGate(provider) != nil else { return }
            let range = target.range ?? NSRange(location: NSNotFound, length: 0)
            let s = AISuggestion(action: action, range: range, original: target.text, instruction: instruction, provider: provider)
            self.inAppAI.suggestionTarget = target
            self.inAppAI.suggestion = s
            s.start()
        }
    }

    func dismissAISuggestion() {
        inAppAI.suggestion?.cancel()
        inAppAI.suggestion = nil
        releaseAISelection(inAppAI.suggestionTarget?.editor)
        inAppAI.suggestionTarget = nil
        if let e = activeEditor { e.focusTextView() }
    }

    /// Leave the visual selection `ga` started from.
    func releaseAISelection(_ editor: VimController?) {
        guard let editor, case .visual = editor.state.mode else { return }
        editor.send(.escape)
    }

    /// `a` / Enter (all), `s` (the focused hunk), "Inserir abaixo".
    func acceptAISuggestion(oneHunk: Bool = false, insertBelow: Bool = false) {
        guard let s = inAppAI.suggestion, let target = inAppAI.suggestionTarget, !inAppAI.committing else { return }
        guard target.range != nil else {
            showToast("Abra o editor (i) para aplicar: o trecho do leitor não foi achado no texto da nota.", tone: .info)
            return
        }
        let hunk = s.focusedHunk
        let planned = insertBelow ? s.insertBelowEdits() : (oneHunk ? s.acceptFocusedEdits() : s.acceptAllEdits())
        guard let planned else { return }
        inAppAI.committing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inAppAI.committing = false }
            guard let book = self.openBook else { return }
            // Never write without the policy check (SPEC-AI §4).
            let ctx = await self.aiBookContext(book)
            guard AIInAppGate.evaluate(ctx, provider: self.inAppAI.settings.provider).access == .write else {
                if oneHunk { s.reopen(hunk: hunk) }
                self.showToast("A política de IA deste livro não permite alterar notas.", tone: .warning)
                return
            }
            switch await self.commitAIEdits(planned.edits, expected: planned.expected, near: s.range, editor: target.editor, book: book) {
            case .applied:
                if !oneHunk || s.pendingHunks.isEmpty { self.dismissAISuggestion() }
            case .stale:
                if oneHunk { s.reopen(hunk: hunk) }
                self.showToast("A nota mudou desde o pedido; nada foi aplicado. Tente de novo (r).", tone: .warning)
            case let .failed(message):
                if oneHunk { s.reopen(hunk: hunk) }
                if let message { self.showToast(message, tone: .warning) }
            }
        }
    }

    /// Apply accepted edits on a LOCAL book as ONE `ai:mac` transaction
    /// (one undo step), re-located if the text moved, refused if the
    /// selection is gone.
    func applyAIEdits(_ edits: [TextEdit], expected: String, near range: NSRange, editor: VimController?) -> Bool {
        func place(in text: String) -> [TextEdit]? {
            guard let at = AISuggestion.locate(expected, in: text, near: range) else { return nil }
            return AISuggestion.rebase(edits, from: range.location, to: at)
        }
        if let editor, editor.isEditable {
            guard let e = place(in: editor.buffer.text) else { return false }
            editor.applyAIEdits(e)
            return true
        }
        if isEditing, let editor = activeEditor, editor.isEditable {
            guard let e = place(in: editor.buffer.text) else { return false }
            editor.applyAIEdits(e)
            return true
        }
        if selectedEntry != nil {
            guard let e = place(in: self.editor.currentText) else { return false }
            self.editor.currentText = TextEdit.apply(e, to: self.editor.currentText)
            self.editor.save()
            return true
        }
        // Server notes never reach here: `commitAIEdits` sends them to the
        // executor (a socket edit would be recorded as the person's own).
        return false
    }

    // MARK: Conversation panel

    /// `gA` / `Space a a` (note), palette (book). `readOnly`: the run gets
    /// only the read tools (`Space a r`, a review never edits).
    func openAIPanel(note: Bool, prompt: String? = nil, readOnly: Bool = false) {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        if let c = inAppAI.conversation, !c.isRunning, note == (c.scope != .book), prompt == nil { return }
        let provider: any AIModelProvider
        switch inAppAI.makeProvider() {
        case .success(let p): provider = p
        case .failure(let e): showToast(e.messagePT, tone: .warning); return
        }
        Task { @MainActor [weak self] in
            guard let self, let book = self.openBook, let gate = await self.aiGate(provider) else { return }
            let ctx = gate.0
            let access: AIAccess = readOnly ? .read : gate.1
            let scope: AIConversation.Scope = note && self.isNoteOpen
                ? .note(path: self.openNotePath ?? "", title: self.openNoteTitle ?? "")
                : .book
            guard let executor = await self.aiExecutor(book, provider: provider.kind) else { return }
            let c = AIConversation(provider: provider, executor: executor, book: ctx, bookName: book.name, access: access, scope: scope)
            c.onAwaitingApproval = { [weak self] wait in self?.aiServerApprovalWaiting(wait, book: book) }
            c.onNotesChanged = { [weak self] notes in self?.aiNotesChanged(notes, book: book) }
            self.inAppAI.conversation?.cancel()
            self.inAppAI.conversation = c
            self.inAppAI.draft = ""
            if let prompt { c.send(prompt) }
        }
    }

    func closeAIPanel() {
        inAppAI.conversation?.cancel()
        inAppAI.approval.deny()
        inAppAI.conversation = nil
    }

    func sendAIDraft() {
        guard let c = inAppAI.conversation else { return }
        let t = inAppAI.draft
        inAppAI.draft = ""
        c.send(t)
    }

    /// The executor for the book: the Mac's own `lpk_` on a server book
    /// (origin `ai:mac` derived by the server), planners on a local one.
    func aiExecutor(_ book: Book, provider: AIProviderKind) async -> AIToolExecutor? {
        if book.kind == .local {
            guard let host = LocalBookAIHost(app: self) else { return nil }
            let approval = inAppAI.approval
            return LocalPlannerExecutor(host: host) { wait in await approval.ask(wait) }
        }
        guard let key = book.accountKey, let client = accounts.client(for: key), let vault = book.vaultID,
              let base = URL(string: key.serverURL) else {
            showToast("Entre na conta deste livro para usar a IA.", tone: .warning)
            return nil
        }
        do {
            let token = try await AIAgentCredentials.token(key, provider, in: inAppAI.secrets) { req in
                try await client.mintAgentToken(req)
            }
            let exec = ServerAgentExecutor(baseURL: base, vaultID: vault, token: token)
            let secrets = inAppAI.secrets
            exec.onUnauthorized = { AIAgentCredentials.forget(key, provider, in: secrets) }
            return exec
        } catch {
            showToast("Não foi possível autorizar a IA neste servidor (\((error as? LumiAPIError).map { "\($0)" } ?? "erro")).", tone: .warning)
            return nil
        }
    }

    /// A server confirmation for the panel's own write: put it in front of
    /// the person right away (the feed's `ai.confirm` may lag).
    func aiServerApprovalWaiting(_ wait: AIApprovalWait, book: Book) {
        guard let id = wait.confirmationID, let key = book.accountKey, let vault = book.vaultID else { return }
        aiConfirmations.ingest(AIConfirmationRequest(id: id, account: key, vaultID: vault, tokenName: "lumi no Mac", runtime: "mac",
                                                     ops: [], notes: [], reasons: wait.reasons, addsRemoteURLs: wait.addsRemoteURLs,
                                                     expiresAt: wait.expiresAt ?? Date().addingTimeInterval(AIConfirmationRequest.ttl)))
        aiAttention()
    }

    private func aiNotesChanged(_ notes: [String], book: Book) {
        guard book.kind == .local, let path = openNotePath, notes.contains(path), !isEditing, let root = session?.rootURL else { return }
        editor.reloadFromDisk(vaultRoot: root)
    }

    /// Undo every AI changeset of the conversation (server books).
    func undoAIConversation() {
        guard let c = inAppAI.conversation, let book = openBook, let key = book.accountKey,
              let client = accounts.client(for: key) else { return }
        let executor = OpsExecutorClient(client: client)
        let ids = c.changesets.reversed()
        Task { @MainActor [weak self] in
            var failed = 0
            for id in ids {
                do {
                    let r = try await executor.revert(changesetID: id)
                    if r.firstError != nil, !r.isPartial { failed += 1 }
                } catch { failed += 1 }
            }
            self?.showToast(failed == 0 ? "Alterações da IA desfeitas" : "Algumas alterações da IA não puderam ser desfeitas",
                            tone: failed == 0 ? .info : .warning)
        }
    }

    // MARK: Helpers

    /// "Título e tags sugeridos" for the open note.
    func aiSuggestTitleTags() {
        guard inAppAI.isOn, inAppAI.settings.helperTitleTags, isNoteOpen else { return }
        guard case .success(let provider) = inAppAI.makeProvider() else { return }
        let text = openNoteText
        Task { @MainActor [weak self] in
            guard let self, await self.aiGate(provider) != nil else { return }
            do {
                let r = try await AIHelpers.titleTags(text, provider: provider)
                let tags = r.tags.map { "#" + $0 }.joined(separator: " ")
                self.showToast("Sugestão: “\(r.title)” \(tags)", tone: .info, action: ShellToast.Action(title: "Copiar") { [weak self] in
                    self?.aiCopy("title: \(r.title)\ntags: [\(r.tags.joined(separator: ", "))]")
                })
            } catch {
                self.showToast(aiProviderError(error).messagePT, tone: .warning)
            }
        }
    }

    /// `Space a s`: the conversation panel on the note, asked for a summary.
    func aiSummarizeNote() {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        guard isNoteOpen else { showToast("Abra uma nota para resumir.", tone: .info); return }
        openAIPanel(note: true, prompt: "Resuma esta nota em poucos tópicos, citando as linhas.")
    }

    /// "Resumo do sprint" of the open note (a sprint board or note).
    func aiSprintSummary() {
        guard inAppAI.isOn, inAppAI.settings.helperSprintSummary, isNoteOpen else { return }
        guard case .success(let provider) = inAppAI.makeProvider() else { return }
        let text = openNoteText
        Task { @MainActor [weak self] in
            guard let self, await self.aiGate(provider) != nil else { return }
            do {
                let s = try await AIHelpers.sprintSummary(text, provider: provider)
                self.showToast(s, tone: .info, action: ShellToast.Action(title: "Copiar") { [weak self] in self?.aiCopy(s) })
            } catch {
                self.showToast(aiProviderError(error).messagePT, tone: .warning)
            }
        }
    }

    /// "Gerar cartões a partir de um texto": the editor selection becomes
    /// task lines right after it (a board picks them up as cards), as one
    /// accepted proposal.
    func aiCardsFromSelection() {
        guard inAppAI.isOn, inAppAI.settings.helperCardsFromText, let editor = paneEditor(focusedLeaf) ?? activeEditor else { return }
        var r = editor.selectionUTF16Range
        if r.length == 0 { r = Self.paragraphRange(editor.buffer.text as NSString, at: editor.cursorUTF16Offset) }
        guard r.length > 0 else { showToast("Selecione o texto que vira cartões.", tone: .info); return }
        let text = (editor.buffer.text as NSString).substring(with: r)
        guard case .success(let provider) = inAppAI.makeProvider() else { return }
        Task { @MainActor [weak self] in
            guard let self, let gate = await self.aiGate(provider) else { return }
            guard gate.1 == .write else { self.showToast("A política de IA deste livro não permite alterar notas.", tone: .warning); return }
            do {
                let cards = try await AIHelpers.cardsFromText(text, provider: provider)
                let insert = (text.hasSuffix("\n") ? "" : "\n") + cards.map { "- [ ] " + $0 }.joined(separator: "\n") + "\n"
                guard let book = self.openBook else { return }
                switch await self.commitAIEdits([TextEdit(location: NSMaxRange(r), length: 0, replacement: insert)], expected: text,
                                                near: r, editor: editor, book: book) {
                case .applied: break
                case .stale: self.showToast("A nota mudou; nada foi aplicado.", tone: .warning)
                case let .failed(message): if let message { self.showToast(message, tone: .warning) }
                }
            } catch {
                self.showToast(aiProviderError(error).messagePT, tone: .warning)
            }
        }
    }

    // MARK: Keys while a menu / proposal is open

    /// Keys for the `ga` menu and the proposal (SPEC-KEYMAP AI proposal).
    /// True = consumed.
    func handleInAppAIKey(_ k: KeyStroke) -> Bool {
        if inAppAI.consentAsk != nil {
            if k.special == .escape { answerAIConsent(.never); return true }
            return k.special == .enter || k.chars == " "
        }
        if inAppAI.menuTarget != nil {
            if k.special == .escape {
                releaseAISelection(inAppAI.menuTarget?.editor)
                inAppAI.menuTarget = nil
                return true
            }
            if let c = k.chars?.first, let a = AISelectionAction.from(key: c) { startAISuggestion(a); return true }
            return true
        }
        guard let s = inAppAI.suggestion else { return false }
        if k.special == .escape { dismissAISuggestion(); return true }
        if k.special == .enter { acceptAISuggestion(); return true }
        switch k.chars {
        case "a": acceptAISuggestion()
        case "s": acceptAISuggestion(oneHunk: true)
        case "X": s.rejectFocused()
        case "r": s.start()
        case "e": inAppAI.editingInstruction = true
        case "]": inAppAI.bracket = "]"
        case "[": inAppAI.bracket = "["
        case "h":
            if inAppAI.bracket == "]" { s.nextHunk() } else if inAppAI.bracket == "[" { s.prevHunk() }
            inAppAI.bracket = nil
        default: inAppAI.bracket = nil
        }
        return true
    }
}


// MARK: - Local books

/// A local (folder) book for the in-process executor: files under the
/// book root, the open note through its editor so an AI edit is one undo
/// step there too.
@MainActor
final class LocalBookAIHost: AILocalBookHost {
    weak var app: AppState?
    let root: URL

    init?(app: AppState) {
        guard let root = app.session?.rootURL else { return nil }
        self.app = app
        self.root = root.standardizedFileURL
    }

    /// Book-relative path → URL, refusing anything outside the root.
    func url(_ rel: String) -> URL? {
        let clean = NoteTree.normalizePath(rel)
        guard !clean.isEmpty, !clean.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let u = root.appendingPathComponent(clean).standardizedFileURL
        return u.path.hasPrefix(root.path + "/") ? u : nil
    }

    func resolve(_ ref: String) -> String? {
        let r = NoteTree.normalizePath(ref)
        for cand in [r, r + ".md"] {
            if let u = url(cand), FileManager.default.fileExists(atPath: u.path) { return cand }
        }
        // By file name anywhere in the book.
        let name = (r as NSString).lastPathComponent.lowercased()
        return notePaths().first { ($0 as NSString).lastPathComponent.lowercased() == name
            || (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() == name }
    }

    private func isOpen(_ path: String) -> Bool {
        guard let app, app.selectedEntry != nil, let open = app.openNotePath else { return false }
        return NoteTree.normalizePath(open) == NoteTree.normalizePath(path)
    }

    func readNote(_ ref: String) -> (path: String, text: String)? {
        guard let path = resolve(ref), let u = url(path) else { return nil }
        if isOpen(path), let app {
            // The live buffer, with the file's header in front.
            let header = app.editor.rawHeader ?? ""
            let body = app.isEditing ? (app.activeEditor?.buffer.text ?? app.editor.currentText) : app.editor.currentText
            return (path, header + body)
        }
        guard let t = try? String(contentsOf: u, encoding: .utf8) else { return nil }
        return (path, t)
    }

    func applyEdits(path: String, _ edits: [TextEdit]) throws {
        guard let u = url(path) else { throw CocoaError(.fileNoSuchFile) }
        if isOpen(path), let app {
            let header = (app.editor.rawHeader ?? "") as NSString
            if edits.allSatisfy({ $0.location >= header.length }) {
                let body = edits.map { TextEdit(location: $0.location - header.length, length: $0.length, replacement: $0.replacement) }
                if app.isEditing, let e = app.activeEditor, e.isEditable {
                    e.applyAIEdits(body)
                } else {
                    app.editor.currentText = TextEdit.apply(body, to: app.editor.currentText)
                    app.editor.save()
                }
                return
            }
            // A frontmatter change: save what is open, write, reload.
            app.editor.save()
        }
        let text = try String(contentsOf: u, encoding: .utf8)
        try TextEdit.apply(edits, to: text).write(to: u, atomically: true, encoding: .utf8)
        if isOpen(path), let app, let root = app.session?.rootURL { app.editor.reloadFromDisk(vaultRoot: root) }
    }

    func createNote(path: String, text: String) throws -> String {
        guard let u = url(path) else { throw CocoaError(.fileWriteInvalidFileName) }
        guard !FileManager.default.fileExists(atPath: u.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
        app?.refreshBook()
        return path
    }

    func notePaths() -> [String] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        for case let u as URL in e {
            let ext = u.pathExtension.lowercased()
            guard ext == "md" || ext == "canvas" else { continue }
            out.append(String(u.standardizedFileURL.path.dropFirst(root.path.count + 1)))
            if out.count >= 5_000 { break }
        }
        return out.sorted()
    }

    func search(_ query: String, limit: Int) -> [(path: String, title: String, snippet: String)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [(String, String, String)] = []
        for p in notePaths() where p.hasSuffix(".md") {
            guard let u = url(p), let t = try? String(contentsOf: u, encoding: .utf8) else { continue }
            let title = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            if let r = t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
                let lo = t.index(r.lowerBound, offsetBy: -60, limitedBy: t.startIndex) ?? t.startIndex
                let hi = t.index(r.upperBound, offsetBy: 80, limitedBy: t.endIndex) ?? t.endIndex
                out.append((p, title, String(t[lo..<hi]).replacingOccurrences(of: "\n", with: " ")))
            } else if title.localizedCaseInsensitiveContains(q) {
                out.append((p, title, ""))
            }
            if out.count >= limit { break }
        }
        return out
    }
}

extension AppState {
    func aiCopy(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        showToast("copiado", tone: .info)
    }
}
