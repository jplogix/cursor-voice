import Foundation
import Speech
import AVFoundation
import Accelerate
import CoreAudio
import NaturalLanguage

/// Outcome of a single spoken turn capture in `NativeSpeechRecognizer`.
enum SpeechCaptureOutcome: Equatable, Sendable {
    case recognized(text: String, detectedLanguageCode: String)
    case noSpeechTimeout
    case cancelled
    case offlineAssetMissing(locale: String)
    case failure(String)
}

/// Captures a single user voice request (or follow-up turn) with:
/// - Configurable English (`en-US`) / Spanish (`es-ES`, `es-MX`) locale
/// - Optional automatic EN/ES language detection (`NLLanguageRecognizer`)
/// - CoreAudio microphone selection without altering hardware sample rate or buffer size
/// - Voice Activity Detection (VAD) + automatic end-of-speech silence detection
/// - Strict on-device recognition enforcement in Local Mode
@MainActor
final class NativeSpeechRecognizer {
    var onPartialTranscript: ((String) -> Void)?
    var onInputLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    private var initialTimeoutTimer: Timer?
    private var endOfSpeechTimer: Timer?
    private var maxDurationTimer: Timer?

    private var continuation: CheckedContinuation<SpeechCaptureOutcome, Never>?
    private var latestTranscript: String = ""
    private var activeLocale: String = "en-US"
    private var autoDetectLanguage: Bool = true
    private var hasHeardSpeech = false
    private(set) var isListening = false

