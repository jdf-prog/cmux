import Foundation

/// What CC Switch says each agent CLI currently uses, from the read-only file
/// it writes when the user turns that on (`agent-metadata.json`).
///
/// `tools` is display information: CC Switch changes one selection per tool for
/// the whole machine. `sessions` are the cards a single new session can use
/// without changing that selection. Only the fields below are decoded; anything
/// else in the file is ignored and never kept. No provider key is ever in it.
struct CCSwitchAgentMetadata: Equatable, Sendable {
    struct Tool: Equatable, Sendable {
        let providerAlias: String
        /// Nil when the provider leaves the model to the CLI's default.
        let modelID: String?

        /// "Provider · model", or the provider alone.
        var summary: String {
            [providerAlias, modelID ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// A card one new session can use on its own.
    struct Session: Equatable, Sendable, Identifiable {
        enum Target: Equatable, Sendable {
            /// A signed-in Claude account with its own configuration directory.
            case account(configDirectory: String)
            /// A third-party card for Claude Code, as a file for `--settings`.
            case claudeSettings(file: String, models: [String])
            /// A third-party card for Codex, as a provider on this computer.
            case codexProvider(baseURL: String, tokenFile: String, models: [String])
            /// A Claude card reused by OpenCode, which speaks the same Messages API.
            case openCodeProvider(baseURL: String, tokenFile: String, models: [String])
        }

        let tool: String
        let id: String
        let label: String
        let target: Target

        var models: [String] {
            switch target {
            case .account: []
            case let .claudeSettings(_, models), let .codexProvider(_, _, models),
                 let .openCodeProvider(_, _, models): models
            }
        }

        var isAccount: Bool {
            if case .account = target { return true }
            return false
        }

        /// The form lists OpenRouter models as `openrouter/<id>`, the way
        /// OpenCode names them. The card itself expects `<id>`.
        var usesOpenRouterNames: Bool {
            !isAccount && label.localizedCaseInsensitiveContains("openrouter")
        }
    }

    /// Keyed by harness id ("claude", "codex").
    let tools: [String: Tool]
    var sessions: [Session] = []

    static let empty = CCSwitchAgentMetadata(tools: [:])
    static let supportedSchemas = 1...2
    static let maximumFileSize = 256 * 1024
    static let maximumFieldLength = 80

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cc-switch", isDirectory: true)
            .appendingPathComponent("agent-metadata.json", isDirectory: false)
    }

    /// Reads the export. A missing, oversized or unreadable file is "no information".
    static func load(from url: URL = defaultURL) -> CCSwitchAgentMetadata {
        // Asked of the file system each time: a URL caches its resource values.
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size <= maximumFileSize,
              let data = try? Data(contentsOf: url) else { return .empty }
        return decode(data)
    }

    static func decode(_ data: Data) -> CCSwitchAgentMetadata {
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
              supportedSchemas.contains(document.schema) else { return .empty }
        var tools: [String: Tool] = [:]
        for entry in document.tools {
            let alias = clean(entry.provider_alias)
            guard !alias.isEmpty else { continue }
            let model = entry.model_id.map(clean).flatMap { $0.isEmpty ? nil : $0 }
            tools[entry.tool] = Tool(providerAlias: alias, modelID: model)
        }
        var seen = Set<String>()
        var sessions = (document.sessions ?? []).compactMap(session).filter {
            seen.insert($0.tool + "/" + $0.id).inserted
        }
        sessions += openCodeSessions(from: sessions, address: claudeAddress)
        return CCSwitchAgentMetadata(tools: tools, sessions: sessions)
    }

    /// OpenCode has no card of its own in CC Switch. It can use a Claude card:
    /// the address is the one CC Switch wrote into that card's settings file,
    /// and the token stays in CC Switch's token file next to it.
    static func openCodeSessions(from sessions: [Session], address: (String) -> String?) -> [Session] {
        sessions.compactMap { card in
            guard card.tool == "claude", case let .claudeSettings(file, models) = card.target,
                  let origin = address(file),
                  origin.range(of: #"^http://127\.0\.0\.1:[0-9]{1,5}/session/claude/[A-Za-z0-9._-]+\z"#,
                               options: .regularExpression) != nil else { return nil }
            let token = URL(fileURLWithPath: file).deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("agent-session-token").path
            guard isSafePath(token) else { return nil }
            return Session(tool: "opencode", id: card.id, label: card.label,
                           target: .openCodeProvider(baseURL: origin + "/v1", tokenFile: token, models: models))
        }
    }

    /// Only `env.ANTHROPIC_BASE_URL` is read from the card's settings file.
    private static func claudeAddress(_ file: String) -> String? {
        let url = URL(fileURLWithPath: file)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumFileSize,
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let env = json["env"] as? [String: Any] else { return nil }
        return env["ANTHROPIC_BASE_URL"] as? String
    }

    /// These values reach a launch command, so a choice with anything unexpected
    /// in it is left out: the address must be CC Switch's own on this computer.
    private static func session(_ entry: SessionEntry) -> Session? {
        let label = clean(entry.label)
        guard !label.isEmpty, !entry.id.isEmpty else { return nil }
        let builder = PersonalAgentLaunchCommandBuilder()
        let models = (entry.models ?? []).filter(builder.isSafeModelName)
        let target: Session.Target
        switch (entry.tool, entry.kind) {
        case ("claude", "account"):
            guard let directory = entry.config_dir, isSafePath(directory) else { return nil }
            target = .account(configDirectory: directory)
        case ("claude", "claude_settings"):
            guard let file = entry.settings_file, isSafePath(file), !models.isEmpty else { return nil }
            target = .claudeSettings(file: file, models: models)
        case ("codex", "codex_provider"):
            guard let address = entry.base_url, let token = entry.token_file,
                  address.range(
                      of: #"^http://127\.0\.0\.1:[0-9]{1,5}/session/codex/[A-Za-z0-9._-]+/v1\z"#,
                      options: .regularExpression
                  ) != nil,
                  isSafePath(token), !models.isEmpty else { return nil }
            target = .codexProvider(baseURL: address, tokenFile: token, models: models)
        default:
            return nil
        }
        return Session(tool: entry.tool, id: entry.id, label: label, target: target)
    }

    /// Absolute, and free of characters that mean something in a quoted shell or
    /// TOML string.
    private static func isSafePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count > 1 && path.count <= 1024
            && !path.split(separator: "/").contains("..")
            && !path.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                    || "'\"\\".unicodeScalars.contains($0)
            }
    }

    /// The file comes from another app: keep it to one short printable line.
    private static func clean(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }
        let line = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return String(line.prefix(maximumFieldLength))
    }

    private struct Document: Decodable {
        let schema: Int
        let tools: [Entry]
        let sessions: [SessionEntry]?
    }

    private struct SessionEntry: Decodable {
        let tool: String
        let id: String
        let label: String
        let kind: String
        let config_dir: String?
        let settings_file: String?
        let base_url: String?
        let token_file: String?
        let models: [String]?
    }

    private struct Entry: Decodable {
        let tool: String
        let provider_alias: String
        let model_id: String?
    }
}
