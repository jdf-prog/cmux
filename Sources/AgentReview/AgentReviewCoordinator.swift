import CmuxAgentJournal
import Foundation

/// Runs review pairings on top of the agent message store.
///
/// It adds no transport: requests, feedback and notices are ordinary agent
/// messages, delivered by the hooks that already deliver them, in a thread
/// per pairing. This type only decides when to send one (through
/// ``AgentReviewEngine``), captures the version being reviewed, and refuses
/// to send to a surface that no longer hosts the agent that was paired.
///
/// Nothing here polls and nothing runs a model. The engine advances only when
/// a worker records a checkpoint or a message is appended to the store.
@MainActor
final class AgentReviewCoordinator {
    static let shared: AgentReviewCoordinator = {
        let coordinator = AgentReviewCoordinator(
            store: AgentReviewPairingStore(fileURL: AgentReviewPairingStore.defaultFileURL()),
            sessions: { AgentReviewSessionDirectory().openSessions() },
            send: { try AgentMessageCenter.store.append($0).id },
            publish: { AgentReviewSidebarPublisher.apply($0) }
        )
        // Pairings loaded from disk show on their rows without waiting for a change.
        Task { @MainActor in coordinator.refreshSidebar() }
        return coordinator
    }()

    enum Failure: Error, Equatable {
        case workerNotFound
        case reviewerNotFound
        case notPaired
        case remoteSessionUnsupported
        case reviewerCannotReceive
        /// A surface of the pairing hosts no agent session right now.
        case sessionGone(title: String)
        case pairing(AgentReviewEngine.PairFailure)
    }

    struct CheckpointReport: Equatable {
        var version: String
        var isImmutable: Bool
        var scope = AgentReviewSnapshotter.Scope()
        var outcomes: [String: AgentReviewEngine.CheckpointOutcome]
        /// Pairings ended while handling this checkpoint, with the reason.
        var ended: [String: String]
        /// Pairings paused while handling this checkpoint. Nothing was sent for them.
        var paused: [String: AgentReviewPause] = [:]
    }

    private(set) var engine: AgentReviewEngine
    private let store: AgentReviewPairingStore
    private let sessions: @MainActor () -> [AgentReviewSession]
    private let send: @MainActor (AgentMessageDraft) throws -> String
    /// Receives the per-workspace summaries whenever a pairing changes.
    private let publish: @MainActor ([String: AgentReviewSidebarSummary]) -> Void
    private let snapshotter: AgentReviewSnapshotter
    private let composer = AgentReviewMessageComposer()
    private let now: () -> Date
    private let makeID: () -> String
    /// Pairings a person made or rebound since this process started. Only for
    /// these may a missing conversation id be filled in from the live session;
    /// for a pairing loaded from disk that would accept whatever runs there now.
    private var confirmedThisRun: Set<String> = []

    init(
        store: AgentReviewPairingStore,
        sessions: @escaping @MainActor () -> [AgentReviewSession],
        send: @escaping @MainActor (AgentMessageDraft) throws -> String,
        publish: @escaping @MainActor ([String: AgentReviewSidebarSummary]) -> Void = { _ in },
        snapshotter: AgentReviewSnapshotter = AgentReviewSnapshotter(),
        now: @escaping () -> Date = { Date() },
        makeID: @escaping () -> String = { UUID().uuidString }
    ) {
        self.store = store
        self.sessions = sessions
        self.send = send
        self.publish = publish
        self.snapshotter = snapshotter
        self.now = now
        self.makeID = makeID
        self.engine = AgentReviewEngine(pairings: store.load())
    }

    var pairings: [AgentReviewPairing] { engine.pairings }

    func openSessions() -> [AgentReviewSession] { sessions() }

    /// Republishes the row summaries from the pairings as they stand.
    func refreshSidebar() {
        publish(AgentReviewSidebarSummary.summaries(pairings: engine.pairings))
    }

    private func persist() {
        store.save(engine.pairings)
        refreshSidebar()
    }

    // MARK: - Discovery

