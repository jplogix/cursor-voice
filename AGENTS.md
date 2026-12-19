# AGENTS.md — Contributor & AI Agent Engineering Guide

## Project Overview

This repository is a native macOS fork of **Cursor Voice** (`https://github.com/cursorvoice/cursor-voice`, MIT License) extended into a **local-first, hands-free macOS voice assistant** powered by **Apple Intelligence (`FoundationModels`)** with interchangeable AI providers, English/Spanish spoken conversations, centralized tool permissions, on-demand contextual screen awareness, and an optional **Logic Pro Studio Mode**.

- **Target Hardware Baseline:** Mac mini M4, 8 GB unified memory.
- **Default Wake Phrase:** `"Hey Jarvis"`
- **Default AI Provider:** `appleIntelligence` (100% local, zero mandatory paid API or account sign-in).
- **Upstream Remote:** `upstream` (`https://github.com/cursorvoice/cursor-voice.git`) — **never push to `upstream`**.
- **Active Development Branch:** `feature/apple-intelligence-provider`.

---

## Core Engineering Rules

1. **Local-First & Zero Silent Cloud Fallback**
   - When `appleIntelligence` (Local Mode) is active, **never** require an OpenAI API key, Google OAuth sign-in, or backend registration.
   - **Never** silently fall back from Apple Intelligence or on-device Speech to a paid cloud provider. Surface explicit availability diagnostics instead.
   - Do not transmit microphone audio, screenshots, clipboard text, or conversation history to external servers in Local Mode.

2. **Resource Discipline (Mac mini M4 / 8 GB RAM)**
   - Zero heavy third-party frameworks; use native Apple frameworks (`FoundationModels`, `Speech`, `AVFoundation`, `ScreenCaptureKit`, `Vision`, `ApplicationServices`, `AppKit`, `SwiftUI`).
   - Do not load multiple LLM sessions simultaneously; release inactive sessions and buffers promptly.
   - **Never** run continuous screen capture or continuous LLM inference. Capture screenshots only on explicit user/tool demand when Screen Awareness is enabled.
   - Do not log or persist background speech transcripts while waiting in `standby` for the wake word.

3. **Security & Untrusted Model Boundary**
   - Treat all LLM tool calls, OCR text, Accessibility labels, and web content as untrusted inputs.
   - Route **every** tool invocation through `ToolPermissionManager` (`lowRisk` vs `sensitive` vs `disabledByDefault`).
   - Keep unrestricted `run_shell` and arbitrary `run_applescript` **disabled by default**.
   - Confirm tool execution results before reporting success to the user.

4. **Pro-Audio & Logic Pro Safety**
   - Never mutate CoreAudio hardware sample rates, buffer sizes, or aggregate device configurations.
   - Prevent assistant TTS output from feeding back into wake-word or STT input (half-duplex / echo-gated synthesis + explicit Studio Mode wake-word suspension during recording/playback).
   - Never modify user Logic Pro projects during automated or manual testing; use disposable projects only.

---

## Build & Test Commands

```bash
# Build production macOS app bundle (./build/CursorVoice.app)
./scripts/build.sh

# Run automated Swift test suite
./scripts/test.sh
```

---

## Documentation Maintenance

Keep these documents synchronized with every phase:
- `docs/UPSTREAM_AUDIT.md` — Baseline audit of upstream `v0.8.1.0` and host capabilities.
- `docs/ARCHITECTURE.md` — Provider abstraction, audio/state pipeline, tools, and screen awareness.
- `docs/SECURITY.md` — Threat model, permission tiers, local vs cloud privacy guarantees.
- `docs/TESTING.md` — Automated unit/integration tests and manual acceptance test matrix.
- `docs/ROADMAP.md` — Phase completion status, measured benchmarks, and prioritized next steps.
