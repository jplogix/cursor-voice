import Foundation
import Combine

/// Canonical assistant lifecycle states for hands-free and push-to-talk operation.
enum AssistantState: Equatable, Sendable {
    case disabled
    case standby
    case listening
    case processing
    case executingAction(String)
    case speaking
    case error(String)

    var label: String {
        switch self {
        case .disabled:                  return "Disabled"
        case .standby:                   return "Standby"
        case .listening:                 return "Listening"
        case .processing:                return "Processing"
        case .executingAction(let tool): return tool.isEmpty ? "Executing action" : "Executing: \(tool)"
        case .speaking:                  return "Speaking"
        case .error(let msg):            return "Error: \(msg)"
        }
    }

    var isActiveConversation: Bool {
        switch self {
        case .listening, .processing, .executingAction, .speaking:
            return true
        case .disabled, .standby, .error:
            return false
        }
    }

    /// Maps to legacy `OrbState.ConnectionState` so the existing aurora `OrbView` renders accurately.
    var orbConnectionState: ConnectionState {
        switch self {
        case .disabled, .standby:
            return .idle
        case .listening:
            return .listening
        case .processing, .executingAction:
            return .thinking
        case .speaking:
            return .speaking
        case .error(let message):
            return .error(message)
        }
    }
}

/// Manages validated state transitions, microphone/screen transparency flags,
/// and state transition history for diagnostics and automated tests.
@MainActor
final class AssistantStateMachine: ObservableObject {
    @Published private(set) var state: AssistantState = .standby
    @Published var isListeningSuspended: Bool = false
    @Published var isMicrophoneCapturing: Bool = false
    @Published var isScreenCaptureActive: Bool = false

    /// Ring buffer of recent transitions (capped at 50 to avoid unbounded memory growth).
    private(set) var recentTransitions: [(from: AssistantState, to: AssistantState, at: Date)] = []

    var onTransition: ((AssistantState, AssistantState) -> Void)?

    init(initialState: AssistantState = .standby) {
        self.state = initialState
    }

    @discardableResult
    func transition(to next: AssistantState) -> Bool {
        let previous = state
        guard previous != next else { return false }
        guard Self.isValidTransition(from: previous, to: next) else {
            NSLog("StateMachine: rejected invalid transition \(previous.label) -> \(next.label)")
            return false
        }

        state = next
        updateActivityFlags(for: next)

        recentTransitions.append((from: previous, to: next, at: Date()))
        if recentTransitions.count > 50 {
            recentTransitions.removeFirst(recentTransitions.count - 50)
        }

        onTransition?(previous, next)
        return true
    }

    func setListeningSuspended(_ suspended: Bool) {
        isListeningSuspended = suspended
        updateActivityFlags(for: state)
    }

    private func updateActivityFlags(for current: AssistantState) {
        switch current {
        case .disabled, .processing, .executingAction, .speaking, .error:
            isMicrophoneCapturing = false
        case .standby:
            isMicrophoneCapturing = !isListeningSuspended
        case .listening:
            isMicrophoneCapturing = true
        }
    }

    /// Validates legal assistant state transitions.
    nonisolated static func isValidTransition(from: AssistantState, to: AssistantState) -> Bool {
        if from == to { return false }
        // Any state can transition to `.disabled`, `.standby` (cancel/reset), or `.error`.
        switch to {
        case .disabled, .standby, .error:
            return true
        case .listening:
            switch from {
            case .standby, .speaking, .error, .disabled, .processing:
                return true
            case .listening, .executingAction:
                return false
            }
        case .processing:
            switch from {
            case .listening, .executingAction, .standby:
                return true
            case .disabled, .processing, .speaking, .error:
                return false
            }
        case .executingAction:
            switch from {
            case .listening, .processing, .executingAction:
                return true
            case .disabled, .standby, .speaking, .error:
                return false
            }
        case .speaking:
            switch from {
            case .processing, .executingAction, .listening, .standby:
                return true
            case .disabled, .speaking, .error:
                return false
            }
        }
    }
}
