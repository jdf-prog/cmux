import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite struct AgentReviewEngineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let worker = AgentReviewEndpoint(
        surfaceId: "WORKER", workspaceId: "WS-A", harnessKey: "claude_code", title: "Fix login", directory: "/p"
    )
    private let reviewer = AgentReviewEndpoint(
        surfaceId: "REVIEWER", workspaceId: "WS-B", harnessKey: "claude_code", title: "Review", directory: "/p"
    )

    private func paired(roundLimit: Int = 5) throws -> AgentReviewEngine {
        var engine = AgentReviewEngine()
        _ = try engine.pair(
            id: "PAIR-1", worker: worker, reviewer: reviewer,
            sameProject: true, allowCrossProject: false, roundLimit: roundLimit, now: now
        )
        return engine
    }

    private func input(_ version: String) -> AgentReviewEngine.CheckpointInput {
        .init(version: version, baseVersion: "base", isImmutable: true, summary: "s", testSummary: nil)
    }

    /// Dispatches a checkpoint and records the request message id.
    private func send(_ engine: inout AgentReviewEngine, version: String, messageId: String) {
        let result = engine.checkpoint(workerSurfaceId: "WORKER", input: input(version), now: now)
        guard case .sendRequest(let pairingID, let checkpoint)? = result.effects.first else { return }
        engine.requestSent(pairingID: pairingID, number: checkpoint.number, messageId: messageId)
    }

    private func reply(_ id: String, to request: String, from sender: String? = "REVIEWER")
        -> AgentReviewEngine.ObservedMessage {
        .init(id: id, inReplyTo: request, senderSurfaceId: sender, recipientSurfaceId: "WORKER")
    }

    // MARK: - Pairing

    @Test func pairingRejectsSelfDuplicateReverseAndUnconfirmedCrossProject() throws {
        var engine = try paired()
        #expect(throws: AgentReviewEngine.PairFailure.sameSession) {
            try engine.pair(id: "X", worker: worker, reviewer: worker, sameProject: true, allowCrossProject: false, now: now)
        }
        #expect(throws: AgentReviewEngine.PairFailure.alreadyPaired(pairingID: "PAIR-1")) {
            try engine.pair(id: "X", worker: worker, reviewer: reviewer, sameProject: true, allowCrossProject: false, now: now)
        }
        // Mutual review would let the two sessions trigger each other.
        #expect(throws: AgentReviewEngine.PairFailure.reversePairingExists(pairingID: "PAIR-1")) {
            try engine.pair(id: "X", worker: reviewer, reviewer: worker, sameProject: true, allowCrossProject: false, now: now)
        }
        var other = reviewer
        other.surfaceId = "OTHER"
        #expect(throws: AgentReviewEngine.PairFailure.crossProjectNeedsConfirmation) {
            try engine.pair(id: "X", worker: worker, reviewer: other, sameProject: false, allowCrossProject: false, now: now)
        }
        _ = try engine.pair(id: "PAIR-2", worker: worker, reviewer: other, sameProject: false, allowCrossProject: true, now: now)
        #expect(engine.activePairings(workerSurfaceId: "WORKER").count == 2)
    }

    // MARK: - The loop

    @Test func workerKeepsGoingAndFeedbackOnAnOldVersionIsMarkedStale() throws {
        var engine = try paired()

        // v1 goes out at once.
        var result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v1"), now: now)
        #expect(result.outcomes["PAIR-1"] == .dispatched(number: 1))
        #expect(result.effects.count == 1)
        engine.requestSent(pairingID: "PAIR-1", number: 1, messageId: "REQ-1")

        // The worker moves on to v2 while v1 is still under review: nothing is sent.
        result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v2"), now: now)
        #expect(result.outcomes["PAIR-1"] == .coalesced(number: 2, replaced: nil))
        #expect(result.effects.isEmpty)

        // v3 replaces v2 in the single waiting slot.
        result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v3"), now: now)
        #expect(result.outcomes["PAIR-1"] == .coalesced(number: 3, replaced: 2))
        #expect(result.effects.isEmpty)

        // Feedback on v1 arrives: the worker is told it is out of date, and
        // only the newest version is sent on.
        let effects = engine.observe(reply("FB-1", to: "REQ-1"))
        #expect(effects.count == 2)
        guard case .sendStaleNotice(_, let feedbackId, let reviewed, let currentNumber, let currentVersion) = effects[0],
              case .sendRequest(_, let next) = effects[1] else {
            Issue.record("unexpected effects \(effects)")
            return
        }
        #expect(feedbackId == "FB-1")
        #expect(reviewed.number == 1)
        #expect(reviewed.version == "v1")
        #expect(currentNumber == 3)
        #expect(currentVersion == "v3")
        #expect(next.number == 3)
        #expect(next.version == "v3")
        let pairing = try #require(engine.pairings.first)
        #expect(pairing.inFlight?.number == 3)
        #expect(pairing.pending == nil)
        #expect(pairing.lastReviewed?.version == "v1")
        #expect(pairing.roundsUsed == 2)
    }

    @Test func currentFeedbackIsNotMarkedStaleAndSendsNothingMore() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        #expect(engine.observe(reply("FB-1", to: "REQ-1")).isEmpty)
        #expect(engine.pairings.first?.inFlight == nil)
        #expect(engine.pairings.first?.lastReviewed?.version == "v1")
    }

    @Test func unchangedVersionIsNeverSentTwice() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        // Same version while it is under review.
        var result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v1"), now: now)
        #expect(result.outcomes["PAIR-1"] == .unchanged(version: "v1"))
        #expect(result.effects.isEmpty)
        // Same version after it was reviewed.
        _ = engine.observe(reply("FB-1", to: "REQ-1"))
        result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v1"), now: now)
        #expect(result.outcomes["PAIR-1"] == .unchanged(version: "v1"))
        #expect(result.effects.isEmpty)
        #expect(engine.pairings.first?.roundsUsed == 1)
    }

    @Test func returningToTheVersionUnderReviewDropsTheWaitingOne() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        _ = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v2"), now: now)
        let result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v1"), now: now)
        #expect(result.outcomes["PAIR-1"] == .unchanged(version: "v1"))
        #expect(engine.pairings.first?.pending == nil)
    }

    // MARK: - No loops

    @Test func onlyRepliesToARequestCountAsFeedback() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        _ = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v2"), now: now)
        let before = engine

        // An unrelated message, a reply to something else, a reply from a
        // third session, and a reply addressed elsewhere change nothing.
        #expect(engine.observe(.init(id: "M1", inReplyTo: nil, senderSurfaceId: "REVIEWER", recipientSurfaceId: "WORKER")).isEmpty)
        #expect(engine.observe(reply("M2", to: "SOMETHING-ELSE")).isEmpty)
        #expect(engine.observe(reply("M3", to: "REQ-1", from: "THIRD")).isEmpty)
        #expect(engine.observe(.init(id: "M4", inReplyTo: "REQ-1", senderSurfaceId: "REVIEWER", recipientSurfaceId: "ELSEWHERE")).isEmpty)
        #expect(engine == before)
    }

    @Test func aReplayedFeedbackEventDoesNothingTheSecondTime() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        _ = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v2"), now: now)
        #expect(engine.observe(reply("FB-1", to: "REQ-1")).count == 2)
        let after = engine
        #expect(engine.observe(reply("FB-1", to: "REQ-1")).isEmpty)
        #expect(engine == after)
    }

    @Test func aSecondReplyToAFinishedReviewNeverStartsAnotherRound() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        _ = engine.observe(reply("FB-1", to: "REQ-1"))
        send(&engine, version: "v2", messageId: "REQ-2")
        // The reviewer adds to its v1 review while v2 is in flight.
        let effects = engine.observe(reply("FB-1b", to: "REQ-1"))
        #expect(effects.count == 1)
        guard case .sendStaleNotice(_, _, let reviewed, let currentNumber, _) = effects[0] else {
            Issue.record("expected only a stale notice, got \(effects)")
            return
        }
        #expect(reviewed.number == 1)
        #expect(currentNumber == 2)
        #expect(engine.pairings.first?.inFlight?.number == 2)
        #expect(engine.pairings.first?.roundsUsed == 2)
    }

    @Test func roundLimitStopsRequestsUntilAPersonResets() throws {
        var engine = try paired(roundLimit: 2)
        send(&engine, version: "v1", messageId: "REQ-1")
        _ = engine.observe(reply("FB-1", to: "REQ-1"))
        send(&engine, version: "v2", messageId: "REQ-2")
        _ = engine.observe(reply("FB-2", to: "REQ-2"))

        var result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v3"), now: now)
        #expect(result.outcomes["PAIR-1"] == .roundLimitReached(limit: 2))
        #expect(result.effects.isEmpty)

        #expect(engine.resetRounds(id: "PAIR-1") != nil)
        result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v3"), now: now)
        #expect(result.outcomes["PAIR-1"] == .dispatched(number: 3))
    }

    // MARK: - Unpairing and failure

    @Test func unpairingStopsRequestsAndIgnoresLateFeedback() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        _ = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v2"), now: now)
        #expect(engine.unpair(id: "PAIR-1", reason: "unpaired")?.isActive == false)

        #expect(engine.observe(reply("FB-1", to: "REQ-1")).isEmpty)
        let result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v3"), now: now)
        #expect(result.outcomes.isEmpty)
        #expect(result.effects.isEmpty)
        #expect(engine.pairings.first?.pending == nil)
    }

    @Test func closingASurfaceEndsEveryPairingThatAddressesIt() throws {
        var engine = try paired()
        #expect(engine.endPairings(involvingSurface: "REVIEWER", reason: "gone").count == 1)
        #expect(engine.activePairings(involvingSurface: "WORKER").isEmpty)
    }

    @Test func aFailedRequestFreesTheSlotWithoutSpendingARound() throws {
        var engine = try paired()
        send(&engine, version: "v1", messageId: "REQ-1")
        #expect(engine.observe(.init(
            id: "REQ-1", inReplyTo: nil, senderSurfaceId: "WORKER", recipientSurfaceId: "REVIEWER", failed: true
        )).isEmpty)
        let pairing = try #require(engine.pairings.first)
        #expect(pairing.inFlight == nil)
        #expect(pairing.roundsUsed == 0)
        #expect(pairing.lastFailure == "delivery failed")
        // Nothing retries on its own; the next checkpoint can send again.
        let result = engine.checkpoint(workerSurfaceId: "WORKER", input: input("v1"), now: now)
        #expect(result.outcomes["PAIR-1"] == .dispatched(number: 2))
    }
}
