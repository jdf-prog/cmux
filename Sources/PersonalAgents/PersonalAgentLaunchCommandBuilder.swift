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

    var loginRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cmux-agent-logins")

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

        let model = trimmed(request.model)
        let openCode = harness.id == "opencode"
        if request.useOpenRouter {
            guard ["opencode", "claude", "codex"].contains(harness.id),
                  request.profile.isEmpty, request.loginSlot.isEmpty,
                  model.hasPrefix("openrouter/"), model.split(separator: "/").count >= 3,
                  !model.contains("//"), !model.hasSuffix("/") else { throw Failure.invalidModel }
            if harness.id == "codex" {
                words += ["-c", "model_provider=cmux_router",
                          "-c", "model_providers.cmux_router.name=OpenRouter",
                          "-c", "model_providers.cmux_router.base_url=https://openrouter.ai/api/v1",
                          "-c", "model_providers.cmux_router.env_key=OPENROUTER_API_KEY",
                          "-c", "model_providers.cmux_router.wire_api=responses"]
            }
        }
        if openCode && !model.isEmpty {
            guard model.split(separator: "/", omittingEmptySubsequences: false).count >= 2,
                  !model.hasPrefix("/"), !model.hasSuffix("/"), !model.contains("//") else { throw Failure.invalidModel }
            words.append("mini")
        }
        if !model.isEmpty, let flag = harness.modelFlag {
            guard isSafeModelName(model) else { throw Failure.invalidModel }
            let routed = request.useOpenRouter && !openCode ? String(model.dropFirst("openrouter/".count)) : model
            words += [flag, "'\(routed)'"]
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

        var command = words.joined(separator: " ")
        if request.useOpenRouter && !openCode {
            // Resolve in the child after login. Never put the key in launch metadata or argv.
            let setup = harness.id == "claude" ? """
            unset -m "ANTHROPIC_*" "CLAUDE_CODE_USE_*" "CLAUDE_CODE_OAUTH_*"
            export ANTHROPIC_API_KEY="" ANTHROPIC_AUTH_TOKEN="$OPENROUTER_API_KEY"
            export ANTHROPIC_BASE_URL=https://openrouter.ai/api
            export ANTHROPIC_MODEL="$1" ANTHROPIC_DEFAULT_HAIKU_MODEL="$1" ANTHROPIC_DEFAULT_SONNET_MODEL="$1" ANTHROPIC_DEFAULT_OPUS_MODEL="$1"
            """ : "unset OPENAI_API_KEY OPENAI_BASE_URL CODEX_API_KEY"
            let script = """
            [[ -n "$OPENROUTER_API_KEY" ]] || { print -u2 "OPENROUTER_API_KEY ?"; exit 2; }
            \(setup)
            shift
            exec "$@"
            """
            let id = model.dropFirst("openrouter/".count)
            command = "/bin/zsh -fc '\(script)' cmux '\(id)' " + command
        }
        if !request.loginSlot.isEmpty {
            guard ["claude", "codex"].contains(harness.id),
                  PersonalAgentLaunchRequest.loginSlots.contains(request.loginSlot),
                  request.profile.isEmpty else { throw Failure.invalidProfile }
            let slot = harness.id + "-" + request.loginSlot
            // Run after login profiles, in the agent process only. Never let a
            // failed directory setup start an agent with the default account.
            let script = """
            umask 077
            root=$1
            [[ "$root" == /* && "$root" != / ]] || exit 1
            dir=$root/$2
            shift 2
            for folder in "$root" "$dir"; do
                [[ ! -L "$folder" ]] || exit 1
                [[ -d "$folder" ]] || /bin/mkdir -m 700 "$folder" || [[ -d "$folder" ]] || exit 1
                [[ -O "$folder" && ! -L "$folder" ]] || exit 1
            done
            unset -m "ANTHROPIC_*" "CLAUDE_CODE_USE_*" "CLAUDE_CODE_OAUTH_*" "OPENAI_*" "AZURE_OPENAI_*"
            unset CLAUDE_CONFIG_DIR CLAUDE_SECURESTORAGE_CONFIG_DIR CLAUDECODE CLAUDE_CODE_ENTRYPOINT CODEX_HOME CODEX_API_KEY CODEX_ACCESS_TOKEN
            export \(harness.id == "claude" ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME")="$dir"
            exec "$@"
            """
            environment["CMUX_AGENT_LOGIN_ROOT"] = loginRoot.path
            command = "/bin/zsh -fc '\(script)' cmux \"$CMUX_AGENT_LOGIN_ROOT\" \(slot) " + command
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
