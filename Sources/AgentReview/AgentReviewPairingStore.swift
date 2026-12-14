import Foundation

/// Keeps review pairings in one small JSON file so they outlive a restart.
///
/// A nil URL keeps them in memory only, which is what automated tests use.
struct AgentReviewPairingStore: Sendable {
    var fileURL: URL?

    /// A per-install file next to the agent message journal.
    static func defaultFileURL(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isRunningUnderAutomatedTests: Bool = SessionRestorePolicy.isRunningUnderAutomatedTests()
    ) -> URL? {
        guard !isRunningUnderAutomatedTests,
              let messages = AgentMessageCenter.defaultFileURL(
                  bundleIdentifier: bundleIdentifier,
                  isRunningUnderAutomatedTests: false
              ) else { return nil }
        let name = messages.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "agent-messages-", with: "agent-review-pairings-")
        return messages.deletingLastPathComponent().appendingPathComponent("\(name).json")
    }

    func load() -> [AgentReviewPairing] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([AgentReviewPairing].self, from: data)) ?? []
    }

    func save(_ pairings: [AgentReviewPairing]) {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(pairings) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
