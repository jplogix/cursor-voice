# Upstream Repository & Environment Audit

**Audit Date:** 2026-12-18  
**Upstream Repository:** https://github.com/cursorvoice/cursor-voice  
**Audited Commit:** `7a9f6d8` (`v0.8.1.0` — `cask: bump to 0.8.1.0`)  
**Target Hardware Profile:** Mac mini M4, 8 GB RAM  

---

## 1. License & Attribution Verification

- **License:** MIT License (`LICENSE`, `Copyright (c) 2026 cursorvoice`).
- **Permissions:** Commercial/private use, modification, distribution, and sublicensing are permitted without restriction provided the original copyright notice and permission notice are preserved.
- **Compliance Plan:**
  - Keep `LICENSE` intact at the repository root with original `Copyright (c) 2026 cursorvoice` attribution.
  - Preserve full upstream Git commit history and tags on `main`.
  - Keep `NSHumanReadableCopyright` MIT attribution in `Info.plist` / `scripts/build.sh`.

---

## 2. Host Environment & SDK Verification

| Component | Verified Value | Notes |
| --- | --- | --- |
| Hardware CPU | Apple M4 (`arm64`, 10 cores) | Matches target M4 architecture |
| Host Memory | 16 GB unified memory | Target budget constrained to **8 GB RAM Mac mini M4** profile |
| macOS Version | macOS 27.2.1 (Build `26B131`) | Exceeds `FoundationModels` minimum (`macOS 26.0`) |
| Xcode Version | Xcode 26.5 (Build `17F42`) | SDK: `MacOSX26.5.sdk` |
| Swift Toolchain | Apple Swift 6.3.2 (`swiftlang-6.3.2.1.108`) | Supports `@Generable` / `@Guide` macros directly via `swiftc` |
| Logic Pro | Installed (`/Applications/Logic Pro.app`) | Available for non-destructive Studio Mode validation |

### 2.1 Apple Intelligence & `FoundationModels` Capabilities

Inspected `FoundationModels.framework` (`MacOSX26.5.sdk/.../arm64e-apple-macos.swiftinterface`, user-module-version `1.5.2`) and ran a live runtime probe against `SystemLanguageModel.default`:

- **Availability:** `SystemLanguageModel.default.isAvailable == true` (`.available`).
  - Enumerated unavailable reasons supported by SDK: `.deviceNotEligible`, `.appleIntelligenceNotEnabled`, `.modelNotReady`.
- **Context Window:** `SystemLanguageModel.default.contextSize == 8192` tokens at runtime on macOS 27.2.1 (4096 back-deployed floor on older 26.x).
- **Token Accounting (`macOS 26.4+`):** Native async `tokenCount(for:)` APIs exist on `SystemLanguageModel` for `Prompt`, `Instructions`, `[any Tool]`, `GenerationSchema`, and `[Transcript.Entry]`.
- **Supported Languages (24 verified at runtime):**
  - `da, de, en, en-AU, en-GB, en-IN, es, es-419, es-US, fr, fr-CA, it, ja, ko, nb, nl, pt, pt-PT, sv, tr, vi, zh, zh-HK, zh-TW`.
  - Explicitly verified `supportsLocale`: `en-US` (`true`), `es-ES` (`true`), `es-MX` (`true`).
- **Session, Streaming & Structured Generation:**
  - `LanguageModelSession(model:tools:instructions:)` and `LanguageModelSession(model:tools:transcript:)`.
  - `prewarm(promptPrefix:)` available to eliminate cold-start latency when wake word triggers.
  - `respond(to:options:)` and `streamResponse(to:options:)` returning `ResponseStream<String>` / `ResponseStream<Content>` (`AsyncSequence` of `Snapshot`s).
  - `@Generable` and `@Guide` macros compile directly with `swiftc -parse-as-library -target arm64-apple-macos26.0`, and `DynamicGenerationSchema` + `GeneratedContent` support dynamic schema bridging.
- **Tool Calling:**
  - Native `FoundationModels.Tool<Arguments, Output>` protocol with `@concurrent func call(arguments:) async throws -> Output`.
