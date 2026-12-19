# Architecture

## 1. High-Level System Overview

The assistant decouples **voice I/O**, **assistant state orchestration**, **language-model reasoning**, **contextual awareness**, and **permission-gated computer control** so that local on-device operation via **Apple Intelligence (`FoundationModels`)** is the default path while preserving **OpenAI Realtime** as an optional speech-to-speech provider.

```mermaid
flowchart TD
    Mic["Microphone (CoreAudio UID)"] --> WW["WakeWordDetector (Standby, On-Device)"]
    Hotkey["GlobalHotkey (Push-to-Talk / Toggle Fallback)"] --> SM["AssistantStateMachine & AppCoordinator"]
    WW -->|"Wake Phrase ('Hey Jarvis')"| SM

    SM --> STT["NativeSpeechRecognizer (EN / ES + VAD + End-of-Speech)"]
    STT --> Router["DeterministicCommandRouter (Fast Local Bypass)"]
    Router -->|"Direct Match"| Perm["ToolPermissionManager"]
    Router -->|"Needs Reasoning"| Prov["AIProvider Session"]

    Ctx["ContextAwarenessService (NSWorkspace + AXTree + On-Demand ScreenCaptureKit/Vision OCR)"] --> Prov

    subgraph Providers["Interchangeable AI Providers"]
        AI["AppleIntelligenceProvider (FoundationModels)"]
        OAI["OpenAIRealtimeProvider (Optional Cloud)"]
        Mock["MockAIProvider (Automated Tests)"]
    end

    Prov --> Providers
    Providers -->|"Typed Tool Call"| Perm
    Perm -->|"Allowed / User Confirmed"| Tools["ComputerControlTools & StudioModeController"]
    Tools -->|"Structured Result"| Providers
    Providers -->|"Streaming / Final Text"| TTS["NativeSpeechSynthesizer (AVSpeechSynthesizer EN / ES)"]
    TTS -->|"Completion -> Follow-up Window -> Standby"| SM
```

---

## 2. Assistant State Machine

All UI indicators (menu bar status, floating `OrbView`, diagnostic logs) and audio transitions are driven by an explicit 7-state machine (`AssistantState`):

| State | Responsibility | Mic / Audio Behavior |
| --- | --- | --- |
| `disabled` | Assistant turned off by user | All audio engines stopped; zero mic tap |
| `standby` | Waiting for wake phrase (`"Hey Jarvis"`) or hotkey | On-device wake-phrase spotter active (unless paused/Studio suspended); **no transcripts logged or saved** |
| `listening` | Capturing user command or follow-up turn | Native STT + RMS level meter + VAD silence/end-of-speech timer active |
| `processing` | Evaluating deterministic router or LLM generation | Mic recognition stopped; `LanguageModelSession` streaming response |
| `executingAction` | Running permission check and macOS tool | Cursor halo / tool pill active; cancellation supported |
| `speaking` | Playing assistant response via `AVSpeechSynthesizer` (or Realtime audio) | Wake-word and STT muted/gated to prevent self-triggering; optional barge-in or stop interruption |
| `error(String)` | Recoverable error surfaced cleanly | Displays/announces concise diagnostic, then recovers to `standby` |

---

## 3. AI Provider Abstraction (`Sources/CursorVoice/Providers/`)

Core protocols decouple `AppCoordinator` from `RealtimeClient`:

- **`AIProviderID`**: `.appleIntelligence` (default), `.openAIRealtime`, `.mock` — with reserved extension identifiers/hooks for `.ollama`, `.gemini`, `.anthropic`, and `.openAICompatible`.
- **`AIProviderCapabilities`**: Declares `supportsStreaming`, `supportsToolCalling`, `supportsNativeAudioIO`, `supportsImageInput`, `isLocalOnDevice`, `requiresAPIKey`, and `supportedLanguageCodes`.
- **`AIProviderAvailability`**: `.available`, `.unavailable(reason: String, remediation: String?)`.
- **`AIProvider`** & **`AIConversationSession`**:
  - Manages multi-turn conversation history, tool registration, streaming token callbacks, tool-execution hooks, cancellation, context-window summarization/compaction, and session reset.
- **Provider Implementations:**
  1. **`AppleIntelligenceProvider`**: Uses `FoundationModels.SystemLanguageModel.default` and `LanguageModelSession`. Bridges typed tools via `FoundationModels.Tool` + `DynamicGenerationSchema` / `GeneratedContent`, prewarms on wake, tracks token usage against `contextSize` (8192 tokens on macOS 27 / 4096 floor), summarizes older turns before exceeding context window, and maps `LanguageModelSession.GenerationError` cases (guardrails, refusals, unsupported locale, context exceeded) into user-friendly spoken/visual feedback.
  2. **`OpenAIRealtimeProvider`**: Wraps the existing `RealtimeClient` + `AudioEngine` speech-to-speech WebSocket pipeline. Requires a Keychain-stored OpenAI API key (`com.cursorvoice.app` / `openai-api-key`) only when selected.
  3. **`MockAIProvider`**: Deterministic, scriptable in-memory provider for fast unit and state-machine integration tests.

