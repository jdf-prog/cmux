import AppKit
import Foundation

/// Creates projects, terminals and agent sessions on top of workspace groups.
///
/// A project is a workspace group: the group's anchor workspace holds the
/// folder, and every terminal or agent session is a member workspace. Projects
/// are found again by the group's external id, so opening the same folder
/// twice lands in the same group instead of making a second one.
@MainActor
struct PersonalProjectActions {
    static let noFolderExternalID = "personal.no-folder"

    static func externalID(forFolder path: String) -> String {
        "personal.folder:" + URL(fileURLWithPath: path).standardizedFileURL.path
    }

    let tabManager: TabManager

    /// The live manager for the frontmost main window, or the one owning a workspace.
    static func current(owningWorkspace workspaceId: UUID? = nil) -> PersonalProjectActions? {
        guard let delegate = AppDelegate.shared else { return nil }
        if let workspaceId, let manager = delegate.tabManagerFor(tabId: workspaceId) {
            return PersonalProjectActions(tabManager: manager)
        }
        return delegate.activeTabManagerForCommands().map(PersonalProjectActions.init(tabManager:))
    }

    /// Opens the project for a folder, creating its group the first time.
    @discardableResult
    func openProject(folder path: String) -> UUID? {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let name = URL(fileURLWithPath: standardized).lastPathComponent
        return openProject(
            externalID: Self.externalID(forFolder: standardized),
            name: name.isEmpty ? standardized : name,
            directory: standardized
        )
    }

    /// Opens the shared project for sessions that belong to no folder.
    @discardableResult
    func openNoFolderProject() -> UUID? {
        openProject(
            externalID: Self.noFolderExternalID,
            name: String(localized: "personalProject.noFolder.name", defaultValue: "No Folder"),
            directory: NSHomeDirectory()
        )
    }

    private func openProject(externalID: String, name: String, directory: String) -> UUID? {
        if let existing = tabManager.workspaceGroups.first(where: { $0.externalID == externalID }) {
            tabManager.selectWorkspaceGroupAnchor(for: existing.id)
            return existing.id
        }
        return tabManager.createWorkspaceGroup(
            name: name,
            anchorWorkingDirectory: directory,
            externalID: externalID
        )
    }

    /// The folder new sessions of a group start in: its anchor's directory.
    func directory(ofGroup groupId: UUID) -> String {
        let directory = tabManager.workspaceGroupAnchor(for: groupId)?.currentDirectory ?? ""
        return directory.isEmpty ? NSHomeDirectory() : directory
    }

    /// Adds a plain terminal session to a group.
    @discardableResult
    func newTerminal(inGroup groupId: UUID) -> Workspace? {
        tabManager.createWorkspaceInGroup(groupId: groupId)
    }

    /// Adds an agent session to a group. Throws what the command builder
    /// rejects; nothing is created in that case.
    @discardableResult
    func newAgent(inGroup groupId: UUID?, request: PersonalAgentLaunchRequest) throws -> Workspace? {
        var builder = PersonalAgentLaunchCommandBuilder()
        let locator = PersonalAgentExecutableLocator()
        builder.executablePath = { locator.path(forExecutable: $0) }
        let launch = try builder.launch(for: request)
        let trimmedName = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedName.isEmpty
            ? PersonalAgentHarness.harness(id: request.harnessID)?.displayName
            : trimmedName
        guard let workspace = tabManager.addWorkspaceIfActive(
            title: title,
            workingDirectory: request.workingDirectory,
            initialTerminalCommand: WorkspaceInitialCommandLoginShell.wrap(launch.command),
            initialTerminalEnvironment: launch.environment,
            inheritWorkingDirectory: false
        ) else { return nil }
        // A launch hint only, superseded by usage reported by a live panel.
        if let panelID = workspace.focusedPanelId {
            var model = request.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if request.ccSwitch?.usesOpenRouterNames == true, model.hasPrefix("openrouter/") {
                model = String(model.dropFirst("openrouter/".count))
            }
            workspace.personalAgentLaunch = (panelID, request.harnessID, model)
            // A shell command title can contain the first prompt. Keep the tab
            // tied to the task, with the requested model visible at launch.
            let label = [title ?? request.harnessID, request.ccSwitch?.label ?? "", model].filter { !$0.isEmpty }.joined(separator: " · ")
            workspace.setPanelCustomTitle(
                panelId: panelID, title: label, source: .auto,
                propagateToRemoteTmux: false, propagateToCloud: false
            )
        }
        if let groupId { tabManager.addWorkspaceToGroup(workspaceId: workspace.id, groupId: groupId) }
        return workspace
    }
}
