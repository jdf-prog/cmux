import CmuxSidebar
import Foundation

/// What a workspace row says about the review pairings its session is in.
///
/// Built from the pairings alone, so it changes only when a pairing changes:
/// nothing here reads a terminal, scans windows while drawing, or runs a model.
struct AgentReviewSidebarSummary: Equatable, Sendable {
    /// The sidebar status entry the summary is published under.
    static let statusKey = "review.pairing"

    var text: String
    var icon: String
    /// One line per pairing, for the tooltip.
    var detail: String

    /// One summary per workspace id that takes part in an active pairing.
    /// The most pressing pairing is spelled out and the rest are counted.
    static func summaries(pairings: [AgentReviewPairing]) -> [String: AgentReviewSidebarSummary] {
        var lines: [String: [(rank: Int, text: String, icon: String)]] = [:]
        for pairing in pairings where pairing.isActive {
            let worker = workerLine(pairing)
            lines[pairing.worker.workspaceId, default: []].append(worker)
            // A session reviewing its own workspace gets one line, not two.
            guard pairing.reviewer.workspaceId != pairing.worker.workspaceId else { continue }
            lines[pairing.reviewer.workspaceId, default: []].append(reviewerLine(pairing))
        }
        return lines.mapValues { rows in
            let sorted = rows.sorted { ($0.rank, $0.text) < ($1.rank, $1.text) }
            let first = sorted[0]
            let more = sorted.count > 1 ? "  +\(sorted.count - 1)" : ""
            return AgentReviewSidebarSummary(
                text: first.text + more,
                icon: first.icon,
                detail: sorted.map(\.text).joined(separator: "\n")
            )
        }
    }

    private static func workerLine(_ pairing: AgentReviewPairing) -> (rank: Int, text: String, icon: String) {
        let reviewer = pairing.reviewer.title
        if pairing.pause != nil { return pausedLine(with: reviewer) }
        if let failure = pairing.lastFailure, pairing.inFlight == nil {
            return (0, String.localizedStringWithFormat(
                String(localized: "agentReview.sidebar.failed", defaultValue: "Review request failed: %@"), failure
            ), "exclamationmark.triangle")
        }
        if let inFlight = pairing.inFlight {
            if let pending = pairing.pending {
                return (2, String.localizedStringWithFormat(
                    String(
                        localized: "agentReview.sidebar.waitingQueued",
                        defaultValue: "Waiting for review #%1$@ from %2$@ · #%3$@ queued"
                    ),
                    "\(inFlight.number)", reviewer, "\(pending.number)"
                ), "hourglass")
            }
            return (2, String.localizedStringWithFormat(
                String(
                    localized: "agentReview.sidebar.waiting",
                    defaultValue: "Waiting for review #%1$@ from %2$@"
                ),
                "\(inFlight.number)", reviewer
            ), "hourglass")
        }
        if pairing.roundsUsed >= pairing.roundLimit {
            return (1, String.localizedStringWithFormat(
                String(localized: "agentReview.sidebar.limit", defaultValue: "Review limit reached with %@"), reviewer
            ), "pause.circle")
        }
        if let reviewed = pairing.lastReviewed {
            return (4, String.localizedStringWithFormat(
                String(localized: "agentReview.sidebar.reviewed", defaultValue: "Review #%1$@ came back from %2$@"),
                "\(reviewed.number)", reviewer
            ), "checkmark.bubble")
        }
        return (5, String.localizedStringWithFormat(
            String(localized: "agentReview.sidebar.reviewer", defaultValue: "Reviewer: %@"), reviewer
        ), "person.2")
    }

    /// Shown on both rows: either side may be the one a person has to look at.
    private static func pausedLine(with other: String) -> (rank: Int, text: String, icon: String) {
        (0, String.localizedStringWithFormat(
            String(localized: "agentReview.sidebar.paused", defaultValue: "Review with %@ paused: confirm sessions"),
            other
        ), "pause.circle")
    }

    private static func reviewerLine(_ pairing: AgentReviewPairing) -> (rank: Int, text: String, icon: String) {
        let worker = pairing.worker.title
        if pairing.pause != nil { return pausedLine(with: worker) }
        if let inFlight = pairing.inFlight {
            return (3, String.localizedStringWithFormat(
                String(localized: "agentReview.sidebar.reviewing", defaultValue: "Asked to review #%1$@ of %2$@"),
                "\(inFlight.number)", worker
            ), "eye")
        }
        return (6, String.localizedStringWithFormat(
            String(localized: "agentReview.sidebar.reviews", defaultValue: "Reviews %@"), worker
        ), "person.2")
    }
}

extension AgentReviewSession {
    /// The first characters of the surface id, as the CLI accepts them.
    var shortId: String { String(surfaceId.prefix(6)).lowercased() }

    /// The title, with the short id added only when another listed session
    /// has the same title, so two sessions are never told apart by position.
    func distinctTitle(among sessions: [AgentReviewSession]) -> String {
        let clash = sessions.contains { $0.surfaceId != surfaceId && $0.title == title }
        return clash ? "\(title) #\(shortId)" : title
    }
}

/// Writes the summaries onto the workspaces as ordinary sidebar status
/// entries, which both sidebar engines already draw and observe.
@MainActor
enum AgentReviewSidebarPublisher {
    static func apply(_ summaries: [String: AgentReviewSidebarSummary]) {
        guard let app = AppDelegate.shared else { return }
        let key = AgentReviewSidebarSummary.statusKey
        let workspaces = app.listMainWindowSummaries()
            .compactMap { app.tabManagerFor(windowId: $0.windowId) }
            .flatMap(\.tabs)
        for workspace in workspaces {
            if let summary = summaries[workspace.id.uuidString] {
                guard workspace.statusEntries[key]?.value != summary.text else { continue }
                workspace.statusEntries[key] = SidebarStatusEntry(
                    key: key, value: summary.text, icon: summary.icon, helpText: summary.detail
                )
            } else if workspace.statusEntries[key] != nil {
                workspace.statusEntries.removeValue(forKey: key)
            }
        }
    }
}