- **Error Taxonomy (`LanguageModelSession.GenerationError`):**
  - `.exceededContextWindowSize`, `.assetsUnavailable`, `.guardrailViolation`, `.unsupportedGuide`, `.unsupportedLanguageOrLocale`, `.decodingFailure`, `.rateLimited`, `.concurrentRequests`, `.refusal(Refusal, Context)`.
- **Image / Audio Modality Check:**
  - `Transcript.Segment` contains **only** `.text(Transcript.TextSegment)` and `.structure(Transcript.StructuredSegment)`.
  - `FoundationModels` **does not accept raw image (`CGImage`/JPEG) or raw audio inputs**.
  - **Architectural Implication:** Local mode must separate STT (`Speech`), LLM reasoning (`FoundationModels`), and TTS (`AVSpeechSynthesizer`), and must use Accessibility metadata (`AXTree`) + on-demand `ScreenCaptureKit` + `Vision` OCR for screen awareness.
- **Measured Baseline Latency on M4:**
  - Cold first-turn text generation: `5.80s` (mitigable via `session.prewarm()`).
  - Warm single-tool-call turn (`get_weather` execution + final answer): **`0.97s`**.

### 2.2 Native Speech Recognition & Synthesis Capabilities

- **`SFSpeechRecognizer` (`Speech.framework`):**
  - 62 supported locales.
  - `en-US`: `isAvailable = true`, `supportsOnDeviceRecognition = true` (offline asset installed).
  - `es-ES`, `es-MX`, `es-US`: `isAvailable = true`, `supportsOnDeviceRecognition = false` on current host (`No Assistant asset for language es-*` until macOS offline Dictation/Speech language pack is downloaded).
  - **Privacy Guardrail Required:** In strict Local Mode, `requiresOnDeviceRecognition = true` must be enforced when offline-only audio privacy is enabled; if the selected locale's offline model is not yet installed on the Mac, the assistant must surface a clear instruction/deep-link to download the offline speech asset rather than silently streaming audio to remote servers.
- **Modern `SpeechAnalyzer` / `SpeechTranscriber` / `SpeechDetector` (`@available(macOS 26.0, *)`):**
  - Present in `MacOSX26.5.sdk` (`SpeechAnalyzer` actor, `SpeechTranscriber`, `SpeechDetector`, and `AssetInventory` for querying `installedLocales`).
  - `SFSpeechRecognizer` remains ideal for ultra-lightweight `contextualStrings`-biased wake-phrase spotting, while `SFSpeechRecognizer` + `AssetInventory` checks (and optional `SpeechTranscriber` support) provide bilingual EN/ES recognition.
- **`AVSpeechSynthesizer` / `AVSpeechSynthesisVoice` (`AVFoundation`):**
  - 181 installed voices on host: **42 English** (e.g., `Samantha` `en-US`) and **18 Spanish** (e.g., `Mónica` `es-ES`, `Paulina` `es-MX`).

---

## 3. Unmodified Upstream Build Verification

Ran `./scripts/build.sh` on unmodified commit `7a9f6d8`:

- **Result:** Succeeded (`exit 0`) in 46s.
- **Output Artifact:** `build/CursorVoice.app` (`4.0 MB`, `arm64-apple-macos14.0`, ad-hoc signed with hardened runtime).
- **Third-Party Dependencies:** **Zero.** No SwiftPM packages, CocoaPods, or binary SDKs; 100% Apple system frameworks (`SwiftUI`, `AppKit`, `AVFoundation`, `Speech`, `ScreenCaptureKit`, `Vision`, `ApplicationServices`, `CoreAudio`, `CoreGraphics`, `Carbon.HIToolbox`, `NaturalLanguage`, `PDFKit`, `Network`, `Security`, `CryptoKit`).
- **Build System Notes:**
  - `scripts/build.sh` compiles all `Sources/CursorVoice/**/*.swift` directly with `swiftc -O -target arm64-apple-macos14.0 -parse-as-library`.
  - `project.yml` is an XcodeGen specification (note: `project.yml` uses `CursorVoice.entitlements`, whereas `scripts/build.sh` signs with root `entitlements.plist` and generates its own `Info.plist` inline).
  - **Tests in Upstream:** **None** (no `Tests/` directory, no `Package.swift`, no `XCTest` / `Swift Testing` targets).
