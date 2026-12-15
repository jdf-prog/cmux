import Foundation

/// What the New Agent form collected. Empty strings mean "use the CLI default".
struct PersonalAgentLaunchRequest: Equatable, Sendable {
    var harnessID: String
    /// Session name shown in the sidebar row.
    var name: String = ""
    var model: String = ""
    var workingDirectory: String
    static let loginSlots = ["A", "B", "C"]
    var loginSlot: String = ""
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
