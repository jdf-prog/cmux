import CmuxSidebar
import Foundation

/// The last state a remote agent reported before its SSH connection dropped.
///
/// Display only. It is never put back into the agent's lifecycle or status, so
/// nothing that decides whether an agent is working, idle or finished can read
/// an old report as a current one.
struct RemoteAgentLastReport: Equatable, Sendable {
    static let statusKeyPrefix = "remote.agent."

    let panelId: UUID
    let agentName: String
    let state: String
    let reportedAt: Date

    static func statusKey(_ agentKey: String) -> String { statusKeyPrefix + agentKey }

    /// While the connection is down the row says so. Once it is back, nothing
    /// replays what the agent did meanwhile, so the row says that instead until
    /// the agent reports again.
    func statusEntry(agentKey: String, isConnected: Bool) -> SidebarStatusEntry {
        let time = reportedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        let format = isConnected
            ? String(
                localized: "remoteAgent.lastReport.reconnected",
                defaultValue: "%1$@: %2$@ as of %3$@ · reconnected, updates may be missing"
            )
            : String(
                localized: "remoteAgent.lastReport.disconnected",
                defaultValue: "%1$@: %2$@ as of %3$@ · SSH disconnected"
            )
        return SidebarStatusEntry(
            key: Self.statusKey(agentKey),
            value: String.localizedStringWithFormat(format, agentName, state, time),
            icon: isConnected ? "clock.arrow.circlepath" : "network.slash",
            timestamp: reportedAt
        )
    }
}

extension Workspace {
    /// Each relay-host agent's latest report on a live pane. When two panes
    /// share an agent key the one that most needs a person is kept.
    func currentRemoteAgentReports(excluding localAgentKeys: Set<String>) -> [String: RemoteAgentLastReport] {
        var reports: [String: RemoteAgentLastReport] = [:]
        for agentKey in AgentHibernationLifecycleStatusKeys.allowedStatusKeys
            where !localAgentKeys.contains(agentKey) {
            let candidates = agentLifecycleStatesByPanelId.compactMap { panelId, states -> (UUID, AgentHibernationLifecycleState)? in
                guard panels[panelId] != nil, let state = states[agentKey] else { return nil }
                return (panelId, state)
            }
            guard let (panelId, lifecycle) = candidates.max(by: {
                (Self.sidebarStatusUrgencyRank($0.1), $0.0.uuidString) < (Self.sidebarStatusUrgencyRank($1.1), $1.0.uuidString)
            }) else { continue }
            let entry = agentStatusEntry(key: agentKey, panelId: panelId) ?? statusEntries[agentKey]
            // Without an entry there is no time to date the report with.
            guard let entry else { continue }
            let state = SidebarAgentActivitySummary.stateMark(lifecycle)?.word ?? entry.value
            guard !state.isEmpty else { continue }
            reports[agentKey] = RemoteAgentLastReport(
                panelId: panelId,
                agentName: AgentReviewSessionDirectory.harnessName(forStatusKey: agentKey),
                state: state,
                reportedAt: entry.timestamp
            )
        }
        return reports
    }

    /// Shows the kept reports for the connection state the workspace is in now.
    func publishRemoteAgentLastReports() {
        let isConnected = remoteConnectionState == .connected
        for (agentKey, report) in remoteAgentLastReports {
            let entry = report.statusEntry(agentKey: agentKey, isConnected: isConnected)
            if statusEntries[entry.key] != entry { statusEntries[entry.key] = entry }
        }
    }

    /// The remote host could not keep every report while the connection was down.
    func noteRemoteAgentReportsMissed(_ count: Int) {
        sidebarMetadata.appendLogEntry(
            message: String.localizedStringWithFormat(
                String(
                    localized: "remoteAgent.reportsMissed",
                    defaultValue: "Remote agent updates lost while SSH was disconnected: %@"
                ),
                count.formatted()
            ),
            level: .warning,
            source: "remote"
        )
    }

    /// The agent reported again, ended, or lost its pane: the old report is done.
    func dropRemoteAgentLastReport(agentKey: String) {
        guard remoteAgentLastReports.removeValue(forKey: agentKey) != nil else { return }
        statusEntries.removeValue(forKey: RemoteAgentLastReport.statusKey(agentKey))
    }

    func dropRemoteAgentLastReports(panelId: UUID? = nil) {
        for (agentKey, report) in remoteAgentLastReports where panelId == nil || report.panelId == panelId {
            dropRemoteAgentLastReport(agentKey: agentKey)
        }
    }
}
