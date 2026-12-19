import Foundation

/// Fast, zero-LLM deterministic intent router for unambiguous single-step voice commands
/// in English and Spanish.
///
/// Design rules:
/// - Only matches clear, atomic commands (never intercepts compound questions or multi-step prompts).
/// - Dispatches through `AIToolExecutor` (`ComputerControlService`) so `ToolPermissionManager`,
///   dry-run mode, argument validation, and `ActionHistoryStore` are always enforced.
/// - Confirms actual tool execution success before returning a localized spoken reply.
enum DeterministicCommandRouter {
    struct MatchedIntent: Equatable, Sendable {
        let toolName: String
        let argumentsJSON: String
        let buildSpokenReply: @Sendable (_ resultDict: [String: Any], _ isSpanish: Bool) -> String

        static func == (lhs: MatchedIntent, rhs: MatchedIntent) -> Bool {
            lhs.toolName == rhs.toolName && lhs.argumentsJSON == rhs.argumentsJSON
        }
    }

    private static let knownWebsites: [String: String] = [
        "youtube": "https://www.youtube.com",
        "github": "https://github.com",
        "google": "https://www.google.com",
        "gmail": "https://mail.google.com",
        "reddit": "https://www.reddit.com",
        "wikipedia": "https://www.wikipedia.org",
        "chatgpt": "https://chatgpt.com",
        "apple": "https://www.apple.com"
    ]

    private static let folderAliases: Set<String> = [
        "downloads", "descargas", "desktop", "escritorio", "documents", "documentos"
    ]

