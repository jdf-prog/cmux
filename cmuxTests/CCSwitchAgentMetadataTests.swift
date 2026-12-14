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

    @Test func aFileFromANewerSchemaIsTreatedAsNoInformation() {
        let metadata = decode("""
        {"schema":2,"tools":[{"tool":"claude","provider_alias":"Relay A","model_id":"m"}]}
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
