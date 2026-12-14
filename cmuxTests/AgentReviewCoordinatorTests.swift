import CmuxAgentJournal
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Runs the review loop end to end against a real temporary git repository
/// and a real in-memory agent message store. Only the hooks that hand a
/// message to an agent are absent; a test plays the reviewer.
@MainActor
@Suite struct AgentReviewCoordinatorTests {
    @MainActor
    private final class Fixture {
        let root: URL
        let messages = AgentMessageStore(fileURL: nil)
        var sessions: [AgentReviewSession]
        private(set) var coordinator: AgentReviewCoordinator!

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-review-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            sessions = [
                Self.session("WORKER", title: "Fix login", directory: root.path),
                Self.session("REVIEWER", title: "Review", directory: root.path),
            ]
            start()
        }

        private let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-review-pairings-\(UUID().uuidString).json")

        /// Builds the coordinator from what is on disk, as a launch does.
        func start() {
            coordinator = AgentReviewCoordinator(
                store: AgentReviewPairingStore(fileURL: storeURL),
                sessions: { [unowned self] in self.sessions },
                send: { [unowned self] draft in
                    let message = try self.messages.append(draft)
                    self.coordinator.observe(Self.observed(message))
                    return message.id
                },
                makeID: { "PAIRING-0001" }
            )
        }

        static func session(_ id: String, title: String, directory: String, harness: String = "claude_code")
            -> AgentReviewSession {
            AgentReviewSession(
                surfaceId: id, workspaceId: "WS-\(id)", title: title, harnessKey: harness,
                harnessName: "Claude Code", state: "idle", directory: directory, branch: "main",
                isRemote: false, canReceiveMessages: true
            )
        }

        static func observed(_ message: AgentMessage) -> AgentReviewEngine.ObservedMessage {
            .init(
                id: message.id, inReplyTo: message.inReplyTo,
                senderSurfaceId: message.senderSurfaceId, recipientSurfaceId: message.recipientSurfaceId
            )
        }

        @discardableResult
        func git(_ arguments: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func write(_ name: String, _ text: String) throws {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        func initRepository() throws {
            try git("init", "-q")
            try write("app.txt", "base\n")
            try git("add", "-A")
            try git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "base")
        }

        func inbox(_ surface: String) -> [AgentMessage] {
            messages.messages(limit: 100).reversed().filter { $0.recipientSurfaceId == surface }
        }

        /// The reviewer answers a request the way `cmux agent message --reply-to` does.
        func reviewerReplies(to request: AgentMessage, _ text: String) throws {
            let reply = try messages.append(AgentMessageDraft(
                senderName: "Review",
                senderSurfaceId: "REVIEWER",
                recipientSurfaceId: try #require(request.senderSurfaceId),
                body: text,
                inReplyTo: request.id
            ))
            coordinator.observe(Self.observed(reply))
        }
    }

