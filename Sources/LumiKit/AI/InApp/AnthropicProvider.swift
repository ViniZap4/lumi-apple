import Foundation

/// The streaming HTTP seam shared by the network providers.
public protocol AILineTransport: Sendable {
    /// Send and stream the body line by line. A non-2xx status comes back
    /// with the whole body in `errorBody` and no lines.
    func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>, errorBody: Data)
}

public struct URLSessionLineTransport: AILineTransport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>, errorBody: Data) {
        let (bytes, resp) = try await session.bytes(for: request)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if !(200..<300).contains(status) {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 64_000 { break } }
            return (status, AsyncThrowingStream { $0.finish() }, data)
        }
        let stream = AsyncThrowingStream<String, Error> { cont in
            let t = Task {
                do {
                    for try await line in bytes.lines { cont.yield(line) }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in t.cancel() }
        }
        return (status, stream, Data())
    }
}

/// BYO Anthropic key (SPEC-AI §1 R2): `claude-opus-5-5` (adaptive
/// thinking, effort medium) for agentic runs, `claude-haiku-5-5` for
/// quick tasks. Raw HTTP (there is no official Swift SDK): the Messages
/// API, streamed, with the byte-stable tool list cached and server-side
/// refusal fallbacks on Opus. The key is read from the Keychain per
/// request and is never logged or put in an error.
public struct AnthropicProvider: AIModelProvider {
    public let kind: AIProviderKind = .anthropic
    public let contextTokens = 200_000
    public let handlesToolsNatively = false
    let keyProvider: @Sendable () -> String?
    let transport: AILineTransport
    let endpoint: URL

    public init(key: @escaping @Sendable () -> String?, transport: AILineTransport = URLSessionLineTransport(),
                endpoint: URL = URL(string: "https://api.anthropic.com/v1/messages")!) {
        self.keyProvider = key
        self.transport = transport
        self.endpoint = endpoint
    }

    public func availability() async -> AIAvailability {
        keyProvider()?.isEmpty == false ? .available : .unavailable("Cole a sua chave da Anthropic abaixo para usar este provedor.")
    }

    /// The request body (pure; tested for byte stability).
    public static func body(_ r: AIRequest) -> Data {
        let model = AIAnthropicModels.model(for: r.task)
        let o = JV.emptyObj()
        o.set("model", .str(model))
        o.set("max_tokens", .int(max(1024, r.maxOutputTokens)))
        o.set("stream", .bool(true))
        if r.task == .agentic {
            o.set("thinking", .obj(["type": .str("adaptive")]))
            o.set("output_config", .obj(["effort": .str("medium")]))
            // Server-side refusal fallback (Opus; Haiku has none).
            o.set("fallbacks", .str("default"))
        } else {
            o.set("output_config", .obj(["effort": .str("low")]))
        }
        if !r.tools.isEmpty {
            var tools: [JV] = []
            for (i, t) in r.tools.enumerated() {
                let tj = JV.emptyObj()
                tj.set("name", .str(t.name))
                tj.set("description", .str(t.description))
                tj.set("input_schema", (try? JV.parse(t.inputSchema)) ?? .emptyObj())
                tj.set("eager_input_streaming", .bool(true))
                if i == r.tools.count - 1 { tj.set("cache_control", .obj(["type": .str("ephemeral")])) }
                tools.append(tj)
            }
            o.set("tools", .arr(tools))
        }
        o.set("system", .arr([.obj(["type": .str("text"), "text": .str(r.system), "cache_control": .obj(["type": .str("ephemeral")])])]))
        o.set("messages", .arr(r.messages.map(message)))
        return Data(JSONText.stringify(o, indent: "").str.utf8)
    }

