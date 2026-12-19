# Cursor Voice — Local Apple Intelligence Edition

A native, hands-free macOS voice assistant forked from [cursorvoice/cursor-voice](https://github.com/cursorvoice/cursor-voice) (MIT License) and extended with **100% local on-device Apple Intelligence (`FoundationModels`)**, always-on `"Hey Jarvis"` wake-word activation, natural spoken conversations in **English and Spanish**, permission-tiered computer control, on-demand contextual screen awareness, and **Logic Pro Studio Mode**.

Optimized for **Apple Silicon Macs (Mac mini M4, 8 GB RAM target baseline)** with zero mandatory paid API keys, zero remote account sign-in, and zero silent cloud fallback.

---

## Key Capabilities

- **Local-First Apple Intelligence (`FoundationModels`)** — Default on-device LLM provider with streaming generation, `@Generable` structured outputs, native tool calling, and automatic context-window summarization. No OpenAI API key or Google sign-in required.
- **Interchangeable AI Providers** — Built-in `AppleIntelligenceProvider` (default), optional `OpenAIRealtimeProvider` (Keychain-backed BYO key), `MockAIProvider` (automated testing), and documented extension hooks for Ollama, Gemini, and Anthropic.
- **Hands-Free Audio Pipeline** — Customizable wake phrase (default `"Hey Jarvis"` / `"Oye Jarvis"`), acoustic VAD pre-gate for ultra-low standby CPU, CoreAudio microphone picker (preserving audio interface sample rate and buffer size), native `Speech` recognition, `AVSpeechSynthesizer` spoken responses, automatic follow-up conversation window, echo/self-trigger protection, and push-to-talk hotkey fallback (`⌃⌥/`).
- **Bilingual English & Spanish** — Configurable `en-US`, `es-ES`, and `es-MX` recognition with automatic spoken language detection (`NLLanguageRecognizer`) and matching voice synthesis.
- **Typed Computer Control + Deterministic Fast Router** — Narrowly scoped native tools for Applications, Media & System Volume, Browser navigation, and macOS operations, plus a `< 1 ms` deterministic router for common single-intent commands.
- **On-Demand Application & Screen Awareness** — Combines `NSWorkspace`, Accessibility (`AXTree`, window title, selected text, and control under the mouse cursor), and strictly on-demand `ScreenCaptureKit` + `Vision` OCR (never continuously recording the desktop).
- **Centralized Security & Privacy (`ToolPermissionManager`)** — Classifies every action into `readOnly`, `lowRisk`, `sensitive` (requiring explicit user confirmation), or `disabledByDefault` (`run_shell`, `run_applescript`, `browser_run_js` disabled by default), blocks credential directories (`~/.ssh`, Keychains), wraps desktop/OCR text as untrusted data, and provides a live **Action History** + **Emergency Stop**.
- **Logic Pro Studio Mode** — Non-destructive transport & marker navigation, active plugin window detection, read-only **Tutor Mode** control explanations & production guidance, active-recording protection, optional auto wake-word suspension, and read-only CoreAudio hardware inspection.

---

## Requirements

- **Hardware:** Apple Silicon Mac (`arm64` — M1/M2/M3/M4; optimized for Mac mini M4 8 GB RAM).
- **macOS:** macOS 26.0+ with **Apple Intelligence** enabled in **System Settings → Apple Intelligence & Siri** (verified on macOS 27.2.1).
- **Build Tools:** Xcode 26+ or Command Line Tools (`swiftc` Swift 6.3+).

---

## Build, Test & Install from Source

```bash
git clone https://github.com/jplogix/cursor-voice.git
cd cursor-voice
git checkout feature/apple-intelligence-provider

# 1. Run the automated Swift test & benchmark suite
./scripts/test.sh

# 2. Build the native macOS application bundle (./build/CursorVoice.app)
./scripts/build.sh

# 3. Install to /Applications (optional) and launch
cp -R ./build/CursorVoice.app /Applications/
xattr -dr com.apple.quarantine /Applications/CursorVoice.app
open /Applications/CursorVoice.app
```

---

## First-Run Permissions & Offline Spanish Setup

1. Launch **Cursor Voice** — a small aurora orb icon appears in the macOS menu bar.
2. Grant macOS permissions in **Settings → Permissions** (or System Settings → Privacy & Security):
   - **Microphone** — required for voice input.
   - **Speech Recognition** — required for on-device `"Hey Jarvis"` wake word and dictation.
   - **Accessibility** — required for UI inspection, window management, and button/keyboard actions.
   - **Screen Recording** *(optional)* — required only for on-demand Vision OCR when asking about visual window contents.
   - *Note:* Quit and reopen `CursorVoice.app` once after granting Accessibility or Screen Recording so macOS activates the TCC grant.
3. **Offline Spanish Speech Recognition (Strict Local Mode):**
   - English (`en-US`) offline recognition is pre-installed on macOS by default.
   - To use Spanish (`es-ES` or `es-MX`) 100% offline with `Require On-Device Speech Recognition` enabled, download the offline Spanish dictation pack in **System Settings → Keyboard → Dictation → Languages**.

---

## Example Voice Commands

- `"Hey Jarvis, open Safari."`
- `"Hey Jarvis, pause my music."`
- `"Turn down the volume."`
- `"Open YouTube."`
- `"What application am I using?"`
- `"What is this window showing?"`
- `"What does this button do?"` *(hover cursor over any control)*
- `"Explícame qué hace esta aplicación."`
- `"Toggle cycle playback."` *(when Logic Pro Studio Mode is active and Tutor Mode is off)*

---

## Documentation

- [`AGENTS.md`](AGENTS.md) — Engineering rules, local-first constraints, and build/test workflow.
- [`docs/UPSTREAM_AUDIT.md`](docs/UPSTREAM_AUDIT.md) — Full Phase 0 audit of upstream `v0.8.1.0` and host SDK verification.
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — State machine, AI provider abstraction, audio pipeline, and screen awareness diagrams.
- [`docs/SECURITY.md`](docs/SECURITY.md) — Threat model, `ToolPermissionManager` tiers, validation rules, and local vs cloud privacy guarantees.
- [`docs/TESTING.md`](docs/TESTING.md) — Automated test suite coverage, manual acceptance test matrix, and measured M4 benchmarks.
- [`docs/ROADMAP.md`](docs/ROADMAP.md) — Phase completion status, measured performance results, known limitations, and prioritized next steps.

---

## Attribution & License

MIT License. Based on [Cursor Voice](https://github.com/cursorvoice/cursor-voice) (`Copyright (c) 2026 cursorvoice`). Original license and copyright notice are preserved in [`LICENSE`](LICENSE).
