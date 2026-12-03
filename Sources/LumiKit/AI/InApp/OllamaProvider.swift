import Foundation

/// Ollama on this Mac (SPEC-AI §1 R2): `POST /api/chat`, streamed NDJSON,
/// tools as functions. Loopback only — `AIInAppSettings.ollamaBase`
/// refuses any other host, so note text stays on the device.
public struct OllamaProvider: AIModelProvider {
    public let kind: AIProviderKind = .ollama
    public let contextTokens: Int
    public let handlesToolsNatively = false
    public let base: URL
    public let model: String
    let transport: AILineTransport
    let fetch: AIHTTPTransport

    /// nil when `baseURL` is not a loopback address.
    public init?(baseURL: String, model: String, contextTokens: Int = 8_192,
                 transport: AILineTransport = URLSessionLineTransport(), fetch: AIHTTPTransport = URLSessionAITransport()) {
        guard let base = AIInAppSettings.ollamaBase(baseURL) else { return nil }
        self.base = base
        self.model = model
        self.contextTokens = contextTokens
        self.transport = transport
        self.fetch = fetch
    }

    public func availability() async -> AIAvailability {
        guard let url = LumiAPIClient.endpoint(base, "/api/tags") else { return .unavailable("Endereço do Ollama inválido.") }
        var r = URLRequest(url: url)
        r.timeoutInterval = 3
        guard let (status, data) = try? await fetch.send(r), status == 200 else {
            return .unavailable("O Ollama não respondeu em \(base.absoluteString). Abra o Ollama e tente de novo.")
        }
        let names = (try? JV.parse(data: data))?["models"]?.arr.compactMap { $0["name"]?.s.str } ?? []
        let want = model.contains(":") ? model : model + ":latest"
        guard names.contains(model) || names.contains(want) else {
            return .unavailable("O modelo \(model) não está instalado. No Terminal: ollama pull \(model)")
        }
        return .available
    }

    public static func body(_ r: AIRequest, model: String, contextTokens: Int) -> Data {
        let o = JV.emptyObj()
        o.set("model", .str(model))
        o.set("stream", .bool(true))
        o.set("options", .obj(["num_ctx": .int(contextTokens)]))
        var msgs: [JV] = [.obj(["role": .str("system"), "content": .str(r.system)])]
        for m in r.messages {
            var text = ""
            var calls: [JV] = []
            for p in m.parts {
                switch p {
                case .text(let t): text += t
                case let .toolUse(_, name, input):
                    calls.append(.obj(["function": .obj(["name": .str(name), "arguments": (try? JV.parse(input)) ?? .emptyObj()])]))
                case let .toolResult(_, c, _):
                    msgs.append(.obj(["role": .str("tool"), "content": .str(c)]))
                case .opaque: break
                }
            }
            if !text.isEmpty || !calls.isEmpty {
                let j = JV.obj(["role": .str(m.role.rawValue), "content": .str(text)])
                if !calls.isEmpty { j.set("tool_calls", .arr(calls)) }
                msgs.append(j)
            }
        }
        o.set("messages", .arr(msgs))
        if !r.tools.isEmpty {
            o.set("tools", .arr(r.tools.map { t in
                .obj(["type": .str("function"), "function": .obj(["name": .str(t.name), "description": .str(t.description),
                                                                   "parameters": (try? JV.parse(t.inputSchema)) ?? .emptyObj()])])
            }))
        }
        return Data(JSONText.stringify(o, indent: "").str.utf8)
    }

    /// One NDJSON line → events.
    public static func parse(_ line: String, callIndex: inout Int) throws -> [AIEvent] {
        guard !line.isEmpty, let d = try? JV.parse(line), d.isObj else { return [] }
        if let err = d["error"]?.s.str, !err.isEmpty { throw AIProviderError.server(500, err) }
        var out: [AIEvent] = []
        if let c = d["message"]?["content"]?.s.str, !c.isEmpty { out.append(.text(c)) }
        for call in d["message"]?["tool_calls"]?.arr ?? [] {
            callIndex += 1
            let f = call["function"]
            let args = f?["arguments"] ?? .emptyObj()
            out.append(.toolUse(AIToolUse(id: "ollama-\(callIndex)", name: f?["name"]?.s.str ?? "",
                                          input: JSONText.stringify(args.isObj ? args : .emptyObj(), indent: "").str)))
        }
        if d["done"]?.b == true {
            out.append(.end(out.contains { if case .toolUse = $0 { return true } else { return false } } ? .toolUse : .endTurn))
        }
        return out
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, Error> {
        let transport = self.transport
        let model = self.model
        let ctx = contextTokens
        let url = LumiAPIClient.endpoint(base, "/api/chat")
        return AsyncThrowingStream { cont in
            let task = Task {
                guard let url else { cont.finish(throwing: AIProviderError.notConfigured("Endereço do Ollama inválido.")); return }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 600
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = Self.body(request, model: model, contextTokens: ctx)
                do {
                    let (status, lines, body) = try await transport.lines(req)
                    guard (200..<300).contains(status) else {
                        let m = (try? JV.parse(data: body))?["error"]?.s.str ?? ""
                        throw AIProviderError.server(status, String(m.prefix(200)))
                    }
                    var n = 0
                    for try await line in lines {
                        try Task.checkCancellation()
                        for e in try Self.parse(line, callIndex: &n) { cont.yield(e) }
                    }
                    cont.finish()
                } catch {
                    let e = aiProviderError(error)
                    cont.finish(throwing: e == .network("") ? AIProviderError.network("o Ollama não respondeu") : e)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
