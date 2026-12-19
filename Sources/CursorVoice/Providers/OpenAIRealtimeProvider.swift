import Foundation

/// Preserves the upstream OpenAI Realtime WebSocket speech-to-speech engine
/// as an optional cloud provider behind the `AIProvider` abstraction.
///
/// Key guarantees:
/// - Never selected by default (`appleIntelligence` is the default).
/// - Requires an OpenAI API key stored in Keychain ONLY when explicitly selected.
/// - Does NOT require Google OAuth sign-in or community backend registration.
final class OpenAIRealtimeProvider: AIProvider, @unchecked Sendable {
    let id: AIProviderID = .openAIRealtime
    var displayName: String { id.displayName }

    private let apiKeyProvider: @Sendable () -> String?
    private let modelProvider: @Sendable () -> String
    private let voiceProvider: @Sendable () -> String
    private let inputDeviceUIDProvider: @Sendable () -> String?

    init(apiKeyProvider: @escaping @Sendable () -> String?,
         modelProvider: @escaping @Sendable () -> String = { "gpt-realtime" },
         voiceProvider: @escaping @Sendable () -> String = { "marin" },
         inputDeviceUIDProvider: @escaping @Sendable () -> String? = { nil }) {
        self.apiKeyProvider = apiKeyProvider
        self.modelProvider = modelProvider
        self.voiceProvider = voiceProvider
        self.inputDeviceUIDProvider = inputDeviceUIDProvider
    }

    var capabilities: AIProviderCapabilities {
        AIProviderCapabilities(
            isLocalOnDevice: false,
            requiresAPIKey: true,
            requiresNetwork: true,
            supportsStreaming: true,
            supportsToolCalling: true,
            supportsStructuredOutput: false,
            supportsNativeAudioIO: true,
            supportsImageInput: true,
            maxContextTokens: 128_000,
            supportedLanguageCodes: ["en", "en-US", "en-GB", "es", "es-ES", "es-MX", "fr", "de", "it", "pt", "ja", "ko", "zh"]
        )
    }

    func checkAvailability() -> AIProviderAvailability {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return .unavailable(
                reason: "OpenAI API key not configured",
                remediation: "Enter an OpenAI API key in Settings → AI Provider, or switch to Apple Intelligence (Local)."
            )
        }
        return .available
    }

    func makeSession(configuration: AISessionConfiguration) throws -> any AIConversationSession {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw AIProviderError.authenticationRequired(provider: displayName)
        }
        return OpenAIRealtimeSession(
            apiKey: key,
            model: modelProvider(),
            voice: voiceProvider(),
            inputDeviceUID: inputDeviceUIDProvider(),
            configuration: configuration
        )
    }

    /// Creates the underlying live WebSocket `RealtimeClient` when the user
    /// explicitly chooses OpenAI Realtime speech-to-speech mode.
    func makeRealtimeClient(instructions: String,
                            toolExecutor: (any AIToolExecutor)? = nil) throws -> RealtimeClient {
        guard let key = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw AIProviderError.authenticationRequired(provider: displayName)
        }
        return RealtimeClient(
            apiKey: key,
            model: modelProvider(),
            voice: voiceProvider(),
            instructions: instructions,
            inputDeviceUID: inputDeviceUIDProvider(),
            toolExecutor: toolExecutor
        )
    }
}

/// Session adapter conforming OpenAI Realtime to `AIConversationSession`.
/// Note: For live speech-to-speech streaming, `AppCoordinator` uses `makeRealtimeClient`
/// when `capabilities.supportsNativeAudioIO` is true; this session supports text/history
/// management and unified session lifecycle calls.
actor OpenAIRealtimeSession: AIConversationSession {
    nonisolated let providerID: AIProviderID = .openAIRealtime

    private let apiKey: String
    private let model: String
    private let voice: String
    private let inputDeviceUID: String?
    private let configuration: AISessionConfiguration
    private var turns: [AIConversationTurn] = []
    private var client: RealtimeClient?
    private(set) var isResponding: Bool = false

    init(apiKey: String,
         model: String,
         voice: String,
         inputDeviceUID: String?,
         configuration: AISessionConfiguration) {
        self.apiKey = apiKey
        self.model = model
        self.voice = voice
        self.inputDeviceUID = inputDeviceUID
        self.configuration = configuration
        if !configuration.instructions.isEmpty {
            self.turns.append(AIConversationTurn(role: .system, text: configuration.instructions))
        }
    }

    func history() -> [AIConversationTurn] {
        turns
    }

    func prewarm() async {}

    func respond(to turn: AIUserTurn) async throws -> AIResponse {
        turns.append(AIConversationTurn(role: .user, text: turn.text, languageCode: turn.languageCode))
        // OpenAI Realtime operates via persistent WebSocket audio stream (`makeRealtimeClient`);
        // text-only turns are not dispatched over REST to avoid hidden billing calls.
        throw AIProviderError.internalError("OpenAI Realtime uses live speech-to-speech WebSocket audio sessions.")
    }

    nonisolated func streamResponse(to turn: AIUserTurn) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    let resp = try await self.respond(to: turn)
                    continuation.yield(.completed(resp))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func cancel() async {
        isResponding = false
        client?.disconnect()
        client = nil
    }

    func reset() async {
        await cancel()
        turns = configuration.instructions.isEmpty
            ? []
            : [AIConversationTurn(role: .system, text: configuration.instructions)]
    }
}
