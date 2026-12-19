import Foundation

@main
struct TestRunnerMain {
    static func main() async {
        print("CursorVoice Automated Test Suite")
        print("================================")
        let runner = TestSuiteRunner()
        await ProviderAndAppleIntelligenceTests.register(into: runner)
        await AudioAndStateMachineTests.register(into: runner)
        await ToolRoutingAndSecurityTests.register(into: runner)
        await ContextAwarenessTests.register(into: runner)
        await StudioModeTests.register(into: runner)
        await EndToEndAcceptanceTests.register(into: runner)
        let ok = await runner.runAll()
        if !ok {
            Foundation.exit(1)
        }
    }
}
