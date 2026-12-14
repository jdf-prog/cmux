import AppKit
import Foundation

/// The "review" section of a workspace row's context menu: invite another
/// open agent session to review this one, ask for a review of the current
/// version, or stop a pairing. Candidates are found by listing what is open,
/// so nobody copies an id.
extension SidebarWorkspaceRowMenuBuilder {
    func addAgentReviewSection(to menu: NSMenu) {
        guard commands.contextMenuWorkspaceIds.count <= 1 else { return }
        let coordinator = AgentReviewCoordinator.shared
        let sessions = coordinator.openSessions()
        let workspaceId = commands.tab.id.uuidString
        let focused = commands.tab.focusedPanelId?.uuidString
        let own = sessions.filter { $0.workspaceId == workspaceId }
        guard let session = own.first(where: { $0.surfaceId == focused }) ?? own.first else { return }
        let presenter = AgentReviewMenuPresenter(coordinator: coordinator)

        menu.addItem(.separator())
        let invite = NSMenuItem(
            title: String(localized: "agentReview.menu.invite", defaultValue: "Invite Reviewer"),
            action: nil,
            keyEquivalent: ""
        )
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let active = coordinator.pairings.filter(\.isActive)
        let others = sessions.filter { $0.surfaceId != session.surfaceId }
        for other in others {
            let item = SidebarRowMenuActionItem(title: presenter.title(for: other)) {
                presenter.invite(reviewer: other, worker: session)
            }
            let paired = active.contains {
                $0.worker.surfaceId == session.surfaceId && $0.reviewer.surfaceId == other.surfaceId
            }
            let reverse = active.contains {
                $0.worker.surfaceId == other.surfaceId && $0.reviewer.surfaceId == session.surfaceId
            }
            item.isEnabled = !other.isRemote && other.canReceiveMessages && !paired && !reverse
            item.toolTip = presenter.detail(for: other, alreadyPaired: paired || reverse)
            submenu.addItem(item)
        }
        if others.isEmpty {
            let empty = NSMenuItem(
                title: String(
                    localized: "agentReview.menu.noCandidates",
                    defaultValue: "No Other Agent Sessions Open"
                ),
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            submenu.addItem(empty)
        }
        invite.submenu = submenu
        menu.addItem(invite)

        let asWorker = active.filter { $0.worker.surfaceId == session.surfaceId }
        if !asWorker.isEmpty {
            menu.addItem(SidebarRowMenuActionItem(
                title: String(
                    localized: "agentReview.menu.checkpoint",
                    defaultValue: "Request Review of Current Version"
                )
            ) { presenter.requestReview(worker: session) })
        }
        for pairing in asWorker {
            if pairing.roundsUsed >= pairing.roundLimit {
                menu.addItem(SidebarRowMenuActionItem(title: String.localizedStringWithFormat(
                    String(
                        localized: "agentReview.menu.resetRounds",
                        defaultValue: "Allow More Review Rounds with \u{201C}%@\u{201D}"
                    ),
                    pairing.reviewer.title
                )) { coordinator.resetRounds(pairingID: pairing.id) })
            }
            menu.addItem(SidebarRowMenuActionItem(title: String.localizedStringWithFormat(
                String(
                    localized: "agentReview.menu.unpairReviewer",
                    defaultValue: "Stop Review by \u{201C}%@\u{201D}"
                ),
                pairing.reviewer.title
            )) { coordinator.unpair(pairingID: pairing.id) })
        }
        for pairing in active where pairing.reviewer.surfaceId == session.surfaceId {
            menu.addItem(SidebarRowMenuActionItem(title: String.localizedStringWithFormat(
                String(
                    localized: "agentReview.menu.unpairWorker",
                    defaultValue: "Stop Reviewing \u{201C}%@\u{201D}"
                ),
                pairing.worker.title
            )) { coordinator.unpair(pairingID: pairing.id) })
        }
    }
}
