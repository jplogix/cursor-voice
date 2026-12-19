import Foundation
import AppKit
import ApplicationServices
import CoreAudio

/// Optional Studio Mode controller for Apple Logic Pro (`com.apple.logic10`).
///
/// Safety guarantees:
/// - Never mutates CoreAudio sample rates, buffer sizes, or aggregate devices.
/// - Tutor Mode is strictly read-only (explains controls, plugins, and production workflow without altering project state).
/// - Detects active Logic Pro recording via Accessibility and blocks accidental transport/voice interference while recording.
/// - Never performs destructive edits (track deletion, project overwrite, bounce overwrite) without explicit confirmation; destructive actions are omitted from initial Studio tools.
enum LogicProStudioController {
    static let logicBundleID = "com.apple.logic10"

    // MARK: - Studio Mode Tool Descriptors

    static let studioTools: [AIToolDescriptor] = [
        AIToolDescriptor(
            name: "logic_inspect_ui",
            friendlyLabel: "inspect Logic Pro interface",
            description: "Read-only inspection of Logic Pro: identifies open windows, the active plugin window, transport/recording status, and the Logic Pro control currently focused or under the mouse cursor.",
            category: "studio",
            riskTier: .readOnly,
            parameters: []
        ),
        AIToolDescriptor(
            name: "logic_tutor_guidance",
            friendlyLabel: "explain Logic Pro control",
            description: "Read-only Tutor Mode lookup returning reference notes for a Logic Pro control, plugin, or music production topic without changing project settings.",
            category: "studio",
            riskTier: .readOnly,
            parameters: [
                AIToolParameter(name: "topic", type: .string, description: "Control name, plugin name, or production concept (e.g. 'Compressor threshold', 'Cycle', 'Channel EQ')")
            ]
        ),
        AIToolDescriptor(
            name: "logic_transport",
            friendlyLabel: "control Logic Pro transport",
            description: "Non-destructive Logic Pro playback & marker navigation: play, stop, return_to_beginning, toggle_cycle, next_marker, previous_marker, or marker_1..marker_8. Disabled while Tutor Mode is active.",
            category: "studio",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(
                    name: "command",
                    type: .string,
                    description: "Non-destructive transport action",
                    required: true,
                    enumValues: [
                        "play",
                        "stop",
                        "return_to_beginning",
                        "toggle_cycle",
                        "next_marker",
                        "previous_marker"
                    ]
                )
            ]
        )
    ]

    // MARK: - Dispatcher

    static func execute(toolName: String, arguments: [String: Any]) async -> [String: Any]? {
        switch toolName {
        case "logic_inspect_ui":
            return await inspectLogicInterface()
        case "logic_tutor_guidance":
            let topic = ((arguments["topic"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return tutorGuidance(for: topic)
        case "logic_transport":
            let command = ((arguments["command"] as? String) ?? "").lowercased()
            return await executeTransport(command: command)
        default:
            return nil
        }
    }

    // MARK: - Read-Only Interface & Plugin Inspector

    static func inspectLogicInterface() async -> [String: Any] {
        await MainActor.run {
            guard let logicApp = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == logicBundleID }) else {
                return [
                    "ok": false,
                    "logic_running": false,
                    "error": "Logic Pro is not currently running."
                ]
            }

            let axTrusted = AXIsProcessTrusted()
            let pid = logicApp.processIdentifier
            let windowTitles = readWindowTitles(forPID: pid, axTrusted: axTrusted)
            let pluginWindows = classifyPluginWindows(from: windowTitles)
            let isRecording = axTrusted ? detectRecordingActive(pid: pid) : false
            let hoveredOrFocused = axTrusted ? readHoveredOrFocusedControl(pid: pid) : nil

            var out: [String: Any] = [
                "ok": true,
                "logic_running": true,
                "logic_active": logicApp.isActive,
                "accessibility_authorized": axTrusted,
                "recording_active": isRecording,
                "open_windows": windowTitles,
                "plugin_windows": pluginWindows,
                "active_plugin_window": pluginWindows.first ?? "None detected",
                "audio_hardware": readOnlyAudioHardwareSummary(),
                "summary": pluginWindows.isEmpty
                    ? "Logic Pro running (\(windowTitles.first ?? "Main Window"))"
                    : "Logic Pro active plugin: \(pluginWindows[0])"
            ]
            if let ctrl = hoveredOrFocused {
                out["selected_control_info"] = ctrl
            }
            return out
        }
    }

    // MARK: - Tutor Mode Reference & Production Guidance (Pure & Read-Only)

    static func tutorGuidance(for rawTopic: String) -> [String: Any] {
        let q = rawTopic.lowercased()
        var notes: [String] = []

        let knowledgeBase: [(keywords: [String], title: String, guidance: String)] = [
            (["cycle", "loop", "yellow bar"],
             "Cycle Mode (C)",
             "Loops playback between the Left and Right Locators in the ruler. Useful for auditioning a mix section, practicing a take, or comping take folders without stopping."),
            (["compressor", "threshold", "ratio", "attack", "release", "make up"],
             "Logic Pro Compressor",
             "Threshold sets the level where gain reduction starts; Ratio sets compression strength (e.g. 3:1 for vocals, 4:1+ for drums); slower Attack (15-30 ms) preserves transient punch; Release controls recovery speed. Aim for 2-4 dB of gain reduction on gentle bus/vocal leveling and match loudness with Make Up Gain (turn off Auto Gain for accurate A/B)."),
            (["channel eq", "eq", "high pass", "low cut", "analyzer"],
             "Channel EQ",
             "8-band parametric equalizer with real-time FFT Analyzer. Engage the high-pass filter (60-100 Hz) on non-bass tracks to clear low-end mud, cut narrow resonances with higher Q, and apply broad gentle boosts for tonal shaping."),
            (["chromaverb", "space designer", "reverb", "decay", "predelay"],
             "Reverb (ChromaVerb / Space Designer)",
             "Place time-based reverbs on an Aux Send bus rather than every track insert to save CPU/RAM and keep instruments in a cohesive acoustic space. Add 15-35 ms of pre-delay so vocal transients stay clear in front of the reverb tail."),
            (["marker", "arrangement"],
             "Markers & Arrangement",
             "Markers label song sections (Intro, Verse, Chorus, Bridge) along the global Marker track so you can jump non-destructively between sections during tracking and mixing."),
            (["low latency", "buffer", "monitoring", "recording"],
             "Low Latency Monitoring & Recording Safety",
             "During vocal or instrument tracking, keep I/O Buffer Size around 64-128 samples (or enable Low Latency Monitoring Mode in Record menu) to bypass lookahead mastering plugins without removing them from the project.")
        ]

        for entry in knowledgeBase {
            if entry.keywords.contains(where: { q.contains($0) }) {
                notes.append("\(entry.title): \(entry.guidance)")
            }
        }

        if notes.isEmpty {
            notes.append("Tutor Mode is active (read-only). Hover over or focus a Logic Pro control and ask what it does to combine live Accessibility control metadata with audio production guidance.")
        }

        return [
            "ok": true,
            "tutor_mode_read_only": true,
            "topic": rawTopic,
            "guidance": notes.joined(separator: " "),
            "summary": "Provided read-only Logic Pro Tutor guidance for '\(rawTopic)'"
        ]
    }

    // MARK: - Safe Non-Destructive Transport Execution

    private static func executeTransport(command: String) async -> [String: Any] {
        guard AXIsProcessTrusted() else {
            return ["ok": false, "error": "Accessibility permission is required to control Logic Pro transport."]
        }

        let check: (running: Bool, recording: Bool) = await MainActor.run {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == logicBundleID }) else {
                return (false, false)
            }
            return (true, detectRecordingActive(pid: app.processIdentifier))
        }

        guard check.running else {
            return ["ok": false, "error": "Logic Pro is not currently running."]
        }

        // Recording protection: NEVER disrupt an active recording pass except on explicit "stop".
        if check.recording && command != "stop" {
            return [
                "ok": false,
                "recording_protected": true,
                "error": "Logic Pro is actively recording. Transport command '\(command)' was blocked to protect your take (say 'stop' to end playback/recording)."
            ]
        }

        return await MainActor.run {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == logicBundleID }) else {
                return ["ok": false, "error": "Logic Pro closed unexpectedly."]
            }

            // Try zero-focus-steal Accessibility AXPress on Transport buttons first where available!
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            switch command {
            case "play":
                if pressTransportButton(in: axApp, titles: ["Play"]) {
                    return ["ok": true, "command": command, "via": "AXPress", "summary": "Started Logic Pro playback"]
                }
                app.activate(options: [.activateAllWindows])
                InputSynth.pressKey("space")
                return ["ok": true, "command": command, "via": "KeyCommand", "summary": "Toggled Logic Pro playback"]

            case "stop":
                if pressTransportButton(in: axApp, titles: ["Stop"]) {
                    return ["ok": true, "command": command, "via": "AXPress", "summary": "Stopped Logic Pro transport"]
                }
                app.activate(options: [.activateAllWindows])
                // Numeric Enter / Return stops playback safely in Logic Pro
                InputSynth.pressKey("return")
                return ["ok": true, "command": command, "via": "KeyCommand", "summary": "Stopped Logic Pro"]

            case "return_to_beginning":
                if pressTransportButton(in: axApp, titles: ["Go to Beginning", "Stop"]) {
                    // Double Stop in Logic Pro returns playhead to bar 1 beat 1
                    _ = pressTransportButton(in: axApp, titles: ["Go to Beginning", "Stop"])
                    return ["ok": true, "command": command, "via": "AXPress", "summary": "Returned playhead to beginning"]
                }
                app.activate(options: [.activateAllWindows])
                InputSynth.pressKey("return")
                return ["ok": true, "command": command, "via": "KeyCommand", "summary": "Returned Logic Pro playhead to beginning"]

            case "toggle_cycle":
                if pressTransportButton(in: axApp, titles: ["Cycle", "Cycle Mode"]) {
                    return ["ok": true, "command": command, "via": "AXPress", "summary": "Toggled Cycle playback"]
                }
                app.activate(options: [.activateAllWindows])
                InputSynth.pressKey("c")
                return ["ok": true, "command": command, "via": "KeyCommand", "summary": "Toggled Logic Pro Cycle playback"]

            case "next_marker":
                app.activate(options: [.activateAllWindows])
                // Logic Pro default: Option + . (Go to Next Marker)
                if let dotCode: CGKeyCode = 47 as CGKeyCode? {
                    postOptionChord(virtualKey: dotCode)
                }
                return ["ok": true, "command": command, "summary": "Navigated to next Logic Pro marker"]

            case "previous_marker":
                app.activate(options: [.activateAllWindows])
                // Logic Pro default: Option + , (Go to Previous Marker)
                if let commaCode: CGKeyCode = 43 as CGKeyCode? {
                    postOptionChord(virtualKey: commaCode)
                }
                return ["ok": true, "command": command, "summary": "Navigated to previous Logic Pro marker"]

            default:
                return ["ok": false, "error": "Unsupported Logic Pro transport command '\(command)'."]
            }
        }
    }

    // MARK: - Window / Plugin Classification & Read-Only CoreAudio Inspection

    /// Distinguishes Logic Pro plugin windows from main Tracks/Mixer/Editor windows.
    static func classifyPluginWindows(from windowTitles: [String]) -> [String] {
        let nonPluginPatterns = [
            " - tracks", " - mixer", " - piano roll", " - score", " - audio track editor",
            " - smart tempo", " - step sequencer", " - live loops", "event list", "project audio"
        ]
        let knownLogicPlugins = [
            "channel eq", "compressor", "chromaverb", "space designer", "alchemy", "sampler",
            "quick sampler", "drum synth", "ultrababe", "ultrabeat", "retro synth", "vintage",
            "multipressor", "adaptive limiter", "limiter", "deesser", "noise gate", "enveloper",
            "tape delay", "stereo delay", "pedalboard", "amp designer", "bass amp", "chroma",
            "pultec", "fabfilter", "kontakt", "serum", "valhalla", "ozone", "neutron", "melodyne",
            "autotune", "auto-tune", "waves", "uad", "ins:", "inst ", "audio fx"
        ]

        var plugins: [String] = []
        for title in windowTitles {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if nonPluginPatterns.contains(where: { lower.contains($0) }) {
                continue
            }
            if knownLogicPlugins.contains(where: { lower.contains($0) }) || (windowTitles.count > 1 && !lower.hasSuffix(".logicx")) {
                plugins.append(trimmed)
            }
        }
        return plugins
    }

    /// Read-only inspection of current CoreAudio default input/output sample rate and buffer frame size.
    /// Guarantees ZERO mutation (`AudioObjectGetPropertyData` only).
    static func readOnlyAudioHardwareSummary() -> String {
        func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var devID: AudioDeviceID = 0
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID)
            return (st == noErr && devID != 0) ? devID : nil
        }

        func sampleRate(_ id: AudioDeviceID) -> Double? {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var sr: Float64 = 0
            var size = UInt32(MemoryLayout<Float64>.size)
            return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &sr) == noErr ? sr : nil
        }

        func bufferFrames(_ id: AudioDeviceID) -> UInt32? {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyBufferFrameSize,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var frames: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &frames) == noErr ? frames : nil
        }

        guard let outID = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else {
            return "Output Device: Default (read-only)"
        }
        let srStr = sampleRate(outID).map { "\(Int($0)) Hz" } ?? "n/a"
        let bufStr = bufferFrames(outID).map { "\($0) frames" } ?? "n/a"
        return "CoreAudio Output (Read-Only): \(srStr) · Buffer \(bufStr)"
    }

    // MARK: - Private AX Helpers

    @MainActor
    private static func readWindowTitles(forPID pid: pid_t, axTrusted: Bool) -> [String] {
        var titles: [String] = []
        if axTrusted {
            let axApp = AXUIElementCreateApplication(pid)
            var winsRef: AnyObject?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement] {
                for w in wins {
                    var tRef: AnyObject?
                    if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &tRef) == .success,
                       let t = tRef as? String, !t.isEmpty, !titles.contains(t) {
                        titles.append(t)
                    }
                }
            }
        }
        if titles.isEmpty {
            let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            if let infos = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] {
                for info in infos where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
                    if let t = info[kCGWindowName as String] as? String, !t.isEmpty, !titles.contains(t) {
                        titles.append(t)
                    }
                }
            }
        }
        return titles
    }

    @MainActor
    private static func detectRecordingActive(pid: pid_t) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        var foundActiveRecord = false
        walkAX(root: axApp, depth: 0, maxDepth: 7) { el in
            var roleRef: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef) == .success,
                  let role = roleRef as? String,
                  (role == "AXCheckBox" || role == "AXButton") else { return false }

            var descRef: AnyObject?
            var titleRef: AnyObject?
            let desc = (AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef) == .success) ? ((descRef as? String) ?? "") : ""
            let title = (AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef) == .success) ? ((titleRef as? String) ?? "") : ""
            let label = (title.isEmpty ? desc : title).lowercased()

            guard label == "record" else { return false }
            var valRef: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &valRef) == .success,
               let num = valRef as? NSNumber, num.intValue == 1 {
                foundActiveRecord = true
                return true
            }
            return false
        }
        return foundActiveRecord
    }

    @MainActor
    private static func pressTransportButton(in axApp: AXUIElement, titles: [String]) -> Bool {
        let targets = Set(titles.map { $0.lowercased() })
        var pressed = false
        walkAX(root: axApp, depth: 0, maxDepth: 7) { el in
            var roleRef: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef) == .success,
                  let role = roleRef as? String,
                  (role == "AXButton" || role == "AXCheckBox") else { return false }

            var descRef: AnyObject?
            var titleRef: AnyObject?
            let desc = (AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef) == .success) ? ((descRef as? String) ?? "") : ""
            let title = (AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef) == .success) ? ((titleRef as? String) ?? "") : ""
            let label = (title.isEmpty ? desc : title).lowercased()

            if targets.contains(label) {
                if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                    pressed = true
                    return true
                }
            }
            return false
        }
        return pressed
    }

    @MainActor
    private static func readHoveredOrFocusedControl(pid: pid_t) -> String? {
        if let cgPos = CGEvent(source: nil)?.location {
            let sys = AXUIElementCreateSystemWide()
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(sys, Float(cgPos.x), Float(cgPos.y), &hit) == .success,
               let hit {
                var hitPID: pid_t = 0
                AXUIElementGetPid(hit, &hitPID)
                if hitPID == pid {
                    return summarizeControl(hit)
                }
            }
        }
        let axApp = AXUIElementCreateApplication(pid)
        var focRef: AnyObject?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focRef) == .success,
           let focRef {
            return summarizeControl(focRef as! AXUIElement)
        }
        return nil
    }

    private static func summarizeControl(_ el: AXUIElement) -> String? {
        func s(_ attr: String) -> String {
            var r: AnyObject?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &r) == .success, let r else { return "" }
            if let str = r as? String { return str.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let num = r as? NSNumber { return num.stringValue }
            return ""
        }
        let role = s(kAXRoleAttribute)
        let title = s(kAXTitleAttribute)
        let desc = s(kAXDescriptionAttribute)
        let help = s(kAXHelpAttribute)
        let val = s(kAXValueAttribute)
        let combined = [role, title, desc, help, val.isEmpty ? "" : "value=\(val)"]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return combined.isEmpty ? nil : combined
    }

    private static func walkAX(root: AXUIElement, depth: Int, maxDepth: Int, visit: (AXUIElement) -> Bool) {
        if depth > maxDepth { return }
        if visit(root) { return }
        var childrenRef: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return }
        for child in children.prefix(40) {
            walkAX(root: child, depth: depth + 1, maxDepth: maxDepth, visit: visit)
        }
    }

    private static func postOptionChord(virtualKey: CGKeyCode) {
        let src = CGEventSource(stateID: .privateState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: virtualKey, keyDown: true)
        down?.flags = .maskAlternate
        down?.setIntegerValueField(.eventSourceUserData, value: InputSynth.eventUserDataMarker)
        down?.post(tap: .cghidEventTap)

        let up = CGEvent(keyboardEventSource: src, virtualKey: virtualKey, keyDown: false)
        up?.flags = .maskAlternate
        up?.setIntegerValueField(.eventSourceUserData, value: InputSynth.eventUserDataMarker)
        up?.post(tap: .cghidEventTap)
    }
}
