import Foundation

/// What the New Agent form collected. Empty strings mean "use the CLI default".
struct PersonalAgentLaunchRequest: Equatable, Sendable {
    var harnessID: String
    /// OpenCode only: list its OpenRouter models.
    var useOpenRouter = false
    /// The CC Switch card this session uses. Nil follows the global selection.
    var ccSwitch: CCSwitchAgentMetadata.Session? = nil
    /// Session name shown in the sidebar row.
    var name: String = ""
    var model: String = ""
    var workingDirectory: String
    var profile: String = ""
    var destination: PersonalAgentDestination? = nil
    var permissionMode: String = ""
    var effort: String = ""
    var initialPrompt: String = ""
}

/// The sheet owns its selection. Cancel must never create or select a group.
struct PersonalAgentDestination: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case ungrouped
        case group(UUID)
        case noFolder
    }

    let name: String
    let directory: String
    let target: Target
}

extension PersonalAgentLaunchRequest {
    /// Validate the whole selection before creating the first workspace.
    func expanded(with others: [String]) throws -> [Self] {
        var seen = Set<String>()
        let builder = PersonalAgentLaunchCommandBuilder()
        let ids = ([model] + others).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { seen.insert($0).inserted }
        guard ids.count <= 4, ids.count == 1 || !ids.contains("") else {
            throw PersonalAgentLaunchCommandBuilder.Failure.invalidModel
        }
        return try ids.map { id in
            var item = self
            item.model = id
            if ids.count > 1 {
                item.effort = ""
                let label = id.split(separator: "/").last.map(String.init) ?? id
                item.name = name.isEmpty ? label : name + " · " + label
            }
            _ = try builder.launch(for: item)
            return item
        }
    }
}
