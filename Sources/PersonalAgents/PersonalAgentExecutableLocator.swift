import Foundation

/// Looks for an agent CLI in the places a login shell usually finds it.
///
/// The app's own `PATH` is not the login shell's, so a miss here is only a
/// hint: the form warns but still lets the user try to start the agent.
struct PersonalAgentExecutableLocator {
    var searchDirectories: [String]
    var isExecutable: (String) -> Bool

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        isExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        var directories = [
            "\(homeDirectory)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(homeDirectory)/bin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.npm-global/bin",
        ]
        directories += (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        self.searchDirectories = directories.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.isExecutable = isExecutable
    }

    func path(forExecutable name: String) -> String? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        return searchDirectories.lazy
            .map { "\($0)/\(name)" }
            .first(where: isExecutable)
    }

    /// The harnesses the form offers: the configurable ones always, the
    /// plain-launch ones only when their CLI is installed.
    func offeredHarnesses() -> [PersonalAgentHarness] {
        PersonalAgentHarness.configurable
            + ([PersonalAgentHarness.openCode] + PersonalAgentHarness.plainLaunch).filter { path(forExecutable: $0.executableName) != nil }
    }
}
