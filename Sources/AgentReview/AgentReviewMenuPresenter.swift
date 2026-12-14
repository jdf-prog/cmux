import AppKit
import Foundation

/// Runs the review actions a person starts from the sidebar: the labels a
/// candidate is listed under, the confirmation before pairing, and what is
/// shown when an action cannot be done.
@MainActor
struct AgentReviewMenuPresenter {
    let coordinator: AgentReviewCoordinator

    /// Title, tool, state and branch. Sessions that share a title also get
    /// their short id, so they are never told apart by position in the menu.
    func title(for session: AgentReviewSession, among sessions: [AgentReviewSession] = []) -> String {
        var parts = [session.distinctTitle(among: sessions), session.harnessName, stateLabel(session.state)]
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

    /// Shows what the version would contain, then sends it. Untracked files
    /// go in only when the person ticks the box.
    func requestReview(worker: AgentReviewSession) {
        let coordinator = coordinator
        Task { @MainActor in
            do {
                let scope = try await coordinator.reviewScope(workerSurface: worker.surfaceId, includeUntracked: false)
                guard let includeUntracked = confirmScope(scope, worker: worker) else { return }
                _ = try await coordinator.checkpoint(
                    workerSurface: worker.surfaceId,
                    summary: "Review requested by the user from the cmux sidebar. No summary was written by the worker.",
                    testSummary: nil,
                    includeUntracked: includeUntracked
                )
            } catch {
                show(error)
            }
        }
    }

    /// Nil when cancelled, else whether untracked files are to be included.
    private func confirmScope(_ scope: AgentReviewSnapshotter.Scope, worker: AgentReviewSession) -> Bool? {
        let alert = NSAlert()
        alert.messageText = String(localized: "agentReview.scope.title", defaultValue: "Send this version for review?")
        var lines = [String.localizedStringWithFormat(
            String(
                localized: "agentReview.scope.changed",
                defaultValue: "Changed tracked files the reviewer will be able to read: %1$@, in %2$@."
            ),
            "\(scope.changedFiles)", worker.directory ?? "?"
        )]
        if !scope.sensitiveFiles.isEmpty {
            lines.append(String.localizedStringWithFormat(
                String(localized: "agentReview.scope.sensitive", defaultValue: "These look sensitive, check them first: %@"),
                scope.sensitiveFiles.joined(separator: ", ")
            ))
        }
        lines.append(String(
            localized: "agentReview.scope.readOnly",
            defaultValue: "Read-only is a rule the reviewer is asked to follow, not an enforced sandbox."
        ))
        alert.informativeText = lines.joined(separator: "\n\n")
        let checkbox = NSButton(
            checkboxWithTitle: String.localizedStringWithFormat(
                String(localized: "agentReview.scope.untracked", defaultValue: "Also include the untracked files (%@)"),
                "\(scope.untrackedLeftOut)"
            ),
            target: nil, action: nil
        )
        if scope.untrackedLeftOut > 0 { alert.accessoryView = checkbox }
        alert.addButton(withTitle: String(localized: "agentReview.scope.send", defaultValue: "Send for Review"))
        alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel"))
        guard alert.runCmuxModal() == .alertFirstButtonReturn else { return nil }
        return scope.untrackedLeftOut > 0 && checkbox.state == .on
    }

    /// A person vouches that both surfaces run the sessions that should be
    /// paired. Sends nothing: the worker asks for a review again when it wants one.
    func rebind(_ pairing: AgentReviewPairing) {
        guard let pause = pairing.pause else { return }
        let why: String
        switch pause.kind {
        case .changed:
            why = String.localizedStringWithFormat(
                String(
                    localized: "agentReview.rebind.changed",
                    defaultValue: "\u{201C}%@\u{201D} now runs a different agent conversation than the one that was paired."
                ),
                pause.title
            )
        case .unverified:
            why = String.localizedStringWithFormat(
                String(
                    localized: "agentReview.rebind.unverified",
                    defaultValue: "cmux cannot tell whether \u{201C}%@\u{201D} still runs the conversation that was paired, for example after a restart."
                ),
                pause.title
            )
        }
        let consequence = String.localizedStringWithFormat(
            String(
                localized: "agentReview.rebind.message",
                defaultValue: "Resuming pairs \u{201C}%1$@\u{201D} and \u{201C}%2$@\u{201D} as they are now. Nothing is sent until the worker asks for a review again."
            ),
            pairing.worker.title, pairing.reviewer.title
        )
        guard confirm(
            title: String(localized: "agentReview.rebind.title", defaultValue: "Resume this review pairing?"),
            message: why + "\n\n" + consequence,
            confirm: String(localized: "agentReview.rebind.confirm", defaultValue: "Resume Pairing")
        ) else { return }
        do {
            try coordinator.rebind(pairingID: pairing.id)
        } catch {
            show(error)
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
