import Foundation

/// Writes the agent-facing text of review requests and notices.
///
/// The text is read by an agent, so it is plain English and not localized,
/// like the message header cmux already puts around agent messages.
struct AgentReviewMessageComposer {
    static let noticeSenderName = "cmux review"
    private static let summaryLimit = 4_000

    func shortVersion(_ version: String) -> String {
        version.count > 12 ? String(version.prefix(10)) : version
    }

    /// The request a reviewer receives for one checkpoint.
    func request(pairing: AgentReviewPairing, checkpoint: AgentReviewCheckpoint) -> String {
        let version = shortVersion(checkpoint.version)
        var lines = [
            "[cmux review request] checkpoint #\(checkpoint.number) from \"\(clean(pairing.worker.title))\"",
            "Pairing \(pairing.shortId), mode: read-only review. The worker is NOT waiting for you and has already moved on.",
        ]
        if checkpoint.isImmutable {
            lines.append("Version: \(checkpoint.version) (immutable git snapshot of the tracked files, uncommitted changes included)")
        } else {
            lines.append("Version: \(checkpoint.version) (label only: no git snapshot exists, so the files may have changed since)")
        }
        if let base = checkpoint.baseVersion { lines.append("HEAD at snapshot: \(base)") }
        if let previous = pairing.lastReviewed, previous.version != checkpoint.version {
            lines.append("Last version you reviewed: #\(previous.number) @ \(previous.version)")
        }
        if let directory = pairing.worker.directory { lines.append("Project: \(directory)") }
        lines.append("")
        lines.append("Worker's summary:")
        lines.append(truncated(checkpoint.summary))
        if let tests = checkpoint.testSummary, !tests.isEmpty {
            lines.append("")
            lines.append("Tests: \(truncated(tests))")
        }
        if checkpoint.isImmutable, let directory = pairing.worker.directory {
            let from = (pairing.lastReviewed?.isImmutable == true ? pairing.lastReviewed?.version : nil)
                ?? checkpoint.baseVersion
            lines.append("")
            lines.append("Read the change without touching the worker's files:")
            if let from, from != checkpoint.version {
                lines.append("  git -C \(quoted(directory)) diff \(from) \(checkpoint.version)")
            }
            lines.append("  git -C \(quoted(directory)) show --stat \(checkpoint.version)")
            lines.append("  git -C \(quoted(directory)) worktree add --detach \"$(mktemp -d)/review-\(version)\" \(checkpoint.version)")
        }
        lines.append("")
        lines.append(
            "Read-only is a rule you are asked to follow, not a sandbox cmux enforces: "
                + "do not edit, commit, stash, reset or run destructive commands in the worker's directory."
        )
        lines.append("")
        lines.append("Reply once, with the reply command shown above, starting with: Review of #\(checkpoint.number) @ \(version)")
        lines.append("List each finding as: severity (blocker|major|minor|nit), file:line, evidence, suggested fix, how to re-verify.")
        lines.append("With nothing to report, reply: Review of #\(checkpoint.number) @ \(version): no findings")
        lines.append("Do not ask the worker a question it must answer before continuing, and do not reply more than once.")
        return lines.joined(separator: "\n")
    }

    /// The worker's summary, with what the version leaves out said to the reviewer.
    func summary(_ summary: String, scope: AgentReviewSnapshotter.Scope) -> String {
        guard scope.untrackedLeftOut > 0 else { return summary }
        return summary + "\n[cmux] \(scope.untrackedLeftOut) untracked file(s) in the worker's directory "
            + "are not part of this version."
    }

    /// Told to the worker when feedback covers a version it has left behind.
    func staleNotice(
        feedbackMessageId: String,
        reviewed: AgentReviewCheckpoint,
        currentNumber: Int,
        currentVersion: String?,
        nextRequested: Bool
    ) -> String {
        var text = "[cmux review] OUT OF DATE: the review feedback in message \(feedbackMessageId) covers checkpoint "
            + "#\(reviewed.number) @ \(shortVersion(reviewed.version)). Your latest checkpoint is #\(currentNumber)"
        if let currentVersion { text += " @ \(shortVersion(currentVersion))" }
        text += ". Check each finding against the current code before acting on it."
        if nextRequested {
            text += " Checkpoint #\(currentNumber) has now been sent for review; keep working, you do not need to wait."
        }
        text += " This notice needs no reply."
        return text
    }

    /// Told to the worker when a pairing starts.
    func workerWelcome(pairing: AgentReviewPairing) -> String {
        """
        [cmux review] This session is now reviewed by "\(clean(pairing.reviewer.title))" (pairing \(pairing.shortId), read-only, non-blocking).
        When you finish a milestone, record a checkpoint and keep going. Do not wait for the review:
          cmux agent review checkpoint --summary "<what changed and why>" --tests "<what you ran and the result>"
        cmux snapshots the tracked files, uncommitted changes included, and sends that exact version to the reviewer. \
        Untracked files are left out unless you add --include-untracked; check that they hold nothing private first. \
        Feedback arrives later as an agent message naming the version it covers. \
        At most \(pairing.roundLimit) review rounds run before a person has to allow more. This notice needs no reply.
        """
    }

    private func truncated(_ text: String) -> String {
        let cleaned = clean(text, keepsNewlines: true)
        guard cleaned.count > Self.summaryLimit else { return cleaned }
        return String(cleaned.prefix(Self.summaryLimit)) + " […truncated]"
    }

    /// Agent messages reject control characters other than newline and tab.
    func clean(_ text: String, keepsNewlines: Bool = false) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return keepsNewlines }
            return !CharacterSet.controlCharacters.contains(scalar)
        })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
