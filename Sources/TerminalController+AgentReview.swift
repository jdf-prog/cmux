import CmuxControlSocket
import Foundation

extension TerminalController {
    /// Handles `agent.review.*`: pairing two open agent sessions for
    /// non-blocking review. Local only; a request that arrived through a
    /// remote relay is refused before anything is resolved.
    nonisolated func agentReviewResponse(_ request: ControlRequest) async -> String {
        let params = request.params.mapValues(\.foundationObject)
        let result: V2CallResult
        if params[WorkspaceRemoteRelayCommandRewriter.remoteWorkspaceIDKey] != nil {
            result = .err(
                code: "forbidden",
                message: "agent.review is not available through a remote relay",
                data: nil
            )
        } else {
            switch request.method {
            case "agent.review.sessions":
                let sessions = await AgentReviewCoordinator.shared.openSessions()
                result = .ok(["sessions": sessions.map(Self.agentReviewPayload(session:))])
            case "agent.review.candidates":
                result = await agentReviewCandidates(params: params)
            case "agent.review.pair":
                result = await agentReviewPair(params: params)
            case "agent.review.unpair":
                result = await agentReviewUnpair(params: params)
            case "agent.review.list":
                result = await agentReviewList(params: params)
            case "agent.review.checkpoint":
                result = await agentReviewCheckpoint(params: params)
            case "agent.review.reset":
                result = await agentReviewReset(params: params)
            default:
                result = .err(
                    code: "method_not_found",
                    message: String(localized: "socket.error.unknownMethod", defaultValue: "Unknown method"),
                    data: nil
                )
            }
        }
        return Self.v2Encoder.response(id: request.id, Self.controlCallResult(fromLegacy: result))
    }

    // MARK: - Methods

    private nonisolated func agentReviewCandidates(params: [String: Any]) async -> V2CallResult {
        guard let worker = await agentReviewSurface(params["worker"] ?? params["surface_id"]) else {
            return Self.agentReviewNotFound("worker")
        }
        do {
            let candidates = try await AgentReviewCoordinator.shared.candidates(forWorkerSurface: worker)
            return .ok([
                "worker_surface_id": worker,
                "candidates": candidates.map { candidate -> [String: Any] in
                    var payload = Self.agentReviewPayload(session: candidate.session)
                    payload["same_project"] = candidate.sameProject
                    payload["pairing_id"] = candidate.existingPairingID ?? NSNull()
                    payload["unavailable_reason"] = candidate.unavailableReason ?? NSNull()
                    return payload
                },
            ] as [String: Any])
        } catch {
            return Self.agentReviewFailure(error)
        }
    }

    private nonisolated func agentReviewPair(params: [String: Any]) async -> V2CallResult {
        guard let worker = await agentReviewSurface(params["worker"] ?? params["surface_id"]) else {
            return Self.agentReviewNotFound("worker")
        }
        guard let reviewer = await agentReviewSurface(params["reviewer"]) else {
            return Self.agentReviewNotFound("reviewer")
        }
        do {
            let pairing = try await AgentReviewCoordinator.shared.pair(
                workerSurface: worker,
                reviewerSurface: reviewer,
                allowCrossProject: params["allow_cross_project"] as? Bool ?? false,
                roundLimit: params["round_limit"] as? Int ?? AgentReviewEngine.defaultRoundLimit,
                notifyWorker: !(params["quiet"] as? Bool ?? false)
            )
            let reviewerSession = await AgentReviewCoordinator.shared.openSessions()
                .first { $0.surfaceId == reviewer }
            var payload = Self.agentReviewPayload(pairing: pairing)
            payload["reviewer_wakes_when_idle"] = reviewerSession?.canWakeWhenIdle ?? false
            return .ok(payload)
        } catch {
            return Self.agentReviewFailure(error)
        }
    }

    private nonisolated func agentReviewUnpair(params: [String: Any]) async -> V2CallResult {
        var ids: [String] = []
        if let id = Self.agentMessageTrimmed(params["pairing_id"]) {
            ids = [id]
        } else if let surface = await agentReviewSurface(params["surface_id"]) {
            ids = await AgentReviewCoordinator.shared.pairings
                .filter { $0.isActive && ($0.worker.surfaceId == surface || $0.reviewer.surfaceId == surface) }
                .map(\.id)
        }
        var ended: [[String: Any]] = []
        for id in ids {
            if let pairing = await AgentReviewCoordinator.shared.unpair(pairingID: id) {
                ended.append(Self.agentReviewPayload(pairing: pairing))
            }
        }
        guard !ended.isEmpty else { return Self.agentReviewNotFound("pairing") }
        return .ok(["unpaired": ended])
    }

