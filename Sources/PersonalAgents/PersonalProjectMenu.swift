import AppKit
import SwiftUI

/// Menu entries for projects and their sessions.
@MainActor
struct PersonalProjectMenu {
    /// Items for a group header's "+" menu: a terminal or an agent in that group.
    static func sessionItems(groupId: UUID, anchorWorkspaceId: UUID) -> [NSMenuItem] {
        [
            SidebarRowMenuActionItem(
                title: String(localized: "personalProject.menu.newTerminal", defaultValue: "New Terminal")
            ) {
                PersonalProjectActions.current(owningWorkspace: anchorWorkspaceId)?
                    .newTerminal(inGroup: groupId)
            },
            SidebarRowMenuActionItem(
                title: String(localized: "personalProject.menu.newAgent", defaultValue: "New Agent…")
            ) {
                startAgent(groupId: groupId, anchorWorkspaceId: anchorWorkspaceId)
            },
        ]
    }

    static func startAgent(groupId: UUID, anchorWorkspaceId: UUID) {
        guard let actions = PersonalProjectActions.current(owningWorkspace: anchorWorkspaceId) else { return }
        let form = PersonalAgentFormPresenter(
            harnesses: PersonalAgentExecutableLocator().offeredHarnesses(),
            directory: actions.directory(ofGroup: groupId)
        )
        guard let request = form.run() else { return }
        do {
            try actions.newAgent(inGroup: groupId, request: request)
        } catch let failure as PersonalAgentLaunchCommandBuilder.Failure {
            PersonalAgentFormPresenter.showMessage(
                String(localized: "personalAgent.form.error.title", defaultValue: "Could Not Start the Agent"),
                detail: PersonalAgentFormPresenter.message(for: failure)
            )
        } catch {
            NSSound.beep()
        }
    }

    static func openFolderProject() {
        guard let actions = PersonalProjectActions.current() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.title = String(localized: "personalProject.openPanel.title", defaultValue: "New Project from Folder")
        panel.prompt = String(localized: "personalProject.openPanel.prompt", defaultValue: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        actions.openProject(folder: url.path)
    }

    static func openNoFolderProject() {
        PersonalProjectActions.current()?.openNoFolderProject()
    }
}

/// File-menu entries that open a project.
struct PersonalProjectFileMenuItems: View {
    var body: some View {
        Button(String(localized: "personalProject.menu.fromFolder", defaultValue: "New Project from Folder…")) {
            PersonalProjectMenu.openFolderProject()
        }
        Button(String(localized: "personalProject.menu.noFolder", defaultValue: "New Project without Folder")) {
            PersonalProjectMenu.openNoFolderProject()
        }
    }
}
