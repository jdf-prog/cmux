import AppKit
import CmuxWorkspaces
import Foundation

/// Local, explicit and limited to one window. No shell or agent messages.
@MainActor
enum PersonalWorkspaceOrganizer {
    struct Row: Equatable {
        let id: UUID
        let directory: String
        let group: UUID?
        let protected: Bool
        let title: String
        let custom: String?
        let priority: Int
    }
    struct Plan {
        let folder: String
        let members: [Row]
        var label: String { URL(fileURLWithPath: folder).lastPathComponent }
    }

    static func plans(_ rows: [Row]) -> [Plan] {
        let eligible = rows.filter {
            !$0.protected && $0.group == nil && $0.directory.hasPrefix("/") &&
                !["/", NSHomeDirectory(), "/tmp", "/private/tmp"].contains($0.directory)
        }
        let buckets = Dictionary(grouping: eligible, by: \.directory)
        var visited = Set<String>()
        return eligible.compactMap { row in
            guard visited.insert(row.directory).inserted, let items = buckets[row.directory], items.count > 1 else { return nil }
            // Keep an ordinary terminal as the group header where possible.
            let ordered = items.sorted { $0.priority < $1.priority }
            let anchor = ordered.first(where: { $0.priority == 4 && $0.custom == nil }) ?? ordered.last!
            return Plan(folder: row.directory, members: [anchor] + ordered.filter { $0.id != anchor.id })
        }
    }

    private struct Change {
        weak var owner: TabManager?
        let original: [UUID]
        let created: [UUID]
        let renamed: [UUID: String]
        let after: [Row]
        let groups: [WorkspaceGroup]
    }
    private static var history: [ObjectIdentifier: Change] = [:]

    private static func rows(_ manager: TabManager) -> [Row] {
        var protected = Set<UUID>()
        for (index, tab) in manager.tabs.enumerated() where tab.statusEntries[SidebarSubagentNesting.statusKey] != nil {
            protected.insert(tab.id)
            if index > 0 { protected.insert(manager.tabs[index - 1].id) }
        }
        return manager.tabs.map { tab in
            let blocked = tab.isPinned || tab.isChiefHome || tab.isRemoteWorkspace || tab.isRemoteTmuxMirror ||
                tab.isManagedCloudVMWorkspace || protected.contains(tab.id)
            let status = SidebarAgentActivitySummary.personalAgent(
                panelIDs: tab.sidebarOrderedPanelIds(), states: tab.agentLifecycleStatesByPanelId)
            let priority = tab.agentLifecycleStatesByPanelId.values.flatMap { $0.values }.compactMap {
                SidebarAgentActivitySummary.stateMark($0)?.priority
            }.min() ?? (status == nil && tab.personalAgentLaunch == nil ? 4 : 3)
            return Row(id: tab.id, directory: tab.currentDirectory, group: tab.groupId,
                       protected: blocked, title: tab.title, custom: tab.customTitle, priority: priority)
        }
    }

    static var title: String { String(localized: "studio.organize.title", defaultValue: "Organize workspaces…") }
    static var undoTitle: String { String(localized: "studio.organize.undo", defaultValue: "Undo organization") }

    private static func sameLayout(_ a: [Row], _ b: [Row]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy {
            $0.id == $1.id && $0.group == $1.group && $0.protected == $1.protected && $0.custom == $1.custom
        }
    }

    private static func changed() {
        PersonalAgentFormPresenter.showMessage(title, detail:
            String(localized: "studio.organize.changed", defaultValue: "The sidebar changed. No changes were applied. Preview again."))
    }

