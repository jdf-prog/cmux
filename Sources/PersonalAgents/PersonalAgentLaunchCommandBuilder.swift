import Foundation

/// Turns a ``PersonalAgentLaunchRequest`` into the command a new terminal runs.
///
/// The command is a shell string because that is what a terminal surface
/// accepts, so nothing the user typed is ever spliced into it. Free text
/// (session name, first prompt) travels in environment variables and is
/// referenced as `"$VAR"`, which every supported login shell expands to exactly
/// one argument. The model name must match a conservative character set and is
/// single-quoted. Permission mode and effort must be values the harness lists.
struct PersonalAgentLaunchCommandBuilder {
    struct Launch: Equatable {
        let command: String
        let environment: [String: String]
    }

    enum Failure: Error, Equatable {
        case unknownHarness
        case emptyWorkingDirectory
        case invalidModel
        case invalidProfile
        case unsupportedPermissionMode
        case unsupportedEffort
    }

    static let nameVariable = "CMUX_PERSONAL_AGENT_NAME"
    static let promptVariable = "CMUX_PERSONAL_AGENT_PROMPT"

    /// When true the terminal drops to a login shell after the agent exits, so
    /// a failed start stays readable instead of closing the session.
    var keepsShellAfterExit = true

    /// Where the CLI is installed, as the form found it. The login shell that
    /// runs the command does not read `~/.zshrc`, so a CLI that only `.zshrc`
    /// puts on `PATH` (often `~/.local/bin`) is otherwise not found.
    var executablePath: (String) -> String? = { _ in nil }

    func launch(for request: PersonalAgentLaunchRequest) throws -> Launch {
        guard let harness = PersonalAgentHarness.harness(id: request.harnessID) else {
            throw Failure.unknownHarness
        }
        guard !trimmed(request.workingDirectory).isEmpty else {
            throw Failure.emptyWorkingDirectory
        }

        var words = [harness.executableName]
        var environment: [String: String] = [:]

        if !request.profile.isEmpty {
            guard harness.id == "codex", PersonalAgentModels.validProfile(request.profile) else {
                throw Failure.invalidProfile
            }
            words += ["--profile", request.profile]
        }

        var model = trimmed(request.model)
        let openCode = harness.id == "opencode"
        if request.useOpenRouter {
            guard openCode, request.ccSwitch == nil, model.hasPrefix("openrouter/"),
                  model.split(separator: "/").count >= 3,
                  !model.contains("//"), !model.hasSuffix("/") else { throw Failure.invalidModel }
        }
        var accountDirectory: String?
        var openCodeProvider: (baseURL: String, tokenFile: String, label: String)?
        if let card = request.ccSwitch {
            guard card.tool == harness.id, request.profile.isEmpty else { throw Failure.invalidProfile }
            switch card.target {
            case let .account(directory):
                accountDirectory = directory
            case let .claudeSettings(file, _):
                // A file, not environment variables: the user's settings.json
                // outranks those, so a later global switch would redirect the
                // session. It also keeps the choice when the session resumes.
                words += ["--settings", "'\(file)'"]
            case let .codexProvider(baseURL, tokenFile, _):
                // Codex runs `cat` for the token, so it never enters argv.
                words += [
                    "-c", "model_provider=ccswitch_session",
                    "-c", """
                    'model_providers.ccswitch_session={name="CC Switch",base_url="\(baseURL)",\
                    wire_api="responses",auth={command="/bin/cat",args=["\(tokenFile)"]}}'
                    """,
                ]
            case let .openCodeProvider(baseURL, tokenFile, _):
                openCodeProvider = (baseURL, tokenFile, card.label)
            }
            if model.isEmpty {
                model = card.models.first ?? ""
            } else if card.usesOpenRouterNames, model.hasPrefix("openrouter/") {
                model = String(model.dropFirst("openrouter/".count))
            }
        }
        if let provider = openCodeProvider, !model.isEmpty {
            // OpenCode reads its provider from this variable. The token stays in
            // CC Switch's file: OpenCode substitutes `{file:…}` itself, in the
            // raw text before parsing, so slashes must not be escaped.
            let config: [String: Any] = [
                "model": "ccswitch/" + model,
                "provider": ["ccswitch": [
                    "npm": "@ai-sdk/anthropic",
                    "name": "CC Switch · " + provider.label,
                    "options": ["baseURL": provider.baseURL, "apiKey": "{file:\(provider.tokenFile)}"],
                    "models": [model: [String: Any]()],
                ]],
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]) else {
                throw Failure.invalidModel
            }
            environment["OPENCODE_CONFIG_CONTENT"] = String(decoding: data, as: UTF8.self)
            model = "ccswitch/" + model
        }
        if openCode && !model.isEmpty {
            guard model.split(separator: "/", omittingEmptySubsequences: false).count >= 2,
                  !model.hasPrefix("/"), !model.hasSuffix("/"), !model.contains("//") else { throw Failure.invalidModel }
            words.append("mini")
            // The shared background service would not see this launch's provider.
            if openCodeProvider != nil { words.append("--standalone") }
        }
        if !model.isEmpty, let flag = harness.modelFlag {
            guard isSafeModelName(model) else { throw Failure.invalidModel }
            words += [flag, "'\(model)'"]
        }

