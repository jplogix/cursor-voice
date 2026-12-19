import Foundation
import AppKit
import ApplicationServices

/// Typed, narrowly scoped macOS computer-control service implementing `AIToolExecutor`.
///
/// Every tool call passes through `ToolPermissionManager`, records an `ActionHistoryEntry`,
/// uses native macOS APIs (preferring `NSWorkspace` / Accessibility / parameterized AppleEvents
/// over fragile coordinate clicking), and verifies results before reporting `ok: true`.
final class ComputerControlService: AIToolExecutor, @unchecked Sendable {
    let permissionManager: ToolPermissionManager
    private let screenContextInspector: (@Sendable (String?) async -> [String: Any])?
    private let studioToolExecutor: (@Sendable (String, [String: Any]) async -> [String: Any]?)?
    private let studioToolProvider: (@Sendable () async -> [AIToolDescriptor])?
    private let policyProvider: ToolPermissionManager.PolicyProvider

    init(permissionManager: ToolPermissionManager,
         policyProvider: @escaping ToolPermissionManager.PolicyProvider,
         screenContextInspector: (@Sendable (String?) async -> [String: Any])? = nil,
         studioToolProvider: (@Sendable () async -> [AIToolDescriptor])? = nil,
         studioToolExecutor: (@Sendable (String, [String: Any]) async -> [String: Any]?)? = nil) {
        self.permissionManager = permissionManager
        self.policyProvider = policyProvider
        self.screenContextInspector = screenContextInspector
        self.studioToolProvider = studioToolProvider
        self.studioToolExecutor = studioToolExecutor
    }

    // MARK: - Tool Catalog

