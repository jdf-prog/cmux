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
                guard let mark = stateMark(state) else { continue }
                rows.append((mark.priority, "\(mark.emoji) \(name) \(mark.word)"))
            }
        }
        rows.sort { ($0.priority, $0.label) < ($1.priority, $1.label) }
        // The most urgent session is spelled out; the rest are counted, so a
        // narrow sidebar still shows the workspace title.
        guard let first = rows.first else { return "" }
        return rows.count > 1 ? first.label + "  +\(rows.count - 1)" : first.label
    }

    /// The emoji and word shown for a lifecycle state, most urgent first.
    /// `unknown` (an agent that has not finished a turn yet) shows nothing.
    static func stateMark(
        _ state: AgentHibernationLifecycleState
    ) -> (priority: Int, emoji: String, word: String)? {
        switch state {
        case .needsInput:
            return (0, "🔴", String(localized: "sidebar.agentState.needsInput", defaultValue: "needs input"))
        case .running:
            return (1, "🟢", String(localized: "sidebar.agentState.working", defaultValue: "working"))
        case .backgroundWorkPending:
            return (2, "⏳", String(localized: "sidebar.agentState.background", defaultValue: "background task"))
        case .idle:
            return (3, "✅", String(localized: "sidebar.agentState.done", defaultValue: "done"))
        case .unknown:
            return nil
        }
    }
}