    /// Every other open agent session, with whether it can review `worker`.
    func candidates(forWorkerSurface workerSurfaceId: String) async throws -> [AgentReviewCandidate] {
        let open = sessions()
        guard let worker = open.first(where: { $0.surfaceId == workerSurfaceId }) else {
            throw Failure.workerNotFound
        }
        let workerRoot = await projectRoot(of: worker)
        var candidates: [AgentReviewCandidate] = []
        for session in open where session.surfaceId != workerSurfaceId {
            let existing = engine.activePairings(workerSurfaceId: workerSurfaceId)
                .first { $0.reviewer.surfaceId == session.surfaceId }
            let reverse = engine.activePairings(workerSurfaceId: session.surfaceId)
                .contains { $0.reviewer.surfaceId == workerSurfaceId }
            var reason: String?
            if session.isRemote {
                reason = "remote sessions cannot be paired yet"
            } else if !session.canReceiveMessages {
                reason = "agent messages are turned off for it"
            } else if reverse {
                reason = "it is already reviewed by this session"
            }
            let root = await projectRoot(of: session)
            candidates.append(AgentReviewCandidate(
                session: session,
                sameProject: workerRoot != nil && workerRoot == root,
                existingPairingID: existing?.id,
                unavailableReason: reason
            ))
        }
        return candidates.sorted {
            ($0.sameProject ? 0 : 1, $0.session.title, $0.session.surfaceId)
                < ($1.sameProject ? 0 : 1, $1.session.title, $1.session.surfaceId)
        }
    }

    private func projectRoot(of session: AgentReviewSession) async -> String? {
        guard let directory = session.directory else { return nil }
        return await snapshotter.repositoryRoot(directory: directory) ?? directory
    }

    // MARK: - Pairing

    /// Pairs two open sessions. Tells the worker how to record checkpoints
    /// unless `notifyWorker` is false (for a person who will trigger them).
    @discardableResult
    func pair(
        workerSurface workerSurfaceId: String,
        reviewerSurface reviewerSurfaceId: String,
        allowCrossProject: Bool = false,
        roundLimit: Int = AgentReviewEngine.defaultRoundLimit,
        notifyWorker: Bool = true
    ) async throws -> AgentReviewPairing {
        let open = sessions()
        guard let worker = open.first(where: { $0.surfaceId == workerSurfaceId }) else {
            throw Failure.workerNotFound
        }
        guard let reviewer = open.first(where: { $0.surfaceId == reviewerSurfaceId }) else {
            throw Failure.reviewerNotFound
        }
        guard !worker.isRemote, !reviewer.isRemote else { throw Failure.remoteSessionUnsupported }
        guard reviewer.canReceiveMessages else { throw Failure.reviewerCannotReceive }
        let workerRoot = await projectRoot(of: worker)
        let reviewerRoot = await projectRoot(of: reviewer)
        let pairing: AgentReviewPairing
        do {
            pairing = try engine.pair(
                id: makeID(),
                worker: worker.endpoint,
                reviewer: reviewer.endpoint,
                sameProject: workerRoot != nil && workerRoot == reviewerRoot,
                allowCrossProject: allowCrossProject,
                roundLimit: roundLimit,
                now: now()
            )
        } catch let failure as AgentReviewEngine.PairFailure {
            throw Failure.pairing(failure)
        }
        confirmedThisRun.insert(pairing.id)
        persist()
        if notifyWorker, worker.canReceiveMessages {
            _ = try? send(AgentMessageDraft(
                senderName: AgentReviewMessageComposer.noticeSenderName,
                recipientSurfaceId: worker.surfaceId,
                recipientWorkspaceId: worker.workspaceId,
                body: composer.workerWelcome(pairing: pairing),
                threadId: threadID(pairing)
            ))
        }
        return pairing
    }

    @discardableResult
    func unpair(pairingID: String, reason: String = "unpaired") -> AgentReviewPairing? {
        let match = engine.pairings.first {
            $0.isActive && ($0.id == pairingID || $0.shortId == pairingID.lowercased())
        }
        guard let match, let ended = engine.unpair(id: match.id, reason: reason) else { return nil }
        persist()
        return ended
    }

    @discardableResult
    func resetRounds(pairingID: String) -> AgentReviewPairing? {
        let match = engine.pairings.first {
            $0.isActive && ($0.id == pairingID || $0.shortId == pairingID.lowercased())
        }
        guard let match, let pairing = engine.resetRounds(id: match.id) else { return nil }
        persist()
        return pairing
    }