    @Test func twoSessionsCompleteANonBlockingReviewLoop() async throws {
        let fixture = try Fixture()
        try fixture.initRepository()
        let coordinator = fixture.coordinator!

        // Discovery needs no ids from the user: the reviewer is found by listing.
        let candidates = try await coordinator.candidates(forWorkerSurface: "WORKER")
        #expect(candidates.map(\.session.surfaceId) == ["REVIEWER"])
        #expect(candidates.first?.sameProject == true)
        #expect(candidates.first?.unavailableReason == nil)

        let pairing = try await coordinator.pair(workerSurface: "WORKER", reviewerSurface: "REVIEWER")
        #expect(fixture.inbox("WORKER").count == 1)
        #expect(fixture.inbox("WORKER").first?.body.contains("cmux agent review checkpoint") == true)
        #expect(fixture.inbox("REVIEWER").isEmpty)

        // v1: uncommitted work is snapshotted without touching the worker's tree.
        try fixture.write("app.txt", "base\nv1\n")
        try fixture.write("new.txt", "untracked v1\n")
        let head = try fixture.git("rev-parse", "HEAD")
        let statusBefore = try fixture.git("status", "--porcelain")
        let first = try await coordinator.checkpoint(
            workerSurface: "WORKER", summary: "v1 done", testSummary: "3 passed", includeUntracked: true
        )
        #expect(first.outcomes[pairing.id] == .dispatched(number: 1))
        #expect(first.isImmutable)
        #expect(first.version != head)
        #expect(try fixture.git("status", "--porcelain") == statusBefore)
        #expect(try fixture.git("rev-parse", "HEAD") == head)
        #expect(try fixture.git("show", "\(first.version):new.txt") == "untracked v1")
        #expect(try fixture.git("show", "\(first.version):app.txt") == "base\nv1")

        let requestV1 = try #require(fixture.inbox("REVIEWER").first)
        #expect(requestV1.senderSurfaceId == "WORKER")
        #expect(requestV1.body.contains("checkpoint #1"))
        #expect(requestV1.body.contains(first.version))
        #expect(requestV1.body.contains("v1 done"))
        #expect(requestV1.body.contains("3 passed"))

        // The worker does not wait: v2 is recorded while v1 is under review,
        // and the reviewer is not sent a second request yet.
        try fixture.write("app.txt", "base\nv1\nv2\n")
        let second = try await coordinator.checkpoint(workerSurface: "WORKER", summary: "v2 done", testSummary: nil, includeUntracked: true)
        #expect(second.outcomes[pairing.id] == .coalesced(number: 2, replaced: nil))
        #expect(second.version != first.version)
        #expect(fixture.inbox("REVIEWER").count == 1)

        // Recording the same content again costs nothing.
        let repeated = try await coordinator.checkpoint(workerSurface: "WORKER", summary: "again", testSummary: nil, includeUntracked: true)
        #expect(repeated.outcomes[pairing.id] == .unchanged(version: second.version))
        #expect(fixture.inbox("REVIEWER").count == 1)

        // The reviewer's v1 feedback returns to the worker, marked out of
        // date, and v2 goes out as the one new request.
        try fixture.reviewerReplies(to: requestV1, "Review of #1: major app.txt:2 ...")
        let workerInbox = fixture.inbox("WORKER")
        #expect(workerInbox.count == 3)
        #expect(workerInbox[1].inReplyTo == requestV1.id)
        #expect(workerInbox[2].body.contains("OUT OF DATE"))
        #expect(workerInbox[2].body.contains("#1"))
        #expect(workerInbox[2].body.contains("#2"))
        #expect(workerInbox[2].senderSurfaceId == nil)
        let reviewerInbox = fixture.inbox("REVIEWER")
        #expect(reviewerInbox.count == 2)
        #expect(reviewerInbox[1].body.contains("checkpoint #2"))
        #expect(reviewerInbox[1].body.contains(second.version))
        #expect(reviewerInbox[1].body.contains("diff \(first.version) \(second.version)"))
        #expect(Set(fixture.messages.messages(limit: 100).map(\.threadId)).count == 1)

        // Feedback on the current version is delivered as is, and nothing
        // the loop sent itself ever started another round.
        try fixture.reviewerReplies(to: reviewerInbox[1], "Review of #2: no findings")
        #expect(fixture.inbox("WORKER").count == 4)
        #expect(fixture.inbox("REVIEWER").count == 2)
        let final = try #require(coordinator.pairings.first)
        #expect(final.roundsUsed == 2)
        #expect(final.inFlight == nil)
        #expect(final.lastReviewed?.version == second.version)

        // After unpairing nothing more is sent.
        #expect(coordinator.unpair(pairingID: pairing.shortId) != nil)
        try fixture.write("app.txt", "v3\n")
        await #expect(throws: AgentReviewCoordinator.Failure.notPaired) {
            try await coordinator.checkpoint(workerSurface: "WORKER", summary: "v3", testSummary: nil)
        }
        #expect(fixture.inbox("REVIEWER").count == 2)
    }

    @Test func untrackedFilesStayOutOfAVersionUnlessAskedFor() async throws {
        let fixture = try Fixture()
        try fixture.initRepository()
        let pairing = try await fixture.coordinator.pair(
            workerSurface: "WORKER", reviewerSurface: "REVIEWER", notifyWorker: false
        )
        try fixture.write("app.txt", "base\nchanged\n")
        try fixture.write("notes.txt", "scratch\n")
        try fixture.write(".env.local", "KEY=value\n")

        let preview = try await fixture.coordinator.reviewScope(workerSurface: "WORKER", includeUntracked: false)
        #expect(preview.changedFiles == 1)
        #expect(preview.untrackedLeftOut == 2)
        #expect(preview.sensitiveFiles.isEmpty)
        let widened = try await fixture.coordinator.reviewScope(workerSurface: "WORKER", includeUntracked: true)
        #expect(widened.changedFiles == 3)
        #expect(widened.sensitiveFiles == [".env.local"])

        let report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "v1", testSummary: nil)
        #expect(report.outcomes[pairing.id] == .dispatched(number: 1))
        #expect(report.scope == preview)
        #expect(try fixture.git("show", "\(report.version):app.txt") == "base\nchanged")
        // The untracked files are not in the version, and the reviewer is told so.
        #expect(try fixture.git("ls-tree", "-r", "--name-only", report.version) == "app.txt")
        #expect(fixture.inbox("REVIEWER").first?.body.contains("2 untracked file(s)") == true)
    }

    @Test func aReusedReviewerSurfacePausesThePairingInsteadOfReceivingTheRequest() async throws {
        let fixture = try Fixture()
        try fixture.initRepository()
        let pairing = try await fixture.coordinator.pair(
            workerSurface: "WORKER", reviewerSurface: "REVIEWER", notifyWorker: false
        )
        // The reviewer surface now runs a different agent.
        fixture.sessions[1] = Fixture.session("REVIEWER", title: "Review", directory: fixture.root.path, harness: "codex")
        try fixture.write("app.txt", "changed\n")
        let report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "s", testSummary: nil)
        #expect(report.paused[pairing.id]?.kind == .changed)
        #expect(report.ended.isEmpty)
        #expect(fixture.inbox("REVIEWER").isEmpty)
        // Paused, not ended, and the round was not spent.
        #expect(fixture.coordinator.pairings.first?.isActive == true)
        #expect(fixture.coordinator.pairings.first?.roundsUsed == 0)
        #expect(fixture.coordinator.pairings.first?.inFlight == nil)
    }

    @Test func afterARestartAPairingSendsOnlyWhenBothConversationsAreTheOnesThatWerePaired() async throws {
        let fixture = try Fixture()
        try fixture.initRepository()
        fixture.sessions[0].sessionId = "worker-conversation"
        fixture.sessions[1].sessionId = "reviewer-conversation"
        let pairing = try await fixture.coordinator.pair(
            workerSurface: "WORKER", reviewerSurface: "REVIEWER", notifyWorker: false
        )

        // Same conversations after the restart: the request goes out.
        fixture.start()
        try fixture.write("app.txt", "one\n")
        var report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "one", testSummary: nil)
        #expect(report.paused.isEmpty)
        #expect(fixture.inbox("REVIEWER").count == 1)

        // The reviewer surface now runs another conversation of the same agent.
        try fixture.reviewerReplies(to: try #require(fixture.inbox("REVIEWER").first), "ok")
        fixture.start()
        fixture.sessions[1].sessionId = "someone-else"
        try fixture.write("app.txt", "two\n")
        report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "two", testSummary: nil)
        #expect(report.paused[pairing.id] == AgentReviewPause(kind: .changed, title: "Review"))
        #expect(fixture.inbox("REVIEWER").count == 1)

        // While paused a checkpoint sends nothing and says why.
        try fixture.write("app.txt", "three\n")
        report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "three", testSummary: nil)
        #expect(report.outcomes[pairing.id] == .paused(AgentReviewPause(kind: .changed, title: "Review")))
        #expect(fixture.inbox("REVIEWER").count == 1)

        // A person rebinds. Nothing is replayed; the next checkpoint is sent.
        let rebound = try fixture.coordinator.rebind(pairingID: pairing.id)
        #expect(rebound.pause == nil)
        #expect(rebound.reviewer.sessionId == "someone-else")
        #expect(fixture.inbox("REVIEWER").count == 1)
        try fixture.write("app.txt", "four\n")
        report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "four", testSummary: nil)
        #expect(report.paused.isEmpty)
        #expect(fixture.inbox("REVIEWER").count == 2)
    }

    @Test func afterARestartAPairingWithNothingToCompareIsPausedNotEnded() async throws {
        let fixture = try Fixture()
        try fixture.initRepository()
        // No conversation ids were known when the sessions were paired.
        let pairing = try await fixture.coordinator.pair(
            workerSurface: "WORKER", reviewerSurface: "REVIEWER", notifyWorker: false
        )
        fixture.start()
        try fixture.write("app.txt", "one\n")
        let report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "one", testSummary: nil)
        #expect(report.paused[pairing.id]?.kind == .unverified)
        #expect(fixture.inbox("REVIEWER").isEmpty)
        #expect(fixture.coordinator.pairings.first?.isActive == true)

        // Rebinding needs both surfaces to host an agent session.
        let reviewer = fixture.sessions.removeLast()
        #expect(throws: AgentReviewCoordinator.Failure.sessionGone(title: "Review")) {
            try fixture.coordinator.rebind(pairingID: pairing.id)
        }
        fixture.sessions.append(reviewer)
        #expect(try fixture.coordinator.rebind(pairingID: pairing.id).pause == nil)
    }

    @Test func aDirectoryWithoutGitIsReviewedWithAnHonestLabel() async throws {
        let fixture = try Fixture()
        try fixture.write("notes.txt", "no repo here\n")
        let pairing = try await fixture.coordinator.pair(
            workerSurface: "WORKER", reviewerSurface: "REVIEWER", notifyWorker: false
        )
        let report = try await fixture.coordinator.checkpoint(workerSurface: "WORKER", summary: "v1", testSummary: nil)
        #expect(report.outcomes[pairing.id] == .dispatched(number: 1))
        #expect(!report.isImmutable)
        #expect(fixture.inbox("REVIEWER").first?.body.contains("label only") == true)
    }

    @Test func pairingAcrossProjectsNeedsConfirmationAndRemoteIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.initRepository()
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-review-other-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        fixture.sessions[1].directory = elsewhere.path

        await #expect(throws: AgentReviewCoordinator.Failure.pairing(.crossProjectNeedsConfirmation)) {
            try await fixture.coordinator.pair(workerSurface: "WORKER", reviewerSurface: "REVIEWER")
        }
        _ = try await fixture.coordinator.pair(
            workerSurface: "WORKER", reviewerSurface: "REVIEWER", allowCrossProject: true, notifyWorker: false
        )

        fixture.sessions.append(Fixture.session("REMOTE", title: "darth", directory: "/srv"))
        fixture.sessions[2].isRemote = true
        await #expect(throws: AgentReviewCoordinator.Failure.remoteSessionUnsupported) {
            try await fixture.coordinator.pair(workerSurface: "WORKER", reviewerSurface: "REMOTE")
        }
    }
}
