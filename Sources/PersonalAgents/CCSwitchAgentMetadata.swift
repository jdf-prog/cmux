import Foundation

/// What CC Switch says each agent CLI currently uses, from the read-only file
/// it writes when the user turns that on (`agent-metadata.json`).
///
/// This is display information only. CC Switch changes one selection per tool
/// for the whole machine, so nothing here describes or isolates a single
/// session. Only the fields below are decoded; anything else in the file is
/// ignored and never kept.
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

    /// Keyed by harness id ("claude", "codex").
    let tools: [String: Tool]

    static let empty = CCSwitchAgentMetadata(tools: [:])
    static let supportedSchema = 1
    static let maximumFileSize = 64 * 1024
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
              document.schema == supportedSchema else { return .empty }
        var tools: [String: Tool] = [:]
        for entry in document.tools {
            let alias = clean(entry.provider_alias)
            guard !alias.isEmpty else { continue }
            let model = entry.model_id.map(clean).flatMap { $0.isEmpty ? nil : $0 }
            tools[entry.tool] = Tool(providerAlias: alias, modelID: model)
        }
        return CCSwitchAgentMetadata(tools: tools)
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
    }

    private struct Entry: Decodable {
        let tool: String
        let provider_alias: String
        let model_id: String?
    }
}
