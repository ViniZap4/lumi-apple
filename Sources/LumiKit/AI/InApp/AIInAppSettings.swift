import Foundation

/// Preferences → IA (the Mac's own AI). Off until the person turns it on:
/// with `enabled == false` no AI entry, key or panel appears anywhere
/// (SPEC-AI §11 spirit, SPEC-KEYMAP §3.1: no upsell, no disabled items).
/// Stored in `~/.config/lumi/ai-mac.json` (0600). Holds no secret: the
/// Anthropic key and the agent tokens live in the Keychain.
public struct AIInAppSettings: Codable, Sendable, Equatable {
    public var enabled = false
    /// The default is the free, on-device Apple model.
    public var provider: AIProviderKind = .apple
    public var ollamaURL = "http://127.0.0.1:11434"
    public var ollamaModel = "llama3.2"
    /// Optional helpers, one switch each, all off by default.
    public var helperTitleTags = false
    public var helperCardSummary = false
    public var helperCardsFromText = false
    public var helperSprintSummary = false
    /// Consent for local books (no server ledger): book id → provider →
    /// `always` / `never`. "Só desta vez" lives in memory only.
    public var localConsents: [String: [String: String]] = [:]
    /// Sealed books: the per-book cloud override (device only, §4.3).
    public var sealedOverrides: [String: [String]] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, provider, ollamaURL = "ollama_url", ollamaModel = "ollama_model"
        case helperTitleTags = "helper_title_tags", helperCardSummary = "helper_card_summary"
        case helperCardsFromText = "helper_cards_from_text", helperSprintSummary = "helper_sprint_summary"
        case localConsents = "local_consents", sealedOverrides = "sealed_overrides"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        provider = (try? c.decodeIfPresent(AIProviderKind.self, forKey: .provider)) ?? .apple
        ollamaURL = try c.decodeIfPresent(String.self, forKey: .ollamaURL) ?? "http://127.0.0.1:11434"
        ollamaModel = try c.decodeIfPresent(String.self, forKey: .ollamaModel) ?? "llama3.2"
        helperTitleTags = try c.decodeIfPresent(Bool.self, forKey: .helperTitleTags) ?? false
        helperCardSummary = try c.decodeIfPresent(Bool.self, forKey: .helperCardSummary) ?? false
        helperCardsFromText = try c.decodeIfPresent(Bool.self, forKey: .helperCardsFromText) ?? false
        helperSprintSummary = try c.decodeIfPresent(Bool.self, forKey: .helperSprintSummary) ?? false
        localConsents = try c.decodeIfPresent([String: [String: String]].self, forKey: .localConsents) ?? [:]
        sealedOverrides = try c.decodeIfPresent([String: [String]].self, forKey: .sealedOverrides) ?? [:]
    }

    /// The consent rows of a local book, as the ledger would hold them.
    public func localConsentRows(bookID: String) -> [AIConsent] {
        (localConsents[bookID] ?? [:]).compactMap { p, s in
            AIConsentScope(rawValue: s).map { AIConsent(provider: p, vaultID: bookID, scope: $0) }
        }
    }

    public mutating func setLocalConsent(bookID: String, provider: AIProviderKind, scope: AIConsentScope?) {
        var m = localConsents[bookID] ?? [:]
        m[provider.wire] = scope?.rawValue
        localConsents[bookID] = m.isEmpty ? nil : m
    }

    public func sealedOverride(bookID: String) -> Set<AIProviderKind> {
        Set((sealedOverrides[bookID] ?? []).compactMap(AIProviderKind.init(rawValue:)))
    }

    // MARK: Ollama: localhost only

    /// The Ollama base URL, or nil when it is not a loopback address. No
    /// note text ever goes to another host through this provider.
    public static func ollamaBase(_ raw: String) -> URL? {
        guard let c = URLComponents(string: raw.trimmingCharacters(in: .whitespaces)),
              let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host?.lowercased(), c.user == nil, c.password == nil else { return nil }
        let loopback = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
            || (host.hasPrefix("127.") && host.split(separator: ".").count == 4 && host.split(separator: ".").allSatisfy { UInt8($0) != nil })
        guard loopback else { return nil }
        return c.url
    }

    // MARK: File

    public static var defaultURL: URL { ConfigPaths.directory.appendingPathComponent("ai-mac.json", isDirectory: false) }

    public static func load(from url: URL = defaultURL) -> AIInAppSettings {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(AIInAppSettings.self, from: data) else {
            return AIInAppSettings()
        }
        return s
    }

    public func save(to url: URL = defaultURL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Where secrets go: the Keychain in the app, a dictionary in tests.
public protocol AISecretStore: Sendable {
    func get(_ account: String) -> String?
    func set(_ value: String?, for account: String) throws
}

public struct KeychainAISecretStore: AISecretStore {
    public static let service = "com.vinizap.lumi.ai"
    public init() {}
    public func get(_ account: String) -> String? { try? Keychain.get(service: Self.service, account: account) }
    public func set(_ value: String?, for account: String) throws {
        if let value, !value.isEmpty {
            try Keychain.set(value, service: Self.service, account: account)
        } else {
            try Keychain.delete(service: Self.service, account: account)
        }
    }
}

public final class MemoryAISecretStore: AISecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init(_ v: [String: String] = [:]) { values = v }
    public func get(_ account: String) -> String? { lock.lock(); defer { lock.unlock() }; return values[account] }
    public func set(_ value: String?, for account: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[account] = value
    }
}

