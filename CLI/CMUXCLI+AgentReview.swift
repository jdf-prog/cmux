import Foundation

/// `cmux agent review`: pair two open agent sessions so one reviews the other
/// without blocking it. Requests and feedback travel as agent messages.
extension CMUXCLI {
    static var agentReviewHelp: String {
        String(localized: "cli.help.agentReview", defaultValue: """
        Usage: cmux agent review candidates [--worker <target>] [--json]
               cmux agent review pair <reviewer> [--worker <target>] [--allow-cross-project] [--rounds <n>] [--quiet] [--json]
               cmux agent review checkpoint --summary <text> [--tests <text>] [--include-untracked] [--worker <target>] [--json]
               cmux agent review list [--all] [--json]
               cmux agent review unpair [<pairing-id>] [--worker <target>] [--json]
               cmux agent review reset <pairing-id> [--json]
               cmux agent review sessions [--json]

        Pair two agent sessions that are already open, so one reviews the other's
        work without blocking it. The worker records a checkpoint and keeps going.
        cmux snapshots the working tree (uncommitted changes included) and sends that
        exact version to the reviewer as an agent message. The reviewer's reply
        returns to the worker, marked out of date if the worker has moved on.

        <target> and <reviewer> are a workspace or surface id or ref, or a workspace
        title. --worker defaults to the session this command runs in. Only one
        review is in flight per pairing; newer checkpoints replace the waiting one,
        an unchanged version is not sent again, and after --rounds requests
        (default 5) a person has to run `reset`. Only Claude Code wakes for a
        request while idle; other agents read it at their next prompt or stop.

        Examples:
          cmux agent review candidates
          cmux agent review pair "Review PR"
          cmux agent review checkpoint --summary "Login retry added" --tests "42 passed"
        """)
    }

    /// Handles `cmux agent review ...`. Returns false for other `agent` verbs.
    func runAgentReviewCommandIfMatched(
        commandArgs: [String],
        client: SocketClient,
        jsonOutput: Bool
    ) throws -> Bool {
        guard commandArgs.first?.lowercased() == "review" else { return false }
        let args = Array(commandArgs.dropFirst())
        guard let verb = args.first?.lowercased(), !Self.agentMessageRequestsHelp(args) else {
            print(Self.agentReviewHelp)
            return true
        }
        let (workerOption, rest) = parseOption(Array(args.dropFirst()), name: "--worker")
        let worker = workerOption ?? ProcessInfo.processInfo.environment["CMUX_SURFACE_ID"]
        var params: [String: Any] = [:]
        if let worker, !worker.isEmpty { params["worker"] = worker }

        switch verb {
        case "sessions":
            let payload = try client.sendV2(method: "agent.review.sessions", params: [:])
            try printAgentReview(payload, jsonOutput: jsonOutput) {
                ($0["sessions"] as? [[String: Any]] ?? []).map(Self.agentReviewSessionLine)
            }
        case "candidates":
            let payload = try client.sendV2(method: "agent.review.candidates", params: params)
            try printAgentReview(payload, jsonOutput: jsonOutput) {
                ($0["candidates"] as? [[String: Any]] ?? []).map(Self.agentReviewSessionLine)
            }
        case "pair":
            let (rounds, rem) = parseOption(rest, name: "--rounds")
            let words = rem.filter { !$0.hasPrefix("--") }
            guard let reviewer = words.first else { throw CLIError(message: Self.agentReviewHelp) }
            params["reviewer"] = reviewer
            params["allow_cross_project"] = rem.contains("--allow-cross-project")
            params["quiet"] = rem.contains("--quiet")
            if let rounds, let value = Int(rounds) { params["round_limit"] = value }
            let payload = try client.sendV2(method: "agent.review.pair", params: params)
            try printAgentReview(payload, jsonOutput: jsonOutput) { payload in
                var lines = [Self.agentReviewPairingLine(payload)]
                if payload["reviewer_wakes_when_idle"] as? Bool == false {
                    lines.append(String(
                        localized: "cli.agentReview.noWake",
                        defaultValue: "This reviewer cannot be woken while idle. It reads requests at its next prompt or stop."
                    ))
                }
                return lines
            }
        case "checkpoint":
            let (summary, rem) = parseOption(rest, name: "--summary")
            let (tests, _) = parseOption(rem, name: "--tests")
            guard let summary, !summary.isEmpty else { throw CLIError(message: Self.agentReviewHelp) }
            params["summary"] = summary
            if let tests { params["tests"] = tests }
            if rest.contains("--include-untracked") { params["include_untracked"] = true }
            let payload = try client.sendV2(method: "agent.review.checkpoint", params: params)
            try printAgentReview(payload, jsonOutput: jsonOutput, lines: Self.agentReviewCheckpointLines)
        case "list":
            let payload = try client.sendV2(method: "agent.review.list", params: ["all": rest.contains("--all")])
            try printAgentReview(payload, jsonOutput: jsonOutput) {
                ($0["pairings"] as? [[String: Any]] ?? []).map(Self.agentReviewPairingLine)
            }
        case "unpair":
            var unpairParams: [String: Any] = [:]
            if let id = rest.first(where: { !$0.hasPrefix("--") }) {
                unpairParams["pairing_id"] = id
            } else if let worker {
                unpairParams["surface_id"] = worker
            }
            let payload = try client.sendV2(method: "agent.review.unpair", params: unpairParams)
            try printAgentReview(payload, jsonOutput: jsonOutput) {
                ($0["unpaired"] as? [[String: Any]] ?? []).map(Self.agentReviewPairingLine)
            }
        case "reset":
            guard let id = rest.first(where: { !$0.hasPrefix("--") }) else {
                throw CLIError(message: Self.agentReviewHelp)
            }
            let payload = try client.sendV2(method: "agent.review.reset", params: ["pairing_id": id])
            try printAgentReview(payload, jsonOutput: jsonOutput) { [Self.agentReviewPairingLine($0)] }
        default:
            throw CLIError(message: Self.agentReviewHelp)
        }
        return true
    }

