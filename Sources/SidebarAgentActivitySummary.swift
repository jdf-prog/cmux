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
    /// The agent a workspace row speaks for: the most urgent one in its panes.
    struct PersonalAgent: Equatable {
        /// Lifecycle status key the agent's hooks report under (`claude_code`).
        let key: String
        /// Empty while the agent has not finished a turn yet.
        let emoji: String
        let word: String
        /// Other agents in the same workspace.
        let others: Int

        /// Asset name of the agent's brand mark, drawn before the row title.
        var logoAssetName: String {
            PersonalAgentHarness.all.first { $0.lifecycleStatusKey == key }?.iconAssetName
                ?? "AgentIcons/" + key.prefix(1).uppercased() + key.dropFirst()
        }
    }

    static func personalTitle(_ title: String, id: UUID) -> String {
        title == "~" ? "~ · \(id.uuidString.prefix(4))" : title
    }

    static func detail(agent: PersonalAgent?, model: String) -> String? {
        let more = (agent?.others ?? 0) > 0 ? "+\(agent?.others ?? 0)" : ""
        let state = [agent?.emoji ?? "", agent?.word ?? "", more].filter { !$0.isEmpty }.joined(separator: " ")
        let text = [state, model].filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    /// Only use lifecycle hooks from panes still present in the layout.
    /// A request for input takes precedence over background activity.
    static func personalAgent(
        panelIDs: [UUID],
        states: [UUID: [String: AgentHibernationLifecycleState]]
    ) -> PersonalAgent? {
        guard !states.isEmpty else { return nil }
        var rows: [(priority: Int, key: String, emoji: String, word: String)] = []
        for panel in panelIDs {
            guard let agents = states[panel] else { continue }
            for (key, state) in agents where AgentHibernationLifecycleStatusKeys.isAllowed(key) {
                let mark = stateMark(state)
                rows.append((mark?.priority ?? 4, key, mark?.emoji ?? "", mark?.word ?? ""))
            }
        }
        rows.sort { ($0.priority, $0.key) < ($1.priority, $1.key) }
        guard let first = rows.first else { return nil }
        return PersonalAgent(key: first.key, emoji: first.emoji, word: first.word, others: rows.count - 1)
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
            return (3, "○", String(localized: "agent.generic.notification.status.idle", defaultValue: "Idle"))
        case .unknown:
            return nil
        }
    }
}