- **Compiler Warnings Observed (6 total, Swift 6 concurrency checks):**
  1. `GoogleAuth.swift:257` — capture of non-`Sendable` `LoopbackServer?` in `@Sendable` closure.
  2. `ToolHandler.swift:1405, 1407, 1413` — capture of non-`Sendable` `NSPasteboard` across `MainActor.run` closures.
  3. `FirstRunOnboarding.swift:57`, `SignInGate.swift:78`, `LaunchOverlay.swift:51` — mutation of `@MainActor` static `window` inside `NSAnimationContext` completion closures.

---

## 4. Upstream Architecture & Pipeline Trace

### 4.1 Directory & Module Map

- `Sources/CursorVoice/App.swift` — `@main CursorVoiceApp`, `MenuBarExtra`, `Settings` scene, `AppDelegate`.
- `Sources/CursorVoice/AppCoordinator.swift` — Central `@MainActor` coordinator managing `GlobalHotkey`, `WakeWordDetector`, `OrbWindowController`, `CursorHalo`, `RealtimeClient`, and system prompt assembly.
- `Sources/CursorVoice/WakeWord/WakeWordDetector.swift` — Continuous `SFSpeechRecognizer` listener (55s cycle timer) with Levenshtein-1 fuzzy token matching.
- `Sources/CursorVoice/Hotkey/GlobalHotkey.swift` — Carbon `RegisterEventHotKey` wrapper supporting press & release (`toggle` and `pushToTalk`).
- `Sources/CursorVoice/Realtime/`
  - `AudioEngine.swift` — `AVAudioEngine` 24 kHz mono PCM16 input capture (with VPIO echo cancellation fallback and CoreAudio device UID binding) + `AVAudioPlayerNode` PCM16 output playback + Accelerate `vDSP_rmsqv` level metering.
  - `RealtimeClient.swift` — `URLSessionWebSocketTask` client coupled directly to `wss://api.openai.com/v1/realtime`, server VAD (`create_response: false`), Whisper-1 input transcription gating, echo-gated barge-in, and tool call dispatch.
  - `ToolHandler.swift` — Swift `actor` defining 41 JSON tool schemas and dispatching calls to `Capabilities/*`.
- `Sources/CursorVoice/Capabilities/` — Native macOS integrations (`AXTree`, `AppleScriptRunner`, `AudioDevices`, `BackendRegister`, `BrowserBridge`, `ClipboardManager`, `CostMeter`, `DocReader`, `FileOps`, `GoogleAuth`, `InputSynth`, `MacroStore`, `MarkOverlay`, `MemoryStore`, `NativeConnectors`, `OCR`, `PluginInstaller`, `PluginManager`, `ScreenCapture`, `ShellRunner`, `WebSearch`, `WindowManager`).
- `Sources/CursorVoice/Orb/` — Floating non-activating `NSPanel` (`OrbPanel`), cursor follower (`CursorTracker` at 60 Hz), AI control indicator (`CursorHalo` at 60 Hz), state-colored aurora `OrbView`, `LaunchOverlay`, `LaunchSound`, and `SignInGate`.
- `Sources/CursorVoice/Settings/` — `SettingsStore` (`UserDefaults` + `KeychainStore`), 6-tab `SettingsView`, `PermissionsView`, `HotkeyRecorderButton`, `UpdateBanner`.

### 4.2 End-to-End Pipeline Trace

1. **Launch:** `AppDelegate.applicationDidFinishLaunching` sets `.accessory` policy -> starts `AppCoordinator` -> triggers `PermissionsOnboarding.requestAll()` -> starts `UpdateChecker.shared.startPeriodicCheck()` -> **blocks behind `SignInGate.presentIfNeeded()` if `GoogleAuth.shared.identity == nil`**.
2. **Standby / Wake:** `GlobalHotkey` listens via Carbon events; if `wakeWordEnabled`, `WakeWordDetector` runs `AVAudioEngine` + `SFSpeechRecognizer(locale: "en-US")` and restarts every 55s.
3. **Activation (`AppCoordinator.activate()`):**
   - Hard-checks `GoogleAuth.shared.identity != nil` (shows full-screen Google sign-in modal if nil).
   - Hard-checks `settings.apiKey != nil` (beeps and opens Settings if missing).
   - Stops `WakeWordDetector` so `AudioEngine` can claim the mic.
   - Presents `OrbWindowController` + starts `CursorHalo` (60 Hz timer).
   - Instantiates `RealtimeClient` and connects WebSocket to `wss://api.openai.com/v1/realtime?model=...`.
