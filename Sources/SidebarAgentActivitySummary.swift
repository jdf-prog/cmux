import Foundation

enum SidebarAgentActivitySummary {
    static func visibleActiveCodingAgentCount(
        showsAgentActivity: Bool,
        statesByPanelId: @autoclosure () -> [UUID: [String: AgentHibernationLifecycleState]]
    ) -> Int {
        guard showsAgentActivity else { return 0 }
        return activeCodingAgentCount(statesByPanelId: statesByPanelId())
    }

    static func activeCodingAgentCount(
        statesByPanelId: [UUID: [String: AgentHibernationLifecycleState]]
    ) -> Int {
        statesByPanelId.values.reduce(0) { partial, panelStates in
            partial + panelStates.values.reduce(0) { ($1 == .running || $1 == .backgroundWorkPending) ? $0 + 1 : $0 }
        }
    }
}

extension SidebarAgentActivitySummary {
    static func personalTitle(_ title: String, id: UUID, badge: String) -> String {
        let label = title == "~" ? "~ · \(id.uuidString.prefix(4))" : title
        return badge.isEmpty ? label : "\(badge)  ·  \(label)"
    }

    /// Only use lifecycle hooks from panes still present in the layout.
    /// A request for input takes precedence over background activity.
    static func personalBadge(
        panelIDs: [UUID],
        states: [UUID: [String: AgentHibernationLifecycleState]]
    ) -> String {
        guard !states.isEmpty else { return "" }
        var rows: [(priority: Int, label: String)] = []
        for panel in panelIDs {
            guard let agents = states[panel] else { continue }
            for (key, state) in agents where AgentHibernationLifecycleStatusKeys.isAllowed(key) {
                let name: String
                switch key {
                case "claude_code": name = "Claude"
                case "opencode": name = "OpenCode"
                case "copilot": name = "Copilot"
                default: name = key.capitalized
                }
                switch state {
                case .needsInput: rows.append((0, "◉ " + name))
                case .running: rows.append((1, "▶ " + name))
                case .backgroundWorkPending: rows.append((2, "◷ " + name))
                case .idle: rows.append((3, "○ " + name))
                case .unknown: continue
                }
            }
        }
        rows.sort { ($0.priority, $0.label) < ($1.priority, $1.label) }
        let visible = rows.prefix(2).map(\.label).joined(separator: "  ·  ")
        return rows.count > 2 ? visible + "  +\(rows.count - 2)" : visible
    }
}
