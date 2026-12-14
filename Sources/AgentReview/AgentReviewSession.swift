import Foundation

/// An agent session that is open right now, as review pairing sees it.
///
/// Built from what cmux already knows about a terminal surface whose agent
/// reported through hooks. Title and directory are for people; the surface id
/// is the only address.
struct AgentReviewSession: Equatable, Sendable {
    var surfaceId: String
    var workspaceId: String
    var title: String
    /// Lifecycle status key (`claude_code`, `codex`, ...).
    var harnessKey: String
    var harnessName: String
    /// `running`, `idle`, `needsInput`, `backgroundWorkPending` or `unknown`.
    var state: String
    var directory: String?
    var branch: String?
    var isRemote: Bool
    /// False when agent messages are switched off for it or app-wide.
    var canReceiveMessages: Bool
    /// The agent's own conversation id, when cmux has seen one for the surface.
    var sessionId: String? = nil

    /// Only Claude Code has a hook that wakes an idle session for a message.
    /// Other harnesses read it at their next prompt or stop.
    var canWakeWhenIdle: Bool { harnessKey == "claude_code" }

    var endpoint: AgentReviewEndpoint {
        AgentReviewEndpoint(
            surfaceId: surfaceId,
            workspaceId: workspaceId,
            harnessKey: harnessKey,
            title: title,
            directory: directory,
            sessionId: sessionId
        )
    }
}

/// A session someone could invite as a reviewer, with what stands in the way.
struct AgentReviewCandidate: Equatable, Sendable {
    var session: AgentReviewSession
    var sameProject: Bool
    /// Set when this session already reviews the worker.
    var existingPairingID: String?
    /// Why it cannot be paired at all, else nil.
    var unavailableReason: String?
}
