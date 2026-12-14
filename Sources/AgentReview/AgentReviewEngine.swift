import Foundation

/// The rules of non-blocking review between paired agent sessions.
///
/// A pure state machine: it decides what to send and never sends anything
/// itself, so every rule is testable without a socket, a store or an agent.
///
/// The rules it holds:
/// - The worker never waits. A checkpoint returns at once.
/// - Only an explicit checkpoint starts a review. Feedback, receipts and the
///   notices this engine asks for never start one, so two sessions cannot
///   drive each other in a loop.
/// - At most one review is in flight per pairing. Checkpoints that arrive
///   meanwhile collapse into the newest pending version.
/// - An unchanged version is never sent twice.
/// - A pairing sends a bounded number of requests, then needs a person.
/// - Feedback names the version it reviewed; when the worker has moved on the
///   worker is told the feedback is out of date.
struct AgentReviewEngine: Equatable {
    static let defaultRoundLimit = 5
    private static let remembered = 32

    private(set) var pairings: [AgentReviewPairing]

    init(pairings: [AgentReviewPairing] = []) {
        self.pairings = pairings
    }

    // MARK: - Types

    enum Effect: Equatable {
        /// Send this checkpoint to the reviewer, then call ``requestSent``.
        case sendRequest(pairingID: String, checkpoint: AgentReviewCheckpoint)
        /// Tell the worker that feedback it received reviewed an older version.
        case sendStaleNotice(
            pairingID: String,
            feedbackMessageId: String,
            reviewed: AgentReviewCheckpoint,
            currentNumber: Int,
            currentVersion: String?
        )
    }

    enum PairFailure: Error, Equatable {
        case sameSession
        case alreadyPaired(pairingID: String)
        /// The reviewer already has this worker reviewing it. Mutual review
        /// would let the two sessions trigger each other.
        case reversePairingExists(pairingID: String)
        case crossProjectNeedsConfirmation
    }

    enum CheckpointOutcome: Equatable {
        case dispatched(number: Int)
        /// Waiting behind the review in flight; `replaced` is the pending
        /// checkpoint this one superseded, if any.
        case coalesced(number: Int, replaced: Int?)
        case unchanged(version: String)
        case roundLimitReached(limit: Int)
        /// The pairing is paused until a person confirms its sessions.
        case paused(AgentReviewPause)
    }

    struct CheckpointInput: Equatable {
        var version: String
        var baseVersion: String?
        var isImmutable: Bool
        var summary: String
        var testSummary: String?
    }

    struct CheckpointResult: Equatable {
        var outcomes: [String: CheckpointOutcome] = [:]
        var effects: [Effect] = []
    }

    /// The parts of an agent message the engine reads.
    struct ObservedMessage: Equatable {
        var id: String
        var inReplyTo: String?
        var senderSurfaceId: String?
        var recipientSurfaceId: String
        var failed = false
    }

    // MARK: - Pairing

    func activePairings(workerSurfaceId: String) -> [AgentReviewPairing] {
        pairings.filter { $0.isActive && $0.worker.surfaceId == workerSurfaceId }
    }

    func activePairings(involvingSurface surfaceId: String) -> [AgentReviewPairing] {
        pairings.filter {
            $0.isActive && ($0.worker.surfaceId == surfaceId || $0.reviewer.surfaceId == surfaceId)
        }
    }

    mutating func pair(
        id: String,
        worker: AgentReviewEndpoint,
        reviewer: AgentReviewEndpoint,
        sameProject: Bool,
        allowCrossProject: Bool,
        roundLimit: Int = AgentReviewEngine.defaultRoundLimit,
        now: Date
    ) throws -> AgentReviewPairing {
        guard worker.surfaceId != reviewer.surfaceId else { throw PairFailure.sameSession }
        if let existing = pairings.first(where: {
            $0.isActive && $0.worker.surfaceId == worker.surfaceId && $0.reviewer.surfaceId == reviewer.surfaceId
        }) {
            throw PairFailure.alreadyPaired(pairingID: existing.id)
        }
        if let reverse = pairings.first(where: {
            $0.isActive && $0.worker.surfaceId == reviewer.surfaceId && $0.reviewer.surfaceId == worker.surfaceId
        }) {
            throw PairFailure.reversePairingExists(pairingID: reverse.id)
        }
        guard sameProject || allowCrossProject else { throw PairFailure.crossProjectNeedsConfirmation }
        let pairing = AgentReviewPairing(
            id: id,
            worker: worker,
            reviewer: reviewer,
            createdAt: now,
            roundLimit: max(1, roundLimit)
        )
        pairings.append(pairing)
        // Ended pairings are history only; keep the list bounded.
        let ended = pairings.filter { !$0.isActive }
        if ended.count > Self.remembered {
            let drop = Set(ended.prefix(ended.count - Self.remembered).map(\.id))
            pairings.removeAll { drop.contains($0.id) }
        }
        return pairing
    }

