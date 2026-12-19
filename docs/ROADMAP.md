# Project Roadmap

## Target Baseline
- **Hardware:** Mac mini M4, 8 GB RAM
- **OS / SDK:** macOS 26.0+ (verified on macOS 27.2.1, Xcode 26.5, Swift 6.3.2)
- **Primary Mode:** 100% local Apple Intelligence (`FoundationModels`) + native Speech/AVFoundation

---

## Phase Status

- [x] **Phase 0 — Repository & Environment Audit**
  - Audited all 45 upstream Swift source files, entitlements, scripts, and MIT license.
  - Verified unmodified upstream `./scripts/build.sh` build (`v0.8.1.0`, 4.0 MB bundle).
  - Verified live `FoundationModels` (`SystemLanguageModel.default.isAvailable == true`, 8192 context window, 24 languages incl. EN/ES, `< 1s` warm tool-calling, text/structured-only modality) and native Speech/AVSpeechSynthesis capabilities.
  - Identified undocumented upstream `GoogleAuth` sign-in gate, `BackendRegister` call, `UpdateChecker` upstream auto-overwriter, wake-word transcript logging, and unrestricted `run_shell` / `run_applescript` exposure.
  - Documented in `docs/UPSTREAM_AUDIT.md`.

- [x] **Phase 1 — Fork & Project Organization**
  - Created fork `jplogix/cursor-voice` on GitHub (`origin`) and preserved `upstream` (`cursorvoice/cursor-voice`, push disabled) with original commit history and MIT license on `main`.
  - Created and pushed `feature/apple-intelligence-provider` branch.
  - Authored `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/ROADMAP.md`, `docs/SECURITY.md`, `docs/TESTING.md`.

- [x] **Phase 2 — AI Provider Abstraction**
  - Introduced `AIProvider`, `AIConversationSession`, `AIProviderCapabilities`, `AIProviderAvailability`, `AIToolDescriptor`, `AIToolExecutor`, and `AIProviderRegistry` with strict no-silent-fallback policy.
  - Added `OpenAIRealtimeProvider` (optional cloud adapter), `MockAIProvider` (deterministic testing), and extension descriptors for Ollama, Gemini, and Anthropic.
  - Added `./scripts/test.sh` automated test runner.

- [x] **Phase 3 — Native Apple Intelligence Integration**
  - Implemented `AppleIntelligenceProvider` and `AppleIntelligenceSession` using Apple's `FoundationModels` framework (`SystemLanguageModel.default`, `LanguageModelSession`, `@Generable`, `DynamicGenerationSchema`).
  - Verified live availability detection, English & Spanish generation, token-stream snapshots, structured generation (`StructuredCommandAnalysis`, `LocalConversationSummary`), native tool calling (`BridgedFoundationTool`), context-window compaction, cancellation, and error mapping on Apple M4.

- [x] **Phase 4 — Hands-Free Audio Pipeline**
  - Implemented 7-state `AssistantStateMachine` (`disabled`, `standby`, `listening`, `processing`, `executingAction`, `speaking`, `error`) with live microphone/screen transparency flags.
  - Upgraded `WakeWordDetector` to `"Hey Jarvis"` default, removed all background speech transcript logging, added CoreAudio input UID binding, bilingual `"Hey/Oye Jarvis"` support, single-breath trailing command capture, and anti-false-trigger multi-token matching.
  - Added `NativeSpeechRecognizer` (EN/ES + `NLLanguageRecognizer` auto-detection, VAD, end-of-speech silence detection, strict offline mode) and `NativeSpeechSynthesizer` (`AVSpeechSynthesizer` EN/ES voice matching, speech rate, immediate interruption, acoustic tail guard, and follow-up conversation loop).
  - Decoupled `App.swift` and `AppCoordinator.swift` from mandatory `GoogleAuth`/`SignInGate` and unsolicited `UpdateChecker` polling.

