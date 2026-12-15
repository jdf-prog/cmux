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
        effortLevels: ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"],
        sessionNameFlag: nil,
        acceptsInitialPrompt: true
    )

    /// Harnesses with verified launch flags, in menu order.
    static let configurable: [PersonalAgentHarness] = [.claude, .codex]

    static let openCode = PersonalAgentHarness(
        id: "opencode", displayName: "OpenCode", executableName: "opencode",
        lifecycleStatusKey: "opencode", iconAssetName: "AgentIcons/OpenCode",
        modelFlag: "--model", permissionFlag: nil, permissionModes: [],
        effortArguments: [], effortLevels: [], sessionNameFlag: nil, acceptsInitialPrompt: true
    )

    /// Other agent CLIs cmux already recognizes. They start with their own
    /// defaults because their flags have not been verified on this machine.
    static let plainLaunch: [PersonalAgentHarness] = [
        .plain(id: "gemini", displayName: "Gemini CLI", executableName: "gemini", icon: "AgentIcons/Gemini"),
        .plain(id: "grok", displayName: "Grok", executableName: "grok", icon: "AgentIcons/Grok"),
        .plain(id: "copilot", displayName: "Copilot CLI", executableName: "copilot", icon: "AgentIcons/Copilot"),
        .plain(id: "kimi", displayName: "Kimi Code", executableName: "kimi", icon: "AgentIcons/Kimi"),
        .plain(id: "pi", displayName: "Pi", executableName: "pi", icon: "AgentIcons/Pi"),
        .plain(id: "hermes-agent", displayName: "Hermes Agent", executableName: "hermes", icon: "AgentIcons/HermesAgent"),
        .plain(id: "codebuddy", displayName: "CodeBuddy", executableName: "codebuddy", icon: "AgentIcons/CodeBuddy"),
        .plain(id: "antigravity", displayName: "Antigravity", executableName: "agy", icon: "AgentIcons/Antigravity"),
    ]

    static let all: [PersonalAgentHarness] = configurable + [openCode] + plainLaunch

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

/// Choices from the local CLI, not a claim about account entitlements.
/// Deliberately never read auth.json, settings.json or a provider database.
struct PersonalAgentModels: Sendable {
    struct Choice: Equatable, Sendable {
        let id: String
        let efforts: [String]
    }

    private struct Cache: Decodable {
        struct Model: Decodable {
            struct Level: Decodable { let effort: String }
            let slug: String
            let visibility: String?
            let supported_reasoning_levels: [Level]?
        }
        let models: [Model]
    }

    let codex: [Choice]
    let profiles: [String]
    var claudeIDs: [String] = []

    static func load() -> Self {
        let env = ProcessInfo.processInfo.environment
        let home = URL(fileURLWithPath: env["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex")
        let file = home.appendingPathComponent("models_cache.json")
        let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let data = info?.isRegularFile == true && (info?.fileSize ?? Int.max) <= 8_388_608
            ? try? Data(contentsOf: file) : nil
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        var result = Self(data: data, filenames: names)
        let root = URL(fileURLWithPath: env["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude")
        let folder = root.appendingPathComponent("cache/model-catalog")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])) ?? []
        let candidates = files.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == "json",
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  info.isRegularFile == true, (info.fileSize ?? Int.max) < 1_048_576 else { return nil }
            return (url, info.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in candidates.prefix(32) {
            guard let raw = try? Data(contentsOf: url) else { continue }
            let ids = claudeModels(raw)
            if !ids.isEmpty { result.claudeIDs = ids; break }
        }
        return result
    }

    static func claudeModels(_ data: Data) -> [String] {
        guard let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let catalog = doc["catalog"] as? [String: Any], catalog["surface"] as? String == "cc",
              let config = catalog["config"] as? [String: Any],
              let models = config["models"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return models.compactMap {
            guard let id = $0["id"] as? String, id.hasPrefix("claude-"),
                  PersonalAgentLaunchCommandBuilder().isSafeModelName(id), seen.insert(id).inserted else { return nil }
            return id
        }
    }

    init(data: Data?, filenames: [String]) {
        let models = data.flatMap { try? JSONDecoder().decode(Cache.self, from: $0).models } ?? []
        var seen = Set<String>()
        codex = models.compactMap { model in
            guard model.visibility == "list",
                  PersonalAgentLaunchCommandBuilder().isSafeModelName(model.slug),
                  seen.insert(model.slug).inserted else { return nil }
            let levels = model.supported_reasoning_levels?.map(\.effort) ?? []
            return Choice(id: model.slug, efforts: PersonalAgentHarness.codex.effortLevels.filter(levels.contains))
        }
        let suffix = ".config.toml"
        profiles = filenames.compactMap { file -> String? in
            guard file.hasSuffix(suffix) else { return nil }
            let name = String(file.dropLast(suffix.count))
            return Self.validProfile(name) ? name : nil
        }.sorted()
    }

    static func validProfile(_ name: String) -> Bool {
        name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil
    }

    func choices(for tool: PersonalAgentHarness) -> [Choice] {
        if tool.id == "opencode" {
            return ["opencode/deepseek-v4.1-flash-free", "opencode/muse-ember-1.1-free",
                    "openrouter/deepseek/deepseek-v4.1-flash-1214", "openrouter/meta/muse-ember-1.1:free",
                    "openrouter/qwen/qwen4-35b-a3b"].map { Choice(id: $0, efforts: []) }
        }
        if tool.id == "codex" { return codex }
        guard tool.id == "claude" else { return [] }
        return (["opus", "sonnet", "haiku", "fable"] + claudeIDs).map {
            Choice(id: $0, efforts: $0 == "haiku" ? [] : tool.effortLevels)
        }
    }

    static func logo(model: String, fallback: String?) -> String? {
        let id = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        if id.hasPrefix("claude") || ["opus", "sonnet", "haiku", "fable"].contains(where: { id.hasPrefix($0) }) { return "AgentIcons/Claude" }
        if id.hasPrefix("gpt") || id.hasPrefix("codex") { return "AgentIcons/Codex" }
        if id.hasPrefix("gemini") { return "AgentIcons/Gemini" }
        if id.hasPrefix("grok") { return "AgentIcons/Grok" }
        if id.hasPrefix("kimi") { return "AgentIcons/Kimi" }
        return fallback
    }
}