    /// Ends a pairing. Anything pending is dropped and later feedback is ignored.
    @discardableResult
    mutating func unpair(id: String, reason: String) -> AgentReviewPairing? {
        guard let index = pairings.firstIndex(where: { $0.id == id && $0.isActive }) else { return nil }
        pairings[index].isActive = false
        pairings[index].endedReason = reason
        pairings[index].pending = nil
        pairings[index].inFlight = nil
        return pairings[index]
    }

    /// Ends every pairing that addresses a surface that is gone or now hosts
    /// something else.
    @discardableResult
    mutating func endPairings(involvingSurface surfaceId: String, reason: String) -> [AgentReviewPairing] {
        activePairings(involvingSurface: surfaceId).compactMap { unpair(id: $0.id, reason: reason) }
    }

    /// Stops a pairing from sending until a person rebinds it. The request in
    /// flight, if any, is dropped without counting its round, and nothing is
    /// replayed later: the worker records a new checkpoint after the rebind.
    @discardableResult
    mutating func pause(id: String, _ pause: AgentReviewPause) -> AgentReviewPairing? {
        guard let index = pairings.firstIndex(where: { $0.id == id && $0.isActive }) else { return nil }
        if pairings[index].inFlight != nil, pairings[index].inFlight?.requestMessageId == nil {
            pairings[index].roundsUsed = max(0, pairings[index].roundsUsed - 1)
            pairings[index].inFlight = nil
        }
        pairings[index].pending = nil
        pairings[index].pause = pause
        return pairings[index]
    }

    /// A person confirmed which sessions the pairing is between. The endpoints
    /// are replaced by what those surfaces run now and sending may resume.
    @discardableResult
    mutating func rebind(id: String, worker: AgentReviewEndpoint, reviewer: AgentReviewEndpoint) -> AgentReviewPairing? {
        guard let index = pairings.firstIndex(where: { $0.id == id && $0.isActive }),
              worker.surfaceId != reviewer.surfaceId else { return nil }
        pairings[index].worker = worker
        pairings[index].reviewer = reviewer
        pairings[index].pause = nil
        pairings[index].lastFailure = nil
        return pairings[index]
    }

    /// Records the conversation id of an endpoint that had none yet.
    mutating func learnSessionIds(id: String, worker: String?, reviewer: String?) {
        guard let index = pairings.firstIndex(where: { $0.id == id && $0.isActive }) else { return }
        if pairings[index].worker.sessionId == nil { pairings[index].worker.sessionId = worker }
        if pairings[index].reviewer.sessionId == nil { pairings[index].reviewer.sessionId = reviewer }
    }

    /// Lets a person allow more review rounds after the limit was reached.
    @discardableResult
    mutating func resetRounds(id: String) -> AgentReviewPairing? {
        guard let index = pairings.firstIndex(where: { $0.id == id && $0.isActive }) else { return nil }
        pairings[index].roundsUsed = 0
        return pairings[index]
    }

    // MARK: - Checkpoints

    /// Records a worker checkpoint for every active pairing it works in.
    mutating func checkpoint(
        workerSurfaceId: String,
        input: CheckpointInput,
        now: Date
    ) -> CheckpointResult {
        var result = CheckpointResult()
        for index in pairings.indices
        where pairings[index].isActive && pairings[index].worker.surfaceId == workerSurfaceId {
            let id = pairings[index].id
            if let pause = pairings[index].pause {
                result.outcomes[id] = .paused(pause)
                continue
            }
            let known = [
                pairings[index].inFlight?.version,
                pairings[index].pending?.version,
                pairings[index].inFlight == nil ? pairings[index].lastReviewed?.version : nil,
            ]
            if pairings[index].pending == nil, known.contains(input.version) {
                result.outcomes[id] = .unchanged(version: input.version)
                continue
            }
            if pairings[index].pending?.version == input.version {
                result.outcomes[id] = .unchanged(version: input.version)
                continue
            }
            if pairings[index].inFlight?.version == input.version {
                // The worker went back to the version already under review.
                pairings[index].pending = nil
                pairings[index].latestVersion = input.version
                result.outcomes[id] = .unchanged(version: input.version)
                continue
            }
            guard pairings[index].roundsUsed < pairings[index].roundLimit else {
                result.outcomes[id] = .roundLimitReached(limit: pairings[index].roundLimit)
                continue
            }
            pairings[index].latestCheckpointNumber += 1
            pairings[index].latestVersion = input.version
            let checkpoint = AgentReviewCheckpoint(
                number: pairings[index].latestCheckpointNumber,
                version: input.version,
                baseVersion: input.baseVersion,
                isImmutable: input.isImmutable,
                summary: input.summary,
                testSummary: input.testSummary,
                createdAt: now
            )
            if pairings[index].inFlight != nil {
                let replaced = pairings[index].pending?.number
                pairings[index].pending = checkpoint
                result.outcomes[id] = .coalesced(number: checkpoint.number, replaced: replaced)
            } else {
                pairings[index].inFlight = checkpoint
                pairings[index].roundsUsed += 1
                result.outcomes[id] = .dispatched(number: checkpoint.number)
                result.effects.append(.sendRequest(pairingID: id, checkpoint: checkpoint))
            }
        }
        return result
    }

