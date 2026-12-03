import Foundation

// The Mac's in-app AI (docs/SPEC-AI.md §1, runtime R2): one provider
// abstraction over Apple Foundation Models (on device, the default),
// Ollama on localhost and a BYO Anthropic key. Everything above this file
// (the `ga` suggestion, the conversation panel, the helpers) talks to an
// `AIModelProvider`, so the loop, the gates and the chunking are tested
// with a deterministic fake.

/// Who runs the model. The raw value is the wire `provider` of `lpk_`
/// tokens and of the consent ledger (SPEC-AI §2.1, §5).
public enum AIProviderKind: String, Sendable, CaseIterable, Codable, Identifiable {
    case apple, ollama, anthropic

    public var id: String { rawValue }
    public var wire: String { rawValue }

    /// Note text never leaves the device (SPEC-AI §4.3: the only kinds
    /// allowed on sealed books without the per-book override).
    public var isOnDevice: Bool { self != .anthropic }

    /// Preferences → IA picker label.
    public var label: String {
        switch self {
        case .apple: return "Apple Intelligence (neste Mac)"
        case .ollama: return "Ollama (neste Mac)"
        case .anthropic: return "Chave própria (Anthropic)"
        }
    }

    /// `<provedor>` in the consent copy (SPEC-AI §5).
    public var consentName: String {
        switch self {
        case .apple: return "a Apple Intelligence, neste Mac"
        case .ollama: return "o Ollama, neste Mac"
        case .anthropic: return "a Anthropic (Claude), pela sua chave"
        }
    }

    /// The data-minimisation line shown under the picker.
    public var dataNote: String {
        switch self {
        case .apple:
            return "Roda no próprio Mac, sem custo e sem internet. Nenhum texto sai do aparelho."
        case .ollama:
            return "Roda no Ollama deste Mac (só localhost). Nenhum texto sai do aparelho."
        case .anthropic:
            return "Só o trecho que você escolher (ou o que a IA ler com a sua permissão) vai para a Anthropic. A chave fica no Porta-chaves e nunca é registrada."
        }
    }
}

/// Which model class a request needs (SPEC-AI §1: agentic runs vs titles,
/// tags, summaries and re-ranking).
public enum AITaskClass: Sendable, Equatable {
    case quick
    case agentic
}

/// Anthropic model ids for the BYO-key provider (SPEC-AI §1).
public enum AIAnthropicModels {
    public static let agentic = "claude-opus-5-5"
    public static let quick = "claude-haiku-5-5"

    public static func model(for task: AITaskClass) -> String {
        task == .agentic ? agentic : quick
    }
}

/// One block of a conversation turn.
public enum AIPart: Sendable, Equatable {
    case text(String)
    /// The model asked for a tool. `input` is a JSON object.
    case toolUse(id: String, name: String, input: String)
    case toolResult(id: String, content: String, isError: Bool)
    /// A provider-specific block replayed unchanged on the next request
    /// of the same run (Anthropic thinking blocks). Never shown.
    case opaque(provider: AIProviderKind, json: String)
}

public struct AIMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var parts: [AIPart]

    public init(role: Role, parts: [AIPart]) {
        self.role = role
        self.parts = parts
    }

    public static func user(_ text: String) -> AIMessage { AIMessage(role: .user, parts: [.text(text)]) }
    public static func assistant(_ text: String) -> AIMessage { AIMessage(role: .assistant, parts: [.text(text)]) }

    /// The plain text of the turn.
    public var text: String {
        parts.compactMap { if case let .text(t) = $0 { return t } else { return nil } }.joined()
    }
}

/// A tool the model may call. The list is built once from the ops
/// registry (`AIToolCatalog`) and is byte-stable (prompt caching).
public struct AIToolSpec: Sendable, Equatable {
    /// The MCP alias (`lumi_read_note`), what the model sees.
    public let name: String
    /// The registry op (`note.read`).
    public let op: String
    public let description: String
    /// JSON Schema, canonical (sorted keys).
    public let inputSchema: String
    public let read: Bool
    public let destructive: Bool
    /// `note` | `multi` | `vault`.
    public let scope: String

    public init(name: String, op: String, description: String, inputSchema: String, read: Bool, destructive: Bool, scope: String) {
        self.name = name
        self.op = op
        self.description = description
        self.inputSchema = inputSchema
        self.read = read
        self.destructive = destructive
        self.scope = scope
    }
}

/// A tool call as the model sent it.
public struct AIToolUse: Sendable, Equatable {
    public let id: String
    public let name: String
    /// JSON object text.
    public let input: String

    public init(id: String, name: String, input: String) {
        self.id = id
        self.name = name
        self.input = input
    }
}

/// What goes back to the model for one tool call.
public struct AIToolOutcome: Sendable, Equatable {
    public var content: String
    public var isError: Bool
    /// The run must end after this result (limit reached, cancelled).
    public var stop: Bool

