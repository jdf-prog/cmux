import Testing
@testable import CMUXAgentLaunch

/// New Agent can start one session on a CC Switch card. Resuming it must not
/// move it to whatever CC Switch has selected globally by then.
@Suite struct CCSwitchSessionResumeTests {
    @Test func resumeKeepsTheClaudeSettingsFile() throws {
        let choice = ["--settings", "/h/.cc-switch/agent-sessions/claude-p1.json", "--model", "vendor/m"]
        #expect(AgentLaunchSanitizer.preservedArguments(kind: "claude", args: choice) == choice)
    }

    @Test func resumeKeepsTheCodexProvider() throws {
        let choice = [
            "-c", "model_provider=ccswitch_session",
            "-c", #"model_providers.ccswitch_session={name="CC Switch",base_url="http://127.0.0.1:15731/session/codex/p1/v1",wire_api="responses",auth={command="/bin/cat",args=["/h/token"]}}"#,
            "--model", "vendor/m",
        ]
        #expect(AgentLaunchSanitizer.preservedArguments(kind: "codex", args: choice) == choice)
    }
}
