# Testing & Acceptance Guide

## 1. Automated Test Suite

Upstream Cursor Voice (`v0.8.1.0`) shipped without automated tests. Our architecture isolates core logic behind protocol boundaries so automated tests run deterministically via `./scripts/test.sh` without requiring an OpenAI API key, network access, or live microphone hardware.

### Automated Test Coverage Areas

1. **Provider Selection & Availability (`ProviderTests`)**
   - Default provider resolves to `appleIntelligence` without requiring API keys or Google OAuth.
   - Availability checks accurately report `.available` vs `.unavailable` reasons (e.g., missing OpenAI key for `openAIRealtime`, simulated unavailable states, and live `SystemLanguageModel.default` availability check).
   - Strict no-silent-fallback guarantee: failure or unavailability in `appleIntelligence` surfaces an explicit error and never instantiates `OpenAIRealtimeProvider`.
2. **Assistant State Machine Transitions (`StateMachineTests`)**
   - Verifies valid transitions across `disabled`, `standby`, `listening`, `processing`, `executingAction`, `speaking`, and `error`.
   - Verifies follow-up listening timeout transitions cleanly back to `standby`.
   - Verifies audio interruption / Emergency Stop (`cancelCurrentTask()`) transitions immediately from `processing`, `executingAction`, or `speaking` back to `standby`.
3. **Deterministic Command Router & Tool Routing (`ToolRoutingTests`)**
   - Verifies fast-path EN/ES intent matching (*"open Safari"*, *"abre Safari"*, *"pause my music"*, *"pausa la música"*, *"turn down the volume"*, *"mute"*, *"what application am I using?"*).
   - Verifies `MockAIProvider` multi-step tool call -> tool result -> spoken response round-trip.
4. **Argument Validation & Security Permission Enforcement (`SecurityPermissionTests`)**
   - Verifies `lowRisk` tools execute when enabled and record entries in `ActionHistoryStore`.
   - Verifies `sensitive` tools invoke the confirmation handler and abort cleanly when denied.
   - Verifies `disabledByDefault` tools (`run_shell`, `run_applescript`, `browser_run_js`) are rejected even if requested by a compromised/prompt-injected model response.
   - Verifies URL scheme validation (blocking `javascript:` / `file://`) and sensitive path blocking (`~/.ssh`, `~/Library/Keychains`).
5. **Cancellation, Context Compaction & Error Recovery (`SessionResilienceTests`)**
   - Verifies in-flight generation cancellation, conversation history summarization/truncation within token budget, and recovery from provider errors back to `standby`.
6. **Wake-Word Matching & Studio Mode Safety (`WakeWordAndStudioTests`)**
   - Verifies `"Hey Jarvis"` multi-token fuzzy matching while rejecting single-word ambient false triggers and Logic Pro Studio Mode Tutor/non-destructive guards.

### Running Automated Tests

```bash
./scripts/test.sh
```

---

## 2. Manual Acceptance Test Matrix

Run on target Apple Silicon macOS (`Mac mini M4` profile) in **Local Mode (`Apple Intelligence`)** with **Wi-Fi / Ethernet disconnected** for offline verification where applicable:

| # | Test Scenario | Spoken Input / Action | Expected Result |
| --- | --- | --- | --- |
| 1 | App launch by voice | `"Hey Jarvis, open Safari."` | Wake word triggers `< 1s`, Safari launches/activates, assistant confirms briefly, returns to follow-up -> `standby`. |
| 2 | Media playback control | `"Hey Jarvis, pause my music."` | Pauses active Music/Spotify/media playback, confirms actual result, returns to `standby`. |
| 3 | System volume control | `"Turn down the volume."` | Lowers system output volume by step, announces new level concisely. |
| 4 | Web navigation | `"Open YouTube."` | Opens `https://www.youtube.com` in default browser (requires network only to load site). |
| 5 | Active app context | `"What application am I using?"` | Identifies frontmost app via `NSWorkspace` without capturing a screenshot. |
| 6 | On-demand screen awareness | `"What is this window showing?"` | Captures single frame (when Screen Awareness enabled), runs `AXTree` + `Vision` OCR, summarizes window content accurately. |
| 7 | Spanish conversation & context | `"Explícame qué hace esta aplicación."` | Understands Spanish request, inspects active app/window metadata, replies naturally in spoken Spanish. |
| 8 | Follow-up turn without wake word | Ask a follow-up within follow-up window | Listens and answers directly without repeating `"Hey Jarvis"`, then returns to `standby` after timeout. |
| 9 | Spoken response interruption | Trigger hotkey / Cancel or speak barge-in while `speaking` | Immediately stops TTS playback without reacting to its own voice. |
| 10 | Microphone device switching | Switch input device in Settings → Microphone | Both `WakeWordDetector` and `NativeSpeechRecognizer` rebind cleanly without mutating hardware sample rate. |
| 11 | System sleep & wake | Put Mac to sleep during `standby` or active session, then wake | Active session closes cleanly on `willSleepNotification`; wake-word standby recovers cleanly on `didWakeNotification`. |
| 12 | Launch at login | Toggle Launch at Login in Settings | Registers/unregisters cleanly via `SMAppService.mainApp`. |
| 13 | Offline Local Mode | Disable network; run commands 1, 2, 3, 5, 6 | Works 100% offline with zero OpenAI/Google/GitHub errors or fallback attempts. |
| 14 | Logic Pro coexistence & Studio Mode | Run alongside Logic Pro playback/recording + Studio Mode commands | Zero sample-rate/buffer disruption, TTS never bleeds into armed recording when Studio suspension is active, transport & Tutor Mode work non-destructively on a disposable project. |

---

## 3. Performance Benchmarking Protocol (Mac mini M4, 8 GB RAM Target)

Measure and record actual values in `docs/ROADMAP.md` / release notes using `ps` / `top` / `footprint` and wall-clock `ContinuousClock` instrumentation:

- **Idle (`standby` with wake-word active):** Measure %CPU over 30s window (target `< 2%`) and resident memory / footprint.
- **Wake-to-Listening Latency:** Time from wake-phrase match callback to `listening` state ready (target `< 1.0s`).
- **Simple Command Latency:** Time from end-of-speech to verified tool completion for routed commands (target `< 2.0s`).
- **Active Apple Intelligence Turn Peak Memory:** Measure process RSS / physical footprint before, during, and after a multi-turn `FoundationModels` + on-demand OCR conversation.