    static let coreTools: [AIToolDescriptor] = [
        // --- Applications ---
        AIToolDescriptor(
            name: "open_app",
            friendlyLabel: "open application",
            description: "Launch or bring forward a macOS application by display name (e.g. 'Safari', 'Notes', 'Logic Pro') or bundle identifier.",
            category: "apps",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "name", type: .string, description: "Application display name or bundle ID")
            ]
        ),
        AIToolDescriptor(
            name: "activate_app",
            friendlyLabel: "switch application",
            description: "Activate an already-running application and bring its windows to the front.",
            category: "apps",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "name", type: .string, description: "Running application name or bundle ID")
            ]
        ),
        AIToolDescriptor(
            name: "frontmost_app",
            friendlyLabel: "check active application",
            description: "Identify the currently active frontmost application and its focused window title.",
            category: "apps",
            riskTier: .readOnly,
            parameters: []
        ),
        AIToolDescriptor(
            name: "list_apps",
            friendlyLabel: "list running applications",
            description: "List visible running macOS applications.",
            category: "apps",
            riskTier: .readOnly,
            parameters: []
        ),
        AIToolDescriptor(
            name: "minimize_window",
            friendlyLabel: "minimize window",
            description: "Minimize the frontmost window of the active or specified application.",
            category: "apps",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "app", type: .string, description: "Optional app name; defaults to frontmost app", required: false)
            ]
        ),
        AIToolDescriptor(
            name: "switch_window",
            friendlyLabel: "switch window",
            description: "Switch focus to a window matching an optional title or cycle windows in an application.",
            category: "apps",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "app", type: .string, description: "Optional app name; defaults to frontmost app", required: false),
                AIToolParameter(name: "title", type: .string, description: "Optional substring of window title to raise", required: false)
            ]
        ),
        AIToolDescriptor(
            name: "quit_app",
            friendlyLabel: "quit application safely",
            description: "Request an application to quit safely (never force-quits, preserving unsaved work prompts).",
            category: "apps",
            riskTier: .sensitive,
            parameters: [
                AIToolParameter(name: "name", type: .string, description: "Application name to quit")
            ]
        ),

        // --- Media & Volume ---
        AIToolDescriptor(
            name: "media_control",
            friendlyLabel: "control media playback",
            description: "Control media playback in Music, Spotify, or system media player: play, pause, resume, stop, next, or previous.",
            category: "media",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(
                    name: "action",
                    type: .string,
                    description: "Media command to perform",
                    required: true,
                    enumValues: ["play", "pause", "resume", "stop", "next", "previous"]
                )
            ]
        ),
        AIToolDescriptor(
            name: "media_now_playing",
            friendlyLabel: "check now playing",
            description: "Identify the currently playing track, artist, and playback state in Music or Spotify.",
            category: "media",
            riskTier: .readOnly,
            parameters: []
        ),
        AIToolDescriptor(
            name: "volume_adjust",
            friendlyLabel: "adjust system volume",
            description: "Adjust system output volume relatively by delta (-100 to 100, e.g. -15 to turn down, 15 to turn up).",
            category: "media",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "delta", type: .integer, description: "Relative volume step, e.g. -15 or 15")
            ]
        ),
        AIToolDescriptor(
            name: "volume_set",
            friendlyLabel: "set system volume",
            description: "Set system output volume to an exact percentage from 0 to 100.",
            category: "media",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "level", type: .integer, description: "Target volume percentage 0..100")
            ]
        ),
        AIToolDescriptor(
            name: "volume_mute",
            friendlyLabel: "mute or unmute audio",
            description: "Mute or unmute system audio output.",
            category: "media",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "muted", type: .boolean, description: "True to mute, false to unmute")
            ]
        ),

        // --- Browser ---
        AIToolDescriptor(
            name: "browser_open",
            friendlyLabel: "open default browser",
            description: "Open or activate the user's default web browser.",
            category: "browser",
            riskTier: .lowRisk,
            parameters: []
        ),
        AIToolDescriptor(
            name: "browser_open_url",
            friendlyLabel: "open website",
            description: "Open an http/https URL or domain (e.g. 'https://youtube.com') in the default browser.",
            category: "browser",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "url", type: .string, description: "Website URL or domain name")
            ]
        ),
        AIToolDescriptor(
            name: "browser_web_search",
            friendlyLabel: "search the web",
            description: "Perform a web search in the user's default browser.",
            category: "browser",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "query", type: .string, description: "Search query text")
            ]
        ),
        AIToolDescriptor(
            name: "browser_new_tab",
            friendlyLabel: "open new browser tab",
            description: "Open a new tab in the active or default browser.",
            category: "browser",
            riskTier: .lowRisk,
            parameters: []
        ),
        AIToolDescriptor(
            name: "browser_navigate",
            friendlyLabel: "navigate browser history",
            description: "Navigate 'back' or 'forward' in the frontmost browser tab.",
            category: "browser",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "direction", type: .string, description: "Navigation direction", enumValues: ["back", "forward"])
            ]
        ),
        AIToolDescriptor(
            name: "browser_current_tab",
            friendlyLabel: "read current browser tab",
            description: "Identify the active browser tab title and URL when Safari, Chrome, Brave, Edge, or Arc is running.",
            category: "browser",
            riskTier: .readOnly,
            parameters: []
        ),

        // --- macOS Operations ---
        AIToolDescriptor(
            name: "open_system_settings",
            friendlyLabel: "open System Settings",
            description: "Open macOS System Settings, optionally to a specific pane (privacy, sound, bluetooth, wifi, displays, keyboard, general).",
            category: "macos",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "pane", type: .string, description: "Optional settings pane name", required: false)
            ]
        ),
        AIToolDescriptor(
            name: "open_path",
            friendlyLabel: "open file or folder",
            description: "Open a user folder or file in Finder or its default app (accepts 'Downloads', 'Desktop', 'Documents', or ~/path).",
            category: "macos",
            riskTier: .lowRisk,
            parameters: [
                AIToolParameter(name: "path", type: .string, description: "Folder alias or file path")
            ]
        ),
        AIToolDescriptor(
            name: "execute_shortcut_keys",
            friendlyLabel: "press keyboard shortcut",
            description: "Execute an approved keyboard shortcut chord such as ['cmd', 't'] or ['cmd', 'c'].",
            category: "macos",
            riskTier: .sensitive,
            parameters: [
                AIToolParameter(name: "keys", type: .stringArray, description: "Modifier(s) followed by key, e.g. ['cmd', 'n']")
            ]
        ),
        AIToolDescriptor(
            name: "run_macos_shortcut",
            friendlyLabel: "run macOS Shortcut",
            description: "Execute a user-approved automation from the macOS Shortcuts app by exact name.",
            category: "macos",
            riskTier: .sensitive,
            parameters: [
                AIToolParameter(name: "name", type: .string, description: "Exact name of the user-approved macOS Shortcut")
            ]
        ),
        AIToolDescriptor(
            name: "system_info",
            friendlyLabel: "read system status",
            description: "Retrieve macOS version, CPU cores, memory, thermal state, uptime, local time, and active app.",
            category: "macos",
            riskTier: .readOnly,
            parameters: []
        ),
        AIToolDescriptor(
            name: "click_element",
            friendlyLabel: "click UI control",
            description: "Activate a labeled button or menu item in the frontmost app via macOS Accessibility (AXPress).",
            category: "macos",
            riskTier: .sensitive,
            parameters: [
                AIToolParameter(name: "name", type: .string, description: "Visible label/title of the UI control"),
                AIToolParameter(name: "role", type: .string, description: "Optional AX role such as AXButton", required: false)
            ]
        )
    ]

    static let screenAwarenessTool = AIToolDescriptor(
        name: "inspect_screen_context",
        friendlyLabel: "inspect active window & screen",
        description: "Inspect the active application window, selected text, accessible UI controls, and on-demand Vision OCR text from the screen.",
        category: "screen",
        riskTier: .readOnly,
        parameters: [
            AIToolParameter(name: "focus_query", type: .string, description: "Optional button, label, or area the user asked about", required: false)
        ]
    )

    /// Restricted legacy scripting tools — kept disabled by default and never advertised unless opted in.
    static let restrictedTools: [AIToolDescriptor] = [
        AIToolDescriptor(
            name: "run_shell",
            friendlyLabel: "run shell command",
            description: "Run a zsh command (restricted; disabled by default).",
            category: "restricted",
            riskTier: .disabledByDefault,
            parameters: [
                AIToolParameter(name: "command", type: .string, description: "Shell command")
            ]
        ),
        AIToolDescriptor(
            name: "run_applescript",
            friendlyLabel: "run AppleScript",
            description: "Run arbitrary AppleScript (restricted; disabled by default).",
            category: "restricted",
            riskTier: .disabledByDefault,
            parameters: [
                AIToolParameter(name: "script", type: .string, description: "AppleScript source")
            ]
        ),
        AIToolDescriptor(
            name: "browser_run_js",
            friendlyLabel: "run browser JavaScript",
            description: "Run arbitrary JavaScript in frontmost browser tab (restricted; disabled by default).",
            category: "restricted",
            riskTier: .disabledByDefault,
            parameters: [
                AIToolParameter(name: "js", type: .string, description: "JavaScript source")
            ]
        )
    ]

    func availableTools() async -> [AIToolDescriptor] {
        let policy = await policyProvider()
        var list = Self.coreTools
        if policy.screenAwarenessEnabled {
            list.append(Self.screenAwarenessTool)
        }
        if policy.studioModeEnabled, let studioTools = await studioToolProvider?() {
            list.append(contentsOf: studioTools)
        }
        if policy.enableRestrictedScriptingTools {
            list.append(contentsOf: Self.restrictedTools)
        }
        return list
    }

    func descriptor(named name: String) async -> AIToolDescriptor? {
        if let hit = Self.coreTools.first(where: { $0.name == name }) { return hit }
        if name == Self.screenAwarenessTool.name { return Self.screenAwarenessTool }
        if let hit = Self.restrictedTools.first(where: { $0.name == name }) { return hit }
        if let studioTools = await studioToolProvider?(),
           let hit = studioTools.first(where: { $0.name == name }) {
            return hit
        }
        return nil
    }

    // MARK: - Execution & Permission Enforcement

    func executeTool(name: String, argumentsJSON: String) async -> ToolDispatchResult {
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        let argSummary = ToolPermissionManager.summarizeArguments(toolName: name, arguments: args)

        guard let desc = await descriptor(named: name) else {
            await recordHistory(
                toolName: name,
                riskTier: .disabledByDefault,
                decision: .deniedByPolicy,
                argumentsSummary: argSummary,
                succeeded: false,
                resultSummary: "Unknown or unpermitted tool '\(name)'"
            )
            return ToolDispatchResult(
                outputJSON: Self.encodeJSON(["ok": false, "error": "Unknown or disabled tool '\(name)'."]),
                attachedImageBase64: nil
            )
        }

        let gate = await permissionManager.authorize(descriptor: desc, arguments: args)
        switch gate {
        case .denied(let decision, let reason):
            await recordHistory(
                toolName: name,
                riskTier: desc.riskTier,
                decision: decision,
                argumentsSummary: argSummary,
                succeeded: false,
                resultSummary: reason
            )
            return ToolDispatchResult(
                outputJSON: Self.encodeJSON(["ok": false, "denied": true, "error": reason]),
                attachedImageBase64: nil
            )

        case .dryRun(let summary):
            let msg = "Dry-run mode is ON: would execute \(name) (\(summary))."
            await recordHistory(
                toolName: name,
                riskTier: desc.riskTier,
                decision: .dryRun,
                argumentsSummary: argSummary,
                succeeded: true,
                resultSummary: msg
            )
            return ToolDispatchResult(
                outputJSON: Self.encodeJSON(["ok": true, "dry_run": true, "would_execute": name, "details": summary]),
                attachedImageBase64: nil
            )

        case .proceed(let decision):
            let output = await performValidatedTool(name: name, args: args)
            let ok = (output["ok"] as? Bool) ?? (output["error"] == nil)
            let summary = (output["summary"] as? String)
                ?? (output["error"] as? String)
                ?? (ok ? "Completed \(desc.friendlyLabel)" : "Failed \(desc.friendlyLabel)")

            await recordHistory(
                toolName: name,
                riskTier: desc.riskTier,
                decision: decision,
                argumentsSummary: argSummary,
                succeeded: ok,
                resultSummary: summary
            )
            return ToolDispatchResult(outputJSON: Self.encodeJSON(output), attachedImageBase64: nil)
        }
    }

    private func recordHistory(toolName: String,
                               riskTier: AIToolRiskTier,
                               decision: ToolAuthorizationDecision,
                               argumentsSummary: String,
                               succeeded: Bool,
                               resultSummary: String) async {
        let entry = ActionHistoryEntry(
            toolName: toolName,
            riskTier: riskTier,
            decision: decision,
            argumentsSummary: argumentsSummary,
            succeeded: succeeded,
            resultSummary: resultSummary
        )
        await MainActor.run {
            ActionHistoryStore.shared.record(entry)
        }
    }

    // MARK: - Concrete Native Tool Implementations

    private func performValidatedTool(name: String, args: [String: Any]) async -> [String: Any] {
        // Check Studio Mode tools first if applicable.
        if let studioOut = await studioToolExecutor?(name, args) {
            return studioOut
        }

        switch name {
        // --- Applications ---
        case "open_app":
            let target = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return await Self.openApplicationVerified(name: target)

        case "activate_app":
            let target = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return await MainActor.run {
                let res = WindowManager.activateApp(query: target)
                if let err = res["error"] as? String {
                    return ["ok": false, "error": err]
                }
                let appName = (res["activated"] as? String) ?? target
                return ["ok": true, "app": appName, "summary": "Activated \(appName)"]
            }

        case "frontmost_app":
            return await MainActor.run {
                var info = WindowManager.frontmostApp()
                if info["error"] == nil {
                    info["ok"] = true
                    if let title = Self.focusedWindowTitleOfFrontmost() {
                        info["window_title"] = title
                    }
                    let appName = (info["name"] as? String) ?? "Unknown"
                    info["summary"] = "Active app is \(appName)"
                }
                return info
            }

        case "list_apps":
            let apps = await MainActor.run { WindowManager.listApps() }
            return ["ok": true, "count": apps.count, "apps": apps]

        case "minimize_window":
            let appQuery = args["app"] as? String
            return await MainActor.run { Self.minimizeWindow(appQuery: appQuery) }

        case "switch_window":
            let appQuery = args["app"] as? String
            let titleQuery = args["title"] as? String
            return await MainActor.run { Self.switchWindow(appQuery: appQuery, titleQuery: titleQuery) }

        case "quit_app":
            let target = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return await Self.quitApplicationSafely(name: target)

        // --- Media & Volume ---
        case "media_control":
            let action = ((args["action"] as? String) ?? "").lowercased()
            return await Self.performMediaControl(action: action)

        case "media_now_playing":
            return await Self.queryNowPlaying()

        case "volume_adjust":
            let delta = Self.intVal(args["delta"]) ?? 0
            return Self.adjustSystemVolume(delta: delta)

        case "volume_set":
            let level = Self.intVal(args["level"]) ?? 50
            return Self.setSystemVolume(level: level)

        case "volume_mute":
            let muted = (args["muted"] as? Bool) ?? true
            return Self.setSystemMute(muted: muted)

        // --- Browser ---
        case "browser_open":
            return await Self.openDefaultBrowser()

        case "browser_open_url":
            let raw = (args["url"] as? String) ?? ""
            guard let url = ToolPermissionManager.normalizeAndValidateHTTPURL(raw) else {
                return ["ok": false, "error": "Invalid HTTP/HTTPS URL."]
            }
            let opened = await MainActor.run { NSWorkspace.shared.open(url) }
            return opened
                ? ["ok": true, "url": url.absoluteString, "summary": "Opened \(url.host ?? url.absoluteString)"]
                : ["ok": false, "error": "macOS could not open \(url.absoluteString)"]

        case "browser_web_search":
            let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://www.google.com/search?q=\(encoded)") else {
                return ["ok": false, "error": "Could not encode search query."]
            }
            let opened = await MainActor.run { NSWorkspace.shared.open(url) }
            return opened
                ? ["ok": true, "query": query, "url": url.absoluteString, "summary": "Searched web for '\(query)'"]
                : ["ok": false, "error": "Could not open browser for web search."]

        case "browser_new_tab":
            return await Self.openNewBrowserTab()

        case "browser_navigate":
            let direction = ((args["direction"] as? String) ?? "back").lowercased()
            return await Self.navigateBrowser(direction: direction)

        case "browser_current_tab":
            return await Self.readCurrentBrowserTab()

        // --- macOS System ---
        case "open_system_settings":
            let pane = args["pane"] as? String
            return await Self.openSystemSettings(pane: pane)

        case "open_path":
            let rawPath = (args["path"] as? String) ?? ""
            switch ToolPermissionManager.resolveAndValidateSafePath(rawPath) {
            case .failure(let err):
                return ["ok": false, "error": err.localizedDescription]
            case .success(let url):
                guard FileManager.default.fileExists(atPath: url.path) else {
                    return ["ok": false, "error": "File or folder does not exist at \(url.path)"]
                }
                let opened = await MainActor.run { NSWorkspace.shared.open(url) }
                return opened
                    ? ["ok": true, "path": url.path, "summary": "Opened \(url.lastPathComponent)"]
                    : ["ok": false, "error": "Failed to open \(url.path)"]
            }

        case "execute_shortcut_keys":
            let keys = (args["keys"] as? [String]) ?? []
            guard AXIsProcessTrusted() else {
                return ["ok": false, "error": "Accessibility permission is required to send keyboard shortcuts."]
            }
            let modAliases: Set<String> = ["cmd", "command", "shift", "opt", "option", "alt", "ctrl", "control"]
            let mods = keys.filter { modAliases.contains($0.lowercased()) }
            guard let mainKey = keys.last(where: { !modAliases.contains($0.lowercased()) }) else {
                return ["ok": false, "error": "Missing main key in shortcut."]
            }
            InputSynth.pressKey(mainKey, modifiers: mods)
            return ["ok": true, "keys": keys, "summary": "Pressed \(keys.joined(separator: "+"))"]

        case "run_macos_shortcut":
            let shortcutName = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return await Self.runApprovedMacOSShortcut(name: shortcutName)

        case "system_info":
            return await Self.collectSystemInfo()

        case "click_element":
            let label = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let role = args["role"] as? String
            guard AXIsProcessTrusted() else {
                return ["ok": false, "error": "Accessibility permission is required to press UI controls."]
            }
            let elements = AXTree.enumerateFrontmost()
            guard let match = AXTree.bestMatch(in: elements, name: label, role: role) else {
                return ["ok": false, "error": "No accessible UI element matching '\(label)' in the active window."]
            }
            // Prefer AXPress exclusively over fragile coordinate clicking whenever possible.
            if AXTree.tryPress(match.element) {
                return ["ok": true, "clicked": match.title, "role": match.role, "via": "AXPress", "summary": "Pressed '\(match.title)'"]
            }
            InputSynth.clickPoint(CGPoint(x: match.frame.midX, y: match.frame.midY))
            return ["ok": true, "clicked": match.title, "role": match.role, "via": "AXFrameCenter", "summary": "Clicked '\(match.title)'"]

        // --- Contextual Screen Awareness ---
        case "inspect_screen_context":
            let query = args["focus_query"] as? String
            if let inspector = screenContextInspector {
                return await inspector(query)
            }
            return ["ok": false, "error": "Screen context service is not configured."]

        // --- Restricted Tools (only reachable when explicitly enabled AND user-confirmed) ---
        case "run_shell":
            let cmd = (args["command"] as? String) ?? ""
            let res = await ShellRunner.run(cmd)
            var out: [String: Any] = res
            out["ok"] = (res["error"] == nil && res["blocked"] == nil)
            return out

        case "run_applescript":
            let script = (args["script"] as? String) ?? ""
            let res = AppleScriptRunner.run(script)
            var out: [String: Any] = res
            out["ok"] = (res["error"] == nil)
            return out

        case "browser_run_js":
            let js = (args["js"] as? String) ?? ""
            var res = BrowserBridge.runJS(js)
            res["ok"] = (res["error"] == nil)
            return res

        default:
            return ["ok": false, "error": "Unsupported tool '\(name)'."]
        }
    }

    // MARK: - Application Helpers

    private static func resolveApplicationURL(name: String) -> URL? {
        let ws = NSWorkspace.shared
        if name.contains("."), let bundleURL = ws.urlForApplication(withBundleIdentifier: name) {
            return bundleURL
        }
        let cleaned = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        let searchDirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "\(NSHomeDirectory())/Applications",
            "/Volumes/Storage/Applications"
        ]
        for dir in searchDirs {
            let exact = "\(dir)/\(cleaned).app"
            if FileManager.default.fileExists(atPath: exact) {
                return URL(fileURLWithPath: exact)
            }
            // Case-insensitive directory match (e.g. "logic pro" -> "Logic Pro.app")
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                if let match = entries.first(where: {
                    $0.lowercased() == "\(cleaned.lowercased()).app"
                }) {
                    return URL(fileURLWithPath: "\(dir)/\(match)")
                }
            }
        }
        return nil
    }

    private static func openApplicationVerified(name: String) async -> [String: Any] {
        // If already running, activate directly and confirm.
        let alreadyRunning: String? = await MainActor.run {
            let q = name.lowercased()
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.activationPolicy == .regular &&
                (($0.localizedName?.lowercased() == q) || ($0.bundleIdentifier?.lowercased() == q))
            }) {
                running.activate(options: [.activateAllWindows])
                return running.localizedName ?? name
            }
            return nil
        }
        if let activeName = alreadyRunning {
            return ["ok": true, "app": activeName, "already_running": true, "summary": "Opened \(activeName)"]
        }

        guard let appURL = resolveApplicationURL(name: name) else {
            return ["ok": false, "error": "Application '\(name)' was not found on this Mac."]
        }

        return await withCheckedContinuation { cont in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { runningApp, error in
                if let error {
                    cont.resume(returning: ["ok": false, "error": error.localizedDescription])
                } else {
                    let displayName = runningApp?.localizedName ?? appURL.deletingPathExtension().lastPathComponent
                    cont.resume(returning: ["ok": true, "app": displayName, "summary": "Opened \(displayName)"])
                }
            }
        }
    }

    private static func quitApplicationSafely(name: String) async -> [String: Any] {
        let q = name.lowercased()
        let matched: NSRunningApplication? = await MainActor.run {
            NSWorkspace.shared.runningApplications.first(where: {
                $0.activationPolicy == .regular &&
                (($0.localizedName?.lowercased() == q) || ($0.bundleIdentifier?.lowercased() == q))
            })
        }
        guard let app = matched else {
            return ["ok": false, "error": "Application '\(name)' is not currently running."]
        }
        let appName = app.localizedName ?? name
        let requested = await MainActor.run { app.terminate() }
        return requested
            ? ["ok": true, "app": appName, "summary": "Requested \(appName) to quit safely"]
            : ["ok": false, "error": "\(appName) declined or deferred quitting (check for unsaved changes)."]
    }

    @MainActor
    static func focusedWindowTitleOfFrontmost() -> String? {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef else { return nil }
        let axWin = winRef as! AXUIElement
        var titleRef: AnyObject?
        guard AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String, !title.isEmpty else { return nil }
        return title
    }

    @MainActor
    private static func resolveTargetApp(query: String?) -> NSRunningApplication? {
        guard let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else {
            return NSWorkspace.shared.frontmostApplication
        }
        let lower = q.lowercased()
        return NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular &&
            (($0.localizedName?.lowercased() == lower) || ($0.localizedName?.lowercased().contains(lower) == true))
        })
    }

    @MainActor
    private static func minimizeWindow(appQuery: String?) -> [String: Any] {
        guard AXIsProcessTrusted() else {
            return ["ok": false, "error": "Accessibility permission is required to minimize windows."]
        }
        guard let app = resolveTargetApp(query: appQuery) else {
            return ["ok": false, "error": "Target application not found."]
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: AnyObject?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) != .success || winRef == nil {
            var listRef: AnyObject?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &listRef) == .success,
               let wins = listRef as? [AXUIElement] {
                winRef = wins.first
            }
        }
        guard let targetWin = winRef else {
            return ["ok": false, "error": "No minimizable window found for \(app.localizedName ?? "application")."]
        }
        let axWin = targetWin as! AXUIElement
        let err = AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        return err == .success
            ? ["ok": true, "app": app.localizedName ?? "", "summary": "Minimized window in \(app.localizedName ?? "app")"]
            : ["ok": false, "error": "Could not minimize window (AX code \(err.rawValue))."]
    }

    @MainActor
    private static func switchWindow(appQuery: String?, titleQuery: String?) -> [String: Any] {
        guard AXIsProcessTrusted() else {
            return ["ok": false, "error": "Accessibility permission is required to switch windows."]
        }
        guard let app = resolveTargetApp(query: appQuery) else {
            return ["ok": false, "error": "Target application not found."]
        }
        app.activate(options: [.activateAllWindows])
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var listRef: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &listRef) == .success,
              let wins = listRef as? [AXUIElement], !wins.isEmpty else {
            return ["ok": false, "error": "No open windows found for \(app.localizedName ?? "app")."]
        }

        var chosen: AXUIElement?
        var chosenTitle = ""
        if let q = titleQuery?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !q.isEmpty {
            for w in wins {
                var tRef: AnyObject?
                let title = (AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &tRef) == .success)
                    ? ((tRef as? String) ?? "") : ""
                if title.lowercased().contains(q) {
                    chosen = w
                    chosenTitle = title
                    break
                }
            }
        } else {
            // Cycle to next window after currently focused one
            chosen = wins.count > 1 ? wins[1] : wins[0]
            var tRef: AnyObject?
            if let c = chosen, AXUIElementCopyAttributeValue(c, kAXTitleAttribute as CFString, &tRef) == .success {
                chosenTitle = (tRef as? String) ?? ""
            }
        }

        guard let win = chosen else {
            return ["ok": false, "error": "No window matching '\(titleQuery ?? "")'."]
        }
        _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        return ["ok": true, "app": app.localizedName ?? "", "window": chosenTitle, "summary": "Switched to window '\(chosenTitle)'"]
    }

    // MARK: - Media & System Audio Helpers

    private static func runningMusicPlayerBundle() async -> String? {
        await MainActor.run {
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            if running.contains("com.spotify.client") { return "com.spotify.client" }
            if running.contains("com.apple.Music") { return "com.apple.Music" }
            return nil
        }
    }

    private static func performMediaControl(action: String) async -> [String: Any] {
        let playerBundle = await runningMusicPlayerBundle()

        if let bundle = playerBundle {
            let appName = (bundle == "com.spotify.client") ? "Spotify" : "Music"
            let command: String
            switch action {
            case "play", "resume": command = "play"
            case "pause":          command = "pause"
            case "stop":           command = (appName == "Spotify") ? "pause" : "stop"
            case "next":           command = "next track"
            case "previous":       command = "previous track"
            default:               return ["ok": false, "error": "Unsupported media action '\(action)'."]
            }
            let script = """
            tell application "\(appName)"
                \(command)
                return (player state as string)
            end tell
            """
            let res = AppleScriptRunner.run(script)
            if let err = res["error"] {
                return ["ok": false, "player": appName, "error": err]
            }
            let state = res["result"] ?? "updated"
            return ["ok": true, "player": appName, "action": action, "player_state": state, "summary": "\(appName): \(action) (\(state))"]
        }

        // System media-key fallback for browser/QuickTime/other Now Playing sources.
        // Note: For "play" when no player is open, launch Music.app first if requested.
        let keyType: Int32
        switch action {
        case "play", "pause", "resume", "stop": keyType = 16 // NX_KEYTYPE_PLAY
        case "next":                            keyType = 17 // NX_KEYTYPE_NEXT
        case "previous":                        keyType = 18 // NX_KEYTYPE_PREVIOUS
        default: return ["ok": false, "error": "Unsupported media action '\(action)'."]
        }
        let posted = await MainActor.run { Self.postMediaKey(keyType) }
        return posted
            ? ["ok": true, "player": "System Media", "action": action, "summary": "Sent system media '\(action)'"]
            : ["ok": false, "error": "No active media player responded to '\(action)'."]
    }

    @MainActor
    private static func postMediaKey(_ key: Int32) -> Bool {
        func send(down: Bool) -> Bool {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | (down ? (0xa << 8) : (0xb << 8)))
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ), let cg = ev.cgEvent else {
                return false
            }
            cg.post(tap: .cghidEventTap)
            return true
        }
        return send(down: true) && send(down: false)
    }

    private static func queryNowPlaying() async -> [String: Any] {
        for appName in ["Music", "Spotify"] {
            let bundle = (appName == "Spotify") ? "com.spotify.client" : "com.apple.Music"
            let isRunning = await MainActor.run {
                NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundle }
            }
            guard isRunning else { continue }
            let script = """
            tell application "\(appName)"
                set st to (player state as string)
                if st is "playing" or st is "paused" then
                    set tName to name of current track
                    set tArtist to artist of current track
                    return st & "||" & tName & "||" & tArtist
                else
                    return st & "||||"
                end if
            end tell
            """
            let res = AppleScriptRunner.run(script)
            if let raw = res["result"], !raw.isEmpty {
                let parts = raw.components(separatedBy: "||")
                let state = parts.first ?? "stopped"
                let track = parts.count > 1 ? parts[1] : ""
                let artist = parts.count > 2 ? parts[2] : ""
                if !track.isEmpty {
                    return [
                        "ok": true,
                        "player": appName,
                        "state": state,
                        "track": track,
                        "artist": artist,
                        "summary": "\(track) by \(artist) (\(state) in \(appName))"
                    ]
                }
            }
        }
        return ["ok": true, "state": "stopped", "summary": "No track is currently playing in Music or Spotify."]
    }

    static func readVolumeSettings() -> (volume: Int, muted: Bool)? {
        let res = AppleScriptRunner.run("""
        set s to get volume settings
        return ((output volume of s) as string) & "," & ((output muted of s) as string)
        """)
        guard let raw = res["result"] else { return nil }
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let vol = Int(parts[0]) else { return nil }
        return (vol, parts[1].lowercased() == "true")
    }

    private static func setSystemVolume(level: Int) -> [String: Any] {
        let clamped = min(100, max(0, level))
        let res = AppleScriptRunner.run("""
        set volume output volume \(clamped) without output muted
        set s to get volume settings
        return (output volume of s) as string
        """)
        if let err = res["error"] {
            return ["ok": false, "error": err]
        }
        let verified = Int(res["result"] ?? "") ?? clamped
        return ["ok": true, "volume": verified, "muted": false, "summary": "Volume set to \(verified)%"]
    }

    private static func adjustSystemVolume(delta: Int) -> [String: Any] {
        guard let current = readVolumeSettings() else {
            return ["ok": false, "error": "Could not read current system volume."]
        }
        let target = min(100, max(0, current.volume + delta))
        return setSystemVolume(level: target)
    }

    private static func setSystemMute(muted: Bool) -> [String: Any] {
        let clause = muted ? "with output muted" : "without output muted"
        let res = AppleScriptRunner.run("""
        set volume \(clause)
        set s to get volume settings
        return (output muted of s) as string
        """)
        if let err = res["error"] {
            return ["ok": false, "error": err]
        }
        let verifiedMuted = (res["result"]?.lowercased() == "true")
        return [
            "ok": true,
            "muted": verifiedMuted,
            "summary": verifiedMuted ? "System audio muted" : "System audio unmuted"
        ]
    }

    // MARK: - Browser Helpers

    private static func openDefaultBrowser() async -> [String: Any] {
        guard let probeURL = URL(string: "https://www.apple.com"),
              let browserAppURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL) else {
            return ["ok": false, "error": "Could not determine the default web browser."]
        }
        let browserName = browserAppURL.deletingPathExtension().lastPathComponent
        return await openApplicationVerified(name: browserName)
    }

    private static func openNewBrowserTab() async -> [String: Any] {
        let frontName = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }
        if frontName == "Safari" {
            let res = AppleScriptRunner.run("""
            tell application "Safari"
                activate
                if (count of windows) is 0 then
                    make new document
                else
                    tell front window to set current tab to (make new tab)
                end if
                return "ok"
            end tell
            """)
            return res["error"] == nil
                ? ["ok": true, "browser": "Safari", "summary": "Opened new tab in Safari"]
                : ["ok": false, "error": res["error"] ?? "Safari error"]
        }
        if ["Google Chrome", "Brave Browser", "Microsoft Edge", "Arc"].contains(frontName) {
            let res = AppleScriptRunner.run("""
            tell application "\(frontName)"
                activate
                if (count of windows) is 0 then
                    make new window
                else
                    tell front window to make new tab at end of tabs
                end if
                return "ok"
            end tell
            """)
            return res["error"] == nil
                ? ["ok": true, "browser": frontName, "summary": "Opened new tab in \(frontName)"]
                : ["ok": false, "error": res["error"] ?? "Browser error"]
        }
        // Open default browser first, then open blank tab if Accessibility is available
        let opened = await openDefaultBrowser()
        if (opened["ok"] as? Bool) == true, AXIsProcessTrusted() {
            try? await Task.sleep(nanoseconds: 250_000_000)
            InputSynth.pressKey("t", modifiers: ["cmd"])
        }
        return opened
    }

    private static func navigateBrowser(direction: String) async -> [String: Any] {
        let frontName = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }
        let supported = ["Safari", "Google Chrome", "Brave Browser", "Microsoft Edge", "Arc", "Firefox"]
        guard supported.contains(frontName) else {
            return ["ok": false, "error": "Bring a web browser to the front before navigating \(direction)."]
        }
        guard AXIsProcessTrusted() else {
            return ["ok": false, "error": "Accessibility permission is required for browser history navigation."]
        }
        // Standard macOS browser back/forward chords: Cmd+LeftArrow / Cmd+RightArrow
        let key = (direction == "forward") ? "right" : "left"
        InputSynth.pressKey(key, modifiers: ["cmd"])
        return ["ok": true, "browser": frontName, "direction": direction, "summary": "Navigated \(direction) in \(frontName)"]
    }

    private static func readCurrentBrowserTab() async -> [String: Any] {
        let candidates = ["Safari", "Google Chrome", "Brave Browser", "Microsoft Edge", "Arc"]
        let frontName = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" }
        let ordered = candidates.contains(frontName)
            ? [frontName] + candidates.filter { $0 != frontName }
            : candidates

        for browser in ordered {
            let isRunning = await MainActor.run {
                NSWorkspace.shared.runningApplications.contains { $0.localizedName == browser }
            }
            guard isRunning else { continue }

            let script: String
            if browser == "Safari" {
                script = """
                tell application "Safari"
                    if (count of windows) is 0 then return ""
                    set tName to name of current tab of front window
                    set tURL to URL of current tab of front window
                    return tName & "||" & tURL
                end tell
                """
            } else {
                script = """
                tell application "\(browser)"
                    if (count of windows) is 0 then return ""
                    set tName to title of active tab of front window
                    set tURL to URL of active tab of front window
                    return tName & "||" & tURL
                end tell
                """
            }
            let res = AppleScriptRunner.run(script)
            if let raw = res["result"], !raw.isEmpty {
                let parts = raw.components(separatedBy: "||")
                let title = parts.first ?? ""
                let url = parts.count > 1 ? parts[1] : ""
                return [
                    "ok": true,
                    "browser": browser,
                    "title": title,
                    "url": url,
                    "summary": "\(title) (\(browser))"
                ]
            }
        }
        return ["ok": false, "error": "No open browser window was found."]
    }

    // MARK: - macOS System Helpers

    private static func openSystemSettings(pane: String?) async -> [String: Any] {
        let anchorMap: [String: String] = [
            "privacy": "x-apple.systempreferences:com.apple.preference.security",
            "microphone": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            "accessibility": "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "screen": "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "sound": "x-apple.systempreferences:com.apple.Sound-Settings.extension",
            "bluetooth": "x-apple.systempreferences:com.apple.BluetoothSettings",
            "wifi": "x-apple.systempreferences:com.apple.wifi-settings-extension",
            "displays": "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            "keyboard": "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            "general": "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings"
        ]
        if let rawPane = pane?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let urlStr = anchorMap[rawPane],
           let url = URL(string: urlStr) {
            let ok = await MainActor.run { NSWorkspace.shared.open(url) }
            return ok
                ? ["ok": true, "pane": rawPane, "summary": "Opened System Settings (\(rawPane))"]
                : ["ok": false, "error": "Could not open System Settings pane '\(rawPane)'."]
        }
        return await openApplicationVerified(name: "System Settings")
    }

    private static func runApprovedMacOSShortcut(name: String) async -> [String: Any] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                let pipe = Pipe()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                proc.arguments = ["run", name]
                proc.standardOutput = pipe
                proc.standardError = pipe

                do {
                    try proc.run()
                } catch {
                    cont.resume(returning: ["ok": false, "error": error.localizedDescription])
                    return
                }

                var timedOut = false
                let watchdog = DispatchWorkItem {
                    if proc.isRunning { timedOut = true; proc.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
                proc.waitUntilExit()
                watchdog.cancel()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if timedOut {
                    cont.resume(returning: ["ok": false, "error": "Shortcut '\(name)' timed out after 20s."])
                } else if proc.terminationStatus == 0 {
                    cont.resume(returning: ["ok": true, "shortcut": name, "output": String(output.prefix(500)), "summary": "Ran Shortcut '\(name)'"])
                } else {
                    cont.resume(returning: ["ok": false, "error": output.isEmpty ? "Shortcut exited with status \(proc.terminationStatus)" : output])
                }
            }
        }
    }

    private static func collectSystemInfo() async -> [String: Any] {
        let info = ProcessInfo.processInfo
        let memGB = Double(info.physicalMemory) / (1024 * 1024 * 1024)
        let thermal: String = {
            switch info.thermalState {
            case .nominal:  return "nominal"
            case .fair:     return "fair"
            case .serious:  return "serious"
            case .critical: return "critical"
            @unknown default: return "unknown"
            }
        }()
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName ?? "None" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        return [
            "ok": true,
            "os_version": info.operatingSystemVersionString,
            "cpu_cores": info.activeProcessorCount,
            "memory_gb": Int(memGB.rounded()),
            "thermal_state": thermal,
            "uptime_hours": Double(Int((info.systemUptime / 3600) * 10)) / 10.0,
            "local_time": formatter.string(from: Date()),
            "frontmost_app": front,
            "summary": "macOS \(info.operatingSystemVersionString), \(Int(memGB.rounded())) GB RAM, thermal \(thermal)"
        ]
    }

    private static func intVal(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String, let i = Int(s) { return i }
        return nil
    }

    static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
