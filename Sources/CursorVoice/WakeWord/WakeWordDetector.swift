import Foundation
import Speech
import AVFoundation
import Accelerate
import CoreAudio

/// Result of matching a wake phrase against a live partial transcript.
struct WakePhraseMatch: Equatable, Sendable {
    let matchedPhrase: String
    /// Any words spoken immediately after the wake phrase in the same breath
    /// (e.g. "Hey Jarvis, open Safari" -> trailingCommand == "open Safari").
    let trailingCommand: String
}

/// On-device wake-phrase detector using `SFSpeechRecognizer` + `AVAudioEngine`.
///
/// Privacy & pro-audio guarantees:
/// - Never logs or saves background transcripts while waiting in Standby.
/// - Forces on-device recognition (`requiresOnDeviceRecognition = true`) in Local Mode.
/// - Binds to the selected CoreAudio input UID without mutating hardware sample rate or buffer size.
/// - Supports single-breath commands ("Hey Jarvis, open Safari") as well as pause-after-wake ("Hey Jarvis" … "Open Safari").
final class WakeWordDetector {
    /// Fired when the wake phrase is confirmed. `trailingCommand` is non-empty if
    /// the user continued speaking their command in the same utterance.
    var onDetect: ((String) -> Void)?
    var onInputLevel: ((Float) -> Void)?
    var onStatusNote: ((String?) -> Void)?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    private var phrase: String = "hey jarvis"
    private var phraseTokens: [String] = ["hey", "jarvis"]
    var preferredInputUID: String?
    var localeIdentifier: String = "en-US"
    var strictOnDevice: Bool = true

    private(set) var isRunning = false
    private var restartTimer: Timer?
    private var settleTimer: Timer?
    private var matchDeadlineTimer: Timer?
    private var pendingMatch: WakePhraseMatch?
    private var levelFrameCounter: Int = 0

