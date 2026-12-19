import SwiftUI
import AppKit
import AVFoundation

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var coordinator: AppCoordinator

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.9.0"
    }

    var body: some View {
        TabView {
            GeneralTab()
                .tabItem { Label("General", systemImage: "gearshape") }
            VoiceAndAudioTab()
                .tabItem { Label("Voice & Audio", systemImage: "waveform.and.mic") }
            SecurityAndHistoryTab()
                .tabItem { Label("Security", systemImage: "checkmark.shield") }
            PermissionsView()
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            StudioTab()
                .tabItem { Label("Studio", systemImage: "pianokeys") }
            CommandsTab()
                .tabItem { Label("Commands", systemImage: "text.bubble") }
            AdvancedTab()
                .tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 580, height: 520)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                Circle()
                    .fill(settings.isLocalMode ? Color.green : Color.blue)
                    .frame(width: 7, height: 7)
                Text(settings.isLocalMode ? "Local · v\(appVersion)" : "Cloud · v\(appVersion)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            .padding(.trailing, 14)
        }
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async {
                for w in NSApp.windows where w.title.contains("Settings") || w.styleMask.contains(.titled) {
                    w.makeKeyAndOrderFront(nil)
                }
            }
        }
    }
}

// MARK: - 1. General Tab

private struct GeneralTab: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var coordinator: AppCoordinator
    @ObservedObject private var stateMachine: AssistantStateMachine

    @State private var apiKeyField: String = ""
    @State private var recordingHotkey = false

    init() {
        // Placeholder; actual observation comes from coordinator.stateMachine via body helper
        _stateMachine = ObservedObject(wrappedValue: AssistantStateMachine())
    }

    var body: some View {
        GeneralTabContent(
            settings: settings,
            coordinator: coordinator,
            stateMachine: coordinator.stateMachine,
            apiKeyField: $apiKeyField,
            recordingHotkey: $recordingHotkey
        )
    }
}

