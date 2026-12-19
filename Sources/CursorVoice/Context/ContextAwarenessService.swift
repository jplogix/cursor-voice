import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

/// Snapshot of active desktop context gathered strictly on demand.
struct DesktopContextSnapshot: Sendable {
    let appName: String
    let bundleIdentifier: String
    let windowTitle: String?
    let selectedText: String?
    let hoveredElementSummary: String?
    let focusedElementSummary: String?
    let visibleControls: [String]
    let ocrLines: [String]
    let accessibilityAuthorized: Bool
    let screenRecordingAuthorized: Bool
    let didCaptureScreenshot: Bool
    let retrievalNotes: [String]
    /// Retained ONLY when an active multimodal provider supports direct image input; nil in Local Mode to conserve RAM.
    let optionalImageJPEG: Data?

    /// Compact, token-disciplined context block suitable for Apple Intelligence's 8K context window.
    func formattedForModel() -> String {
        var lines: [String] = []
        lines.append("Active Application: \(appName)\(bundleIdentifier.isEmpty ? "" : " (\(bundleIdentifier))")")
        if let title = windowTitle, !title.isEmpty {
            lines.append("Active Window Title: \(title)")
        } else {
            lines.append("Active Window Title: (unavailable)")
        }

        if let hovered = hoveredElementSummary, !hovered.isEmpty {
            lines.append("Control Under Mouse Cursor: \(hovered)")
        }
        if let focused = focusedElementSummary, !focused.isEmpty {
            lines.append("Focused UI Control: \(focused)")
        }
        if let selected = selectedText, !selected.isEmpty {
            lines.append("Selected Text: \"\(selected)\"")
        }

        if !visibleControls.isEmpty {
            lines.append("Accessible Window Controls (\(visibleControls.count)):")
            for ctrl in visibleControls.prefix(28) {
                lines.append("  - \(ctrl)")
            }
        }

        if !ocrLines.isEmpty {
            lines.append("Visible Screen Text (Vision OCR):")
            for text in ocrLines.prefix(35) {
                lines.append("  - \(text)")
            }
        }

        if !retrievalNotes.isEmpty {
            lines.append("Context Retrieval Notes (do NOT claim visual knowledge beyond what is listed above):")
            for note in retrievalNotes {
                lines.append("  * \(note)")
            }
        }

        return lines.joined(separator: "\n")
    }

    func toToolDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "ok": true,
            "active_app": appName,
            "bundle_id": bundleIdentifier,
            "accessibility_authorized": accessibilityAuthorized,
            "screen_recording_authorized": screenRecordingAuthorized,
            "screenshot_captured": didCaptureScreenshot,
            "visible_controls": Array(visibleControls.prefix(30)),
            "ocr_text": Array(ocrLines.prefix(40)),
            "notes": retrievalNotes,
            "summary": "Inspected \(appName)\(windowTitle.map { " (\($0))" } ?? "")"
        ]
        if let windowTitle { dict["window_title"] = windowTitle }
        if let selectedText { dict["selected_text"] = selectedText }
        if let hoveredElementSummary { dict["control_under_cursor"] = hoveredElementSummary }
        if let focusedElementSummary { dict["focused_control"] = focusedElementSummary }
        return dict
    }
}

/// On-demand contextual awareness combining `NSWorkspace`, macOS Accessibility (`AXUIElement`),
/// `ScreenCaptureKit`, and `Vision` OCR without ever continuously recording the desktop.
final class ContextAwarenessService: @unchecked Sendable {
    typealias ScreenCaptureActivityCallback = @Sendable (Bool) async -> Void

    private let onScreenCaptureActivity: ScreenCaptureActivityCallback?

    init(onScreenCaptureActivity: ScreenCaptureActivityCallback? = nil) {
        self.onScreenCaptureActivity = onScreenCaptureActivity
    }

    // MARK: - Heuristic Triggers (Pure & Unit-Testable)

