import AppKit
import Foundation
import SwiftUI

/// The New Agent form: which harness, and the options that harness takes.
@MainActor
final class PersonalAgentFormPresenter: NSObject {
    private let harnesses: [PersonalAgentHarness]
    private let directory: String

    init(harnesses: [PersonalAgentHarness], directory: String) {
        self.harnesses = harnesses
        self.directory = directory
    }

    /// Shows the form. Returns nil when cancelled.
    func run() -> PersonalAgentLaunchRequest? {
        guard !harnesses.isEmpty else {
            Self.showMessage(
                String(localized: "personalAgent.form.noHarness.title", defaultValue: "No Agent CLI Found"),
                detail: String(
                    localized: "personalAgent.form.noHarness.detail",
                    defaultValue: "Install Claude Code, Codex or another supported agent CLI, then try again."
                )
            )
            return nil
        }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 496, height: 450),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.title = String(localized: "personalAgent.form.title", defaultValue: "New Agent")
        panel.isReleasedWhenClosed = false
        var result: PersonalAgentLaunchRequest?
        let form = PersonalAgentForm(harnesses: harnesses, directory: directory) { request in
            result = request
            if let parent = panel.sheetParent {
                parent.endSheet(panel)
            } else {
                NSApp.stopModal()
            }
        }
        let host = NSHostingView(rootView: form)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        if let window = NSApp.cmuxMainWindowForModalPresentation(), window.attachedSheet == nil {
            window.beginSheet(panel) { _ in NSApp.stopModal() }
        } else {
            panel.center()
        }
        NSApp.runModal(for: panel)
        return result
    }

    static func showMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "personalAgent.form.ok", defaultValue: "OK"))
        _ = alert.runCmuxModal()
    }

    static func message(for failure: PersonalAgentLaunchCommandBuilder.Failure) -> String {
        switch failure {
        case .invalidModel:
            return String(
                localized: "personalAgent.form.error.model",
                defaultValue: "The model name may contain only letters, digits and . _ - : / [ ]."
            )
        case .unknownHarness, .emptyWorkingDirectory, .unsupportedPermissionMode, .unsupportedEffort:
            return String(
                localized: "personalAgent.form.error.generic",
                defaultValue: "These options are not supported by the selected agent."
            )
        }
    }
}

/// Keep each CLI's inputs separate. Switching tools must not accidentally
/// submit a prompt, model override or permission choice from another CLI.
@MainActor
struct PersonalAgentForm: View {
    let harnesses: [PersonalAgentHarness]
    let directory: String
    let finish: (PersonalAgentLaunchRequest?) -> Void

