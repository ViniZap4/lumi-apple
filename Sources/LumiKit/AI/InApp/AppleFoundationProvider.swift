import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence on this Mac (SPEC-AI §1 R2, owner 2026-12-03: "a IA
/// de forma gratuita do próprio Mac"): the `FoundationModels` framework,
/// on device, free and offline. The default provider.
///
/// - No entitlement: `LanguageModelSession` works in an ad-hoc signed,
///   non-sandboxed app; availability is a runtime question only
///   (`SystemLanguageModel.default.availability`).
/// - Small window (~4 096 tokens): callers chunk (`AIText`), tool results
///   are clipped, the tool list is the compact one, history is trimmed.
/// - Tools run natively: the framework calls `AIRequest.invoke`, which is
///   the same gated path as every other provider.
/// - Where the framework is missing (older SDK, Intel, visionOS 2) the
///   type still exists and reports itself unavailable; the picker then
///   hides Apple.
public struct AppleFoundationProvider: AIModelProvider {
    public let kind: AIProviderKind = .apple
    public let handlesToolsNatively = true

    public init() {}

    /// Compiled with the framework at all.
    public static var isCompiled: Bool {
        #if canImport(FoundationModels)
        return true
        #else
        return false
        #endif
    }

    public var contextTokens: Int {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) { return SystemLanguageModel.default.contextSize }
        #endif
        return 4_096
    }

    public func availability() async -> AIAvailability { Self.currentAvailability() }

    public static func currentAvailability() -> AIAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(let why): return .unavailable(reason(why))
            }
        }
        return .unavailable("A IA da Apple precisa do macOS 26 ou mais recente.")
        #else
        return .unavailable("Esta versão do lumi foi compilada sem a IA da Apple.")
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    static func reason(_ r: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch r {
        case .deviceNotEligible:
            return "Este Mac não é compatível com a Apple Intelligence (precisa de um chip Apple)."
        case .appleIntelligenceNotEnabled:
            return "Ative a Apple Intelligence em Ajustes do Sistema → Apple Intelligence e Siri."
        case .modelNotReady:
            return "O modelo da Apple ainda está sendo baixado. Tente de novo em alguns minutos."
        @unknown default:
            return "A IA da Apple não está disponível agora."
        }
    }
    #endif

    /// One prompt from the conversation: the last user turn, preceded by a
    /// trimmed history (the window is small; the oldest turns go first).
    static func prompt(_ messages: [AIMessage], budget: Int) -> String {
        guard let last = messages.last(where: { $0.role == .user })?.text else { return "" }
        let history = messages.dropLast().filter { !$0.text.isEmpty }
        guard !history.isEmpty else { return last }
        var lines: [String] = []
        var used = AIText.estimateTokens(last)
        for m in history.reversed() {
            let line = (m.role == .user ? "Pessoa: " : "Assistente: ") + m.text
            let t = AIText.estimateTokens(line)
            if used + t > budget { break }
            used += t
            lines.insert(line, at: 0)
        }
        guard !lines.isEmpty else { return last }
        return "Conversa até aqui:\n" + lines.joined(separator: "\n") + "\n\nPedido atual:\n" + last
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, Error> {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            return Self.fmStream(request, context: contextTokens)
        }
        #endif
        return AsyncThrowingStream { $0.finish(throwing: AIProviderError.unavailable(Self.currentAvailability().reasonPT ?? "")) }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    static func fmStream(_ request: AIRequest, context: Int) -> AsyncThrowingStream<AIEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                guard case .available = SystemLanguageModel.default.availability else {
                    cont.finish(throwing: AIProviderError.unavailable(currentAvailability().reasonPT ?? ""))
                    return
                }
                var tools: [any Tool] = []
                if let invoke = request.invoke {
                    for spec in request.tools {
                        if let t = FMToolBridge(spec: spec, invoke: invoke) { tools.append(t) }
                    }
                }
                let session = LanguageModelSession(model: .default, tools: tools, instructions: request.system)
                let answer = min(request.maxOutputTokens, max(256, context / 3))
                let prompt = Self.prompt(request.messages, budget: max(256, context - answer - AIText.estimateTokens(request.system) - 400))
                let options = GenerationOptions(maximumResponseTokens: answer)
                do {
                    var sent = ""
                    for try await snap in session.streamResponse(to: prompt, options: options) {
                        try Task.checkCancellation()
                        let s = snap.content
                        if s.hasPrefix(sent) {
                            let delta = String(s.dropFirst(sent.count))
                            if !delta.isEmpty { cont.yield(.text(delta)) }
                        } else {
                            // The framework revised earlier text: send the rest.
                            cont.yield(.text(String(s.dropFirst(commonPrefix(sent, s)))))
                        }
                        sent = s
                    }
                    cont.yield(.end(.endTurn))
                    cont.finish()
                } catch {
                    cont.finish(throwing: Self.map(error))
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    static func commonPrefix(_ a: String, _ b: String) -> Int {
        var n = 0
        for (x, y) in zip(a, b) { if x != y { break }; n += 1 }
        return n
    }

    /// Framework errors → calm pt-BR (guardrails, refusals, window).
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    static func map(_ error: Error) -> AIProviderError {
        if error is CancellationError { return .cancelled }
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
            if let e = error as? LanguageModelError {
                switch e {
                case .contextSizeExceeded: return .contextTooLarge
                case .guardrailViolation: return .guardrail
                case .refusal: return .refusal
                case .rateLimited: return .rateLimited
                case .unsupportedLanguageOrLocale: return .unsupportedLanguage
                default: return .server(0, "")
                }
            }
            if let e = error as? LanguageModelSession.Error, e == .concurrentRequests { return .busy }
        }
        if let e = error as? LanguageModelSession.GenerationError { return mapLegacy(e) }
        return aiProviderError(error)
    }

    @available(macOS, introduced: 26.0, deprecated: 27.0)
    @available(iOS, introduced: 26.0, deprecated: 27.0)
    @available(visionOS, introduced: 26.0, deprecated: 27.0)
    static func mapLegacy(_ e: LanguageModelSession.GenerationError) -> AIProviderError {
        switch e {
        case .exceededContextWindowSize: return .contextTooLarge
        case .guardrailViolation: return .guardrail
        case .refusal: return .refusal
        case .rateLimited: return .rateLimited
        case .concurrentRequests: return .busy
        case .unsupportedLanguageOrLocale: return .unsupportedLanguage
        case .assetsUnavailable: return .unavailable("O modelo da Apple ainda está sendo baixado. Tente de novo em alguns minutos.")
        default: return .invalidResponse
        }
    }
    #endif
}

