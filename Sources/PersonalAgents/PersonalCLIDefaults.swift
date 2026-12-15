import Foundation

/// What Claude Code or Codex will use when New Agent leaves a choice to the CLI,
/// read from the CLI's own settings so the form can name it.
///
/// Only these keys are read. Nothing is written, and no login or key file is
/// opened. A value that is not set stays nil, and the form says so instead of
/// guessing.
struct PersonalCLIDefaults: Equatable, Sendable {
    struct Value: Equatable, Sendable {
        let text: String
        /// The file it came from, for the tooltip.
        let source: String
    }

    var model: Value?
    var effort: Value?
    var permission: Value?

    static func load(tool: String, switchModel: String? = nil) -> Self {
        let home = NSHomeDirectory()
        let env = ProcessInfo.processInfo.environment
        switch tool {
        case "claude":
            let root = env["CLAUDE_CONFIG_DIR"] ?? home + "/.claude"
            return claude(settings: read(root + "/settings.json"), catalog: latestCatalog(root),
                          root: root, switchModel: switchModel)
        case "codex":
            let root = env["CODEX_HOME"] ?? home + "/.codex"
            return codex(config: read(root + "/config.toml"), path: root + "/config.toml",
                         switchModel: switchModel)
        default:
            return Self()
        }
    }

    static func claude(settings: Data?, catalog: Data?, root: String, switchModel: String?) -> Self {
        let file = (root as NSString).abbreviatingWithTildeInPath + "/settings.json"
        let json = settings.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let env = json["env"] as? [String: Any] ?? [:]
        let state = catalog
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { ($0["catalog"] as? [String: Any])?["state"] as? [String: Any] } ?? [:]
        let thinking = state["thinking"] as? [String: Any] ?? [:]
        var result = Self()
        if let model = switchModel.flatMap(clean) {
            result.model = Value(text: model, source: "CC Switch")
        } else if let model = (env["ANTHROPIC_MODEL"] as? String).flatMap(clean) ?? (json["model"] as? String).flatMap(clean) {
            result.model = Value(text: model, source: file)
        } else if let model = (state["model"] as? String).flatMap(clean) {
            result.model = Value(text: model, source: "Claude Code")
        }
        if let effort = (json["effortLevel"] as? String).flatMap(clean) {
            result.effort = Value(text: effort, source: file)
        } else if let effort = (thinking["effort"] as? String).flatMap(clean) {
            result.effort = Value(text: effort, source: "Claude Code")
        }
        let mode = ((json["permissions"] as? [String: Any])?["defaultMode"] as? String).flatMap(clean)
        // Claude Code asks before edits and commands unless a mode is set.
        result.permission = Value(text: mode ?? "default", source: file)
        return result
    }

    static func codex(config: Data?, path: String, switchModel: String?) -> Self {
        let file = (path as NSString).abbreviatingWithTildeInPath
        var keys: [String: String] = [:]
        for line in String(decoding: config ?? Data(), as: UTF8.self).split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("[") { break } // Only top-level keys apply to every session.
            let parts = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[1].hasPrefix("\""), parts[1].dropFirst().contains("\"") else { continue }
            keys[parts[0]] = String(parts[1].dropFirst().prefix { $0 != "\"" })
        }
        var result = Self()
        if let model = switchModel.flatMap(clean) {
            result.model = Value(text: model, source: "CC Switch")
        } else if let model = keys["model"].flatMap(clean) {
            result.model = Value(text: model, source: file)
        }
        result.effort = keys["model_reasoning_effort"].flatMap(clean).map { Value(text: $0, source: file) }
        result.permission = keys["sandbox_mode"].flatMap(clean).map { Value(text: $0, source: file) }
        return result
    }

    private static func read(_ path: String) -> Data? {
        let url = URL(fileURLWithPath: path)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, (info.fileSize ?? .max) <= 1_048_576 else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Claude Code's own record of the model and effort it currently uses.
    private static func latestCatalog(_ root: String) -> Data? {
        let folder = URL(fileURLWithPath: root + "/cache/model-catalog")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.filter { $0.lastPathComponent.hasSuffix("-cc.json") }
            .max { a, b in
                let date = { (url: URL) in
                    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                }
                return date(a) < date(b)
            }
        return newest.flatMap { read($0.path) }
    }

    private static func clean(_ text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.count <= 80, PersonalAgentLaunchCommandBuilder().isSafeModelName(line) else { return nil }
        return line
    }
}