4. **Audio & Turn Detection:**
   - `AudioEngine` taps mic -> converts to 24 kHz PCM16 -> base64-streams `input_audio_buffer.append` frames to OpenAI.
   - OpenAI server VAD detects speech start/stop and runs `whisper-1` transcription.
   - `RealtimeClient` filters Whisper noise/hallucinations (`isMeaningfulSpeech`) and sends `response.create`.
5. **Tool Execution:**
   - On `response.function_call_arguments.done`, `RealtimeClient` calls `await ToolHandler.dispatch(name:argsJSON:)`.
   - Many mutating tools call `confirmWithScreenshot(...)`, capturing the full display via `ScreenCaptureKit` and uploading a base64 JPEG `input_image` item to OpenAI before sending `function_call_output`.
6. **Spoken Response & Teardown:**
   - OpenAI streams `response.output_audio.delta` PCM16 chunks -> `AudioEngine.enqueueOutput` schedules buffers on `AVAudioPlayerNode` -> `OrbView` animates transcript and output level.
   - Session remains open continuously streaming audio to OpenAI until the user clicks outside the orb, presses `Esc`, presses the hotkey again, or the Mac sleeps (`NSWorkspace.willSleepNotification`). On `deactivate()`, WebSocket closes and `WakeWordDetector` resumes.

---

## 5. Critical Audit Findings: Hidden Dependencies, Gaps & Risks

### 5.1 Undocumented Remote Dependencies & Gates (Must Decouple)

1. **Mandatory Google OAuth Sign-In Wall (`GoogleAuth.swift`, `SignInGate.swift`, `App.swift:100`, `AppCoordinator.swift:111`):**
   - Not mentioned in `README.md`, yet **completely blocks** the app at launch and on activation unless signed into Google OAuth (using a baked-in OAuth client ID/XOR-obfuscated secret and a 4-account device cap).
   - **Action:** Bypass/disable mandatory `GoogleAuth` and `SignInGate` in local/default mode; zero remote account sign-in required.
2. **Community Backend Telemetry/Registration (`BackendRegister.swift`):**
   - Sends user's Google `idToken` via `POST https://api.cursorvoice.app/register` upon sign-in.
   - **Action:** Do not invoke in local mode.
3. **Hardcoded OpenAI Realtime Coupling (`AppCoordinator.swift`, `RealtimeClient.swift`):**
   - `AppCoordinator.activate()` requires `settings.apiKey` and directly constructs `RealtimeClient`.
   - **Action:** Replace with `AIProvider` / `ConversationSession` abstraction defaulting to native **Apple Intelligence (`FoundationModels`)** with zero API key requirement, keeping OpenAI Realtime as an opt-in provider.
4. **Upstream Self-Updater (`UpdateChecker.swift`, `App.swift:92`, `SettingsView.swift:37`):**
   - Polls `https://api.github.com/repos/cursorvoice/cursor-voice/releases/latest` on launch, every 6 hours, on app focus, and when opening Settings; `installNow()` overwrites `/Applications/CursorVoice.app` with upstream's DMG.
   - **Action:** Disable automatic background polling against upstream releases in local mode so network calls aren't made unprompted and users don't overwrite the fork.

### 5.2 Discrepancies & Quality/Privacy/Performance Issues in Upstream

1. **Wake-Word Privacy & Device Bugs (`WakeWordDetector.swift`):**
   - Logs every partial background speech recognition string to system logs (`NSLog("WakeWord: heard \"\(text)\"")`) — **must be removed** so background speech is never logged or saved while waiting in Standby.
   - Hardcodes `en-US` locale and `"hey cursor"` default instead of configurable EN/ES + `"Hey Jarvis"`.
   - Ignores `settings.inputDeviceUID` (always uses default system input, unlike `AudioEngine`).
   - Single-word fallback in `WakeWordDetector.matches` triggers whenever the longest word (`>= 5` chars, e.g., `"jarvis"` or `"cursor"`) appears anywhere in background conversation without `"hey"`, increasing false activations (especially problematic around music/studio playback).