    func start(phrase: String,
               localeIdentifier: String = "en-US",
               preferredInputUID: String? = nil,
               strictOnDevice: Bool = true) {
        let normalized = Self.normalizePhrase(phrase.isEmpty ? "Hey Jarvis" : phrase)
        self.phrase = normalized
        self.phraseTokens = Self.tokenize(normalized)
        self.localeIdentifier = localeIdentifier
        self.preferredInputUID = preferredInputUID
        self.strictOnDevice = strictOnDevice

        SFSpeechRecognizer.requestAuthorization { [weak self] speechStatus in
            guard speechStatus == .authorized else {
                NSLog("WakeWord: speech recognition not authorized (\(speechStatus.rawValue))")
                DispatchQueue.main.async {
                    self?.onStatusNote?("Speech Recognition permission is required for wake-word activation.")
                }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { micGranted in
                guard micGranted else {
                    DispatchQueue.main.async {
                        self?.onStatusNote?("Microphone permission is required for wake-word activation.")
                    }
                    return
                }
                DispatchQueue.main.async { self?.spinUp() }
            }
        }
    }

    func stop() {
        isRunning = false
        invalidateTimers()
        pendingMatch = nil
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        onInputLevel?(0)
    }

    // MARK: - Pure Matching Logic (Unit-Testable)

    static func normalizePhrase(_ raw: String) -> String {
        raw.lowercased()
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tokenize(_ raw: String) -> [String] {
        normalizePhrase(raw)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Checks whether `transcript` contains `phraseTokens` in sequence (allowing
    /// minor homophone / edit-distance-1 variations on longer tokens, plus Spanish
    /// "oye" as an equivalent prefix for "hey").
    ///
    /// Unlike upstream, multi-word wake phrases require ALL tokens in order so a
    /// single ambient word in music or conversation cannot false-trigger activation.
    static func matchWakePhrase(in transcript: String, phraseTokens: [String]) -> WakePhraseMatch? {
        guard !phraseTokens.isEmpty else { return nil }

        // Tokenize preserving original character ranges so we can slice any trailing command cleanly.
        var originalWords: [(norm: String, range: Range<String.Index>)] = []
        var idx = transcript.startIndex
        while idx < transcript.endIndex {
            while idx < transcript.endIndex && !transcript[idx].isLetter && !transcript[idx].isNumber {
                idx = transcript.index(after: idx)
            }
            let start = idx
            while idx < transcript.endIndex && (transcript[idx].isLetter || transcript[idx].isNumber) {
                idx = transcript.index(after: idx)
            }
            if start < idx {
                let slice = String(transcript[start..<idx])
                let norm = normalizePhrase(slice)
                if !norm.isEmpty {
                    originalWords.append((norm, start..<idx))
                }
            }
        }

        guard originalWords.count >= phraseTokens.count else { return nil }

        // Search for contiguous (or max-1-filler-gap) ordered match of phraseTokens.
        for startPos in 0...(originalWords.count - phraseTokens.count) {
            var tokenIndex = 0
            var wordPos = startPos
            var gapsUsed = 0
            var lastMatchedWordIndex = startPos

            while wordPos < originalWords.count && tokenIndex < phraseTokens.count {
                if tokensMatch(spoken: originalWords[wordPos].norm, target: phraseTokens[tokenIndex], isLeadingGreeting: tokenIndex == 0) {
                    lastMatchedWordIndex = wordPos
                    tokenIndex += 1
                    wordPos += 1
                } else if tokenIndex > 0 && gapsUsed < 1 {
                    gapsUsed += 1
                    wordPos += 1
                } else {
                    break
                }
            }

            if tokenIndex == phraseTokens.count {
                let matchStart = originalWords[startPos].range.lowerBound
                let matchEnd = originalWords[lastMatchedWordIndex].range.upperBound
                let matchedStr = String(transcript[matchStart..<matchEnd])

                let trailingRaw = String(transcript[matchEnd...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                return WakePhraseMatch(matchedPhrase: matchedStr, trailingCommand: trailingRaw)
            }
        }

        return nil
    }

    private static func tokensMatch(spoken: String, target: String, isLeadingGreeting: Bool) -> Bool {
        if spoken == target { return true }
        // Bilingual convenience: treat "hey" / "oye" / "ey" / "hi" equivalently on the greeting token.
        if isLeadingGreeting && ["hey", "oye", "ey"].contains(target) {
            if ["hey", "oye", "ey", "hi"].contains(spoken) { return true }
        }
        // Common phonetic transcriptions of "jarvis"
        if target == "jarvis" && ["jarves", "jarviz", "harvis", "charvis", "yarvis"].contains(spoken) {
            return true
        }
        guard target.count >= 4, spoken.count >= 3 else { return false }
        return levenshtein(spoken, target) <= 1
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        if abs(s.count - t.count) > 1 { return 2 }
        var prev = Array(0...t.count)
        var cur = [Int](repeating: 0, count: t.count + 1)
        for i in 1...max(1, s.count) {
            guard i <= s.count else { break }
            cur[0] = i
            for j in 1...max(1, t.count) {
                guard j <= t.count else { break }
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                cur[j] = Swift.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return prev[t.count]
    }

    // MARK: - Audio & Recognition Lifecycle

    private func spinUp() {
        guard !isRunning else { return }
        guard let resolved = resolveRecognizer() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.spinUp() }
            return
        }

        let (rec, useOnDevice) = resolved
        recognizer = rec

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = useOnDevice
        req.contextualStrings = Array(Set([phrase, "oye jarvis", "hey jarvis"] + phraseTokens))
        req.addsPunctuation = false
        request = req

        let input = engine.inputNode
        applyPreferredInputDevice(on: input)

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.spinUp() }
            return
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            req.append(buffer)
            guard let self else { return }
            // Throttle standby RMS callbacks (~10 Hz) to keep idle CPU well below 2%.
            self.levelFrameCounter += 1
            if self.levelFrameCounter >= 4 {
                self.levelFrameCounter = 0
                let lvl = Self.rmsLevel(buffer: buffer)
                self.onInputLevel?(lvl)
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            NSLog("WakeWord: audio engine failed to start: \(error.localizedDescription)")
            input.removeTap(onBus: 0)
            return
        }

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                // Privacy rule: inspect transiently in memory ONLY; never log or persist background speech.
                let transientText = result.bestTranscription.formattedString
                if let match = Self.matchWakePhrase(in: transientText, phraseTokens: self.phraseTokens) {
                    DispatchQueue.main.async {
                        self.handleCandidateMatch(match, isFinal: result.isFinal)
                    }
                }
            }
            if let error {
                let nsErr = error as NSError
                // Codes 1110 (no speech) and 203/216 (cancel/retry) are normal standby rotations.
                if ![1110, 203, 216, 301].contains(nsErr.code) {
                    NSLog("WakeWord: cycling after code \(nsErr.code)")
                }
                DispatchQueue.main.async {
                    if let confirmed = self.pendingMatch {
                        self.fireConfirmedMatch(confirmed)
                    } else if self.isRunning {
                        self.cycle()
                    }
                }
            }
        }

        isRunning = true
        // Rotate recognition buffer every 50s so transient memory stays tiny and hits no 60s task ceiling.
        restartTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: true) { [weak self] _ in
            guard let self, self.pendingMatch == nil else { return }
            self.cycle()
        }
    }

    private func handleCandidateMatch(_ match: WakePhraseMatch, isFinal: Bool) {
        guard isRunning else { return }
        let isFirstSighting = (pendingMatch == nil)
        pendingMatch = match

        if isFinal {
            fireConfirmedMatch(match)
            return
        }

        // Wait a short settle window:
        // - If user paused after "Hey Jarvis" (trailingCommand.isEmpty): 0.48s -> sub-second wake!
        // - If user continued speaking ("Hey Jarvis, open Safari"): 0.78s after their last word so
        //   the entire single-breath command arrives intact.
        settleTimer?.invalidate()
        let waitInterval: TimeInterval = match.trailingCommand.isEmpty ? 0.48 : 0.78
        settleTimer = Timer.scheduledTimer(withTimeInterval: waitInterval, repeats: false) { [weak self] _ in
            guard let self, let finalMatch = self.pendingMatch else { return }
            self.fireConfirmedMatch(finalMatch)
        }

        // Hard ceiling (4.5s) from initial wake sighting so continuous background noise cannot stall firing.
        if isFirstSighting {
            matchDeadlineTimer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: false) { [weak self] _ in
                guard let self, let finalMatch = self.pendingMatch else { return }
                self.fireConfirmedMatch(finalMatch)
            }
        }
    }

    private func fireConfirmedMatch(_ match: WakePhraseMatch) {
        invalidateTimers()
        pendingMatch = nil
        let trailing = match.trailingCommand
        NSLog("WakeWord: activated (hasTrailingCommand=\(!trailing.isEmpty))")
        stop()
        onDetect?(trailing)
    }

    private func resolveRecognizer() -> (SFSpeechRecognizer, Bool)? {
        let primary = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
        if let primary, primary.isAvailable {
            if primary.supportsOnDeviceRecognition {
                onStatusNote?(nil)
                return (primary, true)
            }
            if !strictOnDevice {
                return (primary, false)
            }
        }

        // Strict local privacy fallback: use en-US on-device recognizer for "Hey Jarvis" spotting
        // rather than transmitting background audio to cloud servers.
        if let fallback = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
           fallback.isAvailable,
           fallback.supportsOnDeviceRecognition {
            if localeIdentifier != "en-US" {
                onStatusNote?("Using on-device English model for wake phrase '\(phrase)' (download offline \(localeIdentifier) speech in System Settings → Keyboard → Dictation for offline \(localeIdentifier) dictation).")
            } else {
                onStatusNote?(nil)
            }
            return (fallback, true)
        }

        return nil
    }

    private func applyPreferredInputDevice(on input: AVAudioInputNode) {
        guard let uid = preferredInputUID, !uid.isEmpty,
              let deviceID = AudioDevices.deviceID(forUID: uid),
              let au = input.audioUnit else { return }
        var dev = deviceID
        let status = AudioUnitSetProperty(
            au,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &dev,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            NSLog("WakeWord: failed to bind input device \(uid) (\(status)) — using system default")
        }
    }

    private func invalidateTimers() {
        restartTimer?.invalidate(); restartTimer = nil
        settleTimer?.invalidate(); settleTimer = nil
        matchDeadlineTimer?.invalidate(); matchDeadlineTimer = nil
    }

    private func cycle() {
        let savedPhrase = phrase
        let savedLocale = localeIdentifier
        let savedUID = preferredInputUID
        let savedStrict = strictOnDevice
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.phrase = savedPhrase
            self.phraseTokens = Self.tokenize(savedPhrase)
            self.localeIdentifier = savedLocale
            self.preferredInputUID = savedUID
            self.strictOnDevice = savedStrict
            self.spinUp()
        }
    }

    private static func rmsLevel(buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let ptr = buffer.floatChannelData?[0] else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(ptr, 1, &rms, vDSP_Length(frames))
        return min(1.0, rms * 6.0)
    }
}
