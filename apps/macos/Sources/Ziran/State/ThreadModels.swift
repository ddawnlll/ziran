// WHY: Defines the client-side thread, pending-send, tool, permission, plan, and swarm models derived from Wire v5.
// WHAT: SendDeliveryState, PendingMessage, ToolCallEntry, DiffHunk, PermissionPrompt, PlanStepItem, SwarmMessageItem, ThreadRecord.
// WHERE: State/ThreadModels.swift — mutated exclusively by AppState and rendered by Views.
// INVARIANTS: Distinct send confirmation states; unconfirmed sends never auto-resend; plan steps preserve stable order without reordering.

import Foundation

/// Honest lifecycle of a user-submitted prompt; never collapses unconfirmed into sent.
public enum SendDeliveryState: Equatable, Sendable {
    case draftSaved
    case sending
    case sentToServer
    case accepted
    case deliveryUnconfirmed(String)

    public var label: String {
        switch self {
        case .draftSaved: return "draft saved"
        case .sending: return "sending…"
        case .sentToServer: return "sent to server"
        case .accepted: return "accepted"
        case .deliveryUnconfirmed(let reason): return "delivery unconfirmed · \(reason)"
        }
    }

    public var isUnconfirmed: Bool {
        if case .deliveryUnconfirmed = self { return true }
        return false
    }
}

public struct PendingMessage: Identifiable, Equatable, Sendable {
    public let id: String // operation_id
    public let sessionID: String
    public let text: String
    public let expectedTurnID: String?
    public var state: SendDeliveryState
    public let createdAt: Date

    public init(
        id: String,
        sessionID: String,
        text: String,
        expectedTurnID: String? = nil,
        state: SendDeliveryState = .draftSaved,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sessionID = sessionID
        self.text = text
        self.expectedTurnID = expectedTurnID
        self.state = state
        self.createdAt = createdAt
    }
}

public struct DiffLine: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case context
        case deletion
        case addition
    }

    public let id: Int
    public let lineNumber: Int?
    public let kind: Kind
    public let text: String
}

public struct DiffBlock: Equatable, Sendable {
    public let path: String
    public let additions: Int
    public let deletions: Int
    public let lines: [DiffLine]
}

public enum ToolPresentation: Equatable, Sendable {
    case plain
    case diff(DiffBlock)
    case searchResults(query: String, hits: [String])
    case webFetch(url: String, preview: String)
    case browserAction(url: String, actions: [String])
}

public struct ToolCallEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public var summary: String
    public var input: String
    public var output: String
    public var meta: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var isDone: Bool
    public var presentation: ToolPresentation

    public init(
        id: String,
        name: String,
        summary: String,
        input: String = "",
        output: String = "",
        meta: String = "",
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        isDone: Bool = false,
        presentation: ToolPresentation = .plain
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.input = input
        self.output = output
        self.meta = meta
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.isDone = isDone
        self.presentation = presentation
    }
}

public struct PermissionPrompt: Identifiable, Equatable, Sendable {
    public var id: String { requestID }
    public let requestID: String
    public let sessionID: String
    public let toolName: String
    public let description: String
    public var isSubmitting: Bool = false
}

public struct FileTouchSummary: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public var additions: Int
    public var deletions: Int
}

public struct PlanStepItem: Identifiable, Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case done
        case active
        case waiting
    }

    public let id: String
    public let index: Int
    public var title: String
    public var detail: String
    public var owner: String
    public var touchedFile: String
    public var status: Status
    public var elapsed: String
}

public struct SwarmMessageItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case broadcast
        case direct(to: String)
        case fileNotice(file: String)
    }

    public let id: String
    public let from: String
    public let kind: Kind
    public let text: String
    public let timestamp: Date
}

public struct SwarmAgentItem: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var role: String
    public var model: String
    public var effort: String
    public var step: String
    public var visualState: ThreadVisualState
}

public struct CompletedReasoning: Equatable, Sendable {
    public let text: String
    public let durationSeconds: Int

    public init(text: String, durationSeconds: Int) {
        self.text = text
        self.durationSeconds = durationSeconds
    }
}

/// Complete client state for one open or cached thread.
public struct ThreadRecord: Equatable, Sendable {
    public var session: SessionSummary
    public var totalMessageCount: Int
    public var itemsByIndex: [Int: HistoryItem]
    public var toolsByCallID: [String: ToolCallEntry] = [:]
    public var reasoningByIndex: [Int: CompletedReasoning] = [:]
    public var liveAssistantText: String = ""
    public var liveReasoningText: String = ""
    public var reasoningStartedAt: Date?
    public var liveTools: [ToolCallEntry] = []
    public var activeTurnID: String?
    public var activeOperationID: String?
    public var turnStartedAt: Date?
    public var pendingSends: [PendingMessage] = []
    public var pendingPermissions: [PermissionPrompt] = []
    public var readingBanner: ReadingPosition?
    public var lastSeq: UInt64 = 0
    public var epoch: String?
    public var hasGap: Bool = false
    public var selectedModel: String?
    public var selectedProvider: String?
    public var selectedEffort: String?
    public var planSteps: [PlanStepItem] = []
    public var swarmMessages: [SwarmMessageItem] = []
    public var swarmAgents: [SwarmAgentItem] = []
    public var filesTouched: [FileTouchSummary] = []
    public var lastError: String?
    public var isAuthoritative: Bool = false

    public init(session: SessionSummary) {
        self.session = session
        self.totalMessageCount = session.messageCount ?? 0
        self.itemsByIndex = [:]
        self.selectedModel = session.model
    }

    public var visualState: ThreadVisualState {
        if !pendingPermissions.isEmpty || session.status == "waiting" {
            return .waitingForYou
        }
        if activeTurnID != nil || session.status == "working" {
            return .working
        }
        if session.status == "done" {
            return .finished
        }
        return .resting
    }

    /// Sorted contiguous or sparse message indices up to `totalMessageCount`.
    public var orderedIndices: [Int] {
        if totalMessageCount > 0 {
            return Array(0..<totalMessageCount)
        }
        return itemsByIndex.keys.sorted()
    }
}
