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
        let own = sessions.filter { $0.workspaceId == commands.tab.id.uuidString }
        guard let session = own.first(where: { $0.surfaceId == commands.tab.focusedPanelId?.uuidString })
            ?? (own.count == 1 ? own.first : nil) else { return }
        menu.addItem(.separator())
        AgentReviewSessionMenu.appendActions(to: menu, session: session, sessions: sessions)
    }
}

/// Resolve open surfaces on demand, never by a copied title or a stale list.
@MainActor
enum AgentReviewSessionMenu {
    static func show(focused: UUID?) {
        let coordinator = AgentReviewCoordinator.shared
        let presenter = AgentReviewMenuPresenter(coordinator: coordinator)
        let sessions = coordinator.openSessions().sorted {
            ($0.title, $0.surfaceId) < ($1.title, $1.surfaceId)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let heading = String(localized: "personalAgent.form.review", defaultValue: "Choose a session to review")
        let empty = String(localized: "personalAgent.form.noSessions", defaultValue: "No agent sessions detected")
        let header = NSMenuItem(title: sessions.isEmpty ? empty : heading, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for session in sessions {
            let item = NSMenuItem(title: presenter.title(for: session, among: sessions), action: nil, keyEquivalent: "")
            item.state = session.surfaceId == focused?.uuidString ? .on : .off
            item.toolTip = presenter.detail(for: session, alreadyPaired: false)
            item.isEnabled = !session.isRemote
            let submenu = NSMenu()
            appendActions(to: submenu, session: session, sessions: sessions)
            item.submenu = submenu
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func appendActions(to menu: NSMenu, session: AgentReviewSession, sessions: [AgentReviewSession]) {
        let coordinator = AgentReviewCoordinator.shared
        let presenter = AgentReviewMenuPresenter(coordinator: coordinator)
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
            let item = SidebarRowMenuActionItem(title: presenter.title(for: other, among: sessions)) {
                presenter.invite(reviewer: other, worker: session)
            }
            let paired = active.contains {
                $0.worker.surfaceId == session.surfaceId && $0.reviewer.surfaceId == other.surfaceId
            }
            let reverse = active.contains {
                $0.worker.surfaceId == other.surfaceId && $0.reviewer.surfaceId == session.surfaceId
            }
            item.isEnabled = !session.isRemote && !other.isRemote && other.canReceiveMessages && !paired && !reverse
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
        invite.isEnabled = !session.isRemote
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
        for pairing in active where pairing.pause != nil
            && (pairing.worker.surfaceId == session.surfaceId || pairing.reviewer.surfaceId == session.surfaceId) {
            let other = pairing.worker.surfaceId == session.surfaceId ? pairing.reviewer.title : pairing.worker.title
            menu.addItem(SidebarRowMenuActionItem(title: String.localizedStringWithFormat(
                String(
                    localized: "agentReview.menu.rebind",
                    defaultValue: "Resume Review with \u{201C}%@\u{201D}\u{2026}"
                ),
                other
            )) { presenter.rebind(pairing) })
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
