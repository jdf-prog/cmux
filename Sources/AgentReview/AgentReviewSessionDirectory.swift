import CmuxAgentJournal
import CmuxSidebar
import Foundation

/// Lists the agent sessions open in this cmux instance.
///
/// A session is a terminal surface whose agent has reported lifecycle state
/// through its hooks. That is the same evidence agent messages use to decide
/// a surface has an agent, so everything listed here can be messaged.
@MainActor
struct AgentReviewSessionDirectory {
    func openSessions() -> [AgentReviewSession] {
        guard let app = AppDelegate.shared else { return [] }
        let messagesEnabled = AgentMessageCenter.isEnabled()
        let workspaces = app.listMainWindowSummaries()
            .compactMap { app.tabManagerFor(windowId: $0.windowId) }
            .flatMap(\.tabs)
        var sessions: [AgentReviewSession] = []
        for workspace in workspaces {
            for (panelId, panel) in workspace.panels where panel is TerminalPanel {
                let states = (workspace.agentLifecycleStatesByPanelId[panelId] ?? [:])
                    .filter { AgentHibernationLifecycleStatusKeys.isAllowed($0.key) }
                guard let harnessKey = states.keys.sorted().first else { continue }
                let receivingOff = AgentMessageCenter.isReceivingDisabled(scope: .surface, id: panelId)
                    || AgentMessageCenter.isReceivingDisabled(scope: .workspace, id: workspace.id)
                sessions.append(AgentReviewSession(
                    surfaceId: panelId.uuidString,
                    workspaceId: workspace.id.uuidString,
                    title: workspace.title,
                    harnessKey: harnessKey,
                    harnessName: Self.harnessName(forStatusKey: harnessKey),
                    state: workspace.agentHibernationLifecycleState(panelId: panelId, fallback: nil).rawValue,
                    directory: workspace.panelDirectories[panelId] ?? workspace.currentDirectory,
                    branch: (workspace.panelGitBranches[panelId] ?? workspace.gitBranch)?.branch,
                    isRemote: workspace.isRemoteWorkspace,
                    canReceiveMessages: messagesEnabled && !receivingOff,
                    sessionId: SharedLiveAgentIndex.shared.snapshot(
                        workspaceId: workspace.id, panelId: panelId
                    )?.sessionId
                ))
            }
        }
        return sessions.sorted { ($0.title, $0.surfaceId) < ($1.title, $1.surfaceId) }
    }

    static func harnessName(forStatusKey key: String) -> String {
        let id = key == "claude_code" ? "claude" : key
        return CmuxTaskManagerCodingAgentDefinition.builtIns.first { $0.id == id }?.displayName
            ?? key.capitalized
    }
}
