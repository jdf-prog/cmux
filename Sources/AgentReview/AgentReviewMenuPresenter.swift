import AppKit
import Foundation

/// Runs the review actions a person starts from the sidebar: the labels a
/// candidate is listed under, the confirmation before pairing, and what is
/// shown when an action cannot be done.
@MainActor
struct AgentReviewMenuPresenter {
    let coordinator: AgentReviewCoordinator

    /// Title, tool, state and branch: enough to tell two sessions with the
    /// same name apart without showing an id.
    func title(for session: AgentReviewSession) -> String {
        var parts = [session.title, session.harnessName, stateLabel(session.state)]
        if let branch = session.branch, !branch.isEmpty { parts.append(branch) }
        return parts.joined(separator: " · ")
    }

    func detail(for session: AgentReviewSession, alreadyPaired: Bool) -> String {
        var lines: [String] = []
        if let directory = session.directory { lines.append(directory) }
        if session.isRemote {
            lines.append(String(
                localized: "agentReview.candidate.remote",
                defaultValue: "Remote sessions cannot be paired yet."
            ))
        } else if !session.canReceiveMessages {
            lines.append(String(
                localized: "agentReview.candidate.messagesOff",
                defaultValue: "Agent messages are turned off for this session."
            ))
        } else if alreadyPaired {
            lines.append(String(
                localized: "agentReview.candidate.alreadyPaired",
                defaultValue: "Already paired with this session."
            ))
        } else if !session.canWakeWhenIdle {
            lines.append(String(
                localized: "agentReview.candidate.noWake",
                defaultValue: "Cannot be woken while idle. It reads review requests at its next prompt or stop."
            ))
        }
        return lines.joined(separator: "\n")
    }

    func invite(reviewer: AgentReviewSession, worker: AgentReviewSession) {
        var text = String.localizedStringWithFormat(
            String(
                localized: "agentReview.invite.message",
                defaultValue: """
                \u{201C}%1$@\u{201D} will review \u{201C}%2$@\u{201D}, read-only. \
                \u{201C}%2$@\u{201D} records checkpoints and keeps working; feedback comes back as agent messages \
                that name the version reviewed. Read-only is a rule the reviewer is asked to follow, not an enforced sandbox.
                """
            ),
            reviewer.title, worker.title
        )
        if !reviewer.canWakeWhenIdle {
            text += "\n\n" + String(
                localized: "agentReview.candidate.noWake",
                defaultValue: "Cannot be woken while idle. It reads review requests at its next prompt or stop."
            )
        }
        guard confirm(
            title: String(localized: "agentReview.invite.title", defaultValue: "Invite this reviewer?"),
            message: text,
            confirm: String(localized: "agentReview.invite.confirm", defaultValue: "Invite")
        ) else { return }
        pair(reviewer: reviewer, worker: worker, allowCrossProject: false)
    }

    func requestReview(worker: AgentReviewSession) {
        let coordinator = coordinator
        Task { @MainActor in
            do {
                _ = try await coordinator.checkpoint(
                    workerSurface: worker.surfaceId,
                    summary: "Review requested by the user from the cmux sidebar. No summary was written by the worker.",
                    testSummary: nil
                )
            } catch {
                show(error)
            }
        }
    }

    private func pair(reviewer: AgentReviewSession, worker: AgentReviewSession, allowCrossProject: Bool) {
        let coordinator = coordinator
        Task { @MainActor in
            do {
                try await coordinator.pair(
                    workerSurface: worker.surfaceId,
                    reviewerSurface: reviewer.surfaceId,
                    allowCrossProject: allowCrossProject
                )
            } catch AgentReviewCoordinator.Failure.pairing(.crossProjectNeedsConfirmation) {
                // Pairing across projects is never implied; ask once, explicitly.
                guard confirm(
                    title: String(
                        localized: "agentReview.crossProject.title",
                        defaultValue: "These sessions are in different projects"
                    ),
                    message: String.localizedStringWithFormat(
                        String(
                            localized: "agentReview.crossProject.message",
                            defaultValue: "The reviewer works in %1$@ and would be sent versions of %2$@. Pair them anyway?"
                        ),
                        reviewer.directory ?? "?", worker.directory ?? "?"
                    ),
                    confirm: String(localized: "agentReview.crossProject.confirm", defaultValue: "Pair Anyway")
                ) else { return }
                pair(reviewer: reviewer, worker: worker, allowCrossProject: true)
            } catch {
                show(error)
            }
        }
    }

    private func stateLabel(_ state: String) -> String {
        switch state {
        case "running": String(localized: "agentReview.state.running", defaultValue: "running")
        case "needsInput": String(localized: "agentReview.state.needsInput", defaultValue: "waiting for input")
        case "backgroundWorkPending": String(localized: "agentReview.state.background", defaultValue: "background work")
        case "idle": String(localized: "agentReview.state.idle", defaultValue: "idle")
        default: String(localized: "agentReview.state.unknown", defaultValue: "unknown")
        }
    }

    private func confirm(title: String, message: String, confirm: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel"))
        return alert.runCmuxModal() == .alertFirstButtonReturn
    }

    private func show(_ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            localized: "agentReview.error.title",
            defaultValue: "The review action could not be completed"
        )
        alert.informativeText = String(describing: error)
        _ = alert.runCmuxModal()
    }
}
