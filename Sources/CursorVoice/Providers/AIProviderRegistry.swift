import Foundation

/// Central registry for interchangeable AI providers.
///
/// Enforces a strict **no-silent-fallback** policy:
/// if the user's selected provider (e.g., Apple Intelligence) is unavailable or
/// encounters an error, the registry NEVER falls back to a paid cloud provider.
final class AIProviderRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var providers: [AIProviderID: any AIProvider] = [:]

    init(providers: [any AIProvider] = []) {
        for provider in providers {
            self.providers[provider.id] = provider
        }
    }

    /// Standard production registry containing Apple Intelligence (default),
    /// OpenAI Realtime (optional), and Mock (testing).
    static func makeDefault(
        openAIKeyProvider: @escaping @Sendable () -> String?,
        openAIModelProvider: @escaping @Sendable () -> String,
        openAIVoiceProvider: @escaping @Sendable () -> String,
        inputDeviceUIDProvider: @escaping @Sendable () -> String?
    ) -> AIProviderRegistry {
        let apple = AppleIntelligenceProvider()
        let openAI = OpenAIRealtimeProvider(
            apiKeyProvider: openAIKeyProvider,
            modelProvider: openAIModelProvider,
            voiceProvider: openAIVoiceProvider,
            inputDeviceUIDProvider: inputDeviceUIDProvider
        )
        let mock = MockAIProvider()
        return AIProviderRegistry(providers: [apple, openAI, mock])
    }

    func register(_ provider: any AIProvider) {
        lock.lock(); defer { lock.unlock() }
        providers[provider.id] = provider
    }

    func provider(for id: AIProviderID) -> (any AIProvider)? {
        lock.lock(); defer { lock.unlock() }
        return providers[id]
    }

    func registeredProviders() -> [any AIProvider] {
        lock.lock(); defer { lock.unlock() }
        return AIProviderID.allCases.compactMap { providers[$0] }
    }

    func availability(for id: AIProviderID) -> AIProviderAvailability {
        guard let provider = provider(for: id) else {
            return .unavailable(
                reason: "\(id.displayName) is not installed in this build",
                remediation: "Select Apple Intelligence (Local) or implement the \(id.rawValue) extension adapter."
            )
        }
        return provider.checkAvailability()
    }

    /// Resolves the requested provider strictly without falling back to any other provider.
    func resolveActiveProvider(id: AIProviderID) throws -> any AIProvider {
        guard let provider = provider(for: id) else {
            throw AIProviderError.providerUnavailable("\(id.displayName) is not registered.")
        }
        let status = provider.checkAvailability()
        guard status.isAvailable else {
            if provider.capabilities.requiresAPIKey {
                throw AIProviderError.authenticationRequired(provider: provider.displayName)
            }
            throw AIProviderError.providerUnavailable(status.summaryText)
        }
        return provider
    }
}