    /// A person confirms that the two surfaces of a paused pairing run the
    /// sessions that should be paired. Nothing is sent: the worker records a
    /// new checkpoint when it wants a review.
    @discardableResult
    func rebind(pairingID: String) throws -> AgentReviewPairing {
        guard let match = engine.pairings.first(where: {
            $0.isActive && ($0.id == pairingID || $0.shortId == pairingID.lowercased())
        }) else { throw Failure.notPaired }
        let open = sessions()
        guard let worker = open.first(where: { $0.surfaceId == match.worker.surfaceId }) else {
            throw Failure.sessionGone(title: match.worker.title)
        }
        guard let reviewer = open.first(where: { $0.surfaceId == match.reviewer.surfaceId }) else {
            throw Failure.sessionGone(title: match.reviewer.title)
        }
        guard !worker.isRemote, !reviewer.isRemote else { throw Failure.remoteSessionUnsupported }
        guard let pairing = engine.rebind(id: match.id, worker: worker.endpoint, reviewer: reviewer.endpoint) else {
            throw Failure.notPaired
        }
        confirmedThisRun.insert(pairing.id)
        persist()
        return pairing
    }

    /// Whether the two surfaces still run what was paired, as far as cmux can tell.
    ///
    /// - A different agent or a different conversation id: changed.
    /// - No agent reported on the surface, or no conversation id to compare
    ///   for a pairing nobody confirmed in this run: not enough evidence.
    /// Either way the caller pauses. Nothing here ends a pairing.
    func identityProblem(of pairing: AgentReviewPairing, open: [AgentReviewSession]) -> AgentReviewPause? {
        let confirmed = confirmedThisRun.contains(pairing.id)
        for endpoint in [pairing.worker, pairing.reviewer] {
            guard let live = open.first(where: { $0.surfaceId == endpoint.surfaceId }) else {
                return AgentReviewPause(kind: .unverified, title: endpoint.title)
            }
            if live.harnessKey != endpoint.harnessKey {
                return AgentReviewPause(kind: .changed, title: endpoint.title)
            }
            if let recorded = endpoint.sessionId, let current = live.sessionId {
                if recorded != current { return AgentReviewPause(kind: .changed, title: endpoint.title) }
            } else if !confirmed {
                // One side of the comparison is missing and nobody has vouched
                // for this pairing since the app started.
                return AgentReviewPause(kind: .unverified, title: endpoint.title)
            }
        }
        return nil
    }

    // MARK: - Checkpoints

    /// What a checkpoint of this worker would send, for a person to confirm first.
    func reviewScope(workerSurface workerSurfaceId: String, includeUntracked: Bool) async throws
        -> AgentReviewSnapshotter.Scope {
        guard let worker = sessions().first(where: { $0.surfaceId == workerSurfaceId }) else {
            throw Failure.workerNotFound
        }
        guard let directory = worker.directory else { return AgentReviewSnapshotter.Scope() }
        return await snapshotter.scope(directory: directory, includeUntracked: includeUntracked)
    }

    /// Snapshots the worker's directory and asks its reviewers to look at
    /// that exact version. Returns as soon as the request is queued.
    func checkpoint(
        workerSurface workerSurfaceId: String,
        summary: String,
        testSummary: String?,
        includeUntracked: Bool = false
    ) async throws -> CheckpointReport {
        guard !engine.activePairings(workerSurfaceId: workerSurfaceId).isEmpty else {
            throw Failure.notPaired
        }
        guard let worker = sessions().first(where: { $0.surfaceId == workerSurfaceId }) else {
            throw Failure.workerNotFound
        }
        let snapshot: AgentReviewSnapshotter.Snapshot
        if let directory = worker.directory {
            snapshot = await snapshotter.snapshot(directory: directory, includeUntracked: includeUntracked)
        } else {
            snapshot = await snapshotter.snapshot(directory: NSTemporaryDirectory())
        }
        let before = Set(engine.pairings.filter(\.isActive).map(\.id))
        let result = engine.checkpoint(
            workerSurfaceId: workerSurfaceId,
            input: .init(
                version: snapshot.version,
                baseVersion: snapshot.baseVersion,
                isImmutable: snapshot.isImmutable,
                summary: composer.summary(summary, scope: snapshot.scope),
                testSummary: testSummary
            ),
            now: now()
        )
        perform(result.effects)
        persist()
        var ended: [String: String] = [:]
        var paused: [String: AgentReviewPause] = [:]
        for pairing in engine.pairings where before.contains(pairing.id) {
            if !pairing.isActive {
                ended[pairing.id] = pairing.endedReason ?? "ended"
            } else if let pause = pairing.pause {
                paused[pairing.id] = pause
            }
        }
        return CheckpointReport(
            version: snapshot.version,
            isImmutable: snapshot.isImmutable,
            scope: snapshot.scope,
            outcomes: result.outcomes,
            ended: ended,
            paused: paused
        )
    }

