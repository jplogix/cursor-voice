import Foundation
import AppKit
import AVFoundation
import ServiceManagement
import Combine

struct HotkeySpec: Codable, Equatable {
    var keyCode: UInt32         // Carbon virtual key code
    var carbonModifiers: UInt32 // Carbon modifier bitmask

    // Default: ⌃⌥/ (control+option+slash) — rarely used by anything else.
    static let defaultSpec = HotkeySpec(keyCode: 44, // /
                                        carbonModifiers: 4096 | 2048) // controlKey | optionKey

    var displayString: String {
        var parts: [String] = []
        if carbonModifiers & 256 != 0 { parts.append("⌘") }   // cmdKey
        if carbonModifiers & 2048 != 0 { parts.append("⌥") }  // optionKey
        if carbonModifiers & 4096 != 0 { parts.append("⌃") }  // controlKey
        if carbonModifiers & 512 != 0 { parts.append("⇧") }   // shiftKey
        parts.append(Self.keyName(for: keyCode))
        return parts.joined()
    }

    static func keyName(for code: UInt32) -> String {
        switch code {
        case 49: return "Space"
        case 36: return "Return"
        case 53: return "Esc"
        case 51: return "⌫"
        case 48: return "⇥"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 44: return "/"
        case 27: return "-"
        case 24: return "="
        case 43: return ","
        case 47: return "."
        case 39: return "'"
        case 41: return ";"
        case 33: return "["
        case 30: return "]"
        case 42: return "\\"
        case 50: return "`"
        default: break
        }
        let map: [UInt32: String] = [
            0:"A",11:"B",8:"C",2:"D",14:"E",3:"F",5:"G",4:"H",34:"I",38:"J",
            40:"K",37:"L",46:"M",45:"N",31:"O",35:"P",12:"Q",15:"R",1:"S",17:"T",
            32:"U",9:"V",13:"W",7:"X",16:"Y",6:"Z",
            18:"1",19:"2",20:"3",21:"4",23:"5",22:"6",26:"7",28:"8",25:"9",29:"0"
        ]
        return map[code] ?? "Key\(code)"
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    // MARK: - Provider & Credentials
    @Published var selectedProvider: AIProviderID
    @Published var apiKey: String?
    @Published var model: String
    @Published var voice: String

    // MARK: - Assistant State & Wake Word
    @Published var assistantEnabled: Bool
    @Published var pauseListening: Bool
    @Published var wakeWordEnabled: Bool
    @Published var wakeWordPhrase: String
    @Published var hotkey: HotkeySpec
    /// Hotkey fallback mode: "toggle" or "pushToTalk".
    @Published var interactionMode: String

    // MARK: - Audio, Speech Recognition & Synthesis
    /// Core Audio UID of the chosen mic, or nil for the system default input.
    @Published var inputDeviceUID: String?
    /// Primary recognition locale ("en-US", "es-ES", "es-MX").
    @Published var recognitionLanguage: String
    /// Automatically detect spoken English vs Spanish per utterance.
    @Published var autoDetectLanguage: Bool
    /// Enforce on-device speech recognition in Local Mode (never transmit mic audio externally).
    @Published var strictOnDeviceSpeech: Bool
    /// Optional AVSpeechSynthesisVoice identifier (nil = auto-match best EN/ES voice).
    @Published var spokenVoiceIdentifier: String?
    /// AVSpeechUtterance rate (0.35 ... 0.65, default 0.50).
    @Published var speechRate: Float
    /// Initial silence timeout when listening starts (seconds).
    @Published var listeningTimeoutSeconds: Double
    /// Follow-up listening window after assistant finishes speaking (0 = disabled).
    @Published var followUpTimeoutSeconds: Double
    /// Allow voice barge-in while speaking (mainly for OpenAI Realtime + headphones).
    @Published var allowBargeIn: Bool

    // MARK: - Context, Permissions & Security
    /// Allow on-demand ScreenCaptureKit + Vision OCR when user asks about visual window content.
    @Published var screenAwarenessEnabled: Bool
    /// Share active frontmost application name as ambient context.
    @Published var ambientContext: Bool
    /// Enable low-risk computer-control actions automatically.
    @Published var lowRiskToolsEnabled: Bool
    /// Require explicit user confirmation dialog before sensitive actions (e.g. quitting apps, moving files).
    @Published var confirmSensitiveActions: Bool
    /// Opt-in: enable restricted raw shell / arbitrary AppleScript tools (OFF by default).
    @Published var enableRestrictedScriptingTools: Bool
    /// Legacy ShellRunner risky command opt-in (OFF by default).
    @Published var allowRiskyShellCommands: Bool
    /// User-approved macOS Shortcuts names (comma-separated or list).
    @Published var approvedShortcutsList: String
    /// Dry run: describe mutating actions without executing them.
    @Published var dryRun: Bool

    // MARK: - Logic Pro Studio Mode
    @Published var studioModeEnabled: Bool
    /// Tutor Mode: read-only explanations and production guidance without project mutations.
    @Published var studioTutorMode: Bool
    /// Automatically suspend wake-word detection while Logic Pro is frontmost/recording if toggled.
    @Published var studioAutoSuspendWakeWord: Bool

    // MARK: - System, Accessibility & Diagnostics
    @Published var launchAtLogin: Bool
    @Published var diagnosticLoggingEnabled: Bool
    @Published var verbosity: String
    @Published var visionAssist: Bool
    @Published var handsFree: Bool
    @Published var orbTheme: String

    private let openAIKeychain = KeychainStore(service: "com.cursorvoice.app", account: "openai-api-key")
    private let defaults = UserDefaults.standard

    init() {
        let rawProvider = defaults.string(forKey: "selectedProvider") ?? AIProviderID.appleIntelligence.rawValue
        self.selectedProvider = AIProviderID(rawValue: rawProvider) ?? .appleIntelligence
        self.apiKey = try? openAIKeychain.read()
        self.model = defaults.string(forKey: "model") ?? "gpt-realtime"
        self.voice = defaults.string(forKey: "voice") ?? "marin"

        self.assistantEnabled = defaults.object(forKey: "assistantEnabled") as? Bool ?? true
        self.pauseListening = defaults.bool(forKey: "pauseListening")
        self.wakeWordEnabled = defaults.object(forKey: "wakeWordEnabled") as? Bool ?? true
        self.wakeWordPhrase = defaults.string(forKey: "wakeWordPhrase") ?? "Hey Jarvis"
        self.interactionMode = defaults.string(forKey: "interactionMode") ?? "pushToTalk"

        if let data = defaults.data(forKey: "hotkey"),
           let spec = try? JSONDecoder().decode(HotkeySpec.self, from: data) {
            self.hotkey = spec
        } else {
            self.hotkey = .defaultSpec
        }

        self.inputDeviceUID = defaults.string(forKey: "inputDeviceUID")
        self.recognitionLanguage = defaults.string(forKey: "recognitionLanguage") ?? "en-US"
        self.autoDetectLanguage = defaults.object(forKey: "autoDetectLanguage") as? Bool ?? true
        self.strictOnDeviceSpeech = defaults.object(forKey: "strictOnDeviceSpeech") as? Bool ?? true
        self.spokenVoiceIdentifier = defaults.string(forKey: "spokenVoiceIdentifier")
        let savedRate = defaults.object(forKey: "speechRate") as? Float ?? AVSpeechUtteranceDefaultSpeechRate
        self.speechRate = min(0.68, max(0.32, savedRate))
        self.listeningTimeoutSeconds = defaults.object(forKey: "listeningTimeoutSeconds") as? Double ?? 6.0
        self.followUpTimeoutSeconds = defaults.object(forKey: "followUpTimeoutSeconds") as? Double ?? 4.5
        self.allowBargeIn = defaults.object(forKey: "allowBargeIn") as? Bool ?? false

        self.screenAwarenessEnabled = defaults.object(forKey: "screenAwarenessEnabled") as? Bool ?? true
        self.ambientContext = defaults.object(forKey: "ambientContext") as? Bool ?? true
        self.lowRiskToolsEnabled = defaults.object(forKey: "lowRiskToolsEnabled") as? Bool ?? true
        self.confirmSensitiveActions = defaults.object(forKey: "confirmSensitiveActions") as? Bool ?? true
        self.enableRestrictedScriptingTools = defaults.bool(forKey: "enableRestrictedScriptingTools")
        self.allowRiskyShellCommands = defaults.bool(forKey: ShellRunner.allowRiskyKey)
        self.approvedShortcutsList = defaults.string(forKey: "approvedShortcutsList") ?? ""
        self.dryRun = defaults.bool(forKey: "dryRun")

        self.studioModeEnabled = defaults.bool(forKey: "studioModeEnabled")
        self.studioTutorMode = defaults.object(forKey: "studioTutorMode") as? Bool ?? true
        self.studioAutoSuspendWakeWord = defaults.bool(forKey: "studioAutoSuspendWakeWord")

        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.diagnosticLoggingEnabled = defaults.bool(forKey: "diagnosticLoggingEnabled")
        self.verbosity = defaults.string(forKey: "verbosity") ?? "concise"
        self.visionAssist = defaults.bool(forKey: "visionAssist")
        self.handsFree = defaults.object(forKey: "handsFree") as? Bool ?? true
        self.orbTheme = defaults.string(forKey: "orbTheme") ?? "aurora"
    }

    var isLocalMode: Bool { selectedProvider.isLocal }

    var approvedShortcutNames: Set<String> {
        Set(
            approvedShortcutsList
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    func currentPermissionPolicy() -> ToolPermissionPolicy {
        ToolPermissionPolicy(
            lowRiskToolsEnabled: lowRiskToolsEnabled,
            confirmSensitiveActions: confirmSensitiveActions,
            enableRestrictedScriptingTools: enableRestrictedScriptingTools,
            screenAwarenessEnabled: screenAwarenessEnabled,
            studioModeEnabled: studioModeEnabled,
            studioTutorMode: studioTutorMode,
            dryRun: dryRun,
            approvedShortcutNames: approvedShortcutNames
        )
    }

    // MARK: - Mutators

    func setSelectedProvider(_ p: AIProviderID) {
        selectedProvider = p
        defaults.set(p.rawValue, forKey: "selectedProvider")
    }

    func setAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed.isEmpty ? nil : trimmed
        try? openAIKeychain.write(trimmed)
    }

    func setHotkey(_ spec: HotkeySpec) {
        hotkey = spec
        if let data = try? JSONEncoder().encode(spec) {
            defaults.set(data, forKey: "hotkey")
        }
    }

    func setAssistantEnabled(_ v: Bool) { assistantEnabled = v; defaults.set(v, forKey: "assistantEnabled") }
    func setPauseListening(_ v: Bool) { pauseListening = v; defaults.set(v, forKey: "pauseListening") }
    func setModel(_ value: String) { model = value; defaults.set(value, forKey: "model") }
    func setVoice(_ value: String) { voice = value; defaults.set(value, forKey: "voice") }
    func setInputDeviceUID(_ uid: String?) {
        inputDeviceUID = uid
        if let uid, !uid.isEmpty { defaults.set(uid, forKey: "inputDeviceUID") }
        else { defaults.removeObject(forKey: "inputDeviceUID") }
    }
    func setWakeWordEnabled(_ v: Bool) { wakeWordEnabled = v; defaults.set(v, forKey: "wakeWordEnabled") }
    func setWakeWordPhrase(_ v: String) { wakeWordPhrase = v; defaults.set(v, forKey: "wakeWordPhrase") }
    func setRecognitionLanguage(_ v: String) { recognitionLanguage = v; defaults.set(v, forKey: "recognitionLanguage") }
    func setAutoDetectLanguage(_ v: Bool) { autoDetectLanguage = v; defaults.set(v, forKey: "autoDetectLanguage") }
    func setStrictOnDeviceSpeech(_ v: Bool) { strictOnDeviceSpeech = v; defaults.set(v, forKey: "strictOnDeviceSpeech") }
    func setSpokenVoiceIdentifier(_ v: String?) {
        spokenVoiceIdentifier = (v?.isEmpty == true) ? nil : v
        if let id = spokenVoiceIdentifier { defaults.set(id, forKey: "spokenVoiceIdentifier") }
        else { defaults.removeObject(forKey: "spokenVoiceIdentifier") }
    }
    func setSpeechRate(_ v: Float) {
        let clamped = min(0.68, max(0.32, v))
        speechRate = clamped
        defaults.set(clamped, forKey: "speechRate")
    }
    func setListeningTimeoutSeconds(_ v: Double) {
        let clamped = min(20.0, max(2.0, v))
        listeningTimeoutSeconds = clamped
        defaults.set(clamped, forKey: "listeningTimeoutSeconds")
    }
    func setFollowUpTimeoutSeconds(_ v: Double) {
        let clamped = min(15.0, max(0.0, v))
        followUpTimeoutSeconds = clamped
        defaults.set(clamped, forKey: "followUpTimeoutSeconds")
    }
    func setScreenAwarenessEnabled(_ v: Bool) { screenAwarenessEnabled = v; defaults.set(v, forKey: "screenAwarenessEnabled") }
    func setLowRiskToolsEnabled(_ v: Bool) { lowRiskToolsEnabled = v; defaults.set(v, forKey: "lowRiskToolsEnabled") }
    func setConfirmSensitiveActions(_ v: Bool) { confirmSensitiveActions = v; defaults.set(v, forKey: "confirmSensitiveActions") }
    func setEnableRestrictedScriptingTools(_ v: Bool) {
        enableRestrictedScriptingTools = v
        defaults.set(v, forKey: "enableRestrictedScriptingTools")
    }
    func setAllowRiskyShellCommands(_ v: Bool) { allowRiskyShellCommands = v; defaults.set(v, forKey: ShellRunner.allowRiskyKey) }
    func setApprovedShortcutsList(_ v: String) { approvedShortcutsList = v; defaults.set(v, forKey: "approvedShortcutsList") }
    func setDryRun(_ v: Bool) { dryRun = v; defaults.set(v, forKey: "dryRun") }
    func setStudioModeEnabled(_ v: Bool) { studioModeEnabled = v; defaults.set(v, forKey: "studioModeEnabled") }
    func setStudioTutorMode(_ v: Bool) { studioTutorMode = v; defaults.set(v, forKey: "studioTutorMode") }
    func setStudioAutoSuspendWakeWord(_ v: Bool) { studioAutoSuspendWakeWord = v; defaults.set(v, forKey: "studioAutoSuspendWakeWord") }
    func setDiagnosticLoggingEnabled(_ v: Bool) { diagnosticLoggingEnabled = v; defaults.set(v, forKey: "diagnosticLoggingEnabled") }
    func setVerbosity(_ v: String) { verbosity = v; defaults.set(v, forKey: "verbosity") }
    func setAmbientContext(_ v: Bool) { ambientContext = v; defaults.set(v, forKey: "ambientContext") }
    func setVisionAssist(_ v: Bool) { visionAssist = v; defaults.set(v, forKey: "visionAssist") }
    func setHandsFree(_ v: Bool) { handsFree = v; defaults.set(v, forKey: "handsFree") }
    func setInteractionMode(_ v: String) { interactionMode = v; defaults.set(v, forKey: "interactionMode") }
    func setAllowBargeIn(_ v: Bool) { allowBargeIn = v; defaults.set(v, forKey: "allowBargeIn") }
    func setOrbTheme(_ v: String) { orbTheme = v; defaults.set(v, forKey: "orbTheme") }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            NSLog("SettingsStore: launchAtLogin failed: \(error.localizedDescription)")
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func resetAll() {
        let keys = [
            "selectedProvider", "hotkey", "model", "voice", "assistantEnabled", "pauseListening",
            "wakeWordEnabled", "wakeWordPhrase", "inputDeviceUID", "recognitionLanguage",
            "autoDetectLanguage", "strictOnDeviceSpeech", "spokenVoiceIdentifier", "speechRate",
            "listeningTimeoutSeconds", "followUpTimeoutSeconds", "screenAwarenessEnabled",
            "lowRiskToolsEnabled", "confirmSensitiveActions", "enableRestrictedScriptingTools",
            ShellRunner.allowRiskyKey, "approvedShortcutsList", "dryRun", "studioModeEnabled",
            "studioTutorMode", "studioAutoSuspendWakeWord", "diagnosticLoggingEnabled",
            "verbosity", "ambientContext", "visionAssist", "handsFree", "interactionMode",
            "allowBargeIn", "orbTheme"
        ]
        for key in keys { defaults.removeObject(forKey: key) }
        try? openAIKeychain.write("")

        selectedProvider = .appleIntelligence
        apiKey = nil
        model = "gpt-realtime"
        voice = "marin"
        assistantEnabled = true
        pauseListening = false
        wakeWordEnabled = true
        wakeWordPhrase = "Hey Jarvis"
        hotkey = .defaultSpec
        interactionMode = "pushToTalk"
        inputDeviceUID = nil
        recognitionLanguage = "en-US"
        autoDetectLanguage = true
        strictOnDeviceSpeech = true
        spokenVoiceIdentifier = nil
        speechRate = AVSpeechUtteranceDefaultSpeechRate
        listeningTimeoutSeconds = 6.0
        followUpTimeoutSeconds = 4.5
        allowBargeIn = false
        screenAwarenessEnabled = true
        ambientContext = true
        lowRiskToolsEnabled = true
        confirmSensitiveActions = true
        enableRestrictedScriptingTools = false
        allowRiskyShellCommands = false
        approvedShortcutsList = ""
        dryRun = false
        studioModeEnabled = false
        studioTutorMode = true
        studioAutoSuspendWakeWord = false
        diagnosticLoggingEnabled = false
        verbosity = "concise"
        visionAssist = false
        handsFree = true
        orbTheme = "aurora"
    }

    func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}