    /// Records the message that carried a request, so its reply is recognized.
    mutating func requestSent(pairingID: String, number: Int, messageId: String) {
        guard let index = pairings.firstIndex(where: { $0.id == pairingID }),
              pairings[index].inFlight?.number == number else { return }
        pairings[index].inFlight?.requestMessageId = messageId
        pairings[index].lastFailure = nil
    }

    /// A request could not be sent or was refused. The slot is freed without
    /// counting the round, and nothing is retried on its own.
    mutating func requestFailed(pairingID: String, number: Int, reason: String) {
        guard let index = pairings.firstIndex(where: { $0.id == pairingID }),
              pairings[index].inFlight?.number == number else { return }
        pairings[index].inFlight = nil
        pairings[index].roundsUsed = max(0, pairings[index].roundsUsed - 1)
        pairings[index].lastFailure = reason
    }

    // MARK: - Feedback

    /// Feeds one new or changed agent message through the rules.
    ///
    /// Only a reply to a request this engine sent has any effect. The effects
    /// it returns are notices and the next coalesced request; neither is ever
    /// a reply to a request, so they cannot re-enter here as feedback.
    mutating func observe(_ message: ObservedMessage) -> [Effect] {
        if message.failed {
            if let index = pairings.firstIndex(where: {
                $0.isActive && $0.inFlight?.requestMessageId == message.id
            }), let number = pairings[index].inFlight?.number {
                requestFailed(pairingID: pairings[index].id, number: number, reason: "delivery failed")
            }
            return []
        }
        guard let replyTo = message.inReplyTo else { return [] }
        guard let index = pairings.firstIndex(where: {
            $0.isActive && ($0.inFlight?.requestMessageId == replyTo || $0.completedRequests[replyTo] != nil)
        }) else { return [] }
        var pairing = pairings[index]
        // A reply reaches the worker. Anything else that quotes the id is not feedback.
        guard message.recipientSurfaceId == pairing.worker.surfaceId,
              message.senderSurfaceId == nil || message.senderSurfaceId == pairing.reviewer.surfaceId,
              !pairing.handledFeedbackIds.contains(message.id) else { return [] }
        pairing.handledFeedbackIds.append(message.id)
        pairing.handledFeedbackIds = Array(pairing.handledFeedbackIds.suffix(Self.remembered))

        var effects: [Effect] = []
        let reviewed: AgentReviewCheckpoint?
        if let inFlight = pairing.inFlight, inFlight.requestMessageId == replyTo {
            reviewed = inFlight
            pairing.lastReviewed = inFlight
            pairing.completedRequests[replyTo] = inFlight.number
            if pairing.completedRequests.count > Self.remembered,
               let oldest = pairing.completedRequests.min(by: { $0.value < $1.value })?.key {
                pairing.completedRequests[oldest] = nil
            }
            pairing.inFlight = nil
        } else {
            // A follow-up to a review that already completed.
            reviewed = pairing.lastReviewed?.requestMessageId == replyTo ? pairing.lastReviewed : nil
        }

        if let reviewed, pairing.latestCheckpointNumber > reviewed.number {
            effects.append(.sendStaleNotice(
                pairingID: pairing.id,
                feedbackMessageId: message.id,
                reviewed: reviewed,
                currentNumber: pairing.latestCheckpointNumber,
                currentVersion: pairing.latestVersion
            ))
        }
        if pairing.pause == nil, pairing.inFlight == nil, let next = pairing.pending {
            pairing.pending = nil
            pairing.inFlight = next
            pairing.roundsUsed += 1
            effects.append(.sendRequest(pairingID: pairing.id, checkpoint: next))
        }
        pairings[index] = pairing
        return effects
    }
}
