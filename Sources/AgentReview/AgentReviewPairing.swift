import Foundation

/// One side of a review pairing: an agent session cmux can address.
///
/// The surface id is the delivery address. The harness key is recorded so a
/// surface that was closed and reused by something else stops receiving
/// review traffic instead of inheriting it.
struct AgentReviewEndpoint: Codable, Equatable, Sendable {
    var surfaceId: String
    var workspaceId: String
    /// Lifecycle status key of the agent seen on the surface (`claude_code`, `codex`).
    var harnessKey: String
    /// Workspace title at pairing time; display only, never an address.
    var title: String
    /// Working directory of the session at pairing time.
    var directory: String?
}

/// One version a worker asked to have reviewed.
struct AgentReviewCheckpoint: Codable, Equatable, Sendable {
    /// 1-based sequence within the pairing.
    var number: Int
    /// Immutable identifier of what was reviewed: a git commit that captures
    /// the working tree (uncommitted changes included), or a timestamp label
    /// when the directory is not a git repository.
    var version: String
    /// `HEAD` when the snapshot was taken.
    var baseVersion: String?
    /// False when `version` is only a label and no immutable snapshot exists.
    var isImmutable: Bool
    var summary: String
    var testSummary: String?
    var createdAt: Date
    /// The agent message that carried the request, once sent.
    var requestMessageId: String?
}

/// A worker session and the session that reviews it without blocking it.
struct AgentReviewPairing: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var worker: AgentReviewEndpoint
    var reviewer: AgentReviewEndpoint
    var createdAt: Date
    var isActive = true
    /// Why the pairing stopped, when it did.
    var endedReason: String?
    /// How many review requests this pairing may send before a person resets it.
    var roundLimit: Int
    var roundsUsed = 0
    var latestCheckpointNumber = 0
    var latestVersion: String?
    /// The request the reviewer is working on. At most one per pairing.
    var inFlight: AgentReviewCheckpoint?
    /// The newest version waiting for the reviewer to finish the current one.
    var pending: AgentReviewCheckpoint?
    var lastReviewed: AgentReviewCheckpoint?
    /// Request message id to checkpoint number, for feedback that arrives late.
    var completedRequests: [String: Int] = [:]
    /// Feedback messages already handled, so a replayed event does nothing.
    var handledFeedbackIds: [String] = []
    var lastFailure: String?

    var shortId: String { String(id.prefix(8)).lowercased() }
}
