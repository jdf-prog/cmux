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
        startAgent(actions: actions, groupId: groupId)
    }

    static func startAgent(actions: PersonalProjectActions, groupId: UUID?) {
        let target = groupId.flatMap { actions.tabManager.workspaceGroupAnchor(for: $0) }
            ?? actions.tabManager.selectedWorkspace
        let selection = actions.tabManager.selectedWorkspace
        let member = selection?.groupId == groupId ? selection : nil
        guard ![target, member].compactMap({ $0 }).contains(where: {
            $0.isRemoteWorkspace || $0.isRemoteTmuxMirror || $0.isManagedCloudVMWorkspace
        }) else {
            PersonalAgentFormPresenter.showMessage(
                String(localized: "personalProject.menu.newAgent", defaultValue: "New Agent…"),
                detail: String(localized: "personalAgent.form.remote", defaultValue: "Run the agent in the SSH terminal. This launcher starts local processes only.")
            )
            return
        }
        let path = target?.currentDirectory ?? ""
        let form = PersonalAgentFormPresenter(
            harnesses: PersonalAgentExecutableLocator().offeredHarnesses(),
            directory: path.isEmpty ? NSHomeDirectory() : path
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

/// Keep the same creation paths as the group menu, even when the sidebar
/// changes list implementation. Resolve selection at click time.
struct PersonalSessionBar: View {
    let tabManager: TabManager

    var body: some View {
        let agent = String(localized: "personalProject.menu.newAgent", defaultValue: "New Agent…")
        let terminal = String(localized: "personalProject.menu.newTerminal", defaultValue: "New Terminal")
        HStack(spacing: 6) {
            Button {
                PersonalProjectMenu.startAgent(
                    actions: PersonalProjectActions(tabManager: tabManager),
                    groupId: tabManager.selectedWorkspace?.groupId
                )
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label(agent, systemImage: "sparkles").fixedSize()
                    Image(systemName: "sparkles").accessibilityLabel(agent)
                }.frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).help(agent)
            Button {
                if let group = tabManager.selectedWorkspace?.groupId {
                    _ = PersonalProjectActions(tabManager: tabManager).newTerminal(inGroup: group)
                } else {
                    _ = tabManager.addWorkspaceIfActive()
                }
            } label: {
                Label(terminal, systemImage: "terminal").labelStyle(.iconOnly)
            }.help(terminal)
            Button {
                AgentReviewSessionMenu.show(focused: tabManager.selectedWorkspace?.focusedPanelId)
            } label: {
                Image(systemName: "person.2")
            }
            .help(String(localized: "personalAgent.form.review", defaultValue: "Choose a session to review"))
            .accessibilityLabel(String(localized: "personalAgent.form.review", defaultValue: "Choose a session to review"))
            Menu {
                PersonalProjectFileMenuItems()
            } label: {
                Image(systemName: "folder.badge.plus")
            }
            .menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(String(localized: "personalProject.openPanel.title", defaultValue: "New Project from Folder"))
        }
        .controlSize(.regular)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .overlay(alignment: .top) { Divider() }
    }
}

struct PersonalSessionIcon: View {
    let asset: String

    var body: some View {
        Group {
            if asset == "terminal" {
                Image(systemName: "terminal").resizable().scaledToFit().foregroundStyle(.secondary)
            } else if let image = NSImage(named: asset) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "sparkles").resizable().scaledToFit()
            }
        }.accessibilityHidden(true)
    }
}