    // Resolve the UI only. Never inspect another app's database or login files.
    private let switchApp: URL? = {
        let identifiers = ["com.jdfprog.ccswitch.personal", "com.ccswitch.desktop"]
        for id in identifiers {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                return app.bundleURL
            }
        }
        for id in identifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }()

    @State private var selected = 0
    @State private var drafts: [String: PersonalAgentLaunchRequest] = [:]
    private var agent: PersonalAgentHarness { harnesses[selected] }
    private var draft: PersonalAgentLaunchRequest {
        drafts[agent.id] ?? PersonalAgentLaunchRequest(harnessID: agent.id, workingDirectory: directory)
    }

    private func binding(_ key: WritableKeyPath<PersonalAgentLaunchRequest, String>) -> Binding<String> {
        let initial = draft
        return Binding(
            get: { (drafts[initial.harnessID] ?? initial)[keyPath: key] },
            set: { drafts[initial.harnessID, default: initial][keyPath: key] = $0 }
        )
    }

    private var validation: String? {
        do {
            _ = try PersonalAgentLaunchCommandBuilder().launch(for: draft)
            return nil
        } catch let error as PersonalAgentLaunchCommandBuilder.Failure {
            return PersonalAgentFormPresenter.message(for: error)
        } catch {
            return error.localizedDescription
        }
    }

    private var toolDefault: String {
        String(localized: "personalAgent.form.default", defaultValue: "Tool default")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "personalAgent.form.title", defaultValue: "New Agent"))
                    .font(.title2.weight(.semibold))
                Label {
                    Text(verbatim: (directory as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                } icon: { Image(systemName: "folder") }
                .foregroundStyle(.secondary)
                .help(directory)
            }
            HStack(spacing: 8) {
                ForEach(harnesses.indices.prefix(2), id: \.self) { index in
                    choice(index)
                }
                if harnesses.count > 2 {
                    Menu {
                        ForEach(2..<harnesses.count, id: \.self) { index in
                            Button(harnesses[index].displayName) { selected = index }
                        }
                    } label: {
                        if selected >= 2 {
                            Text(verbatim: agent.displayName)
                        } else {
                            Image(systemName: "ellipsis")
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel(String(localized: "personalAgent.form.agent", defaultValue: "Agent"))
                }
            }
            options.id(agent.id)
            if let validation {
                Label(validation, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text(verbatim: agent.executableName)
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "personalAgent.form.cancel", defaultValue: "Cancel")) {
                    finish(nil)
                }.keyboardShortcut(.cancelAction)
                Button(String(localized: "personalAgent.form.start", defaultValue: "Start")) {
                    if validation == nil { finish(draft) }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(validation != nil)
            }.controlSize(.large)
        }
        .padding(24)
        .frame(width: 496)
        .background(Color(nsColor: .windowBackgroundColor))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ index: Int) -> some View {
        let tool = harnesses[index]
        let active = selected == index
        return Button { selected = index } label: {
            HStack(spacing: 8) {
                if let asset = tool.iconAssetName, let image = NSImage(named: asset) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 19, height: 19)
                } else {
                    Image(systemName: "terminal")
                }
                Text(verbatim: tool.displayName).fontWeight(.medium)
                Spacer(minLength: 0)
                if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 42)
            .background(Color.accentColor.opacity(active ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(active ? Color.accentColor : Color.secondary.opacity(0.3)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            content().accessibilityLabel(title)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func menu(_ title: String, _ values: [String], _ key: WritableKeyPath<PersonalAgentLaunchRequest, String>) -> some View {
        field(title) {
            Picker(title, selection: binding(key)) {
                Text(toolDefault).tag("")
                ForEach(values, id: \.self) { Text(verbatim: $0).tag($0) }
            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var options: some View {
        // The workspace title remains useful even if the CLI has no naming flag.
        HStack(spacing: 14) {
            field(String(localized: "personalAgent.form.name", defaultValue: "Name")) {
                TextField(String(localized: "personalAgent.form.name.placeholder", defaultValue: "Optional"), text: binding(\.name))
            }
            if agent.modelFlag != nil {
                field(String(localized: "personalAgent.form.model", defaultValue: "Model")) {
                    TextField(String(localized: "personalAgent.form.model.placeholder", defaultValue: "Tool default"), text: binding(\.model))
                }
            }
        }.textFieldStyle(.roundedBorder).controlSize(.large)
        if let switchApp, agent.id == "claude" || agent.id == "codex" {
            HStack(spacing: 8) {
                Text(draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? String(localized: "personalAgent.form.cliConfig", defaultValue: "Uses the current CLI configuration")
                    : String(localized: "personalAgent.form.modelOverride", defaultValue: "Model override for this session"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    NSWorkspace.shared.openApplication(at: switchApp, configuration: .init()) { _, error in
                        if error != nil { DispatchQueue.main.async { NSSound.beep() } }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: switchApp.deletingPathExtension().lastPathComponent)
                        Image(systemName: "arrow.up.right")
                    }
                }.buttonStyle(.link).fixedSize()
            }
            .font(.callout)
        }
        if agent.permissionFlag != nil || !agent.effortArguments.isEmpty {
            HStack(spacing: 14) {
                if agent.permissionFlag != nil {
                    menu(String(localized: "personalAgent.form.permission", defaultValue: "Permissions"), agent.permissionModes, \.permissionMode)
                }
                if !agent.effortArguments.isEmpty {
                    menu(String(localized: "personalAgent.form.effort", defaultValue: "Effort"), agent.effortLevels, \.effort)
                }
            }.controlSize(.large)
        }
        if agent.acceptsInitialPrompt {
            field(String(localized: "personalAgent.form.prompt", defaultValue: "Prompt")) {
                ZStack(alignment: .topLeading) {
                    if draft.initialPrompt.isEmpty {
                        Text(String(localized: "personalAgent.form.prompt.placeholder", defaultValue: "Optional first message"))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    TextEditor(text: binding(\.initialPrompt))
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .frame(height: 76)
                }
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
            }
        } else {
            Text(toolDefault).foregroundStyle(.secondary)
        }
    }
}