    // MARK: - Message observation

    /// Called for every message the store appends or fails. Hops to the main
    /// actor so the store's caller is never blocked on review bookkeeping.
    nonisolated static func noteMessageChange(_ change: AgentMessageStoreChange) {
        guard change.state == .queued || change.state == .failed else { return }
        let message = change.message
        let observed = AgentReviewEngine.ObservedMessage(
            id: message.id,
            inReplyTo: message.inReplyTo,
            senderSurfaceId: message.senderSurfaceId,
            recipientSurfaceId: message.recipientSurfaceId,
            failed: change.state == .failed
        )
        Task { @MainActor in shared.observe(observed) }
    }

    func observe(_ message: AgentReviewEngine.ObservedMessage) {
        let before = engine
        let effects = engine.observe(message)
        perform(effects)
        if engine != before { persist() }
    }

    // MARK: - Effects

    private func perform(_ effects: [AgentReviewEngine.Effect]) {
        for effect in effects {
            switch effect {
            case .sendRequest(let pairingID, let checkpoint):
                sendRequest(pairingID: pairingID, checkpoint: checkpoint)
            case .sendStaleNotice(let pairingID, let feedbackId, let reviewed, let number, let version):
                guard let pairing = engine.pairings.first(where: { $0.id == pairingID }) else { continue }
                _ = try? send(AgentMessageDraft(
                    senderName: AgentReviewMessageComposer.noticeSenderName,
                    recipientSurfaceId: pairing.worker.surfaceId,
                    recipientWorkspaceId: pairing.worker.workspaceId,
                    body: composer.staleNotice(
                        feedbackMessageId: feedbackId,
                        reviewed: reviewed,
                        currentNumber: number,
                        currentVersion: version,
                        nextRequested: pairing.inFlight?.number == number
                    ),
                    threadId: threadID(pairing)
                ))
            }
        }
    }

    private func sendRequest(pairingID: String, checkpoint: AgentReviewCheckpoint) {
        guard let pairing = engine.pairings.first(where: { $0.id == pairingID }) else { return }
        // The surface is the address, so check it still runs the conversation
        // that was paired. When that cannot be shown, pause rather than send to
        // whatever is there now, and rather than end a pairing that may be fine.
        let open = sessions()
        if let problem = identityProblem(of: pairing, open: open) {
            engine.pause(id: pairingID, problem)
            return
        }
        if confirmedThisRun.contains(pairingID) {
            engine.learnSessionIds(
                id: pairingID,
                worker: open.first { $0.surfaceId == pairing.worker.surfaceId }?.sessionId,
                reviewer: open.first { $0.surfaceId == pairing.reviewer.surfaceId }?.sessionId
            )
        }
        do {
            let messageId = try send(AgentMessageDraft(
                // The worker is the sender so the reviewer's reply returns to it.
                senderName: String(composer.clean(pairing.worker.title).prefix(AgentMessageDraft.maximumSenderNameLength)),
                senderSurfaceId: pairing.worker.surfaceId,
                senderWorkspaceId: pairing.worker.workspaceId,
                recipientSurfaceId: pairing.reviewer.surfaceId,
                recipientWorkspaceId: pairing.reviewer.workspaceId,
                body: composer.request(pairing: pairing, checkpoint: checkpoint),
                threadId: threadID(pairing)
            ))
            engine.requestSent(pairingID: pairingID, number: checkpoint.number, messageId: messageId)
        } catch {
            engine.requestFailed(pairingID: pairingID, number: checkpoint.number, reason: "\(error)")
        }
    }

    private func threadID(_ pairing: AgentReviewPairing) -> String { "review-\(pairing.shortId)" }
}
