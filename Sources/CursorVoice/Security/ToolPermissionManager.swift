import Foundation
import AppKit

/// Request presented to the user when a `sensitive` or opted-in restricted tool requires confirmation.
struct ToolConfirmationRequest: Equatable, Sendable {
    let toolName: String
    let friendlyLabel: String
    let riskTier: AIToolRiskTier
    let targetSummary: String
}

/// Policy snapshot read by `ToolPermissionManager` so permission checks are value-typed and testable.
struct ToolPermissionPolicy: Equatable, Sendable {
    var lowRiskToolsEnabled: Bool
    var confirmSensitiveActions: Bool
    var enableRestrictedScriptingTools: Bool
    var screenAwarenessEnabled: Bool
    var studioModeEnabled: Bool
    var studioTutorMode: Bool
    var dryRun: Bool
    var approvedShortcutNames: Set<String>

    static let defaultPolicy = ToolPermissionPolicy(
        lowRiskToolsEnabled: true,
        confirmSensitiveActions: true,
        enableRestrictedScriptingTools: false,
        screenAwarenessEnabled: true,
        studioModeEnabled: false,
        studioTutorMode: true,
        dryRun: false,
        approvedShortcutNames: []
    )
}

/// Result of permission & argument validation before a tool executes.
enum ToolGateOutcome: Equatable, Sendable {
    case proceed(decision: ToolAuthorizationDecision)
    case dryRun(summary: String)
    case denied(decision: ToolAuthorizationDecision, reason: String)
}

/// Centralized security boundary between untrusted LLM/router requests and macOS system APIs.
///
/// Responsibilities:
/// - Classifies every tool into `readOnly`, `lowRisk`, `sensitive`, or `disabledByDefault`.
/// - Disables unrestricted `run_shell`, `run_applescript`, and `browser_run_js` by default.
/// - Validates URLs, file paths (blocking `~/.ssh`, Keychains, TCC, etc.), keyboard shortcuts, and approved macOS Shortcuts.
/// - Requests explicit user confirmation for sensitive actions.
final class ToolPermissionManager: @unchecked Sendable {
    typealias PolicyProvider = @Sendable () async -> ToolPermissionPolicy
    typealias ConfirmationHandler = @Sendable (ToolConfirmationRequest) async -> Bool

    private let policyProvider: PolicyProvider
    private let confirmationHandler: ConfirmationHandler

    init(policyProvider: @escaping PolicyProvider,
         confirmationHandler: ConfirmationHandler? = nil) {
        self.policyProvider = policyProvider
        self.confirmationHandler = confirmationHandler ?? Self.presentNativeConfirmationDialog
    }

    /// Evaluates policy, validates arguments, and requests user confirmation if required.
    func authorize(descriptor: AIToolDescriptor, arguments: [String: Any]) async -> ToolGateOutcome {
        let policy = await policyProvider()

        // 1. Validate arguments & scope BEFORE any user prompt or execution.
        if let validationError = Self.validateArguments(toolName: descriptor.name, arguments: arguments, policy: policy) {
            return .denied(decision: .deniedByPolicy, reason: validationError)
        }

        // 2. Feature-specific capability gates.
        if descriptor.category == "screen" && !policy.screenAwarenessEnabled {
            return .denied(decision: .deniedByPolicy, reason: "Screen awareness is turned off in Settings.")
        }
        if descriptor.category == "studio" {
            guard policy.studioModeEnabled else {
                return .denied(decision: .deniedByPolicy, reason: "Logic Pro Studio Mode is turned off in Settings.")
            }
            if policy.studioTutorMode && descriptor.riskTier != .readOnly {
                return .denied(
                    decision: .deniedByPolicy,
                    reason: "Studio Tutor Mode is read-only. Turn off Tutor Mode in Settings → Studio to control Logic Pro playback or markers."
                )
            }
        }

        // 3. Dry-run check for mutating tiers.
        if policy.dryRun && descriptor.riskTier != .readOnly {
            return .dryRun(summary: Self.summarizeArguments(toolName: descriptor.name, arguments: arguments))
        }

        // 4. Risk-tier enforcement.
        switch descriptor.riskTier {
        case .readOnly:
            return .proceed(decision: .allowed)

        case .lowRisk:
            guard policy.lowRiskToolsEnabled else {
                return .denied(decision: .deniedByPolicy, reason: "Automatic low-risk Mac actions are disabled in Settings.")
            }
            return .proceed(decision: .allowed)

        case .sensitive:
            if policy.confirmSensitiveActions {
                let req = ToolConfirmationRequest(
                    toolName: descriptor.name,
                    friendlyLabel: descriptor.friendlyLabel,
                    riskTier: .sensitive,
                    targetSummary: Self.summarizeArguments(toolName: descriptor.name, arguments: arguments)
                )
                let approved = await confirmationHandler(req)
                return approved
                    ? .proceed(decision: .confirmedByUser)
                    : .denied(decision: .deniedByUser, reason: "User declined sensitive action '\(descriptor.friendlyLabel)'.")
            }
            return .proceed(decision: .allowed)

        case .disabledByDefault:
            guard policy.enableRestrictedScriptingTools else {
                return .denied(
                    decision: .deniedByPolicy,
                    reason: "Tool '\(descriptor.name)' is disabled by default for security. Use typed computer-control tools instead."
                )
            }
            // Even when opted in, restricted scripting ALWAYS requires explicit confirmation.
            let req = ToolConfirmationRequest(
                toolName: descriptor.name,
                friendlyLabel: descriptor.friendlyLabel,
                riskTier: .disabledByDefault,
                targetSummary: Self.summarizeArguments(toolName: descriptor.name, arguments: arguments)
            )
            let approved = await confirmationHandler(req)
            return approved
                ? .proceed(decision: .confirmedByUser)
                : .denied(decision: .deniedByUser, reason: "User declined restricted scripting action '\(descriptor.name)'.")
        }
    }

