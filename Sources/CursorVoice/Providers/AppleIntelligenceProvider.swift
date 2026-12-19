import Foundation
import FoundationModels

// MARK: - Structured Generation Schemas (@Generable)

/// Structured summary generated locally when compacting long conversations
/// to stay comfortably inside Apple Intelligence's on-device context window.
@Generable(description: "Concise factual summary of earlier conversation turns")
struct LocalConversationSummary {
    @Guide(description: "Key user goals, preferences, and facts established so far in 2-4 short sentences")
    var summary: String

    @Guide(description: "Most recent application or task context mentioned, if any")
    var activeTopic: String
}

/// Structured classification schema available for structured-output extraction tasks.
@Generable(description: "Structured voice command intent classification")
struct StructuredCommandAnalysis {
    @Guide(description: "Normalized intent category", .anyOf(["app_control", "media_control", "browser_control", "system_control", "screen_question", "conversation"]))
    var category: String

    @Guide(description: "Short spoken summary suitable for voice output")
    var briefAnswer: String
}

// MARK: - Dynamic FoundationModels Tool Bridge

/// Bridges any `AIToolDescriptor` into a native `FoundationModels.Tool` using
/// `DynamicGenerationSchema` + `GeneratedContent` so tool arguments are schema-validated
/// on-device and routed through `AIToolExecutor` (`ToolPermissionManager`).
struct BridgedFoundationTool: FoundationModels.Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let descriptor: AIToolDescriptor
    let parameters: GenerationSchema
    let executor: any AIToolExecutor
    let eventSink: (@Sendable (AIStreamEvent) -> Void)?

    var name: String { descriptor.name }
    var description: String { descriptor.description }

    init?(descriptor: AIToolDescriptor,
          executor: any AIToolExecutor,
          eventSink: (@Sendable (AIStreamEvent) -> Void)? = nil) {
        self.descriptor = descriptor
        self.executor = executor
        self.eventSink = eventSink

        var dynamicProps: [DynamicGenerationSchema.Property] = []
        for param in descriptor.parameters {
            let propSchema: DynamicGenerationSchema
            switch param.type {
            case .string:
                if let choices = param.enumValues, !choices.isEmpty {
                    propSchema = DynamicGenerationSchema(
                        name: "\(descriptor.name)_\(param.name)",
                        description: param.description,
                        anyOf: choices
                    )
                } else {
                    propSchema = DynamicGenerationSchema(type: String.self)
                }
            case .integer:
                propSchema = DynamicGenerationSchema(type: Int.self)
            case .number:
                propSchema = DynamicGenerationSchema(type: Double.self)
            case .boolean:
                propSchema = DynamicGenerationSchema(type: Bool.self)
            case .stringArray:
                propSchema = DynamicGenerationSchema(
                    arrayOf: DynamicGenerationSchema(type: String.self)
                )
            }
            dynamicProps.append(
                DynamicGenerationSchema.Property(
                    name: param.name,
                    description: param.description,
                    schema: propSchema,
                    isOptional: !param.required
                )
            )
        }

        let root = DynamicGenerationSchema(
            name: "\(descriptor.name)_args",
            description: descriptor.description,
            properties: dynamicProps
        )
        guard let compiledSchema = try? GenerationSchema(root: root, dependencies: []) else {
            NSLog("AppleIntelligenceProvider: failed to compile GenerationSchema for tool \(descriptor.name)")
            return nil
        }
        self.parameters = compiledSchema
    }

    func call(arguments: GeneratedContent) async throws -> String {
        eventSink?(.toolCallStarted(name: descriptor.name, label: descriptor.friendlyLabel))
        let argsJSON = arguments.jsonString
        let result = await executor.executeTool(name: descriptor.name, argumentsJSON: argsJSON)
        let ok = !result.outputJSON.contains("\"error\"") && !result.outputJSON.contains("\"denied\"")
        eventSink?(.toolCallCompleted(name: descriptor.name, ok: ok))
        return result.outputJSON
    }
}

// MARK: - Apple Intelligence Provider

/// Native on-device AI provider powered by Apple's `FoundationModels` framework.
///
/// Operates 100% locally on Apple Silicon without API keys, remote sign-in,
/// or cloud network traffic, and never falls back to paid cloud services.
final class AppleIntelligenceProvider: AIProvider, Sendable {
    let id: AIProviderID = .appleIntelligence
    var displayName: String { id.displayName }

