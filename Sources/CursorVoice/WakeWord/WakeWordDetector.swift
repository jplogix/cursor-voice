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
    private var useOnDeviceRecognition = true
    private var settleTimer: Timer?
    private var matchDeadlineTimer: Timer?
    private var vadHangoverTimer: Timer?
    private var pendingMatch: WakePhraseMatch?
    private var levelFrameCounter: Int = 0

    // Acoustic VAD pre-gate state (keeps standby CPU < 1% during silence while preserving leading syllables)
    private let vadLock = NSLock()
    private var preRollBuffers: [AVAudioPCMBuffer] = []
    private let maxPreRollBuffers = 6
    private var isSpeechBurstActive = false
    private var activeBurstStartTime: Date?
    /// Normalized RMS threshold (0..1, where rmsLevel multiplies raw RMS by 6.0).
    private let vadActivationLevel: Float = 0.032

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
        teardownActiveSpeechTask()
        vadLock.lock()
        preRollBuffers.removeAll()
        isSpeechBurstActive = false
        activeBurstStartTime = nil
        vadLock.unlock()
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
        useOnDeviceRecognition = useOnDevice

        let input = engine.inputNode
        applyPreferredInputDevice(on: input)

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.spinUp() }
            return
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.processAudioTapBuffer(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            NSLog("WakeWord: audio engine failed to start: \(error.localizedDescription)")
            input.removeTap(onBus: 0)
            return
        }

        isRunning = true
    }

    private func processAudioTapBuffer(_ buffer: AVAudioPCMBuffer) {
        let lvl = Self.rmsLevel(buffer: buffer)
        levelFrameCounter += 1
        if levelFrameCounter >= 3 {
            levelFrameCounter = 0
            onInputLevel?(lvl)
        }

        guard let copy = Self.copyBuffer(buffer) else { return }

        vadLock.lock()
        let currentlyActive = isSpeechBurstActive
        if !currentlyActive {
            if lvl >= vadActivationLevel {
                isSpeechBurstActive = true
                activeBurstStartTime = Date()
                let preRoll = preRollBuffers
                preRollBuffers.removeAll()
                vadLock.unlock()

                DispatchQueue.main.async { [weak self] in
                    self?.startRecognitionBurst(preRoll: preRoll, firstBuffer: copy)
                }
                return
            } else {
                preRollBuffers.append(copy)
                if preRollBuffers.count > maxPreRollBuffers {
                    preRollBuffers.removeFirst(preRollBuffers.count - maxPreRollBuffers)
                }
                vadLock.unlock()
                return
            }
        }
        let burstAge = activeBurstStartTime.map { Date().timeIntervalSince($0) } ?? 0
        vadLock.unlock()

        request?.append(copy)

        if lvl >= vadActivationLevel {
            DispatchQueue.main.async { [weak self] in
                self?.refreshVADHangover(burstAge: burstAge)
            }
        }
    }

    private func startRecognitionBurst(preRoll: [AVAudioPCMBuffer], firstBuffer: AVAudioPCMBuffer) {
        guard isRunning, let rec = recognizer, rec.isAvailable else {
            endRecognitionBurst()
            return
        }

        teardownActiveSpeechTask()

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = useOnDeviceRecognition
        req.contextualStrings = Array(Set([phrase, "oye jarvis", "hey jarvis"] + phraseTokens))
        req.addsPunctuation = false
        request = req

        for b in preRoll { req.append(b) }
        req.append(firstBuffer)

        refreshVADHangover(burstAge: 0)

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
            if error != nil {
                DispatchQueue.main.async {
                    if let confirmed = self.pendingMatch {
                        self.fireConfirmedMatch(confirmed)
                    } else {
                        self.endRecognitionBurst()
                    }
                }
            }
        }
    }

    private func refreshVADHangover(burstAge: TimeInterval) {
        guard isRunning else { return }
        // Rotate recognition burst if continuous room audio exceeds 45s without matching.
        if burstAge > 45, pendingMatch == nil {
            endRecognitionBurst()
            return
        }
        vadHangoverTimer?.invalidate()
        vadHangoverTimer = Timer.scheduledTimer(withTimeInterval: 2.4, repeats: false) { [weak self] _ in
            guard let self, self.pendingMatch == nil else { return }
            self.endRecognitionBurst()
        }
    }

    private func endRecognitionBurst() {
        vadHangoverTimer?.invalidate()
        vadHangoverTimer = nil
        teardownActiveSpeechTask()
        vadLock.lock()
        isSpeechBurstActive = false
        activeBurstStartTime = nil
        vadLock.unlock()
    }

    private func teardownActiveSpeechTask() {
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
    }

    private static func copyBuffer(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let dst = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameLength) else {
            return nil
        }
        dst.frameLength = src.frameLength
        let channels = Int(src.format.channelCount)
        let frames = Int(src.frameLength)
        if let srcFloat = src.floatChannelData, let dstFloat = dst.floatChannelData {
            for ch in 0..<channels {
                memcpy(dstFloat[ch], srcFloat[ch], frames * MemoryLayout<Float>.size)
            }
            return dst
        }
        if let srcInt16 = src.int16ChannelData, let dstInt16 = dst.int16ChannelData {
            for ch in 0..<channels {
                memcpy(dstInt16[ch], srcInt16[ch], frames * MemoryLayout<Int16>.size)
            }
            return dst
        }
        return nil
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
        vadHangoverTimer?.invalidate(); vadHangoverTimer = nil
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
