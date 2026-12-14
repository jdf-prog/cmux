import CmuxFoundation
import Foundation

/// Captures the exact state of a worker's directory as an immutable version.
///
/// `HEAD` does not describe uncommitted work, so a checkpoint is a commit
/// object built from the working tree through a throwaway index. Only files
/// git already tracks go in unless the caller asks for untracked ones too: an
/// untracked file is where a stray secret or scratch note usually lives. The
/// worker's own index, working tree, branches and stash are never touched;
/// the only writes are new objects and one ref under `refs/cmux/review/`
/// that keeps the snapshot from being garbage collected. Identical content
/// yields the identical commit id, which is how "nothing changed" is known.
struct AgentReviewSnapshotter: Sendable {
    struct Snapshot: Equatable, Sendable {
        var version: String
        var baseVersion: String?
        var isImmutable: Bool
        /// Top of the repository, when there is one.
        var root: String?
        var scope = Scope()
    }

    /// What a snapshot would hand to a reviewer, counted before it is sent.
    struct Scope: Equatable, Sendable {
        /// Tracked files that differ from `HEAD`, plus untracked ones when included.
        var changedFiles = 0
        /// Untracked, unignored files that are not part of the version.
        var untrackedLeftOut = 0
        /// Included files whose names look like credentials. A hint, not a scan.
        var sensitiveFiles: [String] = []
    }

    var commands: any CommandRunning = CommandRunner()
    var temporaryDirectory: String = NSTemporaryDirectory()
    var now: @Sendable () -> Date = { Date() }
    var timeout: TimeInterval = 60

    func snapshot(directory: String, includeUntracked: Bool = false) async -> Snapshot {
        guard let root = await git(directory, ["rev-parse", "--show-toplevel"]) else {
            return unversioned(root: nil)
        }
        let scope = await scope(root: root, includeUntracked: includeUntracked)
        let head = await git(root, ["rev-parse", "--verify", "--quiet", "HEAD"])
        let index = (temporaryDirectory as NSString)
            .appendingPathComponent("cmux-review-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: index) }
        let scratch = ["GIT_INDEX_FILE=\(index)"]

        if head != nil, await git(root, ["read-tree", "HEAD"], environment: scratch) == nil {
            return unversioned(root: root)
        }
        guard await git(root, ["add", includeUntracked ? "--all" : "--update"], environment: scratch) != nil,
              let tree = await git(root, ["write-tree"], environment: scratch) else {
            return unversioned(root: root)
        }
        if let head, await git(root, ["rev-parse", "HEAD^{tree}"]) == tree {
            // Nothing uncommitted: the commit itself is the immutable version.
            return Snapshot(version: head, baseVersion: head, isImmutable: true, root: root, scope: scope)
        }
        // A fixed identity and date make the commit id a function of content alone.
        let identity = [
            "GIT_AUTHOR_NAME=cmux review", "GIT_AUTHOR_EMAIL=review@cmux.invalid",
            "GIT_COMMITTER_NAME=cmux review", "GIT_COMMITTER_EMAIL=review@cmux.invalid",
            "GIT_AUTHOR_DATE=2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE=2000-01-01T00:00:00Z",
        ]
        var arguments = ["commit-tree", tree, "-m", "cmux review snapshot"]
        if let head { arguments += ["-p", head] }
        guard let commit = await git(root, arguments, environment: identity),
              await git(root, ["update-ref", "refs/cmux/review/\(commit)", commit]) != nil else {
            return unversioned(root: root)
        }
        return Snapshot(version: commit, baseVersion: head, isImmutable: true, root: root, scope: scope)
    }

    /// Counts what a snapshot of `directory` would contain, without writing anything.
    func scope(directory: String, includeUntracked: Bool) async -> Scope {
        guard let root = await git(directory, ["rev-parse", "--show-toplevel"]) else { return Scope() }
        return await scope(root: root, includeUntracked: includeUntracked)
    }

    private func scope(root: String, includeUntracked: Bool) async -> Scope {
        // Not trimmed: a line starts with its two status letters, and one may be a space.
        let status = await git(root, ["status", "--porcelain=v1", "--untracked-files=all"], trims: false) ?? ""
        var tracked: [String] = []
        var untracked: [String] = []
        for entry in status.split(separator: "\n", omittingEmptySubsequences: true) where entry.count > 3 {
            // A rename reads `old -> new`; the new name is the one in the version.
            let path = String(entry.dropFirst(3)).components(separatedBy: " -> ").last ?? ""
            if entry.hasPrefix("??") { untracked.append(path) } else { tracked.append(path) }
        }
        let included = includeUntracked ? tracked + untracked : tracked
        return Scope(
            changedFiles: included.count,
            untrackedLeftOut: includeUntracked ? 0 : untracked.count,
            sensitiveFiles: Self.sensitive(included)
        )
    }

    /// File names that usually hold credentials, at most five of them.
    static func sensitive(_ paths: [String]) -> [String] {
        let extensions: Set<String> = ["pem", "key", "p12", "pfx", "keystore", "jks"]
        let fragments = ["secret", "credential", "token", "password", "id_rsa", "id_ed25519", ".npmrc", ".netrc", ".pgpass"]
        return Array(paths.filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            return name.hasPrefix(".env")
                || extensions.contains((name as NSString).pathExtension)
                || fragments.contains { name.contains($0) }
        }.prefix(5))
    }

    /// Top of the git repository containing `directory`, or nil outside one.
    func repositoryRoot(directory: String) async -> String? {
        await git(directory, ["rev-parse", "--show-toplevel"])
    }

    private func unversioned(root: String?) -> Snapshot {
        let stamp = ISO8601DateFormatter().string(from: now())
        return Snapshot(version: "unversioned-\(stamp)", baseVersion: nil, isImmutable: false, root: root)
    }

    /// Trimmed standard output of a git command that succeeded, else nil.
    private func git(
        _ directory: String, _ arguments: [String], environment: [String] = [], trims: Bool = true
    ) async -> String? {
        let result = await commands.run(
            directory: directory,
            executable: "/usr/bin/env",
            arguments: environment + ["git"] + arguments,
            timeout: timeout
        )
        guard result.executionError == nil, !result.timedOut, result.exitStatus == 0 else { return nil }
        let output = result.stdout ?? ""
        return trims ? output.trimmingCharacters(in: .whitespacesAndNewlines) : output
    }
}
