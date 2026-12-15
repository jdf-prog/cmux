import AppKit
import SwiftUI

/// Menu entries for projects and their sessions.
@MainActor
struct PersonalProjectMenu {
    private static func item(_ title: String, _ icon: String, action: @escaping () -> Void) -> NSMenuItem {
        let item = SidebarRowMenuActionItem(title: title, run: action)
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        return item
    }

    static func creationItems(manager: TabManager) -> [NSMenuItem] {
        let groupID = manager.selectedWorkspace?.groupId
        let tools = sessionItems(manager: manager, groupId: groupID)
        return tools + [
            .separator(),
            item(PersonalWorkspaceOrganizer.title, "wand.and.stars") {
                PersonalWorkspaceOrganizer.preview(manager)
            },
            item(String(localized: "personalProject.menu.fromFolder", defaultValue: "New Project from Folder…"), "folder.badge.plus") {
                openFolderProject()
            },
            item(String(localized: "personalProject.menu.noFolder", defaultValue: "New Project without Folder"), "folder") {
                _ = PersonalProjectActions(tabManager: manager).openNoFolderProject()
            },
        ]
    }

    static func showChoices(groupId: UUID, anchorWorkspaceId: UUID) {
        guard let actions = PersonalProjectActions.current(owningWorkspace: anchorWorkspaceId) else { return }
        if actions.tabManager.isChiefHomeGroup(groupId) {
            ChiefHomeNavigation.newConversation(in: actions.tabManager)
            return
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        sessionItems(manager: actions.tabManager, groupId: groupId).forEach(menu.addItem)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func sessionItems(groupId: UUID, anchorWorkspaceId: UUID) -> [NSMenuItem] {
        guard let manager = PersonalProjectActions.current(owningWorkspace: anchorWorkspaceId)?.tabManager else { return [] }
        return sessionItems(manager: manager, groupId: groupId)
    }

    private static func sessionItems(manager: TabManager, groupId: UUID?) -> [NSMenuItem] {
        let actions = PersonalProjectActions(tabManager: manager)
        return [
            item(String(localized: "personalProject.menu.newAgent", defaultValue: "New Agent…"), "sparkles") {
                startAgent(actions: actions, groupId: groupId)
            },
            item(String(localized: "personalProject.menu.newTerminal", defaultValue: "New Terminal"), "terminal") {
                if let groupId {
                    _ = actions.newTerminal(inGroup: groupId)
                } else {
                    _ = manager.addWorkspaceIfActive()
                }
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
        let manager = actions.tabManager
        var choices: [PersonalAgentDestination] = []
        if groupId == nil {
            let path = selection?.currentDirectory ?? ""
            choices.append(.init(
                name: selection?.title ?? String(localized: "workspace.displayName.fallback", defaultValue: "Workspace"),
                directory: path.isEmpty ? NSHomeDirectory() : path, target: .ungrouped
            ))
        }
        for group in manager.workspaceGroups {
            guard let anchor = manager.workspaceGroupAnchor(for: group.id),
                  !manager.isChiefHomeGroup(group.id), !anchor.isRemoteWorkspace,
                  !anchor.isRemoteTmuxMirror, !anchor.isManagedCloudVMWorkspace else { continue }
            let choice = PersonalAgentDestination(
                name: group.name, directory: actions.directory(ofGroup: group.id), target: .group(group.id)
            )
            if group.id == groupId { choices.insert(choice, at: 0) } else { choices.append(choice) }
        }
        if !manager.workspaceGroups.contains(where: { $0.externalID == PersonalProjectActions.noFolderExternalID }) {
            choices.append(.init(name: String(localized: "personalProject.noFolder.name", defaultValue: "No Folder"),
                                 directory: NSHomeDirectory(), target: .noFolder))
        }
        guard let first = choices.first else { NSSound.beep(); return }
        let form = PersonalAgentFormPresenter(
            harnesses: PersonalAgentExecutableLocator().offeredHarnesses(),
            directory: first.directory, destinations: choices
        )
        form.present { requests in
            guard let requests, let request = requests.first else { return }
            if requests.count > 1 {
                let alert = NSAlert()
                alert.messageText = String(localized: "studio.models.confirm", defaultValue: "Start separate sessions in the same folder?")
                alert.informativeText = requests.map(\.model).joined(separator: "\n")
                alert.addButton(withTitle: String(localized: "personalAgent.form.start", defaultValue: "Start"))
                alert.addButton(withTitle: String(localized: "personalAgent.form.cancel", defaultValue: "Cancel"))
                guard alert.runCmuxModal() == .alertFirstButtonReturn else { return }
            }
            launch(requests, first: request, actions: actions)
        }
    }

    private static func launch(_ requests: [PersonalAgentLaunchRequest], first request: PersonalAgentLaunchRequest, actions: PersonalProjectActions) {
        let manager = actions.tabManager
        guard let destination = request.destination else { return }
        let selectedGroup: UUID?
        switch destination.target {
        case .ungrouped:
            selectedGroup = nil
        case .noFolder:
            guard let id = actions.openNoFolderProject() else { NSSound.beep(); return }
            selectedGroup = id
        case .group(let id):
            guard let anchor = manager.workspaceGroupAnchor(for: id), !anchor.isRemoteWorkspace,
                  !anchor.isRemoteTmuxMirror, !anchor.isManagedCloudVMWorkspace else { NSSound.beep(); return }
            selectedGroup = id
        }
        do {
            for item in requests {
                guard try actions.newAgent(inGroup: selectedGroup, request: item) != nil else {
                    PersonalAgentFormPresenter.showMessage(
                        String(localized: "personalAgent.form.error.title", defaultValue: "Could Not Start the Agent"),
                        detail: String(localized: "studio.models.stopped", defaultValue: "Stopped launching sessions. Already opened sessions remain open."))
                    return
                }
            }
            PersonalModelBrowser.remember(requests)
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
        // Not `runModal()`: one entry point is a SwiftUI menu, and a loop nested in
        // its action keeps SwiftUI from handling anything until the panel closes.
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            actions.openProject(folder: url.path)
        }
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
                    Text(agent).fixedSize()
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
            Button { PersonalWorkspaceOrganizer.preview(tabManager) } label: {
                Image(systemName: "wand.and.stars")
            }.help(PersonalWorkspaceOrganizer.title).accessibilityLabel(PersonalWorkspaceOrganizer.title)
            Menu {
                PersonalProjectFileMenuItems()
            } label: {
                Image(systemName: "folder.badge.plus")
            }
            .menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(String(localized: "personalProject.openPanel.title", defaultValue: "New Project from Folder"))
        }
        .controlSize(.small)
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