    /// Inspects whether the given locale has an offline on-device Speech model installed.
    nonisolated static func supportsOnDevice(localeIdentifier: String) -> Bool {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) else {
            return false
        }
        return rec.supportsOnDeviceRecognition
    }

    /// Detects whether a recognized utterance is Spanish or English using `NLLanguageRecognizer`.
    nonisolated static func detectLanguageCode(for text: String, fallback: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return fallback }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageHints = [.english: 0.5, .spanish: 0.5]
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        if let esConf = hypotheses[.spanish], esConf >= 0.58 {
            return fallback.lowercased().hasPrefix("es") ? fallback : "es-ES"
        }
        if let enConf = hypotheses[.english], enConf >= 0.58 {
            return fallback.lowercased().hasPrefix("en") ? fallback : "en-US"
        }
        return fallback
    }

    /// Starts listening for one spoken turn and suspends until end-of-speech, timeout, or cancellation.
    func listenForSingleTurn(
        localeIdentifier: String,
        preferredInputUID: String?,
        strictOnDevice: Bool,
        autoDetectLanguage: Bool = true,
        initialSilenceTimeout: TimeInterval = 6.0,
        endOfSpeechSilence: TimeInterval = 1.15,
        maxTurnDuration: TimeInterval = 25.0
    ) async -> SpeechCaptureOutcome {
        cancel()

        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return .failure("Speech Recognition permission is not granted.")
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return .failure("Microphone permission is not granted.")
        }

        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)), rec.isAvailable else {
            return .failure("Speech recognizer for \(localeIdentifier) is unavailable.")
        }

        if strictOnDevice && !rec.supportsOnDeviceRecognition {
            return .offlineAssetMissing(locale: localeIdentifier)
        }

        self.recognizer = rec
        self.activeLocale = localeIdentifier
        self.autoDetectLanguage = autoDetectLanguage
        self.latestTranscript = ""
        self.hasHeardSpeech = false

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = strictOnDevice ? true : rec.supportsOnDeviceRecognition
        req.addsPunctuation = true
        self.request = req

        let input = engine.inputNode
        applyPreferredInputDevice(uid: preferredInputUID, on: input)

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return .failure("Selected microphone returned an invalid audio format.")
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            req.append(buffer)
            let lvl = Self.rmsLevel(buffer: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                self.onInputLevel?(lvl)
                // Acoustic VAD signal: reset initial timeout if voice energy exceeds threshold.
                if lvl > 0.14 && !self.hasHeardSpeech {
                    self.hasHeardSpeech = true
                    self.initialTimeoutTimer?.invalidate()
                    self.scheduleEndOfSpeechTimer(seconds: endOfSpeechSilence * 1.6)
                }
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return .failure("Could not start microphone capture: \(error.localizedDescription)")
        }

        isListening = true

        return await withCheckedContinuation { (cont: CheckedContinuation<SpeechCaptureOutcome, Never>) in
            self.continuation = cont

            // 1. Initial silence timeout (e.g. user didn't speak or follow-up window expired).
            self.initialTimeoutTimer = Timer.scheduledTimer(withTimeInterval: initialSilenceTimeout, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening else { return }
                    if self.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.finish(with: .noSpeechTimeout)
                    } else {
                        self.finalizeRecognizedText()
                    }
                }
            }

            // 2. Hard ceiling per turn so background noise can never keep mic open indefinitely.
            self.maxDurationTimer = Timer.scheduledTimer(withTimeInterval: maxTurnDuration, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening else { return }
                    if self.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.finish(with: .noSpeechTimeout)
                    } else {
                        self.finalizeRecognizedText()
                    }
                }
            }

            // 3. Recognition task
            self.task = rec.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening else { return }
                    if let result {
                        let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            self.hasHeardSpeech = true
                            self.initialTimeoutTimer?.invalidate()
                            self.latestTranscript = text
                            self.onPartialTranscript?(text)
                            if result.isFinal {
                                self.finalizeRecognizedText()
                                return
                            }
                            self.scheduleEndOfSpeechTimer(seconds: endOfSpeechSilence)
                        }
                    }
                    if let error {
                        let nsErr = error as NSError
                        if !self.latestTranscript.isEmpty {
                            self.finalizeRecognizedText()
                        } else if nsErr.code == 1110 || nsErr.code == 203 {
                            self.finish(with: .noSpeechTimeout)
                        } else if nsErr.code == 216 || nsErr.code == 301 {
                            self.finish(with: .cancelled)
                        } else {
                            self.finish(with: .failure(nsErr.localizedDescription))
                        }
                    }
                }
            }
        }
    }

    /// Stops recording early and finalizes whatever speech has already been recognized (used for push-to-talk key release).
    func finishCurrentUtteranceNow() {
        guard isListening else { return }
        if latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finish(with: .noSpeechTimeout)
        } else {
            finalizeRecognizedText()
        }
    }

    func cancel() {
        guard isListening || continuation != nil else {
            teardownAudio()
            return
        }
        finish(with: .cancelled)
    }

    // MARK: - Helpers

    private func scheduleEndOfSpeechTimer(seconds: TimeInterval) {
        endOfSpeechTimer?.invalidate()
        endOfSpeechTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                if self.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.finish(with: .noSpeechTimeout)
                } else {
                    self.finalizeRecognizedText()
                }
            }
        }
    }

    private func finalizeRecognizedText() {
        let cleaned = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            finish(with: .noSpeechTimeout)
            return
        }
        let lang = autoDetectLanguage
            ? Self.detectLanguageCode(for: cleaned, fallback: activeLocale)
            : activeLocale
        finish(with: .recognized(text: cleaned, detectedLanguageCode: lang))
    }

    private func finish(with outcome: SpeechCaptureOutcome) {
        isListening = false
        teardownAudio()
        if let cont = continuation {
            continuation = nil
            cont.resume(returning: outcome)
        }
    }

    private func teardownAudio() {
        initialTimeoutTimer?.invalidate(); initialTimeoutTimer = nil
        endOfSpeechTimer?.invalidate(); endOfSpeechTimer = nil
        maxDurationTimer?.invalidate(); maxDurationTimer = nil

        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        onInputLevel?(0)
    }

    private func applyPreferredInputDevice(uid: String?, on input: AVAudioInputNode) {
        guard let uid, !uid.isEmpty,
              let deviceID = AudioDevices.deviceID(forUID: uid),
              let au = input.audioUnit else { return }
        var dev = deviceID
        _ = AudioUnitSetProperty(
            au,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &dev,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    nonisolated private static func rmsLevel(buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let ptr = buffer.floatChannelData?[0] else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(ptr, 1, &rms, vDSP_Length(frames))
        return min(1.0, rms * 6.0)
    }
}