    // MARK: - Argument & Scope Validators

    static func validateArguments(toolName: String,
                                  arguments: [String: Any],
                                  policy: ToolPermissionPolicy) -> String? {
        switch toolName {
        case "open_app", "activate_app", "quit_app":
            let raw = ((arguments["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return "Application name cannot be empty." }
            if raw.count > 120 || raw.contains("/") || raw.contains("..") {
                return "Invalid application name '\(raw)'."
            }
            if toolName == "quit_app" {
                let lower = raw.lowercased()
                if lower == "finder" || lower == "com.apple.finder" || lower == "cursorvoice" || lower == "cursor voice" {
                    return "Quitting \(raw) is blocked for session safety."
                }
            }
            return nil

        case "browser_open_url":
            let raw = ((arguments["url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalized = normalizeAndValidateHTTPURL(raw) else {
                return "Only valid http:// or https:// URLs are permitted (rejected '\(raw)')."
            }
            _ = normalized
            return nil

        case "browser_web_search":
            let q = ((arguments["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return "Search query cannot be empty." }
            if q.count > 300 { return "Search query exceeds maximum length." }
            return nil

        case "browser_navigate":
            let dir = ((arguments["direction"] as? String) ?? "").lowercased()
            if dir != "back" && dir != "forward" {
                return "Direction must be 'back' or 'forward'."
            }
            return nil

        case "volume_set":
            guard let lvl = intValue(arguments["level"]), (0...100).contains(lvl) else {
                return "Volume level must be between 0 and 100."
            }
            return nil

        case "volume_adjust":
            guard let delta = intValue(arguments["delta"]), (-100...100).contains(delta), delta != 0 else {
                return "Volume delta must be a non-zero integer between -100 and 100."
            }
            return nil

        case "open_path":
            let raw = ((arguments["path"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return validateSafeFilePath(raw)

        case "move_file":
            let from = ((arguments["from"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let to = ((arguments["to"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let err = validateSafeFilePath(from) { return err }
            if let err = validateSafeFilePath(to) { return err }
            return nil

        case "execute_shortcut_keys":
            let keys = (arguments["keys"] as? [String]) ?? []
            return validateKeyboardShortcut(keys)

        case "run_macos_shortcut":
            let name = ((arguments["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { return "Shortcut name cannot be empty." }
            if name.contains(";") || name.contains("|") || name.contains("`") || name.contains("$") {
                return "Invalid characters in Shortcut name."
            }
            let allowedLower = Set(policy.approvedShortcutNames.map { $0.lowercased() })
            guard allowedLower.contains(name.lowercased()) else {
                return "macOS Shortcut '\(name)' is not in your Approved Shortcuts list in Settings → Security."
            }
            return nil

        default:
            return nil
        }
    }

    /// Normalizes bare domains (`youtube.com` -> `https://youtube.com`) and rejects non-HTTP(S) schemes.
    static func normalizeAndValidateHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else if trimmed.lowercased().hasPrefix("javascript:") || trimmed.lowercased().hasPrefix("data:") || trimmed.lowercased().hasPrefix("file:") {
            return nil
        } else if trimmed.contains(".") {
            candidate = "https://\(trimmed)"
        } else {
            return nil
        }

        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Resolves friendly folder names (`Downloads`, `Desktop`, `Documents`) and blocks credential/secret directories.
    static func resolveAndValidateSafePath(_ raw: String) -> Result<URL, NSError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(NSError(domain: "ToolPermission", code: 1, userInfo: [NSLocalizedDescriptionKey: "Path cannot be empty."]))
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let expanded: String
        switch trimmed.lowercased() {
        case "downloads", "descargas":
            expanded = home.appendingPathComponent("Downloads").path
        case "desktop", "escritorio":
            expanded = home.appendingPathComponent("Desktop").path
        case "documents", "documentos":
            expanded = home.appendingPathComponent("Documents").path
        case "home", "~":
            expanded = home.path
        default:
            expanded = (trimmed as NSString).expandingTildeInPath
        }

        let canonical = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let lower = canonical.lowercased()
        let homeLower = home.standardizedFileURL.path.lowercased()

        let blockedPrefixes = [
            "\(homeLower)/.ssh",
            "\(homeLower)/.aws",
            "\(homeLower)/.gnupg",
            "\(homeLower)/.config/gh",
            "\(homeLower)/.netrc",
            "\(homeLower)/library/keychains",
            "\(homeLower)/library/cookies",
            "/library/keychains",
            "/library/application support/com.apple.tcc",
            "/private/etc",
            "/etc",
            "/var/db"
        ]

        for prefix in blockedPrefixes {
            if lower == prefix || lower.hasPrefix(prefix + "/") {
                return .failure(NSError(
                    domain: "ToolPermission",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Access to protected credential or system path '\(trimmed)' is blocked."]
                ))
            }
        }

        return .success(URL(fileURLWithPath: canonical))
    }

    static func validateSafeFilePath(_ raw: String) -> String? {
        switch resolveAndValidateSafePath(raw) {
        case .success:
            return nil
        case .failure(let err):
            return err.localizedDescription
        }
    }

    /// Ensures synthesized keyboard shortcuts include at least one standard modifier and are not destructive/lockout chords.
    static func validateKeyboardShortcut(_ keys: [String]) -> String? {
        guard keys.count >= 2 && keys.count <= 4 else {
            return "Keyboard shortcut must specify 1-3 modifiers plus 1 main key."
        }
        let modAliases: Set<String> = ["cmd", "command", "shift", "opt", "option", "alt", "ctrl", "control"]
        let normalized = keys.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let mods = normalized.filter { modAliases.contains($0) }
        let nonMods = normalized.filter { !modAliases.contains($0) }

        guard !mods.isEmpty, nonMods.count == 1, let mainKey = nonMods.first else {
            return "Keyboard shortcut requires at least one modifier (cmd/option/ctrl/shift) and exactly one key."
        }

        let hasCmd = mods.contains("cmd") || mods.contains("command")
        let hasCtrl = mods.contains("ctrl") || mods.contains("control")
        let hasOpt = mods.contains("opt") || mods.contains("option") || mods.contains("alt")

        // Block destructive / system-lock / quit bypass chords:
        if hasCmd && mainKey == "q" && !hasCtrl {
            return "Cmd+Q is blocked in keyboard shortcuts; use quit_app so unsaved-work checks apply."
        }
        if hasCmd && hasCtrl && mainKey == "q" {
            return "Screen-lock chord Cmd+Ctrl+Q is blocked."
        }
        if hasCmd && hasOpt && (mainKey == "esc" || mainKey == "escape") {
            return "Force-Quit chord Cmd+Option+Esc is blocked."
        }
        if hasCmd && (mainKey == "delete" || mainKey == "backspace") {
            return "File-deletion chord Cmd+Delete is blocked."
        }

        return nil
    }

    static func summarizeArguments(toolName: String, arguments: [String: Any]) -> String {
        if arguments.isEmpty { return toolName }
        let pairs = arguments.keys.sorted().compactMap { key -> String? in
            guard let val = arguments[key] else { return nil }
            let str = "\(val)"
            let clipped = str.count > 80 ? String(str.prefix(77)) + "…" : str
            return "\(key)=\(clipped)"
        }
        return pairs.joined(separator: ", ")
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String, let i = Int(s) { return i }
        return nil
    }

    // MARK: - Default Native Confirmation Dialog

    @Sendable
    private static func presentNativeConfirmationDialog(_ req: ToolConfirmationRequest) async -> Bool {
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Allow assistant to \(req.friendlyLabel)?"
            alert.informativeText = """
            Tool: \(req.toolName) (\(req.riskTier.rawValue))
            Details: \(req.targetSummary)

            Only approve this action if you just asked for it.
            """
            alert.alertStyle = req.riskTier == .disabledByDefault ? .critical : .warning
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Deny")
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
}
