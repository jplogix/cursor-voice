import SwiftUI
import AppKit
import Combine

@main
struct CursorVoiceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(coordinator: appDelegate.coordinator, settings: appDelegate.settings)
        } label: {
            MenuBarStatusLabel(stateMachine: appDelegate.coordinator.stateMachine, settings: appDelegate.settings)
        }

        Settings {
            SettingsView()
                .environmentObject(appDelegate.settings)
                .environmentObject(appDelegate.coordinator)
        }
    }
}

/// Transparent menu bar icon + subtle live mic/screen activity badge.
private struct MenuBarStatusLabel: View {
    @ObservedObject var stateMachine: AssistantStateMachine
    @ObservedObject var settings: SettingsStore

    var body: some View {
        HStack(spacing: 3) {
            Image(nsImage: MenuBarIcon.image)
            if stateMachine.isScreenCaptureActive {
                Image(systemName: "rectangle.dashed.badge.record")
                    .help("Capturing on-demand screen context")
            } else if stateMachine.state == .listening {
                Image(systemName: "mic.fill")
                    .help("Microphone actively listening to your request")
            } else if !settings.assistantEnabled || settings.pauseListening {
                Image(systemName: "mic.slash")
                    .help("Voice listening paused or disabled")
            }
        }
    }
}

/// Menu-bar dropdown providing direct hands-free, privacy, and emergency controls.
private struct MenuContent: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var settings: SettingsStore

    private var versionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.9.0"
    }

    var body: some View {
        // Live status & processing mode transparency
        Text("\(coordinator.stateMachine.state.label) · \(settings.isLocalMode ? "Local Mode" : "Cloud Mode")")
            .font(.caption)

        if coordinator.stateMachine.isMicrophoneCapturing {
            Text(coordinator.stateMachine.state == .listening
                 ? "● Mic Active (Transcribing Command)"
                 : "○ Standby Wake Phrase (\"\(settings.wakeWordPhrase)\")")
                .font(.caption2)
        } else {
            Text("○ Microphone Inactive")
                .font(.caption2)
        }

        if coordinator.stateMachine.isScreenCaptureActive {
            Text("● Capturing Screen Context…")
                .font(.caption2)
        }

        Divider()

        Button(settings.assistantEnabled ? "Disable Assistant" : "Enable Assistant") {
            settings.setAssistantEnabled(!settings.assistantEnabled)
        }

        Button(settings.pauseListening ? "Resume Wake-Word Listening" : "Pause Listening") {
            settings.setPauseListening(!settings.pauseListening)
        }
        .disabled(!settings.assistantEnabled)

        Divider()

        Button("Start Conversation") {
            coordinator.startManualConversation()
        }
        .disabled(!settings.assistantEnabled)

        Button("Cancel Current Task / Stop") {
            coordinator.emergencyStop()
        }
        .keyboardShortcut(".")

        if settings.studioModeEnabled {
            Divider()
            Text("Studio Mode: \(settings.studioTutorMode ? "Tutor (Read-Only)" : "Active")")
                .font(.caption2)
        }

        Divider()

        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
            .simultaneousGesture(TapGesture().onEnded { Self.frontSettings() })

        Divider()
        Text("Cursor Voice v\(versionString)")
        Button("Quit Cursor Voice") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    static func frontSettings() {
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            for w in NSApp.windows where w.styleMask.contains(.titled) && !w.isMiniaturized {
                w.makeKeyAndOrderFront(nil)
                w.orderFrontRegardless()
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let settings = SettingsStore()
    lazy var coordinator: AppCoordinator = AppCoordinator(settings: settings)

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            PluginInstaller.handle(url)
        }
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let str = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: str) else { return }
        PluginInstaller.handle(url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        coordinator.start()
        // Request Microphone / Speech / Accessibility / Screen permissions non-blockingly.
        // Note: No Google OAuth sign-in gate and no unsolicited GitHub auto-update polling in Local Mode.
        Task { @MainActor in
            await PermissionsOnboarding.requestAll()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
    }
}