        let permissionMode = trimmed(request.permissionMode)
        if !permissionMode.isEmpty, let flag = harness.permissionFlag {
            guard harness.permissionModes.contains(permissionMode) else {
                throw Failure.unsupportedPermissionMode
            }
            words += [flag, permissionMode]
        }

        let effort = trimmed(request.effort)
        if !effort.isEmpty, !harness.effortArguments.isEmpty {
            guard harness.effortLevels.contains(effort) else {
                throw Failure.unsupportedEffort
            }
            words += harness.effortArguments.map { $0.replacingOccurrences(of: "%@", with: effort) }
        }

        let name = trimmed(request.name)
        if !name.isEmpty, let flag = harness.sessionNameFlag {
            environment[Self.nameVariable] = name
            words += [flag, "\"$\(Self.nameVariable)\""]
        }

        let prompt = request.initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty, harness.acceptsInitialPrompt {
            environment[Self.promptVariable] = prompt
            // `--` keeps a prompt that starts with a dash from parsing as a flag.
            words += [openCode ? "--prompt" : "--", "\"$\(Self.promptVariable)\""]
        }

        if let path = executablePath(harness.executableName), path.hasPrefix("/"), !path.contains("'") {
            switch harness.id {
            // cmux's wrapper adds its hooks, then runs the CLI it is given here.
            case "claude": environment["CMUX_CUSTOM_CLAUDE_PATH"] = path
            case "codex": environment["CMUX_CUSTOM_CODEX_PATH"] = path
            default: words[0] = "'\(path)'"
            }
        }

        var command = words.joined(separator: " ")
        if let accountDirectory {
            // Run after login profiles, in the agent process only. A missing
            // directory must never start an agent with the default account.
            let script = """
            [[ -d "$1" ]] || { print -u2 "CC Switch account ?: $1"; exit 1; }
            unset -m "ANTHROPIC_*" "CLAUDE_CODE_USE_*" "CLAUDE_CODE_OAUTH_*"
            unset CLAUDE_SECURESTORAGE_CONFIG_DIR CLAUDECODE CLAUDE_CODE_ENTRYPOINT
            export CLAUDE_CONFIG_DIR="$1"
            shift
            exec "$@"
            """
            command = "/bin/zsh -fc '\(script)' cmux '\(accountDirectory)' " + command
        }
        if keepsShellAfterExit {
            command += "; exec \"$SHELL\" -l"
        }
        return Launch(command: command, environment: environment)
    }

    /// Letters, digits and the punctuation model identifiers use
    /// (`claude-opus-4-1`, `gpt-5.1-codex`, `opus[1m]`, `openrouter/x:free`).
    func isSafeModelName(_ model: String) -> Bool {
        guard !model.isEmpty, model.count <= 128, !model.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:/[]@"
        )
        return model.unicodeScalars.allSatisfy(allowed.contains)
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