    private func printAgentReview(
        _ payload: [String: Any],
        jsonOutput: Bool,
        lines: ([String: Any]) -> [String]
    ) throws {
        if jsonOutput {
            print(jsonString(payload))
            return
        }
        let rendered = lines(payload)
        if rendered.isEmpty {
            print(String(localized: "cli.agentReview.none", defaultValue: "Nothing to show."))
        } else {
            rendered.forEach { print($0) }
        }
    }

    /// One line per session: title, tool, state, branch, directory, and what
    /// stands in the way of pairing. Ids stay out of the way but copyable.
    static func agentReviewSessionLine(_ session: [String: Any]) -> String {
        var parts = [
            session["title"] as? String ?? "?",
            session["harness_name"] as? String ?? "?",
            session["state"] as? String ?? "?",
        ]
        if let branch = session["branch"] as? String { parts.append(branch) }
        if let directory = session["directory"] as? String { parts.append(directory) }
        if session["same_project"] as? Bool == false { parts.append("other project") }
        if session["wakes_when_idle"] as? Bool == false { parts.append("no idle wake") }
        if session["pairing_id"] is String { parts.append("already paired") }
        if let reason = session["unavailable_reason"] as? String { parts.append("unavailable: \(reason)") }
        let surface = String((session["surface_id"] as? String ?? "").prefix(8))
        return parts.joined(separator: " · ") + "  [\(surface)]"
    }

    static func agentReviewPairingLine(_ pairing: [String: Any]) -> String {
        func label(_ key: String) -> String? {
            guard let checkpoint = pairing[key] as? [String: Any],
                  let number = checkpoint["number"] as? Int else { return nil }
            return "#\(number) @ \(String((checkpoint["version"] as? String ?? "").prefix(10)))"
        }
        var parts = [
            pairing["short_id"] as? String ?? "?",
            "\(pairing["worker_title"] as? String ?? "?") → \(pairing["reviewer_title"] as? String ?? "?")",
            "rounds \(pairing["rounds_used"] as? Int ?? 0)/\(pairing["round_limit"] as? Int ?? 0)",
        ]
        if let inFlight = label("in_flight") { parts.append("reviewing \(inFlight)") }
        if let pending = label("pending") { parts.append("waiting \(pending)") }
        if let reviewed = label("last_reviewed") { parts.append("reviewed \(reviewed)") }
        if let failure = pairing["last_failure"] as? String { parts.append("failed: \(failure)") }
        if let session = pairing["paused_session"] as? String { parts.append("paused: confirm \"\(session)\" in cmux") }
        if pairing["active"] as? Bool == false {
            parts.append("ended: \(pairing["ended_reason"] as? String ?? "")")
        }
        return parts.joined(separator: " · ")
    }

    static func agentReviewCheckpointLines(_ payload: [String: Any]) -> [String] {
        let version = String((payload["version"] as? String ?? "").prefix(10))
        var lines: [String] = []
        if payload["immutable"] as? Bool == false {
            lines.append(String(
                localized: "cli.agentReview.notImmutable",
                defaultValue: "No git snapshot could be taken here, so the reviewer sees the files as they are when it reads them."
            ))
        }
        if let leftOut = payload["untracked_left_out"] as? Int, leftOut > 0 {
            lines.append("\(leftOut) untracked file(s) were left out. Add --include-untracked to send them too.")
        }
        let sensitive = payload["sensitive_files"] as? [String] ?? []
        if !sensitive.isEmpty {
            lines.append("These included files look sensitive, check them: \(sensitive.joined(separator: ", "))")
        }
        for result in payload["results"] as? [[String: Any]] ?? [] {
            let reviewer = result["reviewer_title"] as? String ?? "?"
            let number = result["checkpoint"] as? Int ?? 0
            switch result["outcome"] as? String {
            case "dispatched":
                lines.append("Checkpoint #\(number) @ \(version) sent to \(reviewer). Keep working; feedback arrives as an agent message.")
            case "coalesced":
                lines.append("Checkpoint #\(number) @ \(version) is waiting: \(reviewer) is still on an earlier version. Keep working.")
            case "unchanged":
                lines.append("Nothing changed since the version \(reviewer) already has (\(version)). No request sent.")
            case "round_limit_reached":
                lines.append("Review round limit (\(result["round_limit"] as? Int ?? 0)) reached with \(reviewer). A person must run: cmux agent review reset \(result["pairing_id"] as? String ?? "")")
            case "paused":
                let session = result["paused_session"] as? String ?? "?"
                let why = result["paused_reason"] as? String == "changed"
                    ? "\"\(session)\" now runs a different agent conversation than the one that was paired"
                    : "cmux cannot tell whether \"\(session)\" still runs the conversation that was paired"
                lines.append("Pairing with \(reviewer) is paused: \(why). No request sent. A person resumes it from the session's row menu in cmux.")
            case "pairing_ended":
                lines.append("Pairing with \(reviewer) ended: \(result["ended_reason"] as? String ?? ""). No request sent.")
            default:
                break
            }
        }
        return lines
    }
}
