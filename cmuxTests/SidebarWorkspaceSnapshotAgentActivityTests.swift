import Foundation
import CmuxSidebar
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension SidebarWorkspaceSnapshotTests {
    @MainActor
    @Test func workspaceAgentSpinnerFeatureFlagDefaultsOff() throws {
        let definition = try #require(CmuxFeatureFlags.allFlags.first {
            $0.key == "sidebar-workspace-agent-spinner-experiment"
        })
        let suiteName = "cmux.feature.flags.sidebar-workspace-agent-spinner.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let flags = CmuxFeatureFlags(defaults: defaults, remoteFlagValueProvider: { _ in nil })

        #expect(!flags.effectiveValue(for: definition))
    }

    @Test func presentationKeyChangesWhenAgentActivityVisibilityChanges() {
        let hidden = Self.presentationKey(showsAgentActivity: false)
        let visible = Self.presentationKey(showsAgentActivity: true)

        #expect(hidden != visible)
        #expect(!hidden.showsAgentActivity)
        #expect(visible.showsAgentActivity)
    }

    @Test func disabledSpinnerDoesNotReadAgentLifecycleStates() {
        var didReadAgentLifecycleStates = false
        let agentLifecycleStates: () -> [UUID: [String: AgentHibernationLifecycleState]] = {
            didReadAgentLifecycleStates = true
            return [
                UUID(): [
                    "codex": .running,
                    "claude_code": .running,
                ],
            ]
        }

        let count = SidebarAgentActivitySummary.visibleActiveCodingAgentCount(
            showsAgentActivity: false,
            statesByPanelId: agentLifecycleStates()
        )

        #expect(count == 0)
        #expect(!didReadAgentLifecycleStates)
    }
}

extension SidebarWorkspaceSnapshotTests {
    @Test func personalSidebarHighlightsInputBeforeRunningAndIgnoresStalePanes() {
        let first = UUID(), second = UUID()
        let agent = SidebarAgentActivitySummary.personalAgent(
            panelIDs: [first, second],
            states: [
                first: ["codex": .running, "claude_code": .idle],
                second: ["claude_code": .needsInput],
                UUID(): ["gemini": .needsInput],
            ]
        )
        #expect(agent?.key == "claude_code")
        #expect(agent?.emoji == "🔴")
        #expect(agent?.others == 2)
        #expect(agent?.logoAssetName == "AgentIcons/Claude")
        let idle = SidebarAgentActivitySummary.personalAgent(panelIDs: [first], states: [first: ["codex": .idle]])
        #expect(idle?.emoji == "○")
        #expect(idle?.word == String(localized: "agent.generic.notification.status.idle", defaultValue: "Idle"))
        #expect(idle?.logoAssetName == "AgentIcons/Codex")
        // An agent that has not finished a turn still shows its logo, with no state yet.
        let starting = SidebarAgentActivitySummary.personalAgent(
            panelIDs: [first], states: [first: ["codex": .unknown]]
        )
        #expect(starting?.key == "codex")
        #expect(starting?.emoji == "")
        #expect(SidebarAgentActivitySummary.personalAgent(panelIDs: [], states: [:]) == nil)
    }

    @Test func personalSidebarKeepsTheSessionNameBeforeTheStateWords() {
        let id = UUID(uuidString: "AB123456-0000-0000-0000-000000000000")!
        typealias Agent = SidebarAgentActivitySummary.PersonalAgent
        #expect(SidebarAgentActivitySummary.personalTitle("~", id: id) == "~ · AB12")
        #expect(SidebarAgentActivitySummary.personalTitle("build", id: id) == "build")
        let working = Agent(key: "codex", emoji: "🟢", word: "working", others: 0)
        #expect(SidebarAgentActivitySummary.detail(agent: working, model: "test-model") == "🟢 working · test-model")
        let several = Agent(key: "codex", emoji: "🔴", word: "needs input", others: 2)
        #expect(SidebarAgentActivitySummary.detail(agent: several, model: "") == "🔴 needs input +2")
        let starting = Agent(key: "codex", emoji: "", word: "", others: 0)
        #expect(SidebarAgentActivitySummary.detail(agent: starting, model: "") == nil)
    }

    @Test func agentRowsLeadWithTheStatusAndStayTwoLines() {
        var row = SidebarWorkspaceSnapshotTests.snapshot()
        row.personalAgentDetail = "○ Idle"
        #expect(row.sessionSubtitle(notification: "A long last message", conversation: nil) == "○ Idle · A long last message")
        #expect(row.sessionSubtitleLineLimit(notification: "A long last message", setting: 12) == 2)
        #expect(row.sessionSubtitleLineLimit(notification: "A long last message", setting: 1) == 1)

        let plain = SidebarWorkspaceSnapshotTests.snapshot()
        #expect(plain.sessionSubtitleLineLimit(notification: "Build finished", setting: 12) == 12)
        #expect(plain.sessionSubtitleLineLimit(notification: nil, setting: 12) == 2)
    }
}
