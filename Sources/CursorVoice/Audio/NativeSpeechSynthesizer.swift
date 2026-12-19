import Foundation
import AVFoundation
import NaturalLanguage

/// Voice metadata for Settings picker (English & Spanish voices).
struct SystemSpeechVoiceInfo: Identifiable, Hashable, Sendable {
    let id: String        // AVSpeechSynthesisVoice.identifier
    let name: String
    let language: String
    let qualityLabel: String

    var displayLabel: String {
        qualityLabel.isEmpty ? "\(name) (\(language))" : "\(name) (\(language) · \(qualityLabel))"
    }
}

/// Native on-device text-to-speech synthesizer powered by `AVSpeechSynthesizer`.
///
/// Supports:
/// - English and Spanish voice selection + automatic per-response language matching
/// - Configurable speech rate
/// - Animated output-level pulse for `OrbView` while speaking
/// - Immediate cancellation/interruption (`stopImmediately()`)
/// - Post-speech acoustic tail settle so the microphone never picks up speaker reverb
@MainActor
final class NativeSpeechSynthesizer: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var pulseTimer: Timer?
    private var wasInterrupted = false

    var onOutputLevel: ((Float) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool {
        synthesizer.isSpeaking
    }

    /// Lists installed English and Spanish `AVSpeechSynthesisVoice` voices for the Settings picker.
    nonisolated static func availableEnglishAndSpanishVoices() -> [SystemSpeechVoiceInfo] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("en") || $0.language.lowercased().hasPrefix("es") }
            .map { v in
                let q: String
                switch v.quality {
                case .premium:  q = "Premium"
                case .enhanced: q = "Enhanced"
                default:        q = ""
                }
                return SystemSpeechVoiceInfo(
                    id: v.identifier,
                    name: v.name,
                    language: v.language,
                    qualityLabel: q
                )
            }
            .sorted {
                if $0.language != $1.language { return $0.language < $1.language }
                return $0.name < $1.name
            }
    }

    /// Speaks `text` aloud and returns `true` if spoken to completion, or `false` if interrupted.
    @discardableResult
    func speak(_ text: String,
               preferredVoiceIdentifier: String? = nil,
               fallbackLanguageCode: String = "en-US",
               rate: Float = AVSpeechUtteranceDefaultSpeechRate) async -> Bool {
        let cleaned = Self.cleanForSpeech(text)
        guard !cleaned.isEmpty else { return true }

        stopImmediately()
        wasInterrupted = false

        let resolvedLang = NativeSpeechRecognizer.detectLanguageCode(for: cleaned, fallback: fallbackLanguageCode)
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = Self.selectVoice(
            preferredIdentifier: preferredVoiceIdentifier,
            targetLanguageCode: resolvedLang
        )
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
        utterance.pitchMultiplier = 1.0
        utterance.postUtteranceDelay = 0.05

        startPulse()

        let completedNormally = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            self.continuation = cont
            self.synthesizer.speak(utterance)
        }

        stopPulse()

        // Acoustic guard: allow room speaker echo to decay before reopening the mic
        // so the assistant never hears or reacts to the tail of its own voice.
        if completedNormally {
            try? await Task.sleep(nanoseconds: 180_000_000)
        }
        return completedNormally
    }

    /// Immediately stops spoken output (barge-in, hotkey cancel, or emergency stop).
    func stopImmediately() {
        wasInterrupted = true
        stopPulse()
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if let cont = continuation {
            continuation = nil
            cont.resume(returning: false)
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.stopPulse()
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(returning: !self.wasInterrupted)
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.stopPulse()
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(returning: false)
            }
        }
    }

    // MARK: - Helpers

    private static func selectVoice(preferredIdentifier: String?, targetLanguageCode: String) -> AVSpeechSynthesisVoice? {
        let targetPrefix = String(targetLanguageCode.prefix(2)).lowercased()

        // Honor the user's explicit voice choice if it matches the language being spoken.
        if let id = preferredIdentifier, !id.isEmpty,
           let chosen = AVSpeechSynthesisVoice(identifier: id),
           chosen.language.lowercased().hasPrefix(targetPrefix) {
            return chosen
        }

        // Pick highest-quality installed voice matching the target locale or language prefix.
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(targetPrefix)
        }
        if let exactBest = candidates
            .filter({ $0.language.caseInsensitiveCompare(targetLanguageCode) == .orderedSame })
            .max(by: { $0.quality.rawValue < $1.quality.rawValue }) {
            return exactBest
        }
        if let langBest = candidates.max(by: { $0.quality.rawValue < $1.quality.rawValue }) {
            return langBest
        }
        return AVSpeechSynthesisVoice(language: targetLanguageCode)
    }

    /// Strips markdown formatting symbols so TTS doesn't read asterisks or backticks aloud.
    nonisolated static func cleanForSpeech(_ raw: String) -> String {
        raw.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "### ", with: "")
            .replacingOccurrences(of: "## ", with: "")
            .replacingOccurrences(of: "# ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startPulse() {
        stopPulse()
        var tick: Double = 0
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.synthesizer.isSpeaking else { return }
                tick += 0.42
                let wave = Float(0.32 + 0.25 * abs(sin(tick)) + 0.12 * abs(cos(tick * 1.7)))
                self.onOutputLevel?(wave)
            }
        }
    }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        onOutputLevel?(0)
    }
}
