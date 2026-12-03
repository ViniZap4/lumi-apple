import Foundation

/// What the Mac knows about a book when the in-app AI is asked to act on
/// it (SPEC-AI §4).
public struct AIBookContext: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case local, bound }

    public var id: String
    public var kind: Kind
    /// Server books: vault id (lower-case uuid).
    public var vaultID: String?
    /// `GET /api/vaults/:vault/ai-policy`; nil when not fetched (bound
    /// books then fail closed).
    public var policy: AIPolicyView?
    /// Sealed (E2E) book: on-device providers only (§4.3).
    public var sealed: Bool
    /// The device-only per-book override for a cloud provider on a sealed
    /// book (confirmed twice).
    public var sealedCloudOverride: Set<AIProviderKind>

    public init(id: String, kind: Kind, vaultID: String? = nil, policy: AIPolicyView? = nil, sealed: Bool = false,
                sealedCloudOverride: Set<AIProviderKind> = []) {
        self.id = id
        self.kind = kind
        self.vaultID = vaultID?.lowercased()
        self.policy = policy
        self.sealed = sealed
        self.sealedCloudOverride = sealedCloudOverride
    }

    /// Shared books taint every run that reads them (§6.2).
    public var shared: Bool { policy?.shared ?? false }
}

/// How far the AI may go in a book.
public enum AIAccess: Sendable, Equatable, Comparable {
    case read, write
}

public enum AIGateResult: Sendable, Equatable {
    case allowed(AIAccess)
    case denied(String)

    public var access: AIAccess? {
        if case let .allowed(a) = self { return a }
        return nil
    }
    public var reasonPT: String? {
        if case let .denied(r) = self { return r }
        return nil
    }
}

/// The consent the ledger (or the device, for local books) holds.
public enum AIConsentState: Sendable, Equatable {
    case allowed
    case denied
    /// Nothing recorded: ask ("Usar IA neste livro?").
    case required
}

/// Pure rules of the in-app AI (SPEC-AI §4, §5, §6): every path that
/// sends note text to a model or writes what a model produced goes
/// through `evaluate` and `consent` first. No exceptions for "on device".
public enum AIInAppGate {
    /// The book policy ceiling for `provider` (§4.1, §4.3).
    public static func evaluate(_ book: AIBookContext, provider: AIProviderKind) -> AIGateResult {
        if book.sealed, !provider.isOnDevice, !book.sealedCloudOverride.contains(provider) {
            return .denied("Livro selado: use a IA deste Mac (Apple ou Ollama).")
        }
        switch book.kind {
        case .local:
            // A folder on this device: personal by definition.
            return .allowed(.write)
        case .bound:
            guard let p = book.policy else {
                return .denied("Não foi possível ler a política de IA deste livro. Verifique a conexão.")
            }
            switch p.effective {
            case .off:
                return .denied(p.shared
                    ? "A IA está desligada neste livro compartilhado. Um administrador do livro pode ativá-la em Ajustes do livro → IA."
                    : "A IA está desligada neste livro (Ajustes do livro → IA).")
            case .read: return .allowed(.read)
            case .allowed: return .allowed(.write)
            }
        }
    }

    /// Whether `op` fits `access`: reads always, writes only with write.
    public static func permits(_ access: AIAccess, read: Bool) -> Bool {
        read || access == .write
    }

    /// Consent precedence (SPEC-AI §5): the book's row wins over the
    /// "all my books" row; `once` is valid one hour.
    public static func consent(rows: [AIConsent], provider: AIProviderKind, vaultID: String?, now: Date = Date()) -> AIConsentState {
        let mine = rows.filter { $0.provider == provider.wire }
        let vault = vaultID?.lowercased()
        let row = mine.first { $0.vaultID?.lowercased() == vault && vault != nil } ?? mine.first { $0.vaultID == nil }
        guard let row else { return .required }
        switch AIConsentScope(rawValue: row.scope) {
        case .never: return .denied
        case .always: return .allowed
        case .once:
            if let exp = row.expiresAt { return exp > now ? .allowed : .required }
            return .required
        case nil:
            // An unknown future scope fails closed.
            return .required
        }
    }

    /// Whether a write in this run needs a person first (§6.3):
    /// destructive ops always; any write once the run is tainted.
    public static func needsConfirmation(destructive: Bool, read: Bool, tainted: Bool) -> Bool {
        !read && (destructive || tainted)
    }

    /// The consent dialog copy (SPEC-AI §5), identical in every client.
    public static func consentTitle() -> String { "Usar IA neste livro?" }
    public static func consentBody(_ provider: AIProviderKind) -> String {
        "O conteúdo das notas que a IA ler vai para \(provider.consentName). Você pode mudar isso a qualquer momento em Ajustes → IA."
    }
}

extension AIConsent {
    /// A ledger row built on the device (local books, tests).
    public init(id: UUID = UUID(), provider: String, vaultID: String?, scope: AIConsentScope, expiresAt: Date? = nil) {
        self.id = id
        self.provider = provider
        self.vaultID = vaultID?.lowercased()
        self.scope = scope.rawValue
        self.createdAt = nil
        self.updatedAt = nil
        self.expiresAt = expiresAt
    }
}