    static func preview(_ manager: TabManager) {
        let before = rows(manager)
        let groups = manager.workspaceGroups
        let proposals = plans(before)
        let key = ObjectIdentifier(manager)
        history = history.filter { $0.value.owner != nil }
        let canUndo = history[key]?.owner === manager
        guard !proposals.isEmpty || canUndo else {
            PersonalAgentFormPresenter.showMessage(title, detail:
                String(localized: "studio.organize.empty", defaultValue: "No ungrouped local workspaces share a project folder in this window. Pinned and remote workspaces are skipped."))
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = String(localized: "studio.organize.preview", defaultValue: "Group ungrouped local sessions by folder in this window. The first row becomes the header. Prioritize sessions needing input. No sessions will close.")
        let rename = NSButton(checkboxWithTitle: String(localized: "studio.organize.rename", defaultValue: "Shorten generic terminal names"), target: nil, action: nil)
        var names: [UUID: String] = [:]
        if !proposals.isEmpty {
            let lines = proposals.map { plan in
                let items = plan.members.enumerated().map { index, row -> String in
                    let name = String(row.title.prefix(70)).replacingOccurrences(of: "\n", with: " ")
                    if row.custom == nil && ["Terminal", "zsh", "bash", row.directory].contains(row.title) {
                        names[row.id] = "\(plan.label) · \(index + 1)"
                        return "    \(name) → \(plan.label) · \(index + 1)"
                    }
                    return "    \(name)"
                }
                return ([plan.folder] + items).joined(separator: "\n")
            }
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 430, height: 242))
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 32, width: 430, height: 210))
            let text = NSTextView(frame: scroll.bounds)
            text.isEditable = false
            text.isVerticallyResizable = true
            text.font = .systemFont(ofSize: 13)
            text.string = lines.joined(separator: "\n\n")
            text.sizeToFit()
            scroll.documentView = text
            scroll.hasVerticalScroller = true
            box.addSubview(scroll)
            rename.frame = NSRect(x: 0, y: 0, width: 430, height: 24)
            rename.state = .on
            if !names.isEmpty { box.addSubview(rename) }
            alert.accessoryView = box
            alert.addButton(withTitle: String(localized: "studio.organize.apply", defaultValue: "Apply groups"))
        } else {
            alert.informativeText = String(localized: "studio.organize.nothing", defaultValue: "No new groups to create. You can undo the last organization in this window.")
        }
        alert.addButton(withTitle: String(localized: "personalAgent.form.cancel", defaultValue: "Cancel"))
        if canUndo { alert.addButton(withTitle: undoTitle) }
        let result = alert.runCmuxModal()
        if canUndo && result.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + alert.buttons.count - 1 {
            undo(manager)
            return
        }
        guard !proposals.isEmpty, result == .alertFirstButtonReturn else { return }
        guard rows(manager) == before, groups == manager.workspaceGroups else { changed(); return }
        var created: [UUID] = []
        for plan in proposals {
            if let id = manager.createWorkspaceGroup(name: plan.label, childWorkspaceIds: plan.members.map(\.id),
                                                    selectAnchor: false, collapseSidebarSelection: false) {
                created.append(id)
            }
        }
        if rename.state == .on {
            for (id, name) in names {
                manager.setCustomTitle(tabId: id, title: name, source: .auto, propagateToRemoteTmux: false, propagateToCloud: false)
            }
        }
        history[key] = Change(owner: manager, original: before.map(\.id), created: created,
                              renamed: rename.state == .on ? names : [:], after: rows(manager), groups: manager.workspaceGroups)
    }

    static func undo(_ manager: TabManager) {
        let key = ObjectIdentifier(manager)
        guard let change = history[key], change.owner === manager,
              sameLayout(rows(manager), change.after), manager.workspaceGroups == change.groups else {
            changed()
            return
        }
        for group in change.created.reversed() { manager.ungroupWorkspaceGroup(groupId: group) }
        for (id, _) in change.renamed {
            manager.setCustomTitle(tabId: id, title: nil, propagateToRemoteTmux: false, propagateToCloud: false)
        }
        manager.reorderWorkspaces(orderedWorkspaceIds: change.original)
        history[key] = nil
    }
}
