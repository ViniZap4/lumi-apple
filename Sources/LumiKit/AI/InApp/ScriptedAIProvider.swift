import Foundation

/// A deterministic provider: the answer of call `n` is `respond(request,
/// n)`. Used by the unit tests and the offscreen renders; never offered
/// in the app. With `native: true` it behaves like Foundation Models: tool
/// calls in the script go through `request.invoke` and are not streamed.
public final class ScriptedAIProvider: AIModelProvider, @unchecked Sendable {
    public let kind: AIProviderKind
    public let contextTokens: Int
    public let handlesToolsNatively: Bool
    private let respond: @Sendable (AIRequest, Int) -> [AIEvent]
    private let lock = NSLock()
    private var calls: [AIRequest] = []
    /// Per-event delay (lets tests cancel mid-stream).
    public var delay: Duration = .zero
    public var availabilityResult: AIAvailability = .available

    public init(kind: AIProviderKind = .apple, contextTokens: Int = 4_096, native: Bool = false,
                respond: @escaping @Sendable (AIRequest, Int) -> [AIEvent]) {
        self.kind = kind
        self.contextTokens = contextTokens
        self.handlesToolsNatively = native
        self.respond = respond
    }

    /// Every request so far.
    public var requests: [AIRequest] { lock.lock(); defer { lock.unlock() }; return calls }

    public func availability() async -> AIAvailability { availabilityResult }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, Error> {
        lock.lock()
        let n = calls.count
        calls.append(request)
        lock.unlock()
        let events = respond(request, n)
        let native = handlesToolsNatively
        let delay = self.delay
        return AsyncThrowingStream { cont in
            let task = Task {
                for e in events {
                    if Task.isCancelled { cont.finish(throwing: AIProviderError.cancelled); return }
                    if delay > .zero { try? await Task.sleep(for: delay) }
                    if case let .toolUse(u) = e, native {
                        _ = await request.invoke?(u)
                        continue
                    }
                    cont.yield(e)
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
