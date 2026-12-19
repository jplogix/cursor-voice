import Foundation

enum StudioModeTests {
    static func register(into runner: TestSuiteRunner) async {
        await runner.add("LogicProStudioController: enforces Studio Mode enablement, read-only Tutor Mode, and plugin detection") {
            final class PolicyHolder: @unchecked Sendable {
                var policy = ToolPermissionPolicy.defaultPolicy
            }
            let holder = PolicyHolder()

            let mgr = ToolPermissionManager(
                policyProvider: { holder.policy },
                confirmationHandler: { _ in true }
            )
            let service = ComputerControlService(
                permissionManager: mgr,
                policyProvider: { holder.policy },
                studioToolProvider: { LogicProStudioController.studioTools },
                studioToolExecutor: { name, args in
                    await LogicProStudioController.execute(toolName: name, arguments: args)
                }
            )

            // 1. Studio Mode OFF by default -> Studio tools excluded & blocked
            let defaultTools = await service.availableTools()
            try expect(!defaultTools.contains(where: { $0.name == "logic_transport" }), "Studio tools must not be advertised when Studio Mode is OFF")
            let offDenied = await service.executeTool(name: "logic_transport", argumentsJSON: "{\"command\":\"play\"}")
            try expect(offDenied.outputJSON.contains("\"denied\":true"), "Studio transport must be denied when Studio Mode is OFF")

            // 2. Studio Mode ON + Tutor Mode ON (read-only) -> Tutor guidance succeeds, transport is blocked
            holder.policy.studioModeEnabled = true
            holder.policy.studioTutorMode = true

            let studioTools = await service.availableTools()
            try expect(studioTools.contains(where: { $0.name == "logic_tutor_guidance" }), "Studio tools should be advertised when Studio Mode is ON")

            let guidance = await service.executeTool(
                name: "logic_tutor_guidance",
                argumentsJSON: "{\"topic\":\"Compressor threshold\"}"
            )
            try expect(guidance.outputJSON.contains("\"ok\":true"), "Read-only Tutor Mode guidance must succeed")
            try expect(guidance.outputJSON.contains("Ratio"), "Expected Compressor production guidance")

            let tutorBlockedTransport = await service.executeTool(
                name: "logic_transport",
                argumentsJSON: "{\"command\":\"toggle_cycle\"}"
            )
            try expect(tutorBlockedTransport.outputJSON.contains("\"denied\":true"), "Tutor Mode must block transport/state changes")

            // 3. Plugin window classification & read-only CoreAudio summary
            let sampleWindows = [
                "DemoSong - Tracks",
                "DemoSong - Mixer",
                "Channel EQ",
                "Inst 1: Alchemy",
                "Compressor"
            ]
            let detectedPlugins = LogicProStudioController.classifyPluginWindows(from: sampleWindows)
            try expectEqual(detectedPlugins, ["Channel EQ", "Inst 1: Alchemy", "Compressor"])

            let audioSummary = LogicProStudioController.readOnlyAudioHardwareSummary()
            try expect(audioSummary.contains("Read-Only") || audioSummary.contains("read-only"), "Audio summary must be read-only: \(audioSummary)")
        }
    }
}
