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
    @Test func separateLoginRejectsInvalidSlotsAndGlobalProfiles() {
        for (tool, slot, profile) in [("codex", "../A", ""), ("claude", "A;id", ""), ("codex", "B", "work"), ("pi", "A", "")] {
            #expect(throws: PersonalAgentLaunchCommandBuilder.Failure.invalidProfile) {
                try builder.launch(for: .init(harnessID: tool, workingDirectory: "/tmp", loginSlot: slot, profile: profile))
            }
        }
    }

    @Test func loginSlotsReachOnlyTheirOwnCLI() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("cmux login " + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        var isolated = builder
        isolated.loginRoot = temp.appendingPathComponent("logins")
        for tool in ["claude", "codex"] {
            let stub = temp.appendingPathComponent(tool)
            let script = """
            #!/bin/sh
            test -z "$ANTHROPIC_AUTH_TOKEN$OPENAI_API_KEY$CLAUDE_CODE_OAUTH_TOKEN" || exit 2
            test "$CLAUDE_CONFIG_DIR$CODEX_HOME" = "$EXPECTED" || exit 3
            test -d "$EXPECTED" || exit 4
            test "$2" = '$(false)' || exit 5
            """
            try script.write(to: stub, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
            for slot in ["A", "B", "A"] {
                let launch = try isolated.launch(for: .init(
                    harnessID: tool, workingDirectory: temp.path, loginSlot: slot, initialPrompt: "$(false)"
                ))
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-fc", launch.command]
                process.environment = launch.environment.merging([
                    "PATH": temp.path + ":/bin:/usr/bin", "ANTHROPIC_AUTH_TOKEN": "fake", "OPENAI_API_KEY": "fake",
                    "CLAUDE_CODE_OAUTH_TOKEN": "fake", "CLAUDE_CONFIG_DIR": "other", "CODEX_HOME": "other",
                    "EXPECTED": isolated.loginRoot.path + "/" + tool + "-" + slot
                ]) { _, new in new }
                try process.run()
                process.waitUntilExit()
                #expect(process.terminationStatus == 0)
            }
        }
    }
}
