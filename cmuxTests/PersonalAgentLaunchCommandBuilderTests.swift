import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite struct PersonalAgentLaunchCommandBuilderTests {
    private let builder = PersonalAgentLaunchCommandBuilder(keepsShellAfterExit: false)

    @Test func defaultsProduceTheBareCommand() throws {
        let launch = try builder.launch(for: .init(harnessID: "claude", workingDirectory: "/tmp/project"))
        #expect(launch.command == "claude")
        #expect(launch.environment.isEmpty)
    }

    @Test func claudeOptionsBecomeVerifiedFlags() throws {
        let launch = try builder.launch(for: .init(
            harnessID: "claude",
            name: "Fix login",
            model: "opus[1m]",
            workingDirectory: "/tmp/project",
            permissionMode: "plan",
            effort: "high",
            initialPrompt: "  look at auth.swift  "
        ))
        #expect(launch.command == """
        claude --model 'opus[1m]' --permission-mode plan --effort high \
        --name "$CMUX_PERSONAL_AGENT_NAME" -- "$CMUX_PERSONAL_AGENT_PROMPT"
        """)
        #expect(launch.environment == [
            "CMUX_PERSONAL_AGENT_NAME": "Fix login",
            "CMUX_PERSONAL_AGENT_PROMPT": "look at auth.swift",
        ])
    }

    @Test func codexOptionsUseSandboxAndConfigOverride() throws {
        let launch = try builder.launch(for: .init(
            harnessID: "codex",
            name: "Review PR",
            model: "gpt-5.1-codex",
            workingDirectory: "/tmp/project",
            permissionMode: "read-only",
            effort: "medium",
            initialPrompt: "review the diff"
        ))
        // Codex has no session-name flag, so the name never reaches the CLI.
        #expect(launch.command == """
        codex --model 'gpt-5.1-codex' --sandbox read-only -c model_reasoning_effort=medium \
        -- "$CMUX_PERSONAL_AGENT_PROMPT"
        """)
        #expect(launch.environment == ["CMUX_PERSONAL_AGENT_PROMPT": "review the diff"])
    }

    @Test func freeTextNeverEntersTheCommandString() throws {
        let hostile = "'; rm -rf ~; echo \"$(whoami)\" `id` \\"
        let launch = try builder.launch(for: .init(
            harnessID: "claude",
            name: hostile,
            workingDirectory: "/tmp/project",
            initialPrompt: hostile
        ))
        #expect(!launch.command.contains("rm -rf"))
        #expect(!launch.command.contains("whoami"))
        #expect(launch.environment["CMUX_PERSONAL_AGENT_PROMPT"] == hostile)
        #expect(launch.environment["CMUX_PERSONAL_AGENT_NAME"] == hostile)
    }

    @Test func unsafeModelNamesAreRejected() {
        for model in ["opus; rm -rf ~", "a'b", "$(id)", "-x", "has space", "back\\slash"] {
            #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidModel) {
                try builder.launch(for: .init(harnessID: "claude", model: model, workingDirectory: "/tmp"))
            }
        }
    }

    @Test func permissionBypassAndUnknownValuesAreRejected() {
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.unsupportedPermissionMode) {
            try builder.launch(for: .init(
                harnessID: "claude", workingDirectory: "/tmp", permissionMode: "bypassPermissions"
            ))
        }
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.unsupportedPermissionMode) {
            try builder.launch(for: .init(
                harnessID: "codex", workingDirectory: "/tmp", permissionMode: "danger-full-access"
            ))
        }
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.unsupportedEffort) {
            try builder.launch(for: .init(harnessID: "codex", workingDirectory: "/tmp", effort: "unsupported"))
        }
    }

    @Test func unknownHarnessAndMissingDirectoryAreRejected() {
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.unknownHarness) {
            try builder.launch(for: .init(harnessID: "nope", workingDirectory: "/tmp"))
        }
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.emptyWorkingDirectory) {
            try builder.launch(for: .init(harnessID: "claude", workingDirectory: "  "))
        }
    }

    @Test func plainLaunchHarnessIgnoresOptionsItCannotVerify() throws {
        let launch = try builder.launch(for: .init(
            harnessID: "gemini",
            name: "Scratch",
            model: "gemini-pro",
            workingDirectory: "/tmp",
            permissionMode: "plan",
            effort: "high",
            initialPrompt: "hello"
        ))
        #expect(launch.command == "gemini")
        #expect(launch.environment.isEmpty)
    }

    @Test func shellFallbackKeepsAFailedStartReadable() throws {
        let launch = try PersonalAgentLaunchCommandBuilder().launch(
            for: .init(harnessID: "codex", workingDirectory: "/tmp")
        )
        #expect(launch.command == "codex; exec \"$SHELL\" -l")
    }

    @Test func locatorFindsInstalledHarnessesOnly() {
        let locator = PersonalAgentExecutableLocator(
            environment: ["PATH": "/custom/bin:/opt/homebrew/bin"],
            homeDirectory: "/Users/tester",
            isExecutable: { ["/Users/tester/.local/bin/claude", "/custom/bin/gemini"].contains($0) }
        )
        #expect(locator.path(forExecutable: "claude") == "/Users/tester/.local/bin/claude")
        #expect(locator.path(forExecutable: "gemini") == "/custom/bin/gemini")
        #expect(locator.path(forExecutable: "codex") == nil)
        #expect(locator.path(forExecutable: "../bin/sh") == nil)
        // Configurable harnesses stay listed even when missing, so the form can explain why.
        #expect(locator.offeredHarnesses().map(\.id) == ["claude", "codex", "gemini"])
        #expect(locator.searchDirectories.filter { $0 == "/opt/homebrew/bin" }.count == 1)
    }
}

@Suite struct PersonalModelChoiceTests {
    @Test func localCatalogFiltersUnlistedUnsafeAndDuplicateIDs() {
        let json = """
        {"models":[{"slug":"gpt-demo","visibility":"list","supported_reasoning_levels":[{"effort":"xhigh"},{"effort":"weird"}]},
        {"slug":"gpt-demo","visibility":"list"},{"slug":"internal","visibility":"hide"},
        {"slug":"--flag","visibility":"list"},{"slug":"test; echo","visibility":"list"}]}
        """
        let catalog = PersonalAgentModels(data: Data(json.utf8), filenames: ["work.config.toml", "config.toml", "-bad.config.toml"])
        #expect(catalog.codex == [.init(id: "gpt-demo", efforts: ["xhigh"])])
        #expect(catalog.profiles == ["work"])
        #expect(PersonalAgentModels(data: nil, filenames: []).codex.isEmpty)
        #expect(catalog.choices(for: .claude).contains { $0.id == "sonnet" })
        #expect(PersonalAgentModels.logo(model: "vendor/gemini-test", fallback: nil) == "AgentIcons/Gemini")
    }

    @Test func perSessionOverrideDoesNotChangeDefaults() throws {
        let builder = PersonalAgentLaunchCommandBuilder(keepsShellAfterExit: false)
        let base = PersonalAgentLaunchRequest(harnessID: "codex", workingDirectory: "/tmp")
        var custom = base
        custom.model = "gpt-demo"
        custom.profile = "work"
        custom.effort = "xhigh"
        let launch = try builder.launch(for: custom)
        #expect(launch.command == "codex --profile work --model 'gpt-demo' -c model_reasoning_effort=xhigh")
        #expect(launch.environment.isEmpty)
        let untouched = try builder.launch(for: base)
        #expect(untouched.command == "codex")
        for invalid in ["../other", "-x", "a b", "x;echo"] {
            custom.profile = invalid
            #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidProfile) {
                try builder.launch(for: custom)
            }
        }
    }
}

extension PersonalAgentLaunchCommandBuilderTests {
    private func card(_ tool: String, _ target: CCSwitchAgentMetadata.Session.Target, label: String = "Relay")
        -> CCSwitchAgentMetadata.Session {
        .init(tool: tool, id: "p1", label: label, target: target)
    }

    @Test func aClaudeCardStartsFromItsSettingsFile() throws {
        var request = PersonalAgentLaunchRequest(harnessID: "claude", workingDirectory: "/tmp")
        request.ccSwitch = card("claude", .claudeSettings(file: "/a b/claude-p1.json", models: ["vendor/m", "x"]), label: "OpenRouter")
        // With no model picked, the card's own first model is used.
        #expect(try builder.launch(for: request).command == "claude --settings '/a b/claude-p1.json' --model 'vendor/m'")
        request.model = "openrouter/meta/muse"
        let launch = try builder.launch(for: request)
        #expect(launch.command.hasSuffix("--model 'meta/muse'"))
        #expect(launch.environment.isEmpty)
    }

    /// OpenCode gets the card as a provider in its config variable, with the
    /// token left in CC Switch's file, and a private server that reads it.
    @Test func openCodeUsesACardThroughItsConfigVariable() throws {
        var request = PersonalAgentLaunchRequest(harnessID: "opencode", workingDirectory: "/tmp")
        request.ccSwitch = card("opencode", .openCodeProvider(baseURL: "http://127.0.0.1:15731/session/claude/p1/v1",
            tokenFile: "/h/.cc-switch/agent-session-token", models: ["deepseek/deepseek-v4.1-flash"]), label: "OpenRouter")
        request.model = "openrouter/meta/muse-ember-1.1:free"
        let launch = try builder.launch(for: request)
        #expect(launch.command == "opencode mini --standalone --model 'ccswitch/meta/muse-ember-1.1:free'")
        let config = try #require(launch.environment["OPENCODE_CONFIG_CONTENT"])
        let json = try #require(try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])
        #expect(json["model"] as? String == "ccswitch/meta/muse-ember-1.1:free")
        let provider = try #require((json["provider"] as? [String: Any])?["ccswitch"] as? [String: Any])
        let options = try #require(provider["options"] as? [String: String])
        #expect(options["baseURL"] == "http://127.0.0.1:15731/session/claude/p1/v1")
        #expect(options["apiKey"] == "{file:/h/.cc-switch/agent-session-token}")
        #expect(!config.contains("sk-"))
        // OpenCode replaces `{file:…}` in the raw text before parsing JSON, so
        // the path must not be written with escaped slashes.
        #expect(config.contains("{file:/h/.cc-switch/agent-session-token}"))
    }

    /// Reasoning effort still reaches the CLI when a CC Switch card is chosen.
    @Test func aCardKeepsTheChosenEffort() throws {
        var request = PersonalAgentLaunchRequest(harnessID: "claude", workingDirectory: "/tmp")
        request.ccSwitch = card("claude", .claudeSettings(file: "/s/claude-p1.json", models: ["deepseek/deepseek-v4.1-flash"]), label: "OpenRouter")
        request.effort = "high"
        let command = try builder.launch(for: request).command
        #expect(command.contains("--settings '/s/claude-p1.json'"))
        #expect(command.contains("high"))
    }

    @Test func aCodexCardIsAProviderWhoseTokenStaysInItsFile() throws {
        var request = PersonalAgentLaunchRequest(harnessID: "codex", workingDirectory: "/tmp")
        request.ccSwitch = card("codex", .codexProvider(
            baseURL: "http://127.0.0.1:15731/session/codex/p1/v1", tokenFile: "/h/token", models: ["vendor/m"]
        ))
        #expect(try builder.launch(for: request).command == #"codex -c model_provider=ccswitch_session -c 'model_providers.ccswitch_session={name="CC Switch",base_url="http://127.0.0.1:15731/session/codex/p1/v1",wire_api="responses",auth={command="/bin/cat",args=["/h/token"]}}' --model 'vendor/m'"#)
        request.profile = "work"
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidProfile) { try builder.launch(for: request) }
    }

    /// New Agent runs a login shell that skips `~/.zshrc`, so the CLI the form
    /// found must reach the launch: cmux's wrapper for Claude and Codex, the
    /// command itself for the rest.
    @Test func theDetectedCLIIsUsedWhenTheLoginShellCannotFindIt() throws {
        var located = builder
        located.executablePath = { "/Users/me/.local/bin/" + $0 }
        let claude = try located.launch(for: .init(harnessID: "claude", workingDirectory: "/tmp"))
        #expect(claude.command == "claude")
        #expect(claude.environment["CMUX_CUSTOM_CLAUDE_PATH"] == "/Users/me/.local/bin/claude")
        let codex = try located.launch(for: .init(harnessID: "codex", workingDirectory: "/tmp"))
        #expect(codex.environment["CMUX_CUSTOM_CODEX_PATH"] == "/Users/me/.local/bin/codex")
        let openCode = try located.launch(for: .init(harnessID: "opencode", workingDirectory: "/tmp"))
        #expect(openCode.command == "'/Users/me/.local/bin/opencode'")
        located.executablePath = { _ in "/odd'path/x" }
        #expect(try located.launch(for: .init(harnessID: "opencode", workingDirectory: "/tmp")).command == "opencode")
    }

    @Test func aCardIsRefusedForAnotherTool() {
        for tool in ["codex", "opencode", "gemini"] {
            var request = PersonalAgentLaunchRequest(harnessID: tool, workingDirectory: "/tmp")
            request.ccSwitch = card("claude", .account(configDirectory: "/a"))
            #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidProfile) { try builder.launch(for: request) }
        }
    }

    @Test func anAccountReachesOnlyItsOwnProcessAndNeverFallsBack() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("cmux account " + UUID().uuidString)
        let account = temp.appendingPathComponent("account one")
        try fm.createDirectory(at: account, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let stub = temp.appendingPathComponent("claude")
        try """
        #!/bin/sh
        : > "$MARKER"
        test -z "$ANTHROPIC_AUTH_TOKEN$ANTHROPIC_BASE_URL$CLAUDE_CODE_OAUTH_TOKEN" || exit 2
        test "$CLAUDE_CONFIG_DIR" = "$EXPECTED" || exit 3
        test "$2" = '$(false)' || exit 5
        """.write(to: stub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let marker = temp.appendingPathComponent("started")

        func run(_ directory: String) throws -> Int32 {
            var request = PersonalAgentLaunchRequest(harnessID: "claude", workingDirectory: temp.path, initialPrompt: "$(false)")
            request.ccSwitch = card("claude", .account(configDirectory: directory))
            let launch = try builder.launch(for: request)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-fc", launch.command]
            process.environment = launch.environment.merging([
                "PATH": temp.path + ":/bin:/usr/bin", "ANTHROPIC_AUTH_TOKEN": "fake", "ANTHROPIC_BASE_URL": "fake",
                "CLAUDE_CODE_OAUTH_TOKEN": "fake", "CLAUDE_CONFIG_DIR": "other",
                "EXPECTED": directory, "MARKER": marker.path,
            ]) { _, new in new }
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }

        #expect(try run(account.path) == 0)
        #expect(fm.fileExists(atPath: marker.path))
        try fm.removeItem(at: marker)
        #expect(try run(temp.path + "/gone") == 1)
        #expect(!fm.fileExists(atPath: marker.path))
    }
}

@Suite struct PersonalStudioTests {
    private let builder = PersonalAgentLaunchCommandBuilder(keepsShellAfterExit: false)

    @Test func interactiveOpenCodeKeepsPromptOutOfCommand() throws {
        var request = PersonalAgentLaunchRequest(harnessID: "opencode", workingDirectory: "/tmp")
        #expect(try builder.launch(for: request).command == "opencode")
        request.model = "opencode/deepseek-v4.1-flash-free"
        request.initialPrompt = "--auto $(echo no)"
        let launch = try builder.launch(for: request)
        #expect(launch.command == "opencode mini --model 'opencode/deepseek-v4.1-flash-free' --prompt \"$CMUX_PERSONAL_AGENT_PROMPT\"")
        #expect(launch.environment[PersonalAgentLaunchCommandBuilder.promptVariable] == request.initialPrompt)
        request.model = "bad"
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidModel) { try builder.launch(for: request) }
    }

    @Test func openRouterModelNamesAreForOpenCodeOnly() throws {
        for tool in ["claude", "codex", "opencode"] {
            let request = PersonalAgentLaunchRequest(harnessID: tool, useOpenRouter: true,
                model: "openrouter/meta/muse-ember-1.1:free", workingDirectory: "/tmp")
            if tool == "opencode" {
                let launch = try builder.launch(for: request)
                #expect(launch.environment.isEmpty)
                #expect(launch.command.contains("'openrouter/meta/muse-ember-1.1:free'"))
            } else {
                #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidModel) { try builder.launch(for: request) }
            }
        }
    }

    @Test func multipleSessionsAreDeduplicatedAndValidatedBeforeLaunch() throws {
        let request = PersonalAgentLaunchRequest(harnessID: "claude", model: "opus", workingDirectory: "/tmp", effort: "high")
        let batch = try request.expanded(with: ["sonnet", "opus", " haiku "])
        #expect(batch.map(\.model) == ["opus", "sonnet", "haiku"])
        #expect(batch.allSatisfy { $0.effort.isEmpty })
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidModel) { try request.expanded(with: ["a", "b", "c", "d"]) }
        #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidModel) { try request.expanded(with: ["bad;exit"]) }
    }

    @Test func catalogsIncludeNewModelsButRejectUnsafeIDs() throws {
        let json = #"{"catalog":{"surface":"cc","config":{"models":[{"id":"claude-new"},{"id":"claude-new"},{"id":"claude-;bad"}]}}}"#
        #expect(PersonalAgentModels.claudeModels(Data(json.utf8)) == ["claude-new"])
        let router = #"{"data":[{"id":"vendor/new","supported_parameters":["tools"],"pricing":{"prompt":"0","completion":"0"}},{"id":"vendor/no-tools","pricing":{"prompt":"0","completion":"0"}}]}"#
        let list = try JSONDecoder().decode(PersonalRouterCatalog.self, from: Data(router.utf8))
        #expect(list.prices() == ["openrouter/vendor/new": "FREE"])
    }

    @MainActor @Test func organizeSkipsProtectedRowsAndKeepsAnExistingAnchor() {
        typealias Row = PersonalWorkspaceOrganizer.Row
        func row(_ priority: Int, _ skip: Bool = false, _ group: UUID? = nil) -> Row {
            Row(id: UUID(), directory: "/tmp/project", group: group, protected: skip, title: "x", custom: nil, priority: priority)
        }
        let a = row(4), b = row(2), c = row(0)
        let plans = PersonalWorkspaceOrganizer.plans([b, row(2, true), a, row(3, false, UUID()), c])
        #expect(plans.count == 1)
        #expect(plans.first?.members == [a, c, b])
        #expect(PersonalWorkspaceOrganizer.plans([a]).isEmpty)
    }
}