#if canImport(FoundationModels)
/// A registry op as a Foundation Models tool. The framework decides when
/// to call it; the call goes through the conversation's gate (policy,
/// confirmation, the 20-call limit) like any other provider's.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
struct FMToolBridge: Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let name: String
    let description: String
    let parameters: GenerationSchema
    let invoke: AIToolInvoker

    init?(spec: AIToolSpec, invoke: @escaping AIToolInvoker) {
        guard let schema = try? JV.parse(spec.inputSchema),
              let params = try? GenerationSchema(root: Self.dynamic(schema, name: spec.name), dependencies: []) else { return nil }
        self.name = spec.name
        // Short descriptions: they count against the window.
        self.description = String(spec.description.prefix(160))
        self.parameters = params
        self.invoke = invoke
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let o = await invoke(AIToolUse(id: ULID.make(), name: name, input: arguments.jsonString))
        if o.stop, o.content.hasPrefix("cancelled") { throw CancellationError() }
        return o.content
    }

    /// JSON Schema (the registry subset) → a dynamic schema. Shapes the
    /// on-device model cannot express (free-form maps) are left out; the
    /// planner validates whatever arrives.
    static func dynamic(_ s: JV, name: String) -> DynamicGenerationSchema {
        let desc = s["description"]?.s.str
        if let e = s["enum"]?.arr, !e.isEmpty, e.allSatisfy(\.isStr) {
            return DynamicGenerationSchema(name: name, description: desc, anyOf: e.map(\.s.str))
        }
        if let alt = (s["anyOf"] ?? s["oneOf"])?.arr.first {
            return dynamic(alt, name: name)
        }
        switch s["type"]?.s.str ?? (s["properties"] != nil ? "object" : "string") {
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        case "array":
            return DynamicGenerationSchema(arrayOf: dynamic(s["items"] ?? .obj(["type": .str("string")]), name: name + "_item"))
        case "object":
            let required = Set((s["required"]?.arr ?? []).map(\.s.str))
            var props: [DynamicGenerationSchema.Property] = []
            for (k, v) in s["properties"]?.obj ?? [] {
                // A map without fixed keys has no dynamic-schema form.
                if v["type"]?.s.str == "object", v["properties"] == nil { continue }
                props.append(DynamicGenerationSchema.Property(name: k.str, description: v["description"]?.s.str,
                                                              schema: dynamic(v, name: name + "_" + k.str),
                                                              isOptional: !required.contains(k.str)))
            }
            return DynamicGenerationSchema(name: name, description: desc, properties: props)
        default:
            return DynamicGenerationSchema(type: String.self)
        }
    }
}
#endif