---

## 4. Hands-Free Audio Pipeline (`Sources/CursorVoice/Audio/`)

Because `FoundationModels` is a text/structured reasoning framework (not speech-to-speech), Local Mode separates audio into three low-overhead native stages:

1. **`WakeWordDetector`**:
   - Uses `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true` (when supported by locale) and `contextualStrings` biased to the user's configured wake phrase (default `"Hey Jarvis"`).
   - Binds to the user-selected CoreAudio `inputDeviceUID` without altering hardware sample rate or buffer size.
   - Never logs or persists non-matching background speech.
   - Supports immediate suspension for "Pause Listening" and Logic Pro Studio Mode.
2. **`NativeSpeechRecognizer`**:
   - Captures spoken requests in English (`en-US`), Spanish (`es-ES` / `es-MX`), or bilingual switching.
   - Computes real-time RMS audio levels via Accelerate (`vDSP_rmsqv`), runs voice activity detection (initial speech timeout + post-speech silence end-of-utterance detection), and enforces strict offline recognition when local-only privacy is active.
3. **`NativeSpeechSynthesizer`**:
   - Wraps `AVSpeechSynthesizer` with configurable English and Spanish voices, speech rate, sentence-chunked low-latency playback, and immediate `stopSpeaking(at: .immediate)` cancellation.
   - Coordinates half-duplex gating so the assistant never hears or reacts to its own voice, then opens a configurable follow-up listening window before returning automatically to `standby`.

---

## 5. Computer Control & Deterministic Command Router

- **`DeterministicCommandRouter`**: Intercepts unambiguous, single-intent voice commands in English and Spanish (e.g., *"open Safari"*, *"abre Safari"*, *"pause my music"*, *"pausa la música"*, *"turn down the volume"*, *"baja el volumen"*, *"mute"*, *"what application am I using?"*) and dispatches directly through `ToolPermissionManager` -> typed tool execution in `< 150 ms` without spending LLM tokens or latency.
- **Typed Tool Domains**:
  - **Applications**: `open_app`, `activate_app`, `frontmost_app`, `list_apps`, `minimize_window`, `switch_window`, `quit_app`.
  - **Media & Volume**: `media_play`, `media_pause`, `media_resume`, `media_stop`, `media_next_track`, `media_previous_track`, `media_now_playing`, `volume_set` / `volume_adjust`, `volume_mute`.
  - **Browser**: `browser_open`, `browser_open_url`, `browser_web_search`, `browser_new_tab`, `browser_navigate` (back/forward), `browser_current_tab`.
  - **macOS System**: `execute_shortcut_keys` (allowlisted keyboard shortcuts), `open_system_settings`, `open_path` (files/folders), `run_macos_shortcut` (user-approved Shortcuts CLI), `system_info`.
  - **Logic Pro Studio Mode**: `logic_transport` (play/stop/return-to-zero/toggle-cycle/marker navigation), `logic_inspector` (active window, active plugin window, focused AX control readout), and `logic_tutor` (read-only explanation & production guidance).

---

## 6. Contextual Application & Screen Awareness

- **Verified Modality Constraint:** `FoundationModels` (`MacOSX26.5.sdk`) accepts text and structured `GeneratedContent` segments only (no image tensors).
- **Tiered On-Demand Context Collection (`ContextAwarenessService`):**
  1. **Lightweight App Context (Zero Screenshot):** `NSWorkspace.shared.frontmostApplication` + Accessibility focused window title + selected text (`kAXSelectedTextAttribute`) + focused/hovered UI control metadata.
  2. **AX Hierarchy Snapshot:** Structured summary of visible interactive controls (`AXTree`) in the active window.
  3. **On-Demand Visual OCR Fallback:** Triggered **only** when the user asks about visual/window contents (e.g., *"What is this window showing?"*, *"What does this button do?"*) and Screen Awareness is enabled in Settings. Captures a single frame excluding the assistant's own windows via `ScreenCaptureKit` (`SCScreenshotManager`), extracts text + layout regions with `Vision` (`VNRecognizeTextRequest`), immediately releases the `CGImage` buffer to conserve RAM, and passes structured metadata to the provider (while keeping optional `imageBase64` attachment ready for vision-capable providers).
  4. **Honesty Contract:** If Screen Recording or Accessibility permissions are missing or OCR yields no readable content, the context payload explicitly states what could not be retrieved so the model never hallucinates visual understanding.
