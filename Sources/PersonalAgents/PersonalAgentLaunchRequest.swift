import Foundation

/// What the New Agent form collected. Empty strings mean "use the CLI default".
struct PersonalAgentLaunchRequest: Equatable, Sendable {
    var harnessID: String
    /// Session name shown in the sidebar row.
    var name: String = ""
    var model: String = ""
    var workingDirectory: String
    var profile: String = ""
    var permissionMode: String = ""
    var effort: String = ""
    var initialPrompt: String = ""
}
