import Foundation

/// Sample executor used in automated provider tests.
private actor SampleToolExecutor: AIToolExecutor {
    private(set) var calls: [(name: String, args: String)] = []

    func availableTools() -> [AIToolDescriptor] {
        [
            AIToolDescriptor(
                name: "get_system_greeting",
                friendlyLabel: "reading greeting",
                description: "Return a deterministic greeting token for verification.",
                category: "system",
                riskTier: .readOnly,
                parameters: [
                    AIToolParameter(name: "target", type: .string, description: "Name to greet", required: true)
                ]
            )
        ]
    }

    func executeTool(name: String, argumentsJSON: String) -> ToolDispatchResult {
        calls.append((name, argumentsJSON))
        return ToolDispatchResult(
            outputJSON: "{\"ok\":true,\"greeting\":\"Hello from local Mac tool\"}",
            attachedImageBase64: nil
        )
    }
}

enum ProviderAndAppleIntelligenceTests {
    static func register(into runner: TestSuiteRunner) async {
        await runner.add("ProviderRegistry: default Apple Intelligence requires no API key and never silently falls back") {
            let registry = AIProviderRegistry.makeDefault(
                openAIKeyProvider: { nil },
                openAIModelProvider: { "gpt-realtime" },
                openAIVoiceProvider: { "marin" },
                inputDeviceUIDProvider: { nil }
            )

            // OpenAI without key is unavailable.
            let openAIAvail = registry.availability(for: .openAIRealtime)
            try expect(!openAIAvail.isAvailable, "OpenAI Realtime without key must report unavailable")

            do {
                _ = try registry.resolveActiveProvider(id: .openAIRealtime)
                try expect(false, "Resolving OpenAI Realtime without key should throw authenticationRequired")
            } catch let err as AIProviderError {
                if case .authenticationRequired = err {
                    // expected
                } else {
                    try expect(false, "Unexpected error: \(err)")
                }
            }

            // Simulated unavailable local provider must NOT fall back to OpenAI even if OpenAI has a key.
            let unavailableMock = MockAIProvider(availability: .unavailable(reason: "Model offline"))
            let openAIWithKey = OpenAIRealtimeProvider(apiKeyProvider: { "sk-test-123" })
            let isolatedRegistry = AIProviderRegistry(providers: [unavailableMock, openAIWithKey])
            do {
                _ = try isolatedRegistry.resolveActiveProvider(id: .mock)
                try expect(false, "Unavailable local provider must throw rather than falling back to cloud")
            } catch let err as AIProviderError {
                if case .providerUnavailable = err {
                    // expected
                } else {
                    try expect(false, "Expected providerUnavailable, got \(err)")
                }
            }
        }

        await runner.add("MockAIProvider: streaming deltas, tool execution, history, reset, and cancellation") {
            let mock = MockAIProvider(steps: [
                .toolThenText(tool: "get_system_greeting", argsJSON: "{\"target\":\"Jarvis\"}", reply: "Greeting complete."),
                .text("Slow streaming reply that will be cancelled", delayMs: 60)
            ])
            let executor = SampleToolExecutor()
            let session = try mock.makeSession(
                configuration: AISessionConfiguration(
                    instructions: "Be concise.",
                    languageCode: "en-US",
                    toolExecutor: executor
                )
            )

            var sawToolStart = false
            var sawDelta = false
            var finalResp: AIResponse?
            for try await event in session.streamResponse(to: AIUserTurn(text: "Run greeting", languageCode: "en-US")) {
                switch event {
                case .toolCallStarted(let name, _):
                    if name == "get_system_greeting" { sawToolStart = true }
                case .textDelta:
                    sawDelta = true
                case .completed(let resp):
                    finalResp = resp
                default:
                    break
                }
            }

            try expect(sawToolStart, "Expected toolCallStarted event")
            try expect(sawDelta, "Expected textDelta event")
            try expectEqual(finalResp?.text, "Greeting complete.")
            try expectEqual(finalResp?.executedTools, ["get_system_greeting"])

            let history = await session.history()
            try expect(history.count == 4, "Expected system + user + tool + assistant in history, got \(history.count)")

            // Test mid-stream cancellation
            let stream = session.streamResponse(to: AIUserTurn(text: "Cancel me", languageCode: "en-US"))
            var chunksBeforeCancel = 0
            do {
                for try await event in stream {
                    if case .textDelta = event {
                        chunksBeforeCancel += 1
                        await session.cancel()
                    }
                }
            } catch let err as AIProviderError {
                try expectEqual(err, .cancelled)
            }
            try expect(chunksBeforeCancel >= 1, "Should receive at least 1 chunk before cancellation")

            await session.reset()
            let resetHistory = await session.history()
            try expectEqual(resetHistory.count, 1, "Reset should retain only system prompt")
        }

        await runner.add("AppleIntelligenceProvider: live availability, capabilities, EN/ES streaming, structured output, and native tool calling") {
            let provider = AppleIntelligenceProvider()
            let caps = provider.capabilities
            try expect(caps.isLocalOnDevice, "Apple Intelligence must be local on-device")
            try expect(!caps.requiresAPIKey, "Apple Intelligence must not require API key")
            try expect(!caps.supportsImageInput, "FoundationModels text/structured modality check")
            try expect(caps.maxContextTokens >= 4096, "Expected >= 4096 context window")

            let avail = provider.checkAvailability()
            guard avail.isAvailable else {
                print("    (Apple Intelligence unavailable on this host: \(avail.summaryText) — skipping live inference)")
                return
            }

            try expect(provider.supportsLanguage("en-US"), "Must support en-US")
            try expect(provider.supportsLanguage("es-ES"), "Must support es-ES")
            try expect(!provider.supportsLanguage("tlh-KL"), "Klingon locale must report unsupported")

            let executor = SampleToolExecutor()
            let session = try provider.makeSession(
                configuration: AISessionConfiguration(
                    instructions: "You are Jarvis, a concise macOS voice assistant. Keep answers under 15 words.",
                    languageCode: "en-US",
                    maxResponseTokens: 120,
                    toolExecutor: executor
                )
            )
            await session.prewarm()

            // 1. Streaming English response + tool call
            var streamedSnapshots = 0
            var completed: AIResponse?
            for try await event in session.streamResponse(
                to: AIUserTurn(text: "Call get_system_greeting with target 'Mac' and tell me the greeting.", languageCode: "en-US")
            ) {
                if case .textSnapshot = event { streamedSnapshots += 1 }
                if case .completed(let r) = event { completed = r }
            }
            try expect(streamedSnapshots >= 1, "Expected streaming text snapshots from Apple Intelligence")
            try expect(!(completed?.text.isEmpty ?? true), "Expected non-empty response")
            let recordedCalls = await executor.calls
            try expect(!recordedCalls.isEmpty, "Expected BridgedFoundationTool to be invoked by Apple Intelligence")

            // 2. Spanish response check
            let esResp = try await session.respond(
                to: AIUserTurn(text: "Responde en tres palabras en español: ¿estás listo?", languageCode: "es-ES")
            )
            try expect(!esResp.text.isEmpty, "Expected non-empty Spanish response")

            // 3. Structured generation check
            if let appleSession = session as? AppleIntelligenceSession {
                let analysis = try await appleSession.generateStructured(
                    prompt: "User asked: Open Safari",
                    as: StructuredCommandAnalysis.self
                )
                try expect(!analysis.category.isEmpty, "Expected structured category")
                try expect(!analysis.briefAnswer.isEmpty, "Expected structured briefAnswer")
            }

            // 4. Unsupported language check
            do {
                _ = try await session.respond(to: AIUserTurn(text: "Hello", languageCode: "tlh-KL"))
                try expect(false, "Unsupported language must throw unsupportedLanguage")
            } catch let err as AIProviderError {
                if case .unsupportedLanguage = err {
                    // expected
                } else {
                    try expect(false, "Expected unsupportedLanguage, got \(err)")
                }
            }
        }
    }
}