    private nonisolated func agentReviewList(params: [String: Any]) async -> V2CallResult {
        let surface = await agentReviewSurface(params["surface_id"])
        let includeEnded = params["all"] as? Bool ?? false
        let pairings = await AgentReviewCoordinator.shared.pairings.filter { pairing in
            (includeEnded || pairing.isActive)
                && (surface == nil || pairing.worker.surfaceId == surface || pairing.reviewer.surfaceId == surface)
        }
        return .ok(["pairings": pairings.map(Self.agentReviewPayload(pairing:))])
    }

    private nonisolated func agentReviewCheckpoint(params: [String: Any]) async -> V2CallResult {
        guard let worker = await agentReviewSurface(params["worker"] ?? params["surface_id"]) else {
            return Self.agentReviewNotFound("worker")
        }
        guard let summary = Self.agentMessageTrimmed(params["summary"]) else {
            return .err(code: "invalid_params", message: "A checkpoint needs a summary.", data: nil)
        }
        do {
            let report = try await AgentReviewCoordinator.shared.checkpoint(
                workerSurface: worker,
                summary: summary,
                testSummary: Self.agentMessageTrimmed(params["tests"]),
                includeUntracked: params["include_untracked"] as? Bool ?? false
            )
            let pairings = await AgentReviewCoordinator.shared.pairings
            return .ok([
                "version": report.version,
                "immutable": report.isImmutable,
                "changed_files": report.scope.changedFiles,
                "untracked_left_out": report.scope.untrackedLeftOut,
                "sensitive_files": report.scope.sensitiveFiles,
                "results": report.outcomes.sorted { $0.key < $1.key }.map { id, outcome -> [String: Any] in
                    var payload: [String: Any] = ["pairing_id": id]
                    if let pairing = pairings.first(where: { $0.id == id }) {
                        payload["reviewer_title"] = pairing.reviewer.title
                    }
                    switch outcome {
                    case .dispatched(let number):
                        payload["outcome"] = report.ended[id] == nil ? "dispatched" : "pairing_ended"
                        payload["checkpoint"] = number
                    case .coalesced(let number, let replaced):
                        payload["outcome"] = "coalesced"
                        payload["checkpoint"] = number
                        payload["replaced_checkpoint"] = replaced ?? NSNull()
                    case .unchanged:
                        payload["outcome"] = "unchanged"
                    case .roundLimitReached(let limit):
                        payload["outcome"] = "round_limit_reached"
                        payload["round_limit"] = limit
                    case .paused(let pause):
                        payload["outcome"] = "paused"
                        payload["paused_reason"] = pause.kind.rawValue
                        payload["paused_session"] = pause.title
                    }
                    if let pause = report.paused[id] {
                        payload["outcome"] = "paused"
                        payload["paused_reason"] = pause.kind.rawValue
                        payload["paused_session"] = pause.title
                    }
                    if let reason = report.ended[id] { payload["ended_reason"] = reason }
                    return payload
                },
            ] as [String: Any])
        } catch {
            return Self.agentReviewFailure(error)
        }
    }

    private nonisolated func agentReviewReset(params: [String: Any]) async -> V2CallResult {
        guard let id = Self.agentMessageTrimmed(params["pairing_id"]),
              let pairing = await AgentReviewCoordinator.shared.resetRounds(pairingID: id) else {
            return Self.agentReviewNotFound("pairing")
        }
        return .ok(Self.agentReviewPayload(pairing: pairing))
    }

    // MARK: - Helpers