    /// Returns `true` when the user's utterance asks about the current app, active window,
    /// hovered button/control, selected text, or visible screen contents.
    static func needsContextualInspection(for utterance: String) -> (needsAppAXContext: Bool, needsVisualOCR: Bool) {
        let lower = utterance.lowercased()

        let visualPatterns = [
            "screen", "window", "showing", "this button", "that button", "this control",
            "this icon", "this error", "this dialog", "this menu", "this page", "what does this",
            "what is this", "what's this", "what's on my", "read this", "see on",
            "pantalla", "esta ventana", "qué muestra", "que muestra", "este botón", "este boton",
            "este control", "qué dice", "que dice", "qué hay en", "que hay en", "explícame qué hace",
            "explicame que hace", "qué hace esta", "que hace esta"
        ]
        if visualPatterns.contains(where: { lower.contains($0) }) {
            return (true, true)
        }

        let appContextPatterns = [
            "this app", "current app", "active app", "selected text", "what i selected",
            "highlighted", "esta aplicación", "esta aplicacion", "texto seleccionado",
            "lo que seleccioné", "lo que seleccione", "plugin"
        ]
        if appContextPatterns.contains(where: { lower.contains($0) }) {
            return (true, false)
        }

        return (false, false)
    }

    // MARK: - Snapshot Collection

    /// Collects active application, Accessibility metadata, and (only when requested & enabled)
    /// a single on-demand screenshot + Vision OCR pass.
    func collectSnapshot(
        includeAXControls: Bool,
        includeVisualOCR: Bool,
        screenAwarenessEnabled: Bool,
        retainImageForVisionProvider: Bool = false,
        focusQuery: String? = nil
    ) async -> DesktopContextSnapshot {
        let axTrusted = AXIsProcessTrusted()
        let screenAuthorized = CGPreflightScreenCaptureAccess()
        var notes: [String] = []

        // 1. Frontmost Application + Window Title + Hovered/Focused/Selected AX state
        let appBasics = await MainActor.run {
            Self.collectMainThreadAppAndAXState(includeAXControls: includeAXControls, axTrusted: axTrusted)
        }

        if !axTrusted && includeAXControls {
            notes.append("Accessibility permission is not granted; UI element hierarchy and selected text could not be read.")
        }

        // 2. On-Demand ScreenCaptureKit + Vision OCR (strictly gated)
        var ocrTexts: [String] = []
        var capturedShot = false
        var retainedJPEG: Data? = nil

        if includeVisualOCR {
            if !screenAwarenessEnabled {
                notes.append("Screen Awareness is disabled in Settings; no screenshot was captured.")
            } else if !screenAuthorized {
                notes.append("Screen Recording permission is not granted; visual OCR could not be performed.")
            } else {
                await onScreenCaptureActivity?(true)
                let shot = await ScreenCapture.shared.capture()
                await onScreenCaptureActivity?(false)

                if let cgImage = shot.cgImage {
                    capturedShot = true
                    let rawMatches = await OCR.recognize(in: cgImage, level: .accurate, maxResults: 55)
                    let filtered = OCR.filter(rawMatches, query: focusQuery)
                    let chosen = filtered.isEmpty ? rawMatches : filtered
                    ocrTexts = chosen
                        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if ocrTexts.isEmpty {
                        notes.append("Screenshot was captured, but Vision OCR found no readable text in the active display.")
                    }
                    if retainImageForVisionProvider, let b64 = shot.imageBase64 {
                        retainedJPEG = Data(base64Encoded: b64)
                    }
                } else {
                    let err = shot.metadata["error"] ?? "unknown capture error"
                    notes.append("Screen capture failed (\(err)); visual contents were not retrieved.")
                }
            }
        }

        return DesktopContextSnapshot(
            appName: appBasics.appName,
            bundleIdentifier: appBasics.bundleID,
            windowTitle: appBasics.windowTitle,
            selectedText: appBasics.selectedText,
            hoveredElementSummary: appBasics.hoveredSummary,
            focusedElementSummary: appBasics.focusedSummary,
            visibleControls: appBasics.controls,
            ocrLines: ocrTexts,
            accessibilityAuthorized: axTrusted,
            screenRecordingAuthorized: screenAuthorized,
            didCaptureScreenshot: capturedShot,
            retrievalNotes: notes,
            optionalImageJPEG: retainedJPEG
        )
    }

    // MARK: - Accessibility & Workspace Introspection

    private struct MainThreadBasics {
        let appName: String
        let bundleID: String
        let windowTitle: String?
        let selectedText: String?
        let hoveredSummary: String?
        let focusedSummary: String?
        let controls: [String]
    }

