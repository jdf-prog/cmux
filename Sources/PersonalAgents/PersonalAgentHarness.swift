import Foundation

/// One agent CLI ("harness") the New Agent form can start.
///
/// A harness is the tool that runs the conversation (Claude Code, Codex CLI).
/// It is deliberately separate from the model it talks to and from the account
/// it signs in with, so the form never folds the three into one field.
struct PersonalAgentHarness: Equatable, Identifiable, Sendable {
    /// Stable identifier, also the `CmuxTaskManagerCodingAgentDefinition` id.
    let id: String
    let displayName: String
    /// Command name resolved through the login shell's `PATH`.
    let executableName: String
    /// Key the harness's hooks report lifecycle state under.
    let lifecycleStatusKey: String
    let iconAssetName: String?
    /// Flag that takes a model name, or nil when the form cannot set one.
    let modelFlag: String?
    /// Flag and accepted values for the permission/sandbox choice.
    let permissionFlag: String?
    let permissionModes: [String]
    /// Arguments that select a reasoning effort; `%@` is replaced by the level.
    let effortArguments: [String]
    let effortLevels: [String]
    /// Flag that names the session inside the harness, when it has one.
    let sessionNameFlag: String?
    /// Whether a trailing positional argument starts the first turn.
    let acceptsInitialPrompt: Bool

    static let claude = PersonalAgentHarness(
        id: "claude",
        displayName: "Claude Code",
        executableName: "claude",
        lifecycleStatusKey: "claude_code",
        iconAssetName: "AgentIcons/Claude",
        modelFlag: "--model",
        permissionFlag: "--permission-mode",
        // `bypassPermissions` and `dontAsk` exist in the CLI but are left out:
        // this form never starts an agent that skips permission prompts.
        permissionModes: ["manual", "plan", "acceptEdits", "auto"],
        effortArguments: ["--effort", "%@"],
        effortLevels: ["low", "medium", "high", "xhigh", "max"],
        sessionNameFlag: "--name",
        acceptsInitialPrompt: true
    )

    static let codex = PersonalAgentHarness(
        id: "codex",
        displayName: "Codex CLI",
        executableName: "codex",
        lifecycleStatusKey: "codex",
        iconAssetName: "AgentIcons/Codex",
        modelFlag: "--model",
        permissionFlag: "--sandbox",
        // `danger-full-access` is left out for the same reason as above.
        permissionModes: ["read-only", "workspace-write"],
        effortArguments: ["-c", "model_reasoning_effort=%@"],
        effortLevels: ["low", "medium", "high"],
        sessionNameFlag: nil,
        acceptsInitialPrompt: true
    )

    /// Harnesses with verified launch flags, in menu order.
    static let configurable: [PersonalAgentHarness] = [.claude, .codex]

    /// Other agent CLIs cmux already recognizes. They start with their own
    /// defaults because their flags have not been verified on this machine.
    static let plainLaunch: [PersonalAgentHarness] = [
        .plain(id: "gemini", displayName: "Gemini CLI", executableName: "gemini", icon: "AgentIcons/Gemini"),
        .plain(id: "opencode", displayName: "OpenCode", executableName: "opencode", icon: "AgentIcons/OpenCode"),
        .plain(id: "grok", displayName: "Grok", executableName: "grok", icon: "AgentIcons/Grok"),
        .plain(id: "copilot", displayName: "Copilot CLI", executableName: "copilot", icon: "AgentIcons/Copilot"),
        .plain(id: "kimi", displayName: "Kimi Code", executableName: "kimi", icon: "AgentIcons/Kimi"),
        .plain(id: "pi", displayName: "Pi", executableName: "pi", icon: "AgentIcons/Pi"),
        .plain(id: "hermes-agent", displayName: "Hermes Agent", executableName: "hermes", icon: "AgentIcons/HermesAgent"),
        .plain(id: "codebuddy", displayName: "CodeBuddy", executableName: "codebuddy", icon: "AgentIcons/CodeBuddy"),
        .plain(id: "antigravity", displayName: "Antigravity", executableName: "agy", icon: "AgentIcons/Antigravity"),
    ]

    static let all: [PersonalAgentHarness] = configurable + plainLaunch

    static func harness(id: String) -> PersonalAgentHarness? {
        all.first { $0.id == id }
    }

    private static func plain(
        id: String, displayName: String, executableName: String, icon: String
    ) -> PersonalAgentHarness {
        PersonalAgentHarness(
            id: id,
            displayName: displayName,
            executableName: executableName,
            lifecycleStatusKey: id,
            iconAssetName: icon,
            modelFlag: nil,
            permissionFlag: nil,
            permissionModes: [],
            effortArguments: [],
            effortLevels: [],
            sessionNameFlag: nil,
            acceptsInitialPrompt: false
        )
    }
}