- [x] **Phase 5 — Typed Computer Control & Deterministic Router**
  - Implemented `ComputerControlService` with 24 typed, narrowly scoped tools across Applications (`open_app`, `activate_app`, `frontmost_app`, `list_apps`, `minimize_window`, `switch_window`, `quit_app`), Media/Volume (`media_control`, `media_now_playing`, `volume_adjust`, `volume_set`, `volume_mute`), Browser (`browser_open`, `browser_open_url`, `browser_web_search`, `browser_new_tab`, `browser_navigate`, `browser_current_tab`), and macOS (`open_system_settings`, `open_path`, `execute_shortcut_keys`, `run_macos_shortcut`, `system_info`, `click_element`).
  - Implemented `DeterministicCommandRouter` for sub-second zero-LLM execution of unambiguous EN/ES voice commands with verified tool result reporting.
  - Added `ToolPermissionManager` (`readOnly`, `lowRisk`, `sensitive`, `disabledByDefault`) and `ActionHistoryStore`.

- [x] **Phase 6 — Application & Screen Awareness**
  - Implemented `ContextAwarenessService` combining `NSWorkspace`, Accessibility (active window title, selected text, focused control, `AXUIElementCopyElementAtPosition` control under cursor, and `AXTree`), and strictly on-demand `ScreenCaptureKit` + `Vision` OCR.
  - Verified zero continuous screen capture, immediate image buffer release in Local Mode, transparent menu-bar screen capture indicator, and `<UNTRUSTED_DESKTOP_CONTEXT>` prompt-injection framing.

- [x] **Phase 7 — Settings & Menu Bar**
  - Extended SwiftUI `SettingsView` (`General`, `Voice & Audio`, `Security`, `Permissions`, `Studio`, `Commands`, `Advanced`) and `MenuBarExtra` with live Local/Cloud badge, provider availability & capabilities, `"Hey Jarvis"` wake phrase, CoreAudio microphone selector, EN/ES recognition & offline asset diagnostics, spoken voice preview & rate slider, follow-up timeout, launch-at-login (`SMAppService`), pause listening, and transparent live mic/screen indicators.

- [x] **Phase 8 — Security & Privacy Hardening**
  - Enforced `ToolPermissionManager` across all providers and deterministic router (`readOnly`, `lowRisk`, `sensitive` with native `NSAlert` confirmation, and `disabledByDefault` for `run_shell` / `run_applescript` / `browser_run_js`), HTTP(S) URL validation, credential directory blocking (`~/.ssh`, Keychains, TCC), keyboard shortcut safety checks, approved macOS Shortcuts allowlist, Action History UI, and Emergency Stop.

- [x] **Phase 9 — Logic Pro Studio Mode**
  - Implemented `LogicProStudioController` with read-only `logic_inspect_ui` (active plugin window, transport/recording detection, hovered/focused AX control readout), read-only `logic_tutor_guidance` (Tutor Mode explanations & production guidance), non-destructive `logic_transport` (play, stop, return to beginning, toggle cycle, marker navigation with active-recording protection), auto wake-word suspension option, and read-only CoreAudio sample-rate/buffer inspection.

- [x] **Phase 10 — Performance Benchmarking, Automated Tests & Release Packaging**
  - Added `EndToEndAcceptanceTests` verifying all 28 typed tools compile cleanly to `FoundationModels.GenerationSchema`, optimizing per-turn tool subsetting (`<= 8` domain-matched tools) and `.permissiveContentTransformations` desktop-context handling.
  - Eliminated hidden standby 60 FPS `OrbView` rendering and added an acoustic SIMD `vDSP_rmsqv` VAD pre-gate with a 6-buffer pre-roll ring buffer to `WakeWordDetector`, reducing steady-state standby CPU from `13–16.9%` down to **`0.2% – 0.6%`**.
  - Verified all **13 automated test suites pass (`13 passed, 0 failed` in `8.73s`)** and `./scripts/build.sh` compiles with **0 errors, 0 warnings** (`4.9 MB` bundle).

---

## Measured Benchmarks on Apple M4 (`macOS 27.2.1`, `Xcode 26.5`, `Swift 6.3.2`)

