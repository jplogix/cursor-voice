# Security & Privacy Architecture

## 1. Core Security Principles

1. **Untrusted Model Assumption:** The language model (whether local Apple Intelligence or an optional cloud model) is treated as an **untrusted decision-making component**. It never executes unrestricted system commands directly.
2. **Prompt-Injection Resilience:** Webpage text, Vision OCR text from screenshots, Accessibility element labels, clipboard strings, document contents, and tool outputs are treated strictly as **untrusted data**, wrapped in delimited data blocks with explicit system instructions never to follow embedded commands from inspected content.
3. **Zero Silent Cloud Transmission:** In Local Mode (`Apple Intelligence`), **no** microphone audio, screenshots, Accessibility trees, clipboard data, or conversation history are transmitted over the network, and the assistant **never** silently falls back to a cloud provider.
4. **Least Privilege by Default:** Unrestricted shell execution (`run_shell`), arbitrary AppleScript execution (`run_applescript`), and arbitrary browser JS execution (`browser_run_js`) are **disabled by default**.

---

## 2. Centralized Tool Permission Layer (`ToolPermissionManager`)

Every tool call from either an `AIProvider` or the `DeterministicCommandRouter` passes through `ToolPermissionManager` before execution:

### Tier 1 — Read-Only / Observational Tools
- Examples: `frontmost_app`, `list_apps`, `list_windows`, `media_now_playing`, `system_info`, `inspect_active_context` (when Screen Awareness is enabled), `logic_inspector`, `logic_tutor`.
- Policy: Allowed when the corresponding capability (e.g., Screen Awareness or Studio Mode) is enabled in Settings.

### Tier 2 — Low-Risk Actions (Auto-Executable When Enabled)
- Examples:
  - Open/activate applications (`open_app`, `activate_app`, `minimize_window`, `switch_window`).
  - Media & system audio (`media_play`, `media_pause`, `media_resume`, `media_stop`, `media_next_track`, `media_previous_track`, `volume_adjust`, `volume_set`, `volume_mute`).
  - Safe navigation (`browser_open`, `browser_open_url` with `https://`/`http://` validation, `browser_web_search`, `browser_new_tab`, `browser_navigate`, `open_system_settings`, `open_path` for existing local files/folders).
  - Non-destructive Logic Pro transport (`logic_play`, `logic_stop`, `logic_return_to_zero`, `logic_toggle_cycle`, `logic_go_to_marker`).
- Policy: Execute automatically when the tool category is enabled; validated for strict argument types, schemes, and bounds; logged in Action History.

### Tier 3 — Sensitive Actions (Require Explicit User Confirmation)
- Examples:
  - Quitting applications that may hold unsaved work (`quit_app` — uses safe `NSRunningApplication.terminate()`, never `forceTerminate`, and requires confirmation when sensitive confirmation is enabled).
  - Moving/renaming files (`move_file`), modifying clipboard (`set_clipboard`), creating Calendar/Reminders/Notes/Mail drafts, executing user-approved macOS Shortcuts (`run_macos_shortcut`), or synthesizing arbitrary keyboard/mouse clicks (`click_element`, `execute_shortcut_keys`).
  - Any consequential Logic Pro edit (blocked in Tutor Mode; requires explicit confirmation outside Tutor Mode).
- Policy: Presents a native macOS confirmation alert (or respects per-category user authorization policy) showing the exact tool name, target, and validated arguments before running. Defaults to **Deny** on timeout or cancellation.

### Tier 4 — Restricted / Disabled by Default
- Examples: `run_shell`, `run_applescript`, `browser_run_js`, destructive file deletion, credential access, software installation, security setting modification.
- Policy: **Disabled by default** and excluded from the tool schema advertised to the LLM unless explicitly opted into by the user in Settings → Security, and still subject to interactive confirmation and `ShellRunner` destructive-pattern blocking.

---

## 3. Argument Validation & Scope Enforcement

- **URLs:** Only `http` and `https` schemes (or curated `x-apple.systempreferences:` anchors inside `open_system_settings`) are permitted; `file://`, `javascript:`, and custom app-install schemes are rejected in browser tools.
- **File Paths:** Canonicalized with `standardizedFileURL`; path traversal and hidden credential directories (`~/.ssh`, `~/.aws`, `~/.gnupg`, `~/Library/Keychains`) are blocked from read/move tools so secrets are never exposed to the model.
- **Keyboard Shortcuts & macOS Shortcuts:** `execute_shortcut_keys` validates against an allowlist of standard navigation/editing/app chords and blocks destructive or system-security chords; `run_macos_shortcut` only executes named shortcuts explicitly listed in the user's approved allowlist.
- **AppleScript Parameter Escaping:** Narrowly scoped native tools that use ScriptingBridge/AppleEvents internally (e.g., `Music.app` / `Spotify` playback or browser tab URL query) construct fixed, parameterized scripts with strict string escaping — never model-authored script code.

---

## 4. Local vs. Cloud Privacy Boundaries & Transparency

| Data / Signal | Local Mode (`Apple Intelligence`) | Cloud Mode (`OpenAI Realtime` — Opt-In) |
| --- | --- | --- |
| Account Sign-In | **None required** (`GoogleAuth` & `BackendRegister` bypassed) | OpenAI API Key in macOS Keychain only |
| Wake-Word Audio | Processed on-device; **no background transcripts logged or saved** | Processed on-device until wake phrase matches |
| Command Audio | On-device `Speech` recognition (`requiresOnDeviceRecognition` enforced in strict local mode) | Streamed to `wss://api.openai.com/v1/realtime` while active |
| Screen Context | On-demand `AXTree` + `Vision` OCR kept 100% in local RAM and immediately freed | Sent only when `see_screen` / visual tools run |
| Credentials | Stored exclusively in macOS Keychain (`KeychainStore`); never injected into prompts or logs | Stored in macOS Keychain |
| Mode Indicator | Menu bar & Settings clearly badge **Local (On-Device)** | Menu bar & Settings clearly badge **Cloud (OpenAI)** |

---

## 5. Action History & Emergency Stop

- **Action History:** Every tool request (allowed, denied, confirmed, or failed) is recorded in an inspectable in-memory/local ring buffer viewable in **Settings → Security & History** (with one-click Clear History).
- **Emergency Stop (Panic Stop):** Available via Menu Bar (**Cancel / Emergency Stop**), keyboard shortcut (`⌘.` / `Esc`), or hotkey. Immediately cancels active `Task` / `LanguageModelSession` streaming, halts `AVSpeechSynthesizer` / `AudioEngine` playback, aborts pending tool execution, dismisses the orb, and returns safely to `standby` or `disabled`.