    /// Resolves a surface or workspace id, ref or title to a surface id.
    private nonisolated func agentReviewSurface(_ raw: Any?) async -> String? {
        guard let target = Self.agentMessageTrimmed(raw) else { return nil }
        return await MainActor.run {
            if let exact = self.agentMessageResolveRecipient(target)?.surfaceId.uuidString {
                return exact
            }
            // The listings print the first eight characters of a session's
            // surface id; accept that prefix when exactly one session has it.
            let prefix = target.lowercased()
            guard prefix.count >= 6 else { return nil }
            let matches = AgentReviewCoordinator.shared.openSessions()
                .map(\.surfaceId)
                .filter { $0.lowercased().hasPrefix(prefix) }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    private nonisolated static func agentReviewNotFound(_ what: String) -> V2CallResult {
        .err(code: "not_found", message: "No matching \(what).", data: nil)
    }

    private nonisolated static func agentReviewFailure(_ error: any Error) -> V2CallResult {
        guard let failure = error as? AgentReviewCoordinator.Failure else {
            return .err(code: "internal_error", message: String(describing: error), data: nil)
        }
        switch failure {
        case .workerNotFound:
            return .err(code: "not_found", message: "No open agent session on the worker surface.", data: nil)
        case .reviewerNotFound:
            return .err(code: "not_found", message: "No open agent session on the reviewer surface.", data: nil)
        case .notPaired:
            return .err(code: "not_paired", message: "This session has no reviewer. Pair one first.", data: nil)
        case .remoteSessionUnsupported:
            return .err(code: "unsupported", message: "Remote sessions cannot be paired yet.", data: nil)
        case .reviewerCannotReceive:
            return .err(code: "blocked", message: "Agent messages are turned off for the reviewer.", data: nil)
        case .sessionGone(let title):
            return .err(code: "not_found", message: "\"\(title)\" hosts no agent session right now.", data: nil)
        case .pairing(.sameSession):
            return .err(code: "invalid_params", message: "A session cannot review itself.", data: nil)
        case .pairing(.alreadyPaired(let id)):
            return .err(code: "already_paired", message: "These sessions are already paired.", data: ["pairing_id": id])
        case .pairing(.reversePairingExists(let id)):
            return .err(
                code: "reverse_pairing",
                message: "The reviewer is already reviewed by this session; mutual review is not allowed.",
                data: ["pairing_id": id]
            )
        case .pairing(.crossProjectNeedsConfirmation):
            return .err(
                code: "cross_project",
                message: "The sessions are in different projects. Confirm with --allow-cross-project.",
                data: nil
            )
        }
    }

    nonisolated static func agentReviewPayload(session: AgentReviewSession) -> [String: Any] {
        [
            "surface_id": session.surfaceId,
            "workspace_id": session.workspaceId,
            "title": session.title,
            "harness": session.harnessKey,
            "harness_name": session.harnessName,
            "state": session.state,
            "host": session.isRemote ? "remote" : "local",
            "directory": session.directory ?? NSNull(),
            "branch": session.branch ?? NSNull(),
            "can_receive_messages": session.canReceiveMessages,
            "wakes_when_idle": session.canWakeWhenIdle,
        ]
    }

    nonisolated static func agentReviewPayload(pairing: AgentReviewPairing) -> [String: Any] {
        func checkpoint(_ value: AgentReviewCheckpoint?) -> Any {
            guard let value else { return NSNull() }
            return [
                "number": value.number,
                "version": value.version,
                "immutable": value.isImmutable,
                "request_message_id": value.requestMessageId ?? NSNull(),
            ] as [String: Any]
        }
        return [
            "id": pairing.id,
            "short_id": pairing.shortId,
            "active": pairing.isActive,
            "ended_reason": pairing.endedReason ?? NSNull(),
            "paused_reason": pairing.pause?.kind.rawValue ?? NSNull(),
            "paused_session": pairing.pause?.title ?? NSNull(),
            "worker_surface_id": pairing.worker.surfaceId,
            "worker_title": pairing.worker.title,
            "reviewer_surface_id": pairing.reviewer.surfaceId,
            "reviewer_title": pairing.reviewer.title,
            "reviewer_harness": pairing.reviewer.harnessKey,
            "rounds_used": pairing.roundsUsed,
            "round_limit": pairing.roundLimit,
            "latest_checkpoint": pairing.latestCheckpointNumber,
            "in_flight": checkpoint(pairing.inFlight),
            "pending": checkpoint(pairing.pending),
            "last_reviewed": checkpoint(pairing.lastReviewed),
            "last_failure": pairing.lastFailure ?? NSNull(),
        ]
    }
}