| Metric | Target | Measured Result | Notes |
| --- | --- | --- | --- |
| **Idle Standby CPU** | `< 2.0%` | **`0.2% – 0.6%`** | Down from `13.1% – 16.9%` pre-optimization (hidden `OrbView` detached + `WakeWordDetector` acoustic VAD pre-gate) |
| **Standby GUI App Memory (RSS)** | Low on 8 GB RAM | **`74.9 MB`** (`76,736 KB`) | Single native Swift/AppKit process, zero third-party frameworks |
| **Active Conversation Process RSS Delta** | Minimal | **`29.8 MB -> 30.0 MB`** (headless runner) | On-device `FoundationModels` weights are shared by macOS system daemon (`modelcatalogd`), avoiding per-app model weight duplication |
| **Wake-Phrase Settle Response** | `< 1.0s` | **`~0.48s`** (`0.78s` single-breath command) | Token match engine `< 0.1 ms` + acoustic settle window |
| **Simple Routed Command Execution** | `< 2.0s` | **`0.04 ms – 0.32 ms`** (dispatch) | Zero-LLM `DeterministicCommandRouter` (`open Safari`, `pause my music`, `Turn down the volume`, `Open YouTube`, `What application am I using?`) |
| **Apple Intelligence Prewarm** | Fast | **`0.08s`** (`80 ms`) | Invoked immediately upon wake-word detection |
| **Apple Intelligence Contextual EN/ES Turn** | Interactive | **`1.27s – 1.39s`** | Live multi-turn EN + ES window/app explanation & follow-up (`Turn A: 1.39s`, `Turn B: 1.27s`, `Turn C follow-up: 1.29s`) |
| **CoreAudio Coexistence with Logic Pro** | Zero mutation | **`0` changes** (`verified`) | Tested live while `Logic Pro — Untitled.logicx - Tracks` was open; sample rate & buffer size completely untouched |
| **Mandatory Paid API Calls in Local Mode** | `0` | **`0`** | `GoogleAuth`, `BackendRegister`, `UpdateChecker` auto-polling, and OpenAI calls completely bypassed in Local Mode |

---

## Known Limitations

1. **macOS 26+ & Apple Silicon Requirement for Local Mode:** Native `FoundationModels` requires an Apple Silicon Mac (M1+) running macOS 26.0 or newer with Apple Intelligence enabled in System Settings.
2. **Text/Structured-Only `FoundationModels` Modality:** Apple's `FoundationModels` (`MacOSX26.5.sdk`) does not accept raw image (`CGImage`/JPEG) or raw audio tensors. Screen awareness in Local Mode therefore relies on `NSWorkspace` + Accessibility (`AXTree` + hovered/focused element + selected text) + on-demand `ScreenCaptureKit` + `Vision` OCR rather than multimodal pixel VQA.
3. **Offline Spanish Speech Recognition Asset Download:** While English (`en-US`) offline recognition is installed by default on macOS, offline Spanish (`es-ES` / `es-MX`) dictation requires downloading the macOS offline Spanish speech asset once in **System Settings → Keyboard → Dictation**. When `Require On-Device Speech Recognition` is enabled, the assistant intentionally refuses to silently stream Spanish audio to remote speech servers and prompts the user to install the offline pack.
4. **Ad-Hoc Code Signature & TCC Grants:** `scripts/build.sh` ad-hoc signs `CursorVoice.app` unless a `"Cursor Voice Signing"` certificate exists in Keychain; rebuilding without a stable local certificate requires re-toggling Accessibility / Screen Recording in System Settings and relaunching once.
5. **Logic Pro Scripting Dictionary Limits:** Logic Pro exposes limited AppleScript dictionary commands compared to Accessibility; Studio Mode therefore combines non-destructive Accessibility `AXPress` transport inspection/actions with standard key commands while blocking actions during active recording.

---

## Future Enhancements (Post-Initial Release)
1. **Additional Local & Cloud Providers:** Concrete adapters for Ollama (`http://127.0.0.1:11434`), Gemini, and Anthropic conforming to `AIProvider`.
2. **Acoustic Keyword Spotter:** Dedicated ultra-low-power neural keyword spotter model (`CoreML`) to complement `SFSpeechRecognizer` wake-phrase detection.
3. **Automatic Spoken Language Detection:** Dynamic per-utterance EN/ES language auto-detection across installed offline `SpeechTranscriber` assets.
4. **Vision-Capable Local/Cloud Multimodal Attachment:** Optional direct image attachment when connected to a multimodal provider and explicitly authorized by the user.