    public init(content: String, isError: Bool = false, stop: Bool = false) {
        self.content = content
        self.isError = isError
        self.stop = stop
    }
}

/// Providers whose framework runs tools itself (Foundation Models) call
/// this; the others hand `.toolUse` events to the loop, which calls it.
public typealias AIToolInvoker = @Sendable (AIToolUse) async -> AIToolOutcome

public struct AIRequest: Sendable {
    public var system: String
    public var messages: [AIMessage]
    public var tools: [AIToolSpec]
    public var task: AITaskClass
    /// Answer cap. Providers clamp it to what they support.
    public var maxOutputTokens: Int
    /// Native-tool providers call this for every tool call.
    public var invoke: AIToolInvoker?

    public init(system: String, messages: [AIMessage], tools: [AIToolSpec] = [], task: AITaskClass = .quick,
                maxOutputTokens: Int = 2048, invoke: AIToolInvoker? = nil) {
        self.system = system
        self.messages = messages
        self.tools = tools
        self.task = task
        self.maxOutputTokens = maxOutputTokens
        self.invoke = invoke
    }
}

public enum AIStopReason: String, Sendable, Equatable {
    case endTurn, toolUse, maxTokens
}

/// A streamed piece of an answer.
public enum AIEvent: Sendable, Equatable {
    /// More answer text (a delta).
    case text(String)
    /// The model asks for a tool (non-native providers).
    case toolUse(AIToolUse)
    /// A block to replay unchanged on the next turn (see `AIPart.opaque`).
    case opaque(String)
    case end(AIStopReason)
}

/// Every failure a provider can surface, with calm pt-BR copy.
public enum AIProviderError: Error, Equatable, Sendable {
    case unavailable(String)
    case contextTooLarge
    case guardrail
    case refusal
    case unsupportedLanguage
    case rateLimited
    case busy
    case network(String)
    case badKey
    case notConfigured(String)
    case server(Int, String)
    case invalidResponse
    case cancelled

    public var messagePT: String {
        switch self {
        case .unavailable(let why): return why
        case .contextTooLarge: return "O texto é grande demais para o modelo. Selecione um trecho menor."
        case .guardrail: return "O modelo preferiu não responder a este pedido. Tente reformular ou escolher outro trecho."
        case .refusal: return "O modelo recusou este pedido. Tente reformular."
        case .unsupportedLanguage: return "O modelo da Apple ainda não entende este idioma. Tente em português ou inglês."
        case .rateLimited: return "Muitos pedidos seguidos. Espere um pouco e tente de novo."
        case .busy: return "O modelo ainda está respondendo ao pedido anterior."
        case .network(let m): return m.isEmpty ? "Sem conexão com o modelo." : "Sem conexão com o modelo: \(m)"
        case .badKey: return "A chave da Anthropic foi recusada. Confira em Ajustes → IA."
        case .notConfigured(let m): return m
        case .server(let status, let m): return m.isEmpty ? "O modelo respondeu com erro (\(status))." : "O modelo respondeu com erro (\(status)): \(m)"
        case .invalidResponse: return "Resposta do modelo ilegível. Tente de novo."
        case .cancelled: return "Cancelado."
        }
    }
}

/// Where a provider stands right now (Preferences → IA status line).
public enum AIAvailability: Sendable, Equatable {
    case available
    case unavailable(String)

    public var isAvailable: Bool { self == .available }
    public var reasonPT: String? {
        if case let .unavailable(r) = self { return r }
        return nil
    }
}

/// A model backend. `stream` must finish (or throw `AIProviderError`)
/// and must stop promptly when the consuming task is cancelled.
public protocol AIModelProvider: Sendable {
    var kind: AIProviderKind { get }
    /// Input tokens the provider can take in one request (instructions,
    /// tools and prompt together). Foundation Models: ~4 096.
    var contextTokens: Int { get }
    /// True when the framework runs tool calls itself through
    /// `AIRequest.invoke` (Foundation Models).
    var handlesToolsNatively: Bool { get }
    func availability() async -> AIAvailability
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, Error>
}

public extension AIModelProvider {
    /// Collect a whole answer (helpers that need the final text).
    func complete(_ request: AIRequest) async throws -> String {
        var out = ""
        for try await e in stream(request) {
            if case let .text(t) = e { out += t }
        }
        return out
    }
}

/// Normalise a thrown error into `AIProviderError`.
public func aiProviderError(_ error: Error) -> AIProviderError {
    if let e = error as? AIProviderError { return e }
    if error is CancellationError { return .cancelled }
    if let u = error as? URLError {
        if u.code == .cancelled { return .cancelled }
        return .network(u.localizedDescription)
    }
    return .network(error.localizedDescription)
}
