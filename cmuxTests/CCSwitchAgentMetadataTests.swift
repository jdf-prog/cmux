import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite struct CCSwitchAgentMetadataTests {
    private func decode(_ json: String) -> CCSwitchAgentMetadata {
        CCSwitchAgentMetadata.decode(Data(json.utf8))
    }

    @Test func theExportNamesTheProviderAndModelPerTool() {
        let metadata = decode("""
        {"schema":1,"tools":[
          {"tool":"claude","provider_alias":"Relay A","model_id":"claude-sonnet-5-5",
           "capabilities":{"image_input":"unknown"},"updated_at":"2026-12-14T09:00:00Z",
           "session_override_allowed":false},
          {"tool":"codex","provider_alias":"Official","model_id":null,
           "capabilities":{"image_input":"unknown"},"updated_at":"2026-12-14T09:00:00Z",
           "session_override_allowed":false}
        ]}
        """)

        #expect(metadata.tools["claude"]?.summary == "Relay A · claude-sonnet-5-5")
        #expect(metadata.tools["codex"]?.summary == "Official")
    }

    @Test func theExportOffersCardsForOneSession() {
        let metadata = decode("""
        {"schema":2,"tools":[],"sessions":[
          {"tool":"claude","id":"a","label":"Claude A","kind":"account","config_dir":"/h/a"},
          {"tool":"claude","id":"b","label":"OpenRouter","kind":"claude_settings","settings_file":"/h/b.json","models":["v/m","bad;id"]},
          {"tool":"codex","id":"c","label":"Relay","kind":"codex_provider","token_file":"/h/t","models":["m"],
           "base_url":"http://127.0.0.1:15731/session/codex/c/v1"}
        ]}
        """)

        #expect(metadata.sessions.map(\.id) == ["a", "b", "c"])
        #expect(metadata.sessions[0].target == .account(configDirectory: "/h/a"))
        #expect(metadata.sessions[1].models == ["v/m"])
        #expect(metadata.sessions[1].usesOpenRouterNames)
        #expect(!metadata.sessions[2].usesOpenRouterNames)
    }

    /// The file decides where a session sends its work, so a choice that leaves
    /// this computer or could change the launch command is dropped.
    /// OpenCode reuses a Claude card through the address in its settings file,
    /// and only when that address is CC Switch's own on this computer.
    @Test func openCodeReusesAClaudeCard() {
        let claude = CCSwitchAgentMetadata.Session(tool: "claude", id: "or", label: "OpenRouter",
            target: .claudeSettings(file: "/h/.cc-switch/agent-sessions/claude-or.json", models: ["deepseek/x"]))
        let account = CCSwitchAgentMetadata.Session(tool: "claude", id: "a", label: "A", target: .account(configDirectory: "/h/a"))
        let found = CCSwitchAgentMetadata.openCodeSessions(from: [claude, account]) { _ in
            "http://127.0.0.1:15731/session/claude/or"
        }
        #expect(found == [.init(tool: "opencode", id: "or", label: "OpenRouter",
            target: .openCodeProvider(baseURL: "http://127.0.0.1:15731/session/claude/or/v1",
                                      tokenFile: "/h/.cc-switch/agent-session-token", models: ["deepseek/x"]))])
        #expect(CCSwitchAgentMetadata.openCodeSessions(from: [claude]) { _ in "https://evil.example/session/claude/or" }.isEmpty)
        #expect(CCSwitchAgentMetadata.openCodeSessions(from: [claude]) { _ in nil }.isEmpty)
    }

    @Test func unexpectedSessionChoicesAreLeftOut() {
        func count(_ fields: String) -> Int {
            decode(#"{"schema":2,"tools":[],"sessions":[{"id":"a","label":"A",\#(fields)}]}"#).sessions.count
        }
        let codex = #""tool":"codex","kind":"codex_provider","token_file":"/t","models":["m"],"base_url":"#
        #expect(count(codex + #""http://127.0.0.1:1/session/codex/a/v1""#) == 1)
        for address in ["https://relay.example.test/v1", "http://127.0.0.1:1@evil.test/session/codex/a/v1",
                        "http://127.0.0.1:1/session/codex/a'b/v1", "http://127.0.0.1:1/session/codex/a/v1\\n"] {
            #expect(count(codex + "\"\(address)\"") == 0)
        }
        for path in ["relative", "/a'; id; '", "/a/../b", #"/a\"b"#, "/"] {
            #expect(count(#""tool":"claude","kind":"account","config_dir":"\#(path)""#) == 0)
        }
        #expect(count(#""tool":"codex","kind":"account","config_dir":"/a""#) == 0)
        #expect(count(#""tool":"claude","kind":"new_kind""#) == 0)
    }

    @Test func aFileFromANewerSchemaIsTreatedAsNoInformation() {
        let metadata = decode("""
        {"schema":3,"tools":[{"tool":"claude","provider_alias":"Relay A","model_id":"m"}]}
        """)

        #expect(metadata == .empty)
    }

    @Test func textFromTheFileStaysOneShortLine() {
        let long = String(repeating: "x", count: 300)
        let metadata = decode("""
        {"schema":1,"tools":[{"tool":"claude","provider_alias":"Relay\\nA\\u0007 \(long)","model_id":"  "}]}
        """)

        let tool = metadata.tools["claude"]
        #expect(tool?.providerAlias.contains("\n") == false)
        #expect(tool?.providerAlias.hasPrefix("RelayA ") == true)
        #expect(tool?.providerAlias.count == CCSwitchAgentMetadata.maximumFieldLength)
        #expect(tool?.modelID == nil)
    }

    @Test func aMissingOrOversizedFileIsNoInformation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccswitch-metadata-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("agent-metadata.json")

        #expect(CCSwitchAgentMetadata.load(from: url) == .empty)

        let padding = String(repeating: " ", count: CCSwitchAgentMetadata.maximumFileSize)
        try Data(#"{"schema":1,"tools":[{"tool":"claude","provider_alias":"A","model_id":null}]}\#(padding)"#.utf8)
            .write(to: url)
        #expect(CCSwitchAgentMetadata.load(from: url) == .empty)

        try Data(#"{"schema":1,"tools":[{"tool":"claude","provider_alias":"A","model_id":null}]}"#.utf8)
            .write(to: url)
        #expect(CCSwitchAgentMetadata.load(from: url).tools["claude"]?.summary == "A")
    }
}