2. **Excessive Automatic Screen Capture (`ToolHandler.swift`):**
   - `confirmWithScreenshot` captures and encodes a 1536px JPEG screenshot after almost every action (`open_url`, `hotkey`, `press_key`, `type_text`, `click_element`, etc.).
   - Wastes CPU/RAM on an 8 GB Mac mini M4 and is useless for text-only `FoundationModels`. Screenshots must be **strictly on-demand** or gated behind explicit screen-awareness tools.
3. **Security Exposure (`ShellRunner.swift`, `AppleScriptRunner.swift`, `BrowserBridge.swift`):**
   - `run_shell`, `run_applescript`, and `browser_run_js` are exposed to the LLM by default with no centralized permission layer or user confirmation dialog (`ShellRunner` only checks a basic substring denylist).
   - **Action:** Introduce centralized `ToolPermissionManager` classifying tools into Low-Risk (auto-allowed when enabled) vs Sensitive (requiring explicit user authorization/confirmation), and disable unrestricted shell and arbitrary AppleScript execution by default.
4. **Idle/Active Timer Overhead (`CursorHalo.swift`, `CursorTracker.swift`, `OrbView.swift`):**
   - Two separate 60 Hz `Timer`s (`CursorTracker` + `CursorHalo`) plus two 60 FPS `TimelineView`s run whenever active. In hands-free voice mode, cursor-tracking timers should pause when the cursor is stationary or halo is inactive to minimize CPU/energy consumption.
5. **No Automatic End-of-Turn / Standby Return in Upstream:**
   - Upstream keeps the orb and OpenAI WebSocket open indefinitely until manually dismissed by mouse click, `Esc`, or hotkey. Hands-free operation requires VAD + end-of-speech detection, spoken response synthesis, configurable follow-up listening window, and automatic return to Standby (`WakeWordDetector`).

---

## 6. Reusable Upstream Capabilities Inventory

| Upstream Component | Verdict | Reuse & Adaptation Plan |
| --- | --- | --- |
| `Orb/*` (`OrbPanel`, `OrbView`, `OrbState`) | **Reuse & Extend** | Map 7-state assistant state machine (`disabled`, `standby`, `listening`, `processing`, `executingAction`, `speaking`, `error`) cleanly to `OrbState` without redesigning UI. |
| `Hotkey/GlobalHotkey.swift` | **Reuse** | Keep as push-to-talk / toggle fallback alongside hands-free wake word. |
| `WakeWord/WakeWordDetector.swift` | **Adapt** | Default to `"Hey Jarvis"`, remove background transcript logging, honor selected microphone UID, tighten wake-phrase matching, add EN/ES locale support & Studio Mode suspension. |
| `Realtime/AudioEngine.swift` & `RealtimeClient.swift` | **Preserve (Optional)** | Keep intact behind `OpenAIRealtimeProvider` adapter for users who explicitly select OpenAI Realtime and supply a Keychain API key. |
| `Capabilities/AudioDevices.swift` | **Reuse & Extend** | Reuse CoreAudio input device enumeration; add non-intrusive sample-rate/buffer read-only inspection so Studio Mode never mutates audio interface settings. |
| `Capabilities/WindowManager.swift` | **Reuse & Extend** | Reuse `frontmostApp`, `listApps`, `activateApp`, `openApp`, `listWindows`, `setWindowBounds`; add safe `quitApp`, `minimizeWindow`, `switchWindow`, and multi-directory/Workspace app resolution. |
| `Capabilities/AXTree.swift` & `OCR.swift` & `ScreenCapture.swift` | **Reuse & Adapt** | Primary local contextual awareness stack (`NSWorkspace` + `AXTree` + on-demand `ScreenCaptureKit` + `Vision` OCR including selected-text inspection). |
| `Capabilities/KeychainStore.swift` | **Reuse** | Provider-scoped Keychain storage for optional cloud API keys. |
| `Settings/*` | **Reuse & Extend** | Keep native tabbed SwiftUI `SettingsView` and `MenuBarExtra`; add AI Provider, Language/Voice, Permissions/Confirmations, Screen Awareness, Studio Mode, and Launch-at-Login (`SMAppService`) controls. |
