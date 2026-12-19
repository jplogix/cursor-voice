import Foundation

enum AudioAndStateMachineTests {
    static func register(into runner: TestSuiteRunner) async {
        await runner.add("AssistantStateMachine: validates legal 7-state lifecycle and mic transparency flags") {
            let sm = await MainActor.run { AssistantStateMachine(initialState: .standby) }

            let initial = await MainActor.run { sm.state }
            try expectEqual(initial, .standby)

            // Valid voice turn lifecycle: standby -> listening -> processing -> executingAction -> speaking -> listening (follow-up) -> standby
            let ok1 = await MainActor.run { sm.transition(to: .listening) }
            try expect(ok1, "standby -> listening should succeed")
            let micDuringListen = await MainActor.run { sm.isMicrophoneCapturing }
            try expect(micDuringListen, "Microphone flag must be true during listening")

            let ok2 = await MainActor.run { sm.transition(to: .processing) }
            try expect(ok2, "listening -> processing should succeed")
            let micDuringProc = await MainActor.run { sm.isMicrophoneCapturing }
            try expect(!micDuringProc, "Microphone flag must be false during processing")

            let ok3 = await MainActor.run { sm.transition(to: .executingAction("open_app")) }
            try expect(ok3, "processing -> executingAction should succeed")

            let ok4 = await MainActor.run { sm.transition(to: .speaking) }
            try expect(ok4, "executingAction -> speaking should succeed")
            let micDuringSpeak = await MainActor.run { sm.isMicrophoneCapturing }
            try expect(!micDuringSpeak, "Microphone flag must be false during speaking (prevents self-trigger)")

            // Follow-up window: speaking -> listening -> standby
            let ok5 = await MainActor.run { sm.transition(to: .listening) }
            try expect(ok5, "speaking -> listening (follow-up) should succeed")

            let ok6 = await MainActor.run { sm.transition(to: .standby) }
            try expect(ok6, "listening -> standby (follow-up timeout) should succeed")

            // Disabled state rejects direct jump to executingAction
            _ = await MainActor.run { sm.transition(to: .disabled) }
            let invalid = await MainActor.run { sm.transition(to: .executingAction("open_app")) }
            try expect(!invalid, "disabled -> executingAction must be rejected")

            // Suspension flag turns off standby mic transparency
            _ = await MainActor.run { sm.transition(to: .standby) }
            await MainActor.run { sm.setListeningSuspended(true) }
            let micWhenSuspended = await MainActor.run { sm.isMicrophoneCapturing }
            try expect(!micWhenSuspended, "Suspended standby must report mic inactive")
        }

        await runner.add("WakeWordDetector: matches 'Hey Jarvis' / 'Oye Jarvis', extracts trailing command, and rejects single ambient words") {
            let tokens = WakeWordDetector.tokenize("Hey Jarvis")
            try expectEqual(tokens, ["hey", "jarvis"])

            // Exact wake phrase only
            let m1 = WakeWordDetector.matchWakePhrase(in: "Hey Jarvis", phraseTokens: tokens)
            try expect(m1 != nil, "Must match 'Hey Jarvis'")
            try expectEqual(m1?.trailingCommand, "")

            // Continuous single-breath command
            let m2 = WakeWordDetector.matchWakePhrase(in: "Hey Jarvis, open Safari.", phraseTokens: tokens)
            try expect(m2 != nil, "Must match 'Hey Jarvis, open Safari.'")
            try expectEqual(m2?.trailingCommand, "open Safari")

            // Spanish greeting prefix variant
            let m3 = WakeWordDetector.matchWakePhrase(in: "Oye Jarvis pausa la música", phraseTokens: tokens)
            try expect(m3 != nil, "Must match Spanish 'Oye Jarvis'")
            try expectEqual(m3?.trailingCommand, "pausa la música")

            // Phonetic homophone tolerance
            let m4 = WakeWordDetector.matchWakePhrase(in: "hey jarves turn down the volume", phraseTokens: tokens)
            try expect(m4 != nil, "Must match phonetic 'hey jarves'")
            try expectEqual(m4?.trailingCommand, "turn down the volume")

            // Anti-false-trigger: bare word "Jarvis" in music/background conversation without greeting must NOT trigger 2-word wake phrase
            let falseTrigger = WakeWordDetector.matchWakePhrase(in: "I watched Iron Man and Jarvis was cool", phraseTokens: tokens)
            try expect(falseTrigger == nil, "Single ambient word 'Jarvis' without 'Hey' must not false-trigger")
        }

        await runner.add("NativeSpeechRecognizer & Synthesizer: EN/ES language auto-detection and TTS text sanitization") {
            let esDetected = NativeSpeechRecognizer.detectLanguageCode(
                for: "Explícame qué hace esta aplicación en mi pantalla",
                fallback: "en-US"
            )
            try expect(esDetected.hasPrefix("es"), "Expected Spanish detection, got \(esDetected)")

            let enDetected = NativeSpeechRecognizer.detectLanguageCode(
                for: "What application am I currently using on my Mac?",
                fallback: "es-ES"
            )
            try expect(enDetected.hasPrefix("en"), "Expected English detection, got \(enDetected)")

            let cleaned = NativeSpeechSynthesizer.cleanForSpeech("## **Safari** is `active`")
            try expectEqual(cleaned, "Safari is active")

            let voices = NativeSpeechSynthesizer.availableEnglishAndSpanishVoices()
            try expect(!voices.isEmpty, "Expected installed English/Spanish system voices")
        }
    }
}