    var capabilities: AIProviderCapabilities {
        let model = SystemLanguageModel.default
        let langCodes = Set(model.supportedLanguages.map { $0.minimalIdentifier })
        let ctxSize = max(4096, model.contextSize)
        return AIProviderCapabilities(
            isLocalOnDevice: true,
            requiresAPIKey: false,
            requiresNetwork: false,
            supportsStreaming: true,
            supportsToolCalling: true,
            supportsStructuredOutput: true,
            supportsNativeAudioIO: false,
            supportsImageInput: false,
            maxContextTokens: ctxSize,
            supportedLanguageCodes: langCodes.isEmpty ? ["en", "es"] : langCodes
        )
    }

    func checkAvailability() -> AIProviderAvailability {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(
                    reason: "This Mac is not eligible for Apple Intelligence",
                    remediation: "Apple Intelligence requires an Apple Silicon Mac (M1 or newer)."
                )
            case .appleIntelligenceNotEnabled:
                return .unavailable(
                    reason: "Apple Intelligence is turned off",
                    remediation: "Enable Apple Intelligence in System Settings → Apple Intelligence & Siri."
                )
            case .modelNotReady:
                return .unavailable(
                    reason: "Apple Intelligence model assets are still preparing",
                    remediation: "Wait for macOS to finish downloading on-device Apple Intelligence assets in System Settings."
                )
            @unknown default:
                return .unavailable(
                    reason: "Apple Intelligence is currently unavailable",
                    remediation: "Check System Settings → Apple Intelligence & Siri."
                )
            }
        }
    }

    /// Checks whether a specific BCP-47 language/locale (e.g. `en-US`, `es-ES`) is supported by `SystemLanguageModel`.
    func supportsLanguage(_ languageCode: String) -> Bool {
        let model = SystemLanguageModel.default
        guard model.isAvailable else { return false }
        if model.supportsLocale(Locale(identifier: languageCode)) {
            return true
        }
        let prefix = String(languageCode.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(languageCode)).lowercased()
        return model.supportedLanguages.contains { $0.minimalIdentifier.lowercased().hasPrefix(prefix) }
    }

    func makeSession(configuration: AISessionConfiguration) throws -> any AIConversationSession {
        let avail = checkAvailability()
        guard avail.isAvailable else {
            throw AIProviderError.providerUnavailable(avail.summaryText)
        }
        return AppleIntelligenceSession(provider: self, configuration: configuration)
    }
}

// MARK: - Apple Intelligence Conversation Session

/// Thread-safe event forwarder allowing `BridgedFoundationTool` callbacks to
/// emit real-time tool events into the active `AsyncThrowingStream`.
private final class ToolEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (AIStreamEvent) -> Void)?
    private var executedToolNames: [String] = []

    func attach(_ handler: @escaping @Sendable (AIStreamEvent) -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.executedToolNames.removeAll()
        self.handler = { [weak self] event in
            if case .toolCallStarted(let name, _) = event {
                self?.recordTool(name)
            }
            handler(event)
        }
    }

    func detach() {
        lock.lock(); defer { lock.unlock() }
        self.handler = nil
    }

    func emit(_ event: AIStreamEvent) {
        lock.lock()
        let current = handler
        lock.unlock()
        current?(event)
    }

    private func recordTool(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        executedToolNames.append(name)
    }

    func drainExecutedTools() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let names = executedToolNames
        executedToolNames.removeAll()
        return names
    }
}