/// The Anthropic API key (BYO). Only in the secret store; never logged,
/// never written to a file, never shown back (only its last 4 chars).
public enum AIAnthropicKey {
    static let account = "anthropic-api-key"

    public static func read(_ store: AISecretStore) -> String? { store.get(account) }

    /// Store a pasted key after a shape check. Returns a pt-BR problem.
    @discardableResult
    public static func save(_ raw: String, in store: AISecretStore) -> String? {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.hasPrefix("sk-ant-"), k.count >= 20, !k.contains(where: \.isWhitespace) else {
            return "Isso não parece uma chave da Anthropic (começa com sk-ant-)."
        }
        do { try store.set(k, for: account) } catch { return "Não foi possível gravar no Porta-chaves." }
        return nil
    }

    public static func clear(_ store: AISecretStore) { try? store.set(nil, for: account) }

    /// "sk-ant-…abcd" for the settings row.
    public static func masked(_ key: String?) -> String? {
        guard let key, key.count > 8 else { return nil }
        return "sk-ant-…" + key.suffix(4)
    }
}

/// The Mac's own `lpk_` per (account, provider): runtime `mac`, so the
/// server derives origin `ai:mac` and the consent ledger keys on the
/// provider (SPEC-AI §2.1, §7). Minted with the person's session on first
/// use, kept in the Keychain, re-minted when revoked or expired.
public enum AIAgentCredentials {
    static func account(_ key: AccountKey, _ provider: AIProviderKind) -> String {
        "lpk|\(AgentTokensFile.serverKey(key.serverURL))|\(key.username.lowercased())|\(provider.wire)"
    }

    public static func stored(_ key: AccountKey, _ provider: AIProviderKind, in store: AISecretStore) -> String? {
        store.get(account(key, provider)).flatMap { $0.hasPrefix("lpk_") ? $0 : nil }
    }

    public static func forget(_ key: AccountKey, _ provider: AIProviderKind, in store: AISecretStore) {
        try? store.set(nil, for: account(key, provider))
    }

    /// The mint body: every book (the book gate and the server policy still
    /// apply per request), scope up to destructive (deletes always wait
    /// for a person), 90 days.
    public static func mintRequest(_ provider: AIProviderKind) -> MintAgentTokenRequest {
        MintAgentTokenRequest(name: "lumi no Mac (\(provider == .apple ? "Apple" : provider == .ollama ? "Ollama" : "Anthropic"))",
                              runtime: "mac", provider: provider.wire, books: .all,
                              scope: AgentScope.destructive.wire, expiresInDays: 90)
    }

    /// The stored token, or a fresh one minted with `mint` (the session).
    public static func token(_ key: AccountKey, _ provider: AIProviderKind, in store: AISecretStore,
                             mint: @Sendable (MintAgentTokenRequest) async throws -> MintedAgentToken) async throws -> String {
        if let t = stored(key, provider, in: store) { return t }
        let minted = try await mint(mintRequest(provider))
        try store.set(minted.token, for: account(key, provider))
        return minted.token
    }
}
