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
        let badge = SidebarAgentActivitySummary.personalBadge(
            panelIDs: [first, second],
            states: [
                first: ["codex": .running, "claude_code": .idle],
                second: ["claude_code": .needsInput],
                UUID(): ["gemini": .needsInput],
            ]
        )
        let word = SidebarAgentActivitySummary.stateMark(.needsInput)?.word ?? ""
        #expect(badge == "🔴 Claude \(word)  +2")
        let done = SidebarAgentActivitySummary.personalBadge(panelIDs: [first], states: [first: ["codex": .idle]])
        #expect(done.hasPrefix("✅ Codex "))
        #expect(SidebarAgentActivitySummary.personalBadge(
            panelIDs: [first], states: [first: ["codex": .unknown]]
        ).isEmpty)
    }

    @Test func personalSidebarPreservesTitlesAndDisambiguatesHome() {
        let id = UUID(uuidString: "AB123456-0000-0000-0000-000000000000")!
        #expect(SidebarAgentActivitySummary.personalTitle("~", id: id, badge: "") == "~ · AB12")
        #expect(SidebarAgentActivitySummary.personalTitle("build", id: id, badge: "") == "build")
        #expect(SidebarAgentActivitySummary.personalTitle("build", id: id, badge: "🟢 Codex working") == "🟢 Codex working  ·  build")
        #expect(SidebarAgentActivitySummary.personalBadge(panelIDs: [], states: [:]).isEmpty)
    }
}