actor AppleIntelligenceSession: AIConversationSession {
    nonisolated let providerID: AIProviderID = .appleIntelligence

    private let provider: AppleIntelligenceProvider
    private let configuration: AISessionConfiguration
    private let relay = ToolEventRelay()

    private var session: LanguageModelSession?
    private var activeToolNames: [String] = []
    private var turns: [AIConversationTurn] = []
    private var rollingSummary: String?
    private var estimatedSessionTokens: Int = 0
    private var currentStreamTask: Task<Void, Never>?
    private(set) var isResponding: Bool = false

    /// Soft compaction threshold (~72% of model context window) so tool schemas,
    /// system instructions, and responses never hit `.exceededContextWindowSize`.
    private var compactionTokenThreshold: Int {
        Int(Double(provider.capabilities.maxContextTokens) * 0.72)
    }

    init(provider: AppleIntelligenceProvider, configuration: AISessionConfiguration) {
        self.provider = provider
        self.configuration = configuration
        if !configuration.instructions.isEmpty {
            self.turns.append(AIConversationTurn(role: .system, text: configuration.instructions))
        }
    }

    func history() -> [AIConversationTurn] {
        turns
    }

    func prewarm() async {
        guard provider.checkAvailability().isAvailable else { return }
        if session == nil {
            session = await buildUnderlyingSession()
        }
        session?.prewarm()
    }

    func cancel() {
        currentStreamTask?.cancel()
        currentStreamTask = nil
        isResponding = false
        relay.detach()
        // FoundationModels cancels active generation when the consuming Task is cancelled;
        // if `session?.isResponding` stays true briefly, rebuild cleanly on next turn.
        if session?.isResponding == true {
            session = nil
        }
    }

    func reset() {
        cancel()
        session = nil
        activeToolNames = []
        rollingSummary = nil
        estimatedSessionTokens = 0
        turns = configuration.instructions.isEmpty
            ? []
            : [AIConversationTurn(role: .system, text: configuration.instructions)]
    }

    /// Generates a structured `@Generable` value using the on-device model.
    func generateStructured<Content: Generable>(
        prompt: String,
        as type: Content.Type = Content.self
    ) async throws -> Content {
        let avail = provider.checkAvailability()
        guard avail.isAvailable else {
            throw AIProviderError.providerUnavailable(avail.summaryText)
        }
        let oneShot = LanguageModelSession(
            model: .default,
            instructions: configuration.instructions.isEmpty ? nil : configuration.instructions
        )
        do {
            let response = try await oneShot.respond(to: prompt, generating: type, options: makeOptions())
            return response.content
        } catch {
            throw await mapGenerationError(error, languageCode: configuration.languageCode)
        }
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
                await self.registerTaskAndRun(turn: turn, continuation: continuation)
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
                Task { await self.cancel() }
            }
        }
    }

    // MARK: - Internal Streaming & Context Window Management

    private func registerTaskAndRun(
        turn: AIUserTurn,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async {
        // Cancel any previous in-flight generation before starting a new turn.
        if isResponding {
            cancel()
        }
        let worker = Task {
            do {
                try await self.executeStreamingTurn(turn: turn, continuation: continuation, allowRetryOnOverflow: true)
            } catch is CancellationError {
                self.finishTurnState()
                continuation.finish(throwing: AIProviderError.cancelled)
            } catch {
                self.finishTurnState()
                continuation.finish(throwing: error)
            }
        }
        currentStreamTask = worker
        await worker.value
    }

    private func finishTurnState() {
        isResponding = false
        relay.detach()
        currentStreamTask = nil
    }

    private func executeStreamingTurn(
        turn: AIUserTurn,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
        allowRetryOnOverflow: Bool
    ) async throws {
        let avail = provider.checkAvailability()
        guard avail.isAvailable else {
            throw AIProviderError.providerUnavailable(avail.summaryText)
        }
        guard provider.supportsLanguage(turn.languageCode) else {
            throw AIProviderError.unsupportedLanguage(turn.languageCode)
        }

        isResponding = true

        // Proactively compact conversation history if approaching context-window ceiling.
        var didCompact = false
        let promptText = buildLocalizedPrompt(for: turn)
        let incomingTokenEstimate = await estimateTokens(for: promptText)
        if estimatedSessionTokens + incomingTokenEstimate > compactionTokenThreshold,
           turns.filter({ $0.role == .user || $0.role == .assistant }).count >= 4 {
            await summarizeAndRebuildSession()
            didCompact = true
            continuation.yield(.contextCompacted)
        }

        // Determine lean domain-relevant tool subset (<= 8 tools) to keep on-device prefill fast,
        // minimize KV-cache RAM on 8 GB M4 Macs, and stay well below SensitiveContentAnalysisML limits.
        let desiredDescriptors = await resolveDesiredTools(for: turn)
        let desiredNames = desiredDescriptors.map(\.name)
        let usePermissiveTransform = (turn.contextSummary != nil)

        if session == nil || session?.isResponding == true || desiredNames != activeToolNames {
            session = await buildUnderlyingSession(
                selectedDescriptors: desiredDescriptors,
                permissiveTransformations: usePermissiveTransform,
                includeRecentTurnsInInstructions: true
            )
        }
        guard let activeSession = session else {
            throw AIProviderError.internalError("Could not initialize Apple Intelligence session.")
        }

        relay.attach { event in
            continuation.yield(event)
        }

        var latestText = ""
        do {
            let stream = activeSession.streamResponse(to: promptText, options: makeOptions())
            for try await snapshot in stream {
                try Task.checkCancellation()
                let current = snapshot.content
                if current.count > latestText.count, current.hasPrefix(latestText) {
                    let delta = String(current.dropFirst(latestText.count))
                    latestText = current
                    continuation.yield(.textDelta(delta))
                    continuation.yield(.textSnapshot(current))
                } else if current != latestText {
                    latestText = current
                    continuation.yield(.textSnapshot(current))
                }
            }
        } catch is CancellationError {
            throw AIProviderError.cancelled
        } catch let genErr as LanguageModelSession.GenerationError {
            // Automatic recovery on context overflow: summarize & retry once!
            if case .exceededContextWindowSize = genErr, allowRetryOnOverflow {
                NSLog("AppleIntelligenceSession: context window exceeded — summarizing and retrying turn")
                relay.detach()
                await summarizeAndRebuildSession()
                continuation.yield(.contextCompacted)
                try await executeStreamingTurn(turn: turn, continuation: continuation, allowRetryOnOverflow: false)
                return
            }
            if case .concurrentRequests = genErr, allowRetryOnOverflow {
                session = await buildUnderlyingSession(
                    selectedDescriptors: desiredDescriptors,
                    permissiveTransformations: usePermissiveTransform,
                    includeRecentTurnsInInstructions: true
                )
                try await executeStreamingTurn(turn: turn, continuation: continuation, allowRetryOnOverflow: false)
                return
            }
            throw await mapGenerationError(genErr, languageCode: turn.languageCode)
        } catch {
            let nsErr = error as NSError
            if nsErr.domain == "com.apple.SensitiveContentAnalysisML", allowRetryOnOverflow {
                relay.detach()
                session = await buildUnderlyingSession(
                    selectedDescriptors: [],
                    permissiveTransformations: true,
                    includeRecentTurnsInInstructions: true
                )
                try await executeStreamingTurn(turn: turn, continuation: continuation, allowRetryOnOverflow: false)
                return
            }
            throw await mapGenerationError(error, languageCode: turn.languageCode)
        }

        let toolsRun = relay.drainExecutedTools()
        let outTokens = await estimateTokens(for: latestText)
        estimatedSessionTokens += incomingTokenEstimate + outTokens

        turns.append(AIConversationTurn(role: .user, text: turn.text, languageCode: turn.languageCode))
        for toolName in toolsRun {
            turns.append(AIConversationTurn(role: .tool, text: "executed", toolName: toolName))
        }
        turns.append(AIConversationTurn(role: .assistant, text: latestText, languageCode: turn.languageCode))

        finishTurnState()
        let final = AIResponse(
            text: latestText.trimmingCharacters(in: .whitespacesAndNewlines),
            executedTools: toolsRun,
            estimatedInputTokens: incomingTokenEstimate,
            estimatedOutputTokens: outTokens,
            wasCompacted: didCompact
        )
        continuation.yield(.completed(final))
        continuation.finish()
    }

    private func resolveDesiredTools(for turn: AIUserTurn?) async -> [AIToolDescriptor] {
        guard let executor = configuration.toolExecutor else { return [] }
        let all = await executor.availableTools()
        if all.count <= 8 { return all }
        guard let turn else {
            return Array(all.prefix(6))
        }

        // If desktop context is already attached for a pure screen/app explanation turn,
        // keep tool overhead minimal so the model answers directly from the provided context.
        let lower = turn.text.lowercased()
        if turn.contextSummary != nil {
            let minimalNames: Set<String> = ["frontmost_app", "inspect_screen_context", "logic_inspect_ui", "logic_tutor_guidance"]
            return all.filter { minimalNames.contains($0.name) }
        }

        var scored: [(desc: AIToolDescriptor, score: Int)] = []
        let categoryKeywords: [String: [String]] = [
            "apps": ["app", "open", "launch", "switch", "window", "minimize", "quit", "close", "abre", "aplicación", "aplicacion", "ventana", "cierra", "salir"],
            "media": ["music", "play", "pause", "resume", "stop", "song", "track", "next", "previous", "volume", "mute", "unmute", "louder", "quieter", "música", "musica", "canción", "cancion", "volumen", "silencia"],
            "browser": ["browser", "safari", "chrome", "web", "website", "url", "http", "search", "youtube", "google", "tab", "back", "forward", "navegador", "buscar", "pestaña", "sitio"],
            "macos": ["setting", "folder", "file", "download", "desktop", "document", "shortcut", "key", "system", "battery", "memory", "click", "button", "ajustes", "carpeta", "archivo", "atajo", "botón", "boton"],
            "screen": ["screen", "window", "showing", "see", "read", "pantalla", "ventana", "muestra"],
            "studio": ["logic", "cycle", "loop", "marker", "plugin", "eq", "compressor", "reverb", "mix", "recording", "bar", "beginning"]
        ]

        let matchedCategories = Set(categoryKeywords.compactMap { cat, words -> String? in
            words.contains(where: { lower.contains($0) }) ? cat : nil
        })

        // Conversational / follow-up question with no computer-control keywords -> attach zero or read-only status tools only!
        if matchedCategories.isEmpty {
            let lightweightReadOnly: Set<String> = ["frontmost_app", "system_info", "media_now_playing"]
            return all.filter { lightweightReadOnly.contains($0.name) }
        }

        for desc in all {
            var s = 0
            if matchedCategories.contains(desc.category) { s += 10 }
            if lower.contains(desc.name.replacingOccurrences(of: "_", with: " ")) { s += 8 }
            if ["open_app", "frontmost_app", "media_control", "volume_adjust", "browser_open_url", "browser_web_search"].contains(desc.name) {
                s += 2
            }
            if s > 0 {
                scored.append((desc, s))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .prefix(8)
            .map(\.desc)
    }

    private func buildUnderlyingSession(
        selectedDescriptors: [AIToolDescriptor]? = nil,
        permissiveTransformations: Bool = false,
        includeRecentTurnsInInstructions: Bool = false
    ) async -> LanguageModelSession {
        var bridgedTools: [any FoundationModels.Tool] = []
        let descriptors: [AIToolDescriptor]
        if let selectedDescriptors {
            descriptors = selectedDescriptors
        } else {
            descriptors = await resolveDesiredTools(for: nil)
        }

        if let executor = configuration.toolExecutor, !descriptors.isEmpty {
            let relayRef = self.relay
            for desc in descriptors {
                if let tool = BridgedFoundationTool(
                    descriptor: desc,
                    executor: executor,
                    eventSink: { event in relayRef.emit(event) }
                ) {
                    bridgedTools.append(tool)
                }
            }
        }
        activeToolNames = descriptors.map(\.name)

        var composedInstructions = configuration.instructions
        if let summary = rollingSummary, !summary.isEmpty {
            composedInstructions += "\n\nCONVERSATION SUMMARY SO FAR:\n\(summary)"
        }

        // Preserve recent user/assistant exchanges whenever rebuilding session across domain switches or compactions.
        let recentDialogue = turns.filter { $0.role == .user || $0.role == .assistant }.suffix(4)
        if !recentDialogue.isEmpty && (rollingSummary != nil || includeRecentTurnsInInstructions) {
            let recap = recentDialogue.map { "\($0.role.rawValue.uppercased()): \($0.text)" }.joined(separator: "\n")
            composedInstructions += "\n\nRECENT TURNS:\n\(recap)"
        }

        let baseEstimate = await estimateTokens(for: composedInstructions)
        let toolsEstimate: Int
        if #available(macOS 26.4, *), !bridgedTools.isEmpty {
            toolsEstimate = (try? await SystemLanguageModel.default.tokenCount(for: bridgedTools)) ?? (bridgedTools.count * 75)
        } else {
            toolsEstimate = bridgedTools.count * 75
        }
        estimatedSessionTokens = baseEstimate + toolsEstimate

        let model = permissiveTransformations
            ? SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
            : SystemLanguageModel.default

        return LanguageModelSession(
            model: model,
            tools: bridgedTools,
            instructions: composedInstructions.isEmpty ? nil : composedInstructions
        )
    }

    /// Compacts older conversation turns using structured `LocalConversationSummary`
    /// generation and releases the old `LanguageModelSession` to keep RAM & token usage low.
    private func summarizeAndRebuildSession() async {
        let dialogue = turns.filter { $0.role == .user || $0.role == .assistant }
        guard !dialogue.isEmpty else {
            session = nil
            estimatedSessionTokens = 0
            return
        }

        let transcriptText = dialogue.suffix(12)
            .map { "\($0.role == .user ? "User" : "Assistant"): \($0.text)" }
            .joined(separator: "\n")

        let summarizer = LanguageModelSession(
            model: .default,
            instructions: "Summarize the conversation history accurately and concisely for memory compaction."
        )

        var prompt = "Summarize these turns:\n\(transcriptText)"
        if let prior = rollingSummary {
            prompt = "Prior summary: \(prior)\n\nNew turns:\n\(transcriptText)"
        }

        if let structured = try? await summarizer.respond(to: prompt, generating: LocalConversationSummary.self) {
            rollingSummary = "\(structured.content.summary) (Active topic: \(structured.content.activeTopic))"
        } else {
            // Deterministic fallback summary if model summarization fails under load.
            rollingSummary = String(transcriptText.suffix(600))
        }

        // Retain system turn + last 2 exchanges so history stays bounded in RAM.
        let sys = turns.filter { $0.role == .system }.prefix(1)
        let tail = dialogue.suffix(4)
        turns = Array(sys) + Array(tail)
        session = await buildUnderlyingSession()
    }

    private func buildLocalizedPrompt(for turn: AIUserTurn) -> String {
        let base = turn.composedPromptText
        if turn.languageCode.lowercased().hasPrefix("es") {
            return "[Respond naturally and concisely in Spanish (español)]\n\(base)"
        }
        return base
    }

    private func makeOptions() -> GenerationOptions {
        GenerationOptions(
            temperature: configuration.temperature,
            maximumResponseTokens: configuration.maxResponseTokens
        )
    }

    private func estimateTokens(for text: String) async -> Int {
        guard !text.isEmpty else { return 0 }
        if #available(macOS 26.4, *) {
            if let exact = try? await SystemLanguageModel.default.tokenCount(for: Prompt(text)) {
                return exact
            }
        }
        return max(1, text.count / 4)
    }

    private func mapGenerationError(_ error: Error, languageCode: String) async -> AIProviderError {
        if error is CancellationError { return .cancelled }
        if let providerErr = error as? AIProviderError { return providerErr }

        if let toolErr = error as? LanguageModelSession.ToolCallError {
            return .toolExecutionFailed(
                tool: toolErr.tool.name,
                reason: toolErr.underlyingError.localizedDescription
            )
        }

        if let genErr = error as? LanguageModelSession.GenerationError {
            switch genErr {
            case .exceededContextWindowSize(let ctx):
                return .contextWindowExceeded(ctx.debugDescription)
            case .assetsUnavailable(let ctx):
                return .providerUnavailable("Apple Intelligence assets unavailable (\(ctx.debugDescription)).")
            case .guardrailViolation(let ctx):
                return .guardrailBlocked(ctx.debugDescription)
            case .unsupportedGuide(let ctx):
                return .structuredDecodingFailed(ctx.debugDescription)
            case .unsupportedLanguageOrLocale:
                return .unsupportedLanguage(languageCode)
            case .decodingFailure(let ctx):
                return .structuredDecodingFailed(ctx.debugDescription)
            case .rateLimited(let ctx):
                return .rateLimited(ctx.debugDescription)
            case .concurrentRequests(let ctx):
                return .rateLimited("Concurrent request in progress (\(ctx.debugDescription)).")
            case .refusal(let refusal, _):
                let explanation = await Self.resolveRefusalExplanation(refusal)
                return .refusal(explanation)
            @unknown default:
                return .internalError(genErr.localizedDescription)
            }
        }

        let nsErr = error as NSError
        if nsErr.domain == "com.apple.SensitiveContentAnalysisML" {
            return .guardrailBlocked(nsErr.localizedDescription)
        }
        return .internalError(error.localizedDescription)
    }

    private nonisolated static func resolveRefusalExplanation(
        _ refusal: LanguageModelSession.GenerationError.Refusal
    ) async -> String {
        (try? await refusal.explanation)?.content ?? ""
    }
}