private struct GeneralTabContent: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var stateMachine: AssistantStateMachine
    @Binding var apiKeyField: String
    @Binding var recordingHotkey: Bool

    private var providerAvailability: AIProviderAvailability {
        coordinator.providerRegistry.availability(for: settings.selectedProvider)
    }

    private var providerCapabilities: AIProviderCapabilities? {
        coordinator.providerRegistry.provider(for: settings.selectedProvider)?.capabilities
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(stateMachine.state.label)
                                .fontWeight(.semibold)
                            Text(settings.isLocalMode ? "ON-DEVICE" : "CLOUD")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(settings.isLocalMode ? Color.green.opacity(0.18) : Color.blue.opacity(0.18)))
                                .foregroundStyle(settings.isLocalMode ? .green : .blue)
                        }
                        HStack(spacing: 12) {
                            Label(
                                stateMachine.isMicrophoneCapturing ? "Mic Active" : "Mic Idle",
                                systemImage: stateMachine.isMicrophoneCapturing ? "mic.fill" : "mic.slash"
                            )
                            .font(.caption)
                            .foregroundStyle(stateMachine.isMicrophoneCapturing ? Color.green : Color.secondary)

                            Label(
                                stateMachine.isScreenCaptureActive ? "Capturing Screen" : "No Screen Capture",
                                systemImage: stateMachine.isScreenCaptureActive ? "rectangle.dashed.badge.record" : "rectangle.slash"
                            )
                            .font(.caption)
                            .foregroundStyle(stateMachine.isScreenCaptureActive ? Color.orange : Color.secondary)
                        }
                    }
                    Spacer()
                    Button("Start") { coordinator.startManualConversation() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!settings.assistantEnabled)
                    Button("Stop", role: .destructive) { coordinator.emergencyStop() }
                        .buttonStyle(.bordered)
                }

                Toggle("Enable Voice Assistant", isOn: Binding(
                    get: { settings.assistantEnabled },
                    set: { settings.setAssistantEnabled($0) }
                ))

                Toggle("Temporarily Pause Wake-Word Listening", isOn: Binding(
                    get: { settings.pauseListening },
                    set: { settings.setPauseListening($0) }
                ))
                .disabled(!settings.assistantEnabled)
            } header: { Text("Live Status & Controls") }

            Section {
                Picker("AI Provider", selection: Binding(
                    get: { settings.selectedProvider },
                    set: { settings.setSelectedProvider($0) }
                )) {
                    ForEach(AIProviderID.initialUserProviders) { providerID in
                        Text(providerID.displayName).tag(providerID)
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: providerAvailability.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(providerAvailability.isAvailable ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(providerAvailability.summaryText)
                            .font(.caption)
                            .foregroundStyle(providerAvailability.isAvailable ? Color.primary : Color.orange)
                        if let caps = providerCapabilities {
                            Text(
                                "\(caps.isLocalOnDevice ? "100% Local On-Device · Zero API Cost" : "Remote Cloud API") · Context: \(caps.maxContextTokens) tokens"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                if settings.selectedProvider == .openAIRealtime {
                    SecureField("OpenAI API Key (sk-...)", text: $apiKeyField, onCommit: commitKey)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Text(settings.apiKey == nil ? "Not set in Keychain" : "Stored securely in macOS Keychain")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save Key") { commitKey() }
                            .disabled(apiKeyField.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            } header: { Text("AI Provider") } footer: {
                Text(settings.isLocalMode
                     ? "Local Mode runs Apple's Foundation Models directly on Apple Silicon. No API key, no account sign-in, and no silent fallback to paid cloud APIs."
                     : "Cloud Mode streams session audio to OpenAI's Realtime API using your Keychain API key.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Always-on Wake Word", isOn: Binding(
                    get: { settings.wakeWordEnabled },
                    set: { settings.setWakeWordEnabled($0) }
                ))
                TextField("Wake phrase (e.g. Hey Jarvis)", text: Binding(
                    get: { settings.wakeWordPhrase },
                    set: { settings.setWakeWordPhrase($0) }
                ))
                .textFieldStyle(.roundedBorder)
                .disabled(!settings.wakeWordEnabled)

                if let note = coordinator.lastStatusNote {
                    Text(note).font(.caption2).foregroundStyle(.orange)
                }

                HStack {
                    Text("Fallback Hotkey:")
                    Text(settings.hotkey.displayString)
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                    Spacer()
                    HotkeyRecorderButton(recording: $recordingHotkey) { spec in
                        settings.setHotkey(spec)
                        recordingHotkey = false
                    }
                }

                Picker("Hotkey Mode", selection: Binding(
                    get: { settings.interactionMode },
                    set: { settings.setInteractionMode($0) }
                )) {
                    Text("Push-to-talk (Hold to Speak)").tag("pushToTalk")
                    Text("Toggle (Press to Start / Stop)").tag("toggle")
                }
            } header: { Text("Activation (Wake Word & Push-to-Talk)") }

            Section {
                Toggle("Launch at Login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
                Toggle("Enable Diagnostic Logging", isOn: Binding(
                    get: { settings.diagnosticLoggingEnabled },
                    set: { settings.setDiagnosticLoggingEnabled($0) }
                ))
            } header: { Text("Startup & Diagnostics") }
        }
        .formStyle(.grouped)
        .onAppear {
            apiKeyField = settings.apiKey ?? ""
        }
    }

    private func commitKey() {
        settings.setAPIKey(apiKeyField)
    }
}

// MARK: - 2. Voice & Audio Tab

private struct VoiceAndAudioTab: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var inputDevices: [AudioInputDevice] = []
    @State private var installedVoices: [SystemSpeechVoiceInfo] = []
    @State private var previewSynth = NativeSpeechSynthesizer()

    private let supportedLocales: [(id: String, label: String)] = [
        ("en-US", "English (United States)"),
        ("es-ES", "Español (España)"),
        ("es-MX", "Español (México / Latinoamérica)")
    ]

    private var selectedLocaleHasOfflineAsset: Bool {
        NativeSpeechRecognizer.supportsOnDevice(localeIdentifier: settings.recognitionLanguage)
    }

    var body: some View {
        Form {
            Section {
                Picker("Microphone", selection: Binding(
                    get: { settings.inputDeviceUID ?? "" },
                    set: { settings.setInputDeviceUID($0.isEmpty ? nil : $0) }
                )) {
                    Text("System Default").tag("")
                    ForEach(inputDevices) { d in
                        Text(d.name).tag(d.uid)
                    }
                }
                Button("Refresh Audio Devices") {
                    inputDevices = AudioDevices.inputDevices()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            } header: { Text("Microphone Input") } footer: {
                Text("Selects the CoreAudio input device without altering hardware sample rates or buffer sizes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Primary Recognition Language", selection: Binding(
                    get: { settings.recognitionLanguage },
                    set: { settings.setRecognitionLanguage($0) }
                )) {
                    ForEach(supportedLocales, id: \.id) { loc in
                        Text(loc.label).tag(loc.id)
                    }
                }

                Toggle("Automatically detect English & Spanish responses", isOn: Binding(
                    get: { settings.autoDetectLanguage },
                    set: { settings.setAutoDetectLanguage($0) }
                ))

                Toggle("Require On-Device Speech Recognition (Strict Local Privacy)", isOn: Binding(
                    get: { settings.strictOnDeviceSpeech },
                    set: { settings.setStrictOnDeviceSpeech($0) }
                ))

                HStack(spacing: 8) {
                    Image(systemName: selectedLocaleHasOfflineAsset ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(selectedLocaleHasOfflineAsset ? .green : .orange)
                    Text(selectedLocaleHasOfflineAsset
                         ? "Offline speech model installed for \(settings.recognitionLanguage)."
                         : "Offline speech model for \(settings.recognitionLanguage) is not installed yet.")
                        .font(.caption)
                    Spacer()
                    if !selectedLocaleHasOfflineAsset {
                        Button("Open Dictation Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            } header: { Text("Speech Recognition (English & Spanish)") }

            Section {
                Picker("Spoken Voice", selection: Binding(
                    get: { settings.spokenVoiceIdentifier ?? "" },
                    set: { settings.setSpokenVoiceIdentifier($0.isEmpty ? nil : $0) }
                )) {
                    Text("Automatic (Best Matching English / Spanish Voice)").tag("")
                    ForEach(installedVoices) { v in
                        Text(v.displayLabel).tag(v.id)
                    }
                }

                HStack {
                    Text("Speech Rate")
                    Slider(
                        value: Binding(
                            get: { Double(settings.speechRate) },
                            set: { settings.setSpeechRate(Float($0)) }
                        ),
                        in: 0.35...0.65
                    )
                    Text(String(format: "%.2f", settings.speechRate))
                        .font(.caption.monospacedDigit())
                        .frame(width: 36)
                }

                Button("Preview Spoken Voice") {
                    let sample = settings.recognitionLanguage.hasPrefix("es")
                        ? "Hola, soy Jarvis, tu asistente local en macOS."
                        : "Hello, I am Jarvis, your local macOS voice assistant."
                    Task {
                        _ = await previewSynth.speak(
                            sample,
                            preferredVoiceIdentifier: settings.spokenVoiceIdentifier,
                            fallbackLanguageCode: settings.recognitionLanguage,
                            rate: settings.speechRate
                        )
                    }
                }
            } header: { Text("Speech Synthesis") }

            Section {
                HStack {
                    Text("Listening Timeout")
                    Slider(
                        value: Binding(
                            get: { settings.listeningTimeoutSeconds },
                            set: { settings.setListeningTimeoutSeconds($0) }
                        ),
                        in: 3...15,
                        step: 0.5
                    )
                    Text("\(String(format: "%.1f", settings.listeningTimeoutSeconds))s")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38)
                }

                HStack {
                    Text("Follow-Up Window")
                    Slider(
                        value: Binding(
                            get: { settings.followUpTimeoutSeconds },
                            set: { settings.setFollowUpTimeoutSeconds($0) }
                        ),
                        in: 0...12,
                        step: 0.5
                    )
                    Text(settings.followUpTimeoutSeconds == 0 ? "Off" : "\(String(format: "%.1f", settings.followUpTimeoutSeconds))s")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38)
                }
            } header: { Text("Conversation Timeouts") } footer: {
                Text("After answering, Jarvis stays open for the follow-up window so you can continue talking without repeating the wake phrase, then returns to Standby.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            inputDevices = AudioDevices.inputDevices()
            installedVoices = NativeSpeechSynthesizer.availableEnglishAndSpanishVoices()
        }
    }
}

// MARK: - 3. Security & Action History Tab

private struct SecurityAndHistoryTab: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var coordinator: AppCoordinator
    @ObservedObject private var history = ActionHistoryStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("Enable On-Demand Screen Awareness (AX + Vision OCR)", isOn: Binding(
                    get: { settings.screenAwarenessEnabled },
                    set: { settings.setScreenAwarenessEnabled($0) }
                ))
                Toggle("Share Active Frontmost Application Name", isOn: Binding(
                    get: { settings.ambientContext },
                    set: { settings.setAmbientContext($0) }
                ))
            } header: { Text("Contextual Privacy") } footer: {
                Text("Screenshots are never captured continuously. When enabled, a single frame is analyzed locally via Vision OCR only when you ask about what is on screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Allow Low-Risk Actions Automatically (open apps, media, volume, web)", isOn: Binding(
                    get: { settings.lowRiskToolsEnabled },
                    set: { settings.setLowRiskToolsEnabled($0) }
                ))
                Toggle("Require Confirmation for Sensitive Actions (quit apps, keyboard chords, Shortcuts)", isOn: Binding(
                    get: { settings.confirmSensitiveActions },
                    set: { settings.setConfirmSensitiveActions($0) }
                ))
                Toggle("Dry-Run Mode (narrate actions without executing them)", isOn: Binding(
                    get: { settings.dryRun },
                    set: { settings.setDryRun($0) }
                ))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Approved macOS Shortcuts (comma-separated exact names):")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("e.g. Morning Focus, Export Bounce", text: Binding(
                        get: { settings.approvedShortcutsList },
                        set: { settings.setApprovedShortcutsList($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                Toggle("Enable Restricted Scripting Tools (Shell / Arbitrary AppleScript — Not Recommended)", isOn: Binding(
                    get: { settings.enableRestrictedScriptingTools },
                    set: { settings.setEnableRestrictedScriptingTools($0) }
                ))
                if settings.enableRestrictedScriptingTools {
                    Text("⚠️ Restricted scripting is enabled. Every invocation will still prompt for confirmation, but keep this disabled unless explicitly needed.")
                        .font(.caption2).foregroundStyle(.orange)
                }
            } header: { Text("Centralized Tool Permissions") }

            Section {
                HStack {
                    Button("Emergency Stop All Tasks", role: .destructive) {
                        coordinator.emergencyStop()
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Clear History") {
                        history.clear()
                    }
                    .disabled(history.entries.isEmpty)
                }

                if history.entries.isEmpty {
                    Text("No tool actions recorded in this session yet.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(history.entries.prefix(25)) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(entry.succeeded ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(entry.toolName).font(.caption.monospaced()).fontWeight(.semibold)
                                    Text(entry.decision.rawValue)
                                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Capsule().fill(Color.secondary.opacity(0.16)))
                                }
                                Text(entry.resultSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text(entry.timestamp, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: { Text("Action History & Emergency Stop") }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 4. Logic Pro Studio Tab

private struct StudioTab: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var audioSnapshot: String = ""

    var body: some View {
        Form {
            Section {
                Toggle("Enable Logic Pro Studio Mode", isOn: Binding(
                    get: { settings.studioModeEnabled },
                    set: { settings.setStudioModeEnabled($0) }
                ))
                Toggle("Tutor Mode (Read-Only — explain Logic Pro controls & plugins without changing project state)", isOn: Binding(
                    get: { settings.studioTutorMode },
                    set: { settings.setStudioTutorMode($0) }
                ))
                .disabled(!settings.studioModeEnabled)

                Toggle("Auto-Suspend Wake Word while Logic Pro is frontmost (prevent accidental triggers / mic bleed)", isOn: Binding(
                    get: { settings.studioAutoSuspendWakeWord },
                    set: { settings.setStudioAutoSuspendWakeWord($0) }
                ))
                .disabled(!settings.studioModeEnabled)
            } header: { Text("Logic Pro Studio Mode") } footer: {
                Text("Studio Mode preserves your CoreAudio interface sample rate and buffer size, never speaks while recording when suspended, and requires confirmation before any consequential edit.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Text(audioSnapshot.isEmpty ? "CoreAudio interface settings preserved (read-only)." : audioSnapshot)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            } header: { Text("Audio Production Safety") }
        }
        .formStyle(.grouped)
        .onAppear {
            audioSnapshot = LogicProStudioController.readOnlyAudioHardwareSummary()
        }
    }
}

// MARK: - 5. Example Voice Commands Tab

private struct CommandsTab: View {
    private let groups: [(title: String, examples: [String])] = [
        ("Hands-Free Mac Control (English)", [
            "Hey Jarvis, open Safari.",
            "Hey Jarvis, pause my music.",
            "Turn down the volume.",
            "Open YouTube.",
            "What application am I using?",
            "What is this window showing?",
            "What does this button do?"
        ]),
        ("Conversaciones en Español", [
            "Hey Jarvis, abre Safari.",
            "Pausa la música.",
            "Baja el volumen.",
            "Explícame qué hace esta aplicación.",
            "¿Qué muestra esta ventana?"
        ]),
        ("Logic Pro Studio Mode", [
            "Start playback in Logic Pro.",
            "Return to the beginning.",
            "Toggle cycle playback.",
            "Go to next marker.",
            "What plugin window is open in Logic Pro?",
            "Explain what this Logic Pro control does."
        ])
    ]

    var body: some View {
        Form {
            ForEach(groups.indices, id: \.self) { idx in
                Section {
                    ForEach(groups[idx].examples, id: \.self) { ex in
                        Text("“\(ex)”").font(.callout)
                    }
                } header: { Text(groups[idx].title) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 6. Advanced Tab

private struct AdvancedTab: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var coordinator: AppCoordinator
    @State private var showResetConfirm = false

    private let models: [(id: String, label: String)] = [
        ("gpt-realtime",           "gpt-realtime · default GA model"),
        ("gpt-realtime-2",         "gpt-realtime-2 · reasoning"),
        ("gpt-realtime-1.5",       "gpt-realtime-1.5 · voice quality"),
        ("gpt-realtime-mini",      "gpt-realtime-mini · fast"),
        ("gpt-realtime-translate", "gpt-realtime-translate · translation")
    ]
    private let voices = ["marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse"]

    var body: some View {
        Form {
            Section {
                Picker("Spoken Detail", selection: Binding(
                    get: { settings.verbosity },
                    set: { settings.setVerbosity($0) }
                )) {
                    Text("Concise").tag("concise")
                    Text("Normal").tag("normal")
                    Text("Detailed").tag("detailed")
                }

                Picker("Orb Theme", selection: Binding(
                    get: { settings.orbTheme },
                    set: { settings.setOrbTheme($0) }
                )) {
                    Text("Aurora").tag("aurora")
                    Text("Ocean").tag("ocean")
                    Text("Sunset").tag("sunset")
                    Text("Forest").tag("forest")
                    Text("Mono").tag("mono")
                }

                Toggle("Vision-Assist (Low-Vision Detailed Screen Narration)", isOn: Binding(
                    get: { settings.visionAssist },
                    set: { settings.setVisionAssist($0) }
                ))
            } header: { Text("Behavior & Appearance") }

            Section {
                Picker("OpenAI Realtime Model", selection: Binding(
                    get: { settings.model },
                    set: { settings.setModel($0) }
                )) {
                    ForEach(models, id: \.id) { m in
                        Text(m.label).tag(m.id)
                    }
                }
                Picker("OpenAI Realtime Voice", selection: Binding(
                    get: { settings.voice },
                    set: { settings.setVoice($0) }
                )) {
                    ForEach(voices, id: \.self) { Text($0.capitalized).tag($0) }
                }
            } header: { Text("Optional OpenAI Realtime Settings") }

            Section {
                Button("Reset Conversation Memory / Session") {
                    coordinator.resetConversationHistory()
                }
                Button("Reset All Settings…", role: .destructive) {
                    showResetConfirm = true
                }
            } header: { Text("Reset") }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset all settings?", isPresented: $showResetConfirm) {
            Button("Reset", role: .destructive) { settings.resetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Restores Apple Intelligence Local Mode, 'Hey Jarvis' wake word, default permissions, and clears stored API keys.")
        }
    }
}
