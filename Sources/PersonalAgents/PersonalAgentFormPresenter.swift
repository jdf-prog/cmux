import AppKit
import Foundation
import SwiftUI

/// The New Agent form: which harness, and the options that harness takes.
@MainActor
final class PersonalAgentFormPresenter: NSObject {
    private let harnesses: [PersonalAgentHarness]
    private let directory: String

    private let destinations: [PersonalAgentDestination]

    init(harnesses: [PersonalAgentHarness], directory: String, destinations: [PersonalAgentDestination] = []) {
        self.destinations = destinations
        self.harnesses = harnesses
        self.directory = directory
    }

    /// Shows the form and returns at once; `completion` gets nil when cancelled.
    ///
    /// Never run this as a blocking modal loop. Every entry point is a SwiftUI
    /// button or a menu item, and a loop nested inside that action keeps SwiftUI
    /// from delivering the form's own clicks.
    func present(completion: @escaping @MainActor (PersonalAgentLaunchRequest?) -> Void) {
        guard !harnesses.isEmpty else {
            Self.showMessage(
                String(localized: "personalAgent.form.noHarness.title", defaultValue: "No Agent CLI Found"),
                detail: String(
                    localized: "personalAgent.form.noHarness.detail",
                    defaultValue: "Install Claude Code, Codex or another supported agent CLI, then try again."
                )
            )
            completion(nil)
            return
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
        var finished = false
        let form = PersonalAgentForm(harnesses: harnesses, directory: directory, destinations: destinations) { request in
            guard !finished else { return }
            finished = true
            if let parent = panel.sheetParent {
                parent.endSheet(panel)
            }
            panel.orderOut(nil)
            // Let the form's own button action unwind before its view goes away.
            Task { @MainActor in
                panel.contentView = nil
                completion(request)
            }
        }
        let host = NSHostingView(rootView: form)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let window = NSApp.cmuxMainWindowForModalPresentation(), window.attachedSheet == nil {
            window.beginSheet(panel, completionHandler: nil)
        } else {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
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
        case .invalidProfile, .unknownHarness, .emptyWorkingDirectory, .unsupportedPermissionMode, .unsupportedEffort:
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
    let destinations: [PersonalAgentDestination]
    @State private var destinationIndex = 0
    private var destination: PersonalAgentDestination? {
        destinations.indices.contains(destinationIndex) ? destinations[destinationIndex] : nil
    }
    private var path: String { destination?.directory ?? directory }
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

    // Only the read-only file CC Switch writes when the user turns that on.
    private let switchMetadata = CCSwitchAgentMetadata.load()

    /// What a session started with the CLI's own configuration will use, as
    /// CC Switch reports it. That selection is global, and the text says so.
    private var cliConfigurationText: String {
        if let current = switchMetadata.tools[agent.id]?.summary, !current.isEmpty {
            return String(
                format: String(
                    localized: "personalAgent.form.cliConfig.switch",
                    defaultValue: "Uses the current CLI configuration: %@. CC Switch sets it for every session."
                ),
                current
            )
        }
        return String(localized: "personalAgent.form.cliConfig", defaultValue: "Uses the current CLI configuration")
    }

    private let catalog = PersonalAgentModels.load()
    @State private var customTools: Set<String> = []
    @State private var selected = 0
    @State private var drafts: [String: PersonalAgentLaunchRequest] = [:]
    private var agent: PersonalAgentHarness { harnesses[selected] }
    private var draft: PersonalAgentLaunchRequest {
        var request = drafts[agent.id] ?? PersonalAgentLaunchRequest(harnessID: agent.id, workingDirectory: path)
        request.destination = destination
        request.workingDirectory = path
        return request
    }

    private func binding(_ key: WritableKeyPath<PersonalAgentLaunchRequest, String>) -> Binding<String> {
        let initial = draft
        return Binding(
            get: { (drafts[initial.harnessID] ?? initial)[keyPath: key] },
            set: { drafts[initial.harnessID, default: initial][keyPath: key] = $0 }
        )
    }

    private var validation: String? {
        if customTools.contains(agent.id), draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "personalAgent.form.enterModel", defaultValue: "Enter a model ID")
        }
        do {
            _ = try PersonalAgentLaunchCommandBuilder().launch(for: draft)
            return nil
        } catch let error as PersonalAgentLaunchCommandBuilder.Failure {
            return PersonalAgentFormPresenter.message(for: error)
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "personalAgent.form.title", defaultValue: "New Agent"))
                    .font(.title2.weight(.semibold))
                if !destinations.isEmpty {
                    Picker(String(localized: "shortcutDiscovery.section.workspace", defaultValue: "Workspace"), selection: $destinationIndex) {
                        ForEach(destinations.indices, id: \.self) { index in
                            Text(verbatim: destinations[index].name).tag(index)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).controlSize(.large)
                }
                Label {
                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                } icon: { Image(systemName: "folder") }
                .foregroundStyle(.secondary)
                .help(path)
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
                Text(verbatim: [agent.executableName, draft.model].filter { !$0.isEmpty }.joined(separator: "  ·  ")).lineLimit(1).truncationMode(.middle)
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
        .frame(width: 528)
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
                Text(followCLI).tag("")
                ForEach(values, id: \.self) { Text(verbatim: $0).tag($0) }
            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var modelChoices: [PersonalAgentModels.Choice] { catalog.choices(for: agent) }

    private var efforts: [String] {
        if let choice = modelChoices.first(where: { $0.id == draft.model }) {
            return choice.efforts
        }
        return agent.id == "codex" ? ["low", "medium", "high", "xhigh"] : agent.effortLevels
    }

    private var followCLI: String {
        String(localized: "personalAgent.form.followCLI", defaultValue: "Use CLI settings")
    }

    private func chooseModel(_ id: String) {
        let tool = agent.id
        if id == "$custom" { customTools.insert(tool) } else { customTools.remove(tool) }
        binding(\.model).wrappedValue = id == "$custom" ? "" : id
        binding(\.effort).wrappedValue = ""
    }

    private var modelField: some View {
        let title = String(localized: "personalAgent.form.model", defaultValue: "Model")
        let custom = customTools.contains(agent.id)
        return field(title) {
            Picker(title, selection: Binding(
                get: { custom ? "$custom" : draft.model },
                set: { chooseModel($0) }
            )) {
                Text(followCLI).tag("")
                if !modelChoices.isEmpty {
                    Divider()
                    ForEach(modelChoices, id: \.id) { item in
                        Text(verbatim: item.id).tag(item.id)
                    }
                }
                Divider()
                Text(String(localized: "personalAgent.form.customModel", defaultValue: "Custom model…")).tag("$custom")
            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var options: some View {
        HStack(alignment: .top, spacing: 14) {
            field(String(localized: "personalAgent.form.name", defaultValue: "Name")) {
                TextField(String(localized: "personalAgent.form.name.placeholder", defaultValue: "Optional"), text: binding(\.name))
            }
            if agent.modelFlag != nil { modelField }
        }.textFieldStyle(.roundedBorder).controlSize(.large)
        if customTools.contains(agent.id) {
            TextField(String(localized: "personalAgent.form.enterModel", defaultValue: "Enter a model ID"), text: binding(\.model))
                .textFieldStyle(.roundedBorder).controlSize(.large)
                .onChange(of: draft.model) { _, _ in binding(\.effort).wrappedValue = "" }
        } else if !modelChoices.isEmpty {
            HStack(spacing: 6) {
                ForEach(modelChoices.prefix(agent.id == "claude" ? 4 : 3), id: \.id) { item in
                    Button { chooseModel(item.id) } label: {
                        HStack(spacing: 5) {
                            if let asset = agent.iconAssetName, let icon = NSImage(named: asset) {
                                Image(nsImage: icon).resizable().scaledToFit().frame(width: 13, height: 13)
                            }
                            Text(verbatim: item.id).lineLimit(1).truncationMode(.middle)
                        }
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(draft.model == item.id ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.09), in: Capsule())
                        .contentShape(Capsule())
                    }.buttonStyle(.plain).help(item.id)
                    .accessibilityAddTraits(draft.model == item.id ? .isSelected : [])
                }
            }.font(.callout)
        }
        if agent.id == "codex" || agent.id == "claude" {
            menu(String(localized: "personalAgent.form.loginSlot", defaultValue: "Login"), PersonalAgentLaunchRequest.loginSlots, \.loginSlot)
                .onChange(of: draft.loginSlot) { _, slot in
                    if !slot.isEmpty { binding(\.profile).wrappedValue = "" }
                }
        }
        if agent.id == "codex", draft.loginSlot.isEmpty, !catalog.profiles.isEmpty {
            menu(String(localized: "personalAgent.form.profile", defaultValue: "Codex profile"), catalog.profiles, \.profile)
        }
        if !draft.loginSlot.isEmpty {
            Text(String(localized: "personalAgent.form.loginHelp", defaultValue: "Separate CLI login. Sign in on first use. The same letter reuses this tool’s login and settings."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let switchApp, agent.id == "claude" || agent.id == "codex" {
            HStack(spacing: 8) {
                Text(draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? cliConfigurationText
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
                if !efforts.isEmpty {
                    menu(String(localized: "personalAgent.form.effort", defaultValue: "Effort"), efforts, \.effort)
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
            Text(followCLI).foregroundStyle(.secondary)
        }
    }
}