    static func message(_ m: AIMessage) -> JV {
        let o = JV.emptyObj()
        o.set("role", .str(m.role.rawValue))
        // The assistant's own content array, replayed unchanged (thinking
        // blocks keep their signatures; preserved thinking).
        for p in m.parts {
            if case let .opaque(.anthropic, json) = p, let arr = try? JV.parse(json), arr.isArr {
                o.set("content", arr)
                return o
            }
        }
        var content: [JV] = []
        for p in m.parts {
            switch p {
            case .text(let t) where !t.isEmpty:
                content.append(.obj(["type": .str("text"), "text": .str(t)]))
            case let .toolUse(id, name, input):
                content.append(.obj(["type": .str("tool_use"), "id": .str(id), "name": .str(name),
                                     "input": (try? JV.parse(input)) ?? .emptyObj()]))
            case let .toolResult(id, c, isError):
                let r = JV.obj(["type": .str("tool_result"), "tool_use_id": .str(id), "content": .str(c)])
                if isError { r.set("is_error", .bool(true)) }
                content.append(r)
            default: break
            }
        }
        o.set("content", .arr(content))
        return o
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, Error> {
        let transport = self.transport
        let endpoint = self.endpoint
        let key = keyProvider()
        return AsyncThrowingStream { cont in
            let task = Task {
                guard let key, !key.isEmpty else {
                    cont.finish(throwing: AIProviderError.notConfigured("Cole a sua chave da Anthropic em Ajustes → IA."))
                    return
                }
                var req = URLRequest(url: endpoint)
                req.httpMethod = "POST"
                req.timeoutInterval = 600
                req.setValue("application/json", forHTTPHeaderField: "content-type")
                req.setValue(key, forHTTPHeaderField: "x-api-key")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                if request.task == .agentic { req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
                req.httpBody = Self.body(request)
                do {
                    let (status, lines, errorBody) = try await transport.lines(req)
                    guard (200..<300).contains(status) else { throw Self.httpError(status, errorBody) }
                    var parser = AnthropicSSEParser()
                    for try await line in lines {
                        try Task.checkCancellation()
                        for e in try parser.feed(line) { cont.yield(e) }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: aiProviderError(error))
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    static func httpError(_ status: Int, _ body: Data) -> AIProviderError {
        let msg = (try? JV.parse(data: body))?["error"]?["message"]?.s.str ?? ""
        switch status {
        case 401, 403: return .badKey
        case 429: return .rateLimited
        case 413: return .contextTooLarge
        default: return .server(status, String(msg.prefix(200)))
        }
    }
}

/// Server-sent events of the Messages API → `AIEvent`s. Pure and tested.
public struct AnthropicSSEParser {
    struct Block {
        var json: JV
        var text = ""
        var partial = ""
        var thinking = ""
        var signature = ""
    }

    private var event = ""
    private var blocks: [Int: Block] = [:]
    private var order: [Int] = []
    private var stop: AIStopReason = .endTurn
    private var sawText = false

    public init() {}

    public mutating func feed(_ line: String) throws -> [AIEvent] {
        if line.hasPrefix("event:") {
            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            return []
        }
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let d = try? JV.parse(payload), d.isObj else { return [] }
        let type = d["type"]?.s.str ?? event
        switch type {
        case "content_block_start":
            let i = Int(d["index"]?.n ?? 0)
            let b = d["content_block"] ?? .emptyObj()
            blocks[i] = Block(json: b)
            order.append(i)
            return []
        case "content_block_delta":
            let i = Int(d["index"]?.n ?? 0)
            guard var b = blocks[i], let delta = d["delta"] else { return [] }
            var out: [AIEvent] = []
            switch delta["type"]?.s.str ?? "" {
            case "text_delta":
                let t = delta["text"]?.s.str ?? ""
                b.text += t
                if !t.isEmpty { sawText = true; out.append(.text(t)) }
            case "input_json_delta": b.partial += delta["partial_json"]?.s.str ?? ""
            case "thinking_delta": b.thinking += delta["thinking"]?.s.str ?? ""
            case "signature_delta": b.signature += delta["signature"]?.s.str ?? ""
            default: break
            }
            blocks[i] = b
            return out
        case "content_block_stop":
            let i = Int(d["index"]?.n ?? 0)
            guard let b = blocks[i] else { return [] }
            let t = b.json["type"]?.s.str ?? ""
            if t == "tool_use" {
                // Eager input streaming: the input is not validated by the
                // server; an unparsable one is refused here, never run.
                let input = b.partial.isEmpty ? "{}" : b.partial
                guard let v = try? JV.parse(input), v.isObj else { throw AIProviderError.invalidResponse }
                b.json.set("input", v)
                blocks[i] = b
                return [.toolUse(AIToolUse(id: b.json["id"]?.s.str ?? "", name: b.json["name"]?.s.str ?? "",
                                           input: JSONText.stringify(v, indent: "").str))]
            }
            if t == "text" { b.json.set("text", .str(b.text)) }
            if t == "thinking" {
                b.json.set("thinking", .str(b.thinking))
                if !b.signature.isEmpty { b.json.set("signature", .str(b.signature)) }
            }
            blocks[i] = b
            return []
        case "message_delta":
            switch d["delta"]?["stop_reason"]?.s.str ?? "" {
            case "tool_use": stop = .toolUse
            case "max_tokens": stop = .maxTokens
            case "refusal": throw AIProviderError.refusal
            default: stop = .endTurn
            }
            return []
        case "message_stop":
            let content = JV.arr(order.compactMap { blocks[$0]?.json })
            return [.opaque(JSONText.stringify(content, indent: "").str), .end(stop)]
        case "error":
            let t = d["error"]?["type"]?.s.str ?? ""
            if t == "rate_limit_error" { throw AIProviderError.rateLimited }
            if t == "authentication_error" { throw AIProviderError.badKey }
            throw AIProviderError.server(529, d["error"]?["message"]?.s.str ?? t)
        default:
            return []
        }
    }
}
