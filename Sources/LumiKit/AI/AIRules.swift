import Foundation

/// Pure rules of the AI control surface (SPEC-AI §4.1, §6.5, §7), kept
/// out of the views so they are tested.
public enum AIRules {
    /// The `claude mcp add` line shown after minting (SPEC-AI §1, R1).
    public static let mcpCommand = "claude mcp add lumi -- lumi mcp"

    /// Who may change a book's AI policy: `vault.manage` (or a wildcard
    /// that covers it). Local books have no server policy.
    public static func canManagePolicy(capabilities: [String]?) -> Bool {
        guard let caps = capabilities else { return false }
        return caps.contains { $0 == "*" || $0 == "vault.*" || $0 == "vault.manage" }
    }

    /// The member-visible notice (SPEC-AI §4.1): shown in a **shared** book
    /// whose effective policy is not `off`; nil otherwise.
    public static func bannerText(_ p: AIPolicyView?) -> String? {
        guard let p, p.shared, p.effective != .off else { return nil }
        let who = (p.setByUsername?.isEmpty == false) ? p.setByUsername! : "um administrador"
        let what = p.effective == .read ? "leitura" : "leitura e escrita"
        return "A IA está ativada neste livro por \(who) (\(what))."
    }

    /// What the policy picker says the default resolves to.
    public static func defaultLabel(shared: Bool) -> String {
        shared ? "Padrão (livro compartilhado: desligada)" : "Padrão (livro pessoal: leitura e escrita)"
    }

    /// "Desfazer alteração da IA" is offered to the token owner only, for
    /// an agent changeset that is not itself a revert.
    public static func offersUndo(_ e: AIChangesetEvent, myUserID: String?) -> Bool {
        guard let me = myUserID?.lowercased(), !me.isEmpty, e.userID == me else { return false }
        return e.origin.hasPrefix("ai:") && !e.origin.hasSuffix(":revert") && e.reverts == nil && !e.changesetID.isEmpty
    }

    /// "Alteração da IA em <nota>" (plus "e mais N" for several notes).
    public static func changesetToast(_ e: AIChangesetEvent, title: (String) -> String?) -> String {
        guard let first = e.notes.first else { return "Alteração da IA neste livro" }
        let name = title(first) ?? first
        return e.notes.count == 1 ? "Alteração da IA em \(name)" : "Alteração da IA em \(name) e mais \(e.notes.count - 1)"
    }
}

/// The "Novo token" form (SPEC-AI §2.1). Validated here, sent as
/// `MintAgentTokenRequest`.
public struct AgentTokenDraft: Sendable, Equatable {
    public static let validityOptions = [30, 90, 180, 365]

    public var name: String = "Claude Code no Mac"
    public var allBooks = true
    public var books: Set<String> = []
    public var scope: AgentScope = .write
    public var expiresInDays = 90

    public init() {}

    /// pt-BR reason the form cannot be sent yet; nil when it can.
    public var problem: String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "Dê um nome ao token." }
        if n.count > 64 { return "O nome tem no máximo 64 caracteres." }
        if !allBooks && books.isEmpty { return "Escolha ao menos um livro." }
        if !(1...365).contains(expiresInDays) { return "A validade vai de 1 a 365 dias." }
        return nil
    }

    public var request: MintAgentTokenRequest? {
        guard problem == nil else { return nil }
        return MintAgentTokenRequest(name: name.trimmingCharacters(in: .whitespacesAndNewlines), runtime: "mcp",
                                     provider: "anthropic", books: allBooks ? .all : .some(books.sorted()),
                                     scope: scope.wire, expiresInDays: expiresInDays)
    }
}
