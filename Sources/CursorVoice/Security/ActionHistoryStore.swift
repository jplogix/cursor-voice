import Foundation
import Combine

/// Outcome of centralized permission evaluation for a tool call.
enum ToolAuthorizationDecision: String, Codable, Equatable, Sendable {
    case allowed
    case confirmedByUser
    case deniedByPolicy
    case deniedByUser
    case dryRun
}

/// Inspectable record of an attempted assistant action for user transparency.
struct ActionHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let timestamp: Date
    let toolName: String
    let riskTier: AIToolRiskTier
    let decision: ToolAuthorizationDecision
    let argumentsSummary: String
    let succeeded: Bool
    let resultSummary: String

    init(id: String = UUID().uuidString,
         timestamp: Date = Date(),
         toolName: String,
         riskTier: AIToolRiskTier,
         decision: ToolAuthorizationDecision,
         argumentsSummary: String,
         succeeded: Bool,
         resultSummary: String) {
        self.id = id
        self.timestamp = timestamp
        self.toolName = toolName
        self.riskTier = riskTier
        self.decision = decision
        self.argumentsSummary = argumentsSummary
        self.succeeded = succeeded
        self.resultSummary = resultSummary
    }
}

/// Bounded user-accessible log of executed, skipped, and blocked tool actions.
@MainActor
final class ActionHistoryStore: ObservableObject {
    static let shared = ActionHistoryStore()

    @Published private(set) var entries: [ActionHistoryEntry] = []
    private let maxEntries = 100

    init() {}

    func record(_ entry: ActionHistoryEntry) {
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
    }

    func clear() {
        entries.removeAll()
    }
}
