import Foundation

/// Deterministic, scriptable in-memory AI provider for automated testing of:
/// - Provider selection & availability
/// - Conversation history & streaming
/// - Tool routing & permission enforcement
/// - Cancellation & error recovery
final class MockAIProvider: AIProvider, @unchecked Sendable {
    struct ScriptedStep: Sendable {
        var toolCalls: [(name: String, argumentsJSON: String)] = []
        var responseChunks: [String] = []
        var simulatedDelayNanoseconds: UInt64 = 0
        var errorToThrow: AIProviderError? = nil

        static func text(_ reply: String, delayMs: UInt64 = 0) -> ScriptedStep {
            let words = reply.split(separator: " ").map(String.init)
            let chunks = words.enumerated().map { idx, w in idx == 0 ? w : " " + w }
            return ScriptedStep(toolCalls: [],
                                responseChunks: chunks.isEmpty ? [reply] : chunks,
                                simulatedDelayNanoseconds: delayMs * 1_000_000)
        }

        static func toolThenText(tool: String, argsJSON: String, reply: String) -> ScriptedStep {
            ScriptedStep(toolCalls: [(tool, argsJSON)], responseChunks: [reply])
        }

        static func failure(_ error: AIProviderError) -> ScriptedStep {
            ScriptedStep(errorToThrow: error)
        }
    }

    let id: AIProviderID = .mock
    var displayName: String { id.displayName }

    private let lock = NSLock()
    private var _availability: AIProviderAvailability
    private var _capabilities: AIProviderCapabilities
    private var _scriptedSteps: [ScriptedStep]

    init(availability: AIProviderAvailability = .available,
         steps: [ScriptedStep] = [],
         capabilities: AIProviderCapabilities? = nil) {
        self._availability = availability
        self._scriptedSteps = steps
        self._capabilities = capabilities ?? AIProviderCapabilities(
            isLocalOnDevice: true,
            requiresAPIKey: false,
            requiresNetwork: false,
            supportsStreaming: true,
            supportsToolCalling: true,
            supportsStructuredOutput: true,
            supportsNativeAudioIO: false,
            supportsImageInput: false,
            maxContextTokens: 4096,
            supportedLanguageCodes: ["en", "en-US", "es", "es-ES", "es-MX"]
        )
    }

    var capabilities: AIProviderCapabilities {
        lock.lock(); defer { lock.unlock() }
        return _capabilities
    }

    func setAvailability(_ availability: AIProviderAvailability) {
        lock.lock(); defer { lock.unlock() }
        _availability = availability
    }

    func enqueue(_ step: ScriptedStep) {
        lock.lock(); defer { lock.unlock() }
        _scriptedSteps.append(step)
    }

    fileprivate func dequeueStep() -> ScriptedStep? {
        lock.lock(); defer { lock.unlock() }
        guard !_scriptedSteps.isEmpty else { return nil }
        return _scriptedSteps.removeFirst()
    }

    func checkAvailability() -> AIProviderAvailability {
        lock.lock(); defer { lock.unlock() }
        return _availability
    }

    func makeSession(configuration: AISessionConfiguration) throws -> any AIConversationSession {
        let avail = checkAvailability()
        guard avail.isAvailable else {
            throw AIProviderError.providerUnavailable(avail.summaryText)
        }
        return MockConversationSession(provider: self, configuration: configuration)
    }
}

actor MockConversationSession: AIConversationSession {
    nonisolated let providerID: AIProviderID = .mock
    private let provider: MockAIProvider
    private let configuration: AISessionConfiguration
    private var turns: [AIConversationTurn] = []
    private var activeTaskCancelled = false
    private(set) var isResponding: Bool = false

    init(provider: MockAIProvider, configuration: AISessionConfiguration) {
        self.provider = provider
        self.configuration = configuration
        if !configuration.instructions.isEmpty {
            self.turns.append(AIConversationTurn(role: .system, text: configuration.instructions))
        }
    }

    func history() -> [AIConversationTurn] {
        turns
    }

    func prewarm() async {}

    func cancel() {
        activeTaskCancelled = true
        isResponding = false
    }

    func reset() {
        activeTaskCancelled = false
        isResponding = false
        turns = configuration.instructions.isEmpty
            ? []
            : [AIConversationTurn(role: .system, text: configuration.instructions)]
    }

    func respond(to turn: AIUserTurn) async throws -> AIResponse {
        var finalResponse: AIResponse?
        for try await event in streamResponse(to: turn) {
            if case .completed(let resp) = event {
                finalResponse = resp
            }
        }
        guard let finalResponse else {
            throw AIProviderError.cancelled
        }
        return finalResponse
    }

    nonisolated func streamResponse(to turn: AIUserTurn) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runStream(turn: turn, continuation: continuation)
                } catch is CancellationError {
                    await self.markFinished()
                    continuation.finish(throwing: AIProviderError.cancelled)
                } catch {
                    await self.markFinished()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
                Task { await self.cancel() }
            }
        }
    }

    private func markFinished() {
        isResponding = false
    }

    private func runStream(turn: AIUserTurn,
                           continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async throws {
        guard provider.capabilities.supportedLanguageCodes.contains(turn.languageCode)
            || provider.capabilities.supportedLanguageCodes.contains(String(turn.languageCode.prefix(2))) else {
            throw AIProviderError.unsupportedLanguage(turn.languageCode)
        }

        activeTaskCancelled = false
        isResponding = true
        turns.append(AIConversationTurn(role: .user, text: turn.text, languageCode: turn.languageCode))

        let step = provider.dequeueStep() ?? .text("Mock response to: \(turn.text)")

        if let err = step.errorToThrow {
            isResponding = false
            throw err
        }

        var executedTools: [String] = []
        for call in step.toolCalls {
            try Task.checkCancellation()
            if activeTaskCancelled { throw AIProviderError.cancelled }

            continuation.yield(.toolCallStarted(name: call.name, label: call.name))
            var toolOK = true
            if let executor = configuration.toolExecutor {
                let res = await executor.executeTool(name: call.name, argumentsJSON: call.argumentsJSON)
                toolOK = !res.outputJSON.contains("\"error\"") && !res.outputJSON.contains("\"denied\"")
                turns.append(AIConversationTurn(role: .tool, text: res.outputJSON, toolName: call.name))
            }
            executedTools.append(call.name)
            continuation.yield(.toolCallCompleted(name: call.name, ok: toolOK))
        }

        var accumulated = ""
        for chunk in step.responseChunks {
            if step.simulatedDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: step.simulatedDelayNanoseconds)
            }
            try Task.checkCancellation()
            if activeTaskCancelled { throw AIProviderError.cancelled }

            accumulated += chunk
            continuation.yield(.textDelta(chunk))
            continuation.yield(.textSnapshot(accumulated))
        }

        turns.append(AIConversationTurn(role: .assistant, text: accumulated, languageCode: turn.languageCode))
        isResponding = false

        let resp = AIResponse(
            text: accumulated,
            executedTools: executedTools,
            estimatedInputTokens: max(1, turn.composedPromptText.count / 4),
            estimatedOutputTokens: max(1, accumulated.count / 4)
        )
        continuation.yield(.completed(resp))
        continuation.finish()
    }
}
