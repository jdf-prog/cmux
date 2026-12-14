import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite struct AgentReviewSidebarSummaryTests {
    private func endpoint(_ id: String, _ title: String) -> AgentReviewEndpoint {
        AgentReviewEndpoint(
            surfaceId: id, workspaceId: "WS-\(id)", harnessKey: "claude_code", title: title, directory: "/tmp/p"
        )
    }

    private func pairing(_ id: String = "P1", worker: String = "W", reviewer: String = "R") -> AgentReviewPairing {
        AgentReviewPairing(
            id: id, worker: endpoint(worker, "Fix login"), reviewer: endpoint(reviewer, "Review"),
            createdAt: Date(timeIntervalSince1970: 0), roundLimit: 3
        )
    }

    private func checkpoint(_ number: Int) -> AgentReviewCheckpoint {
        AgentReviewCheckpoint(
            number: number, version: "v\(number)", baseVersion: nil, isImmutable: true,
            summary: "", testSummary: nil, createdAt: Date(timeIntervalSince1970: 0), requestMessageId: nil
        )
    }

    @Test func aFreshPairingNamesEachSideOnTheOtherRow() {
        let summaries = AgentReviewSidebarSummary.summaries(pairings: [pairing()])
        #expect(summaries["WS-W"]?.text.contains("Review") == true)
        #expect(summaries["WS-R"]?.text.contains("Fix login") == true)
        #expect(summaries.count == 2)
    }

    @Test func aRequestInFlightShowsItsNumberOnBothRowsAndTheQueuedOne() {
        var waiting = pairing()
        waiting.inFlight = checkpoint(1)
        waiting.pending = checkpoint(3)
        let summaries = AgentReviewSidebarSummary.summaries(pairings: [waiting])
        #expect(summaries["WS-W"]?.text.contains("#1") == true)
        #expect(summaries["WS-W"]?.text.contains("#3") == true)
        #expect(summaries["WS-R"]?.text.contains("#1") == true)
        #expect(summaries["WS-R"]?.text.contains("#3") == false)
    }

    @Test func aReturnedReviewIsNotCalledApprovalAndEndedPairingsAreSilent() {
        var reviewed = pairing()
        reviewed.lastReviewed = checkpoint(2)
        #expect(AgentReviewSidebarSummary.summaries(pairings: [reviewed])["WS-W"]?.text.contains("#2") == true)
        reviewed.isActive = false
        #expect(AgentReviewSidebarSummary.summaries(pairings: [reviewed]).isEmpty)
    }

    @Test func aSpentRoundLimitAndAFailureOutrankAQuietPairing() {
        var spent = pairing("P1", reviewer: "R1")
        spent.roundsUsed = 3
        let quiet = pairing("P2", reviewer: "R2")
        var summary = AgentReviewSidebarSummary.summaries(pairings: [quiet, spent])["WS-W"]
        #expect(summary?.icon == "pause.circle")
        #expect(summary?.text.hasSuffix("+1") == true)
        #expect(summary?.detail.split(separator: "\n").count == 2)

        var failed = pairing("P3", reviewer: "R3")
        failed.lastFailure = "reviewer closed"
        summary = AgentReviewSidebarSummary.summaries(pairings: [quiet, spent, failed])["WS-W"]
        #expect(summary?.icon == "exclamationmark.triangle")
        #expect(summary?.text.contains("reviewer closed") == true)
    }

    @Test func aPausedPairingSaysSoOnBothRowsAheadOfEverythingElse() {
        var paused = pairing()
        paused.inFlight = checkpoint(2)
        paused.pause = AgentReviewPause(kind: .unverified, title: "Review")
        let rows = AgentReviewSidebarSummary.summaries(pairings: [paused])
        #expect(rows["WS-W"]?.text == "Review with Review paused: confirm sessions")
        #expect(rows["WS-R"]?.text == "Review with Fix login paused: confirm sessions")
        #expect(rows["WS-W"]?.icon == "pause.circle")
    }

    @Test func sessionsWithTheSameTitleAreToldApartByShortId() {
        func session(_ id: String, _ title: String) -> AgentReviewSession {
            AgentReviewSession(
                surfaceId: id, workspaceId: "WS", title: title, harnessKey: "claude_code",
                harnessName: "Claude Code", state: "idle", directory: nil, branch: nil,
                isRemote: false, canReceiveMessages: true
            )
        }
        let first = session("AAAAAA11-0000", "Fix login")
        let second = session("BBBBBB22-0000", "Fix login")
        let other = session("CCCCCC33-0000", "Docs")
        let all = [first, second, other]
        #expect(first.distinctTitle(among: all) == "Fix login #aaaaaa")
        #expect(second.distinctTitle(among: all) == "Fix login #bbbbbb")
        #expect(other.distinctTitle(among: all) == "Docs")
    }
}
