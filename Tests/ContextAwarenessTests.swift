import Foundation

enum ContextAwarenessTests {
    static func register(into runner: TestSuiteRunner) async {
        await runner.add("ContextAwarenessService: triggers visual OCR only on screen/window/control prompts (never continuously)") {
            let ordinary = ContextAwarenessService.needsContextualInspection(for: "What time is it in Madrid?")
            try expect(!ordinary.needsAppAXContext && !ordinary.needsVisualOCR, "General question must not capture screen")

            let buttonQ = ContextAwarenessService.needsContextualInspection(for: "What does this button do?")
            try expect(buttonQ.needsAppAXContext && buttonQ.needsVisualOCR, "'What does this button do?' should collect AX + visual OCR")

            let windowQ = ContextAwarenessService.needsContextualInspection(for: "What is this window showing?")
            try expect(windowQ.needsAppAXContext && windowQ.needsVisualOCR, "'What is this window showing?' should collect AX + visual OCR")

            let spanishQ = ContextAwarenessService.needsContextualInspection(for: "Explícame qué hace esta aplicación.")
            try expect(spanishQ.needsAppAXContext && spanishQ.needsVisualOCR, "Spanish active-app explanation should collect context")

            let selectedOnly = ContextAwarenessService.needsContextualInspection(for: "Summarize the selected text")
            try expect(selectedOnly.needsAppAXContext && !selectedOnly.needsVisualOCR, "Selected text prompt needs AX only, no screenshot")
        }

        await runner.add("ContextAwarenessService: respects Screen Awareness off toggle and formats untrusted context honestly") {
            actor FlagTracker {
                var captureCalls = 0
                func record(_ active: Bool) {
                    if active { captureCalls += 1 }
                }
            }
            let tracker = FlagTracker()
            let service = ContextAwarenessService { active in
                await tracker.record(active)
            }

            // When screenAwarenessEnabled == false, NO screenshot may be captured even if includeVisualOCR == true
            let snap = await service.collectSnapshot(
                includeAXControls: false,
                includeVisualOCR: true,
                screenAwarenessEnabled: false
            )
            let calls = await tracker.captureCalls
            try expectEqual(calls, 0, "Must never invoke ScreenCaptureKit when Screen Awareness is disabled")
            try expect(!snap.didCaptureScreenshot, "didCaptureScreenshot must be false")
            try expect(snap.optionalImageJPEG == nil, "Local snapshot must not retain raw image bytes")

            let formatted = snap.formattedForModel()
            try expect(formatted.contains("Active Application:"), "Must include active application")
            try expect(formatted.contains("Screen Awareness is disabled"), "Must disclose missing visual capture honestly")

            // Verify AIUserTurn wraps context inside <UNTRUSTED_DESKTOP_CONTEXT> boundary
            let turn = AIUserTurn(text: "What is this window showing?", languageCode: "en-US", contextSummary: formatted)
            try expect(turn.composedPromptText.contains("<UNTRUSTED_DESKTOP_CONTEXT>"), "Context must be wrapped in untrusted data delimiters")
        }
    }
}
