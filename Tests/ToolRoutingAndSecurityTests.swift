import Foundation

enum ToolRoutingAndSecurityTests {
    static func register(into runner: TestSuiteRunner) async {
        await runner.add("DeterministicCommandRouter: matches English & Spanish commands and defers complex prompts to LLM") {
            let safari = DeterministicCommandRouter.match(utterance: "Open Safari.")
            try expectEqual(safari?.toolName, "open_app")

            let pauseEN = DeterministicCommandRouter.match(utterance: "Pause my music")
            try expectEqual(pauseEN?.toolName, "media_control")
            try expectEqual(pauseEN?.argumentsJSON, "{\"action\":\"pause\"}")

            let pauseES = DeterministicCommandRouter.match(utterance: "Pausa la música")
            try expectEqual(pauseES?.toolName, "media_control")

            let volDown = DeterministicCommandRouter.match(utterance: "Turn down the volume.")
            try expectEqual(volDown?.toolName, "volume_adjust")
            try expectEqual(volDown?.argumentsJSON, "{\"delta\":-15}")

            let youtube = DeterministicCommandRouter.match(utterance: "Open YouTube")
            try expectEqual(youtube?.toolName, "browser_open_url")
            try expect(youtube?.argumentsJSON.contains("youtube.com") == true, "Expected YouTube URL")

            let activeApp = DeterministicCommandRouter.match(utterance: "What application am I using?")
            try expectEqual(activeApp?.toolName, "frontmost_app")

            // Complex / explanatory queries must return nil so Apple Intelligence handles them.
            let explainES = DeterministicCommandRouter.match(utterance: "Explícame qué hace esta aplicación.")
            try expect(explainES == nil, "Explanatory question must pass through to LLM")

            let windowQ = DeterministicCommandRouter.match(utterance: "What is this window showing?")
            try expect(windowQ == nil, "Screen inspection question must pass through to LLM")
        }

        await runner.add("ToolPermissionManager: enforces risk tiers, sensitive confirmation, and blocks disabledByDefault scripting") {
            await MainActor.run { ActionHistoryStore.shared.clear() }

            final class PolicyBox: @unchecked Sendable {
                var policy = ToolPermissionPolicy.defaultPolicy
                var approveNextSensitive = false
                var confirmationCount = 0
            }
            let box = PolicyBox()

            let mgr = ToolPermissionManager(
                policyProvider: { box.policy },
                confirmationHandler: { _ in
                    box.confirmationCount += 1
                    return box.approveNextSensitive
                }
            )
            let service = ComputerControlService(
                permissionManager: mgr,
                policyProvider: { box.policy }
            )

            // 1. Read-only tool executes without confirmation
            let sysRes = await service.executeTool(name: "system_info", argumentsJSON: "{}")
            try expect(sysRes.outputJSON.contains("\"ok\":true"), "system_info should succeed: \(sysRes.outputJSON)")
            try expectEqual(box.confirmationCount, 0)

            // 2. Disabled-by-default tools (run_shell, run_applescript, browser_run_js) are hard-blocked
            let toolsAdvertised = await service.availableTools()
            try expect(!toolsAdvertised.contains(where: { $0.name == "run_shell" }), "run_shell must not be advertised by default")
            try expect(!toolsAdvertised.contains(where: { $0.name == "run_applescript" }), "run_applescript must not be advertised by default")

            let shellBlocked = await service.executeTool(name: "run_shell", argumentsJSON: "{\"command\":\"whoami\"}")
            try expect(shellBlocked.outputJSON.contains("\"denied\":true"), "run_shell must be denied by default")

            // 3. Sensitive tool (quit_app) invokes confirmation handler and blocks when denied
            box.approveNextSensitive = false
            let quitDenied = await service.executeTool(name: "quit_app", argumentsJSON: "{\"name\":\"Calculator\"}")
            try expectEqual(box.confirmationCount, 1)
            try expect(quitDenied.outputJSON.contains("\"denied\":true"), "Sensitive quit_app must abort when user denies")

            // 4. Dry-run mode skips mutating lowRisk actions cleanly
            box.policy.dryRun = true
            let dryRunOpen = await service.executeTool(name: "open_app", argumentsJSON: "{\"name\":\"Safari\"}")
            try expect(dryRunOpen.outputJSON.contains("\"dry_run\":true"), "Dry-run should skip actual launch")

            let historyCount = await MainActor.run { ActionHistoryStore.shared.entries.count }
            try expect(historyCount >= 4, "ActionHistoryStore must record executed, denied, and dry-run actions")
        }

        await runner.add("ToolPermissionManager: validates URLs, blocks credential directories, and enforces Shortcut allowlist") {
            let policy = ToolPermissionPolicy(
                lowRiskToolsEnabled: true,
                confirmSensitiveActions: false,
                enableRestrictedScriptingTools: false,
                screenAwarenessEnabled: true,
                studioModeEnabled: false,
                studioTutorMode: true,
                dryRun: false,
                approvedShortcutNames: ["Morning Focus"]
            )

            // URL validation
            try expect(ToolPermissionManager.normalizeAndValidateHTTPURL("https://apple.com") != nil)
            try expect(ToolPermissionManager.normalizeAndValidateHTTPURL("youtube.com")?.absoluteString == "https://youtube.com")
            try expect(ToolPermissionManager.normalizeAndValidateHTTPURL("javascript:alert(1)") == nil, "Must reject javascript: URLs")
            try expect(ToolPermissionManager.normalizeAndValidateHTTPURL("file:///etc/passwd") == nil, "Must reject file: URLs")

            // Protected credential / secret path blocking
            try expect(ToolPermissionManager.validateSafeFilePath("~/.ssh/id_rsa") != nil, "Must block ~/.ssh")
            try expect(ToolPermissionManager.validateSafeFilePath("~/Library/Keychains/login.keychain-db") != nil, "Must block Keychains")
            try expect(ToolPermissionManager.validateSafeFilePath("Downloads") == nil, "Must allow Downloads folder")

            // Keyboard shortcut safety
            try expect(ToolPermissionManager.validateKeyboardShortcut(["cmd", "t"]) == nil, "Cmd+T is safe")
            try expect(ToolPermissionManager.validateKeyboardShortcut(["cmd", "q"]) != nil, "Cmd+Q must use quit_app")
            try expect(ToolPermissionManager.validateKeyboardShortcut(["cmd", "delete"]) != nil, "Cmd+Delete must be blocked")

            // Approved macOS Shortcuts allowlist
            try expect(
                ToolPermissionManager.validateArguments(toolName: "run_macos_shortcut", arguments: ["name": "Morning Focus"], policy: policy) == nil,
                "Approved shortcut should pass validation"
            )
            try expect(
                ToolPermissionManager.validateArguments(toolName: "run_macos_shortcut", arguments: ["name": "Unapproved Script"], policy: policy) != nil,
                "Unapproved shortcut must be rejected"
            )
        }
    }
}