    /// Attempts to match `utterance` to a deterministic tool invocation.
    /// Returns `nil` when language-model reasoning should handle the request instead.
    static func match(utterance: String) -> MatchedIntent? {
        let cleaned = utterance
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = cleaned.lowercased()

        // Never intercept compound commands ("and", "then", "also", "y luego", "porque", "what does").
        let compoundMarkers = [" and ", " then ", " y ", " luego ", " after ", " because ", "explain", "explica", "explícame", "explicame", "summarize", "resume"]
        if compoundMarkers.contains(where: { lower.contains($0) }) {
            return nil
        }

        // 1. Active application inquiry ("What application am I using?", "¿Qué aplicación estoy usando?")
        let activeAppPhrases: Set<String> = [
            "what application am i using",
            "what app am i using",
            "which application am i using",
            "which app am i using",
            "what is the active app",
            "what's the active app",
            "que aplicacion estoy usando",
            "qué aplicación estoy usando",
            "cual aplicacion estoy usando",
            "cuál aplicación estoy usando"
        ]
        if activeAppPhrases.contains(lower) {
            return MatchedIntent(
                toolName: "frontmost_app",
                argumentsJSON: "{}"
            ) { res, es in
                let app = (res["name"] as? String) ?? "unknown"
                if let win = res["window_title"] as? String, !win.isEmpty {
                    return es ? "Estás usando \(app), ventana \(win)." : "You're using \(app) — \(win)."
                }
                return es ? "Estás usando \(app)." : "You're using \(app)."
            }
        }

        // 2. Media playback commands
        let pausePhrases: Set<String> = [
            "pause", "pause music", "pause my music", "pause the music", "pause playback",
            "pausa", "pausa la música", "pausa la musica", "pausa mi música", "pausa mi musica", "pausar música", "pausar musica"
        ]
        if pausePhrases.contains(lower) {
            return MatchedIntent(
                toolName: "media_control",
                argumentsJSON: "{\"action\":\"pause\"}"
            ) { res, es in
                let player = (res["player"] as? String) ?? ""
                return es ? "Música en pausa\(player.isEmpty ? "" : " en \(player)")." : "Paused\(player.isEmpty ? "" : " \(player)")."
            }
        }

        let playPhrases: Set<String> = [
            "play music", "play my music", "resume music", "resume playback", "resume my music",
            "reproduce música", "reproduce musica", "pon música", "pon musica", "continúa la música", "continua la musica"
        ]
        if playPhrases.contains(lower) {
            return MatchedIntent(
                toolName: "media_control",
                argumentsJSON: "{\"action\":\"play\"}"
            ) { _, es in
                es ? "Reproduciendo." : "Playing."
            }
        }

        let nextTrackPhrases: Set<String> = [
            "next track", "next song", "skip track", "skip song",
            "siguiente canción", "siguiente cancion", "siguiente pista"
        ]
        if nextTrackPhrases.contains(lower) {
            return MatchedIntent(
                toolName: "media_control",
                argumentsJSON: "{\"action\":\"next\"}"
            ) { _, es in
                es ? "Siguiente pista." : "Skipped to next track."
            }
        }

        let prevTrackPhrases: Set<String> = [
            "previous track", "previous song",
            "canción anterior", "cancion anterior", "pista anterior"
        ]
        if prevTrackPhrases.contains(lower) {
            return MatchedIntent(
                toolName: "media_control",
                argumentsJSON: "{\"action\":\"previous\"}"
            ) { _, es in
                es ? "Pista anterior." : "Previous track."
            }
        }

        // 3. Volume & Mute commands
        let volDownPhrases: Set<String> = [
            "turn down the volume", "turn volume down", "volume down", "lower the volume", "quieter",
            "baja el volumen", "bajar el volumen", "bajar volumen", "menos volumen"
        ]
        if volDownPhrases.contains(lower) {
            return MatchedIntent(
                toolName: "volume_adjust",
                argumentsJSON: "{\"delta\":-15}"
            ) { res, es in
                if let v = res["volume"] as? Int {
                    return es ? "Volumen al \(v) por ciento." : "Volume down to \(v) percent."
                }
                return es ? "Volumen reducido." : "Turned down the volume."
            }
        }

        let volUpPhrases: Set<String> = [
            "turn up the volume", "turn volume up", "volume up", "raise the volume", "louder",
            "sube el volumen", "subir el volumen", "subir volumen", "más volumen", "mas volumen"
        ]
        if volUpPhrases.contains(lower) {
            return MatchedIntent(
                toolName: "volume_adjust",
                argumentsJSON: "{\"delta\":15}"
            ) { res, es in
                if let v = res["volume"] as? Int {
                    return es ? "Volumen al \(v) por ciento." : "Volume up to \(v) percent."
                }
                return es ? "Volumen aumentado." : "Turned up the volume."
            }
        }

        if ["mute", "mute volume", "mute audio", "silencia", "silenciar", "silencia el volumen"].contains(lower) {
            return MatchedIntent(
                toolName: "volume_mute",
                argumentsJSON: "{\"muted\":true}"
            ) { _, es in
                es ? "Audio silenciado." : "Muted."
            }
        }

        if ["unmute", "unmute volume", "unmute audio", "activa el sonido", "quita el silencio"].contains(lower) {
            return MatchedIntent(
                toolName: "volume_mute",
                argumentsJSON: "{\"muted\":false}"
            ) { _, es in
                es ? "Sonido activado." : "Unmuted."
            }
        }

        // 4. "Open <target>" / "Abre <target>" (Website, Folder, System Settings, or Application)
        let openPrefixes = ["open ", "launch ", "abre ", "abrir "]
        for prefix in openPrefixes where lower.hasPrefix(prefix) {
            let rawTarget = String(cleaned.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            var targetLower = rawTarget.lowercased()
            for article in ["the ", "my ", "el ", "la ", "mis "] where targetLower.hasPrefix(article) {
                targetLower = String(targetLower.dropFirst(article.count))
            }
            if targetLower.hasSuffix(" folder") {
                targetLower = String(targetLower.dropLast(" folder".count))
            }
            guard !targetLower.isEmpty, targetLower.split(separator: " ").count <= 4 else { return nil }

            // Known website shortcut ("Open YouTube", "Abre GitHub") or explicit domain ("Open apple.com")
            if let siteURL = knownWebsites[targetLower] {
                let siteDisplay = rawTarget
                return MatchedIntent(
                    toolName: "browser_open_url",
                    argumentsJSON: ComputerControlService.encodeJSON(["url": siteURL])
                ) { _, es in
                    es ? "Abriendo \(siteDisplay)." : "Opened \(siteDisplay)."
                }
            }
            let resolvedTarget = targetLower
            if resolvedTarget.contains(".") && !resolvedTarget.hasSuffix(".app") && !resolvedTarget.contains(" ") {
                return MatchedIntent(
                    toolName: "browser_open_url",
                    argumentsJSON: ComputerControlService.encodeJSON(["url": resolvedTarget])
                ) { _, es in
                    es ? "Abriendo \(resolvedTarget)." : "Opened \(resolvedTarget)."
                }
            }

            // Common user folders ("Open Downloads")
            if folderAliases.contains(resolvedTarget) {
                return MatchedIntent(
                    toolName: "open_path",
                    argumentsJSON: ComputerControlService.encodeJSON(["path": resolvedTarget])
                ) { _, es in
                    es ? "Carpeta abierta." : "Opened \(resolvedTarget.capitalized)."
                }
            }

            // System Settings ("Open System Settings" / "Abre Ajustes del Sistema")
            if targetLower == "system settings" || targetLower == "ajustes del sistema" || targetLower == "configuración del sistema" {
                return MatchedIntent(
                    toolName: "open_system_settings",
                    argumentsJSON: "{}"
                ) { _, es in
                    es ? "Ajustes del Sistema abiertos." : "Opened System Settings."
                }
            }

            // Otherwise treat as macOS Application ("Open Safari", "Abre Notas", "Open Logic Pro")
            return MatchedIntent(
                toolName: "open_app",
                argumentsJSON: ComputerControlService.encodeJSON(["name": rawTarget])
            ) { res, es in
                let appName = (res["app"] as? String) ?? rawTarget
                return es ? "\(appName) abierto." : "Opened \(appName)."
            }
        }

        return nil
    }

    /// Executes a matched intent through `executor` and confirms `ok == true` before announcing success.
    static func tryRoute(utterance: String,
                         languageCode: String,
                         executor: any AIToolExecutor,
                         onExecutingTool: (@Sendable (String) async -> Void)? = nil) async -> String? {
        guard let intent = match(utterance: utterance) else { return nil }
        await onExecutingTool?(intent.toolName)

        let dispatch = await executor.executeTool(name: intent.toolName, argumentsJSON: intent.argumentsJSON)
        guard let data = dispatch.outputJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let isSpanish = languageCode.lowercased().hasPrefix("es")

        if (obj["dry_run"] as? Bool) == true {
            let details = (obj["details"] as? String) ?? intent.toolName
            return isSpanish
                ? "Modo de prueba activo: habría ejecutado \(intent.toolName) (\(details))."
                : "Dry run is active: I would have run \(intent.toolName) (\(details))."
        }

        let ok = (obj["ok"] as? Bool) ?? false
        if ok {
            return intent.buildSpokenReply(obj, isSpanish)
        }

        let errMsg = (obj["error"] as? String) ?? (isSpanish ? "La acción falló." : "The action failed.")
        return isSpanish ? "No pude hacerlo: \(errMsg)" : "I couldn't do that: \(errMsg)"
    }
}