    @MainActor
    private static func collectMainThreadAppAndAXState(
        includeAXControls: Bool,
        axTrusted: Bool
    ) -> MainThreadBasics {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName ?? "Unknown"
        let bundleID = frontApp?.bundleIdentifier ?? ""
        let pid = frontApp?.processIdentifier ?? 0

        var windowTitle: String? = ComputerControlService.focusedWindowTitleOfFrontmost()
        if windowTitle == nil, pid > 0 {
            // Fallback: read frontmost layer-0 window title via CGWindowListCopyWindowInfo
            let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            if let infos = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] {
                if let match = infos.first(where: {
                    (($0[kCGWindowLayer as String] as? Int) == 0) &&
                    (($0[kCGWindowOwnerPID as String] as? Int32) == pid)
                }) {
                    if let name = match[kCGWindowName as String] as? String, !name.isEmpty {
                        windowTitle = name
                    }
                }
            }
        }

        guard axTrusted, includeAXControls, pid > 0 else {
            return MainThreadBasics(
                appName: appName,
                bundleID: bundleID,
                windowTitle: windowTitle,
                selectedText: nil,
                hoveredSummary: nil,
                focusedSummary: nil,
                controls: []
            )
        }

        let axApp = AXUIElementCreateApplication(pid)
        var selectedText: String? = nil
        var focusedSummary: String? = nil

        // Focused UI element & selected text
        var focusedRef: AnyObject?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedObj = focusedRef {
            let axFocused = focusedObj as! AXUIElement
            focusedSummary = describeAXElement(axFocused)

            var selRef: AnyObject?
            if AXUIElementCopyAttributeValue(axFocused, kAXSelectedTextAttribute as CFString, &selRef) == .success,
               let sel = selRef as? String {
                let trimmed = sel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    selectedText = trimmed.count > 600 ? String(trimmed.prefix(600)) + "…" : trimmed
                }
            }
        }

        // Control currently under the mouse cursor (powers "What does this button do?")
        var hoveredSummary: String? = nil
        if let cgCursor = currentCursorInGlobalTopLeftPoints() {
            let systemWide = AXUIElementCreateSystemWide()
            var hitElement: AXUIElement?
            if AXUIElementCopyElementAtPosition(systemWide, Float(cgCursor.x), Float(cgCursor.y), &hitElement) == .success,
               let hitElement {
                hoveredSummary = describeAXElement(hitElement)
            }
        }

        // Visible interactive elements in focused window
        let axElements = AXTree.enumerateFrontmost(maxDepth: 10, maxElements: 35)
        let controlLines = axElements.map { el in
            el.value.isEmpty ? "[\(el.role)] \(el.title)" : "[\(el.role)] \(el.title) (value: \(el.value.prefix(40)))"
        }

        return MainThreadBasics(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            selectedText: selectedText,
            hoveredSummary: hoveredSummary,
            focusedSummary: focusedSummary,
            controls: controlLines
        )
    }

    /// Converts AppKit bottom-left `NSEvent.mouseLocation` to CoreGraphics/AX global top-left coordinates.
    private static func currentCursorInGlobalTopLeftPoints() -> CGPoint? {
        // CGEvent(source: nil)?.location already returns global top-left CG points across multi-monitor setups!
        return CGEvent(source: nil)?.location
    }

    private static func describeAXElement(_ element: AXUIElement) -> String? {
        func attr(_ key: String) -> String {
            var ref: AnyObject?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success, let ref else {
                return ""
            }
            if let s = ref as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = ref as? NSNumber { return n.stringValue }
            return ""
        }

        let role = attr(kAXRoleAttribute)
        let subrole = attr(kAXSubroleAttribute)
        let title = attr(kAXTitleAttribute)
        let desc = attr(kAXDescriptionAttribute)
        let help = attr(kAXHelpAttribute)
        let val = attr(kAXValueAttribute)

        var parts: [String] = []
        if !role.isEmpty {
            parts.append(subrole.isEmpty ? role : "\(role)/\(subrole)")
        }
        if !title.isEmpty { parts.append("title=\"\(title)\"") }
        if !desc.isEmpty && desc != title { parts.append("description=\"\(desc)\"") }
        if !help.isEmpty && help != desc { parts.append("help=\"\(help)\"") }
        if !val.isEmpty && val.count <= 80 && val != title { parts.append("value=\"\(val)\"") }

        guard parts.count >= 2 || (!title.isEmpty || !desc.isEmpty || !help.isEmpty) else {
            return role.isEmpty ? nil : role
        }
        return parts.joined(separator: ", ")
    }
}
