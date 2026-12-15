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
    func present(completion: @escaping @MainActor ([PersonalAgentLaunchRequest]?) -> Void) {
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
    let finish: ([PersonalAgentLaunchRequest]?) -> Void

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
    @State private var extras: [String: [String]] = [:]
    @State private var showModels = false
    @State private var prices: [String: String] = [:]
    private var additional: [String] { extras[agent.id] ?? [] }
    private var models: [String] { ([draft.model] + additional).filter { !$0.isEmpty } }
    @State private var selected = 0
    @State private var staleCard = false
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
        if staleCard {
            return String(localized: "personalAgent.form.ccSwitch.stale", defaultValue: "This CC Switch choice changed. Close this window and open New Agent again.")
        }
        if draft.useOpenRouter && models.isEmpty {
            return String(localized: "studio.models.required", defaultValue: "Select an OpenRouter model.")
        }
        do {
            _ = try draft.expanded(with: additional)
            return nil
        } catch let error as PersonalAgentLaunchCommandBuilder.Failure {
            return PersonalAgentFormPresenter.message(for: error)
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                ForEach(harnesses.indices.prefix(3), id: \.self) { index in
                    choice(index)
                }
                if harnesses.count > 3 {
                    Menu {
                        ForEach(3..<harnesses.count, id: \.self) { index in
                            Button(harnesses[index].displayName) { selected = index }
                        }
                    } label: {
                        if selected >= 3 {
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
                Text(verbatim: [agent.executableName, shown(draft.model)].filter { !$0.isEmpty }.joined(separator: "  ·  ")).lineLimit(1).truncationMode(.middle)
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "personalAgent.form.cancel", defaultValue: "Cancel")) {
                    finish(nil)
                }.keyboardShortcut(.cancelAction)
                Button(startTitle) {
                    guard !showModels, let requests = try? draft.expanded(with: additional) else { return }
                    // CC Switch may have moved this account into the shared
                    // slot, or removed the card, since the form opened.
                    if let card = draft.ccSwitch, !CCSwitchAgentMetadata.load().sessions.contains(card) {
                        staleCard = true
                        return
                    }
                    finish(requests)
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(validation != nil)
            }.controlSize(.large)
        }
        .padding(24)
        .frame(width: 612)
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

    private func menu(_ title: String, _ values: [String], _ key: WritableKeyPath<PersonalAgentLaunchRequest, String>,
                      default value: PersonalCLIDefaults.Value? = nil) -> some View {
        field(title) {
            Picker(title, selection: binding(key)) {
                Text(defaultLabel(value)).tag("")
                ForEach(values, id: \.self) { Text(verbatim: $0).tag($0) }
            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Read from the CLI's own settings each time the tool changes.
    private var cliDefaults: PersonalCLIDefaults {
        PersonalCLIDefaults.load(tool: agent.id, switchModel: switchMetadata.tools[agent.id]?.modelID)
    }

    /// A choice left to the CLI, named: "Claude Code default: claude-opus-5-5".
    private func defaultLabel(_ value: PersonalCLIDefaults.Value?) -> String {
        let format = String(localized: "personalAgent.form.cliDefault", defaultValue: "%1$@ default: %2$@")
        let unset = String(localized: "personalAgent.form.cliDefault.unset", defaultValue: "not set, the CLI decides")
        return String(format: format, agent.displayName, value?.text ?? unset)
    }

    /// A card's own model names, without the `openrouter/` the catalog adds.
    private func shown(_ id: String) -> String {
        draft.ccSwitch?.usesOpenRouterNames == true && id.hasPrefix("openrouter/") ? String(id.dropFirst("openrouter/".count)) : id
    }

    private var modelChoices: [PersonalAgentModels.Choice] {
        if draft.useOpenRouter {
            return catalog.choices(for: .openCode).filter { $0.id.hasPrefix("openrouter/") }
        }
        if let card = draft.ccSwitch, !card.isAccount {
            let own = card.models.map { PersonalAgentModels.Choice(id: card.usesOpenRouterNames ? "openrouter/" + $0 : $0, efforts: []) }
            guard card.usesOpenRouterNames else { return own }
            return own + catalog.choices(for: .openCode).filter { item in
                item.id.hasPrefix("openrouter/") && !own.contains { $0.id == item.id }
            }
        }
        return catalog.choices(for: agent).filter { !$0.id.hasPrefix("openrouter/") }
    }

    private var efforts: [String] {
        if draft.useOpenRouter || !additional.isEmpty { return [] }
        // A CC Switch card's models carry no effort list of their own; the CLI
        // still passes its effort setting on to the provider.
        if draft.ccSwitch?.isAccount == false {
            return agent.id == "codex" ? ["low", "medium", "high", "xhigh"] : agent.effortLevels
        }
        if let choice = modelChoices.first(where: { $0.id == draft.model }) {
            return choice.efforts
        }
        return agent.id == "codex" ? ["low", "medium", "high", "xhigh"] : agent.effortLevels
    }

    private var startTitle: String {
        if models.count < 2 { return String(localized: "personalAgent.form.start", defaultValue: "Start") }
        return String(format: String(localized: "studio.models.start", defaultValue: "Start %@ sessions"), String(models.count))
    }

    private func select(_ ids: [String]) {
        let tool = agent.id
        var request = draft
        request.model = ids.first ?? ""
        request.effort = ""
        drafts[tool] = request
        extras[tool] = Array(ids.dropFirst())
    }

    private var modelField: some View {
        field(String(localized: "personalAgent.form.model", defaultValue: "Model")) {
            Button { showModels = true } label: {
                HStack {
                    Text(verbatim: models.isEmpty ? (draft.useOpenRouter ? "OpenRouter" : defaultLabel(cliDefaults.model)) : models.map(shown).joined(separator: " + "))
                        .lineLimit(1).truncationMode(.middle)
                        .help(models.isEmpty ? cliDefaults.model?.source ?? "" : models.joined(separator: " + "))
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }
            }.popover(isPresented: $showModels) {
                PersonalModelBrowser(tool: agent.id, presets: modelChoices.map(\.id),
                    selection: Binding(get: { models }, set: { select($0) }),
                    prices: $prices, router: draft.useOpenRouter || draft.ccSwitch?.usesOpenRouterNames == true,
                    hidesRouterPrefix: draft.ccSwitch?.usesOpenRouterNames == true)
            }
        }
    }

    private var quickModels: some View {
        HStack(spacing: 6) {
            ForEach(modelChoices.prefix(agent.id == "claude" ? 4 : 3), id: \.id) { item in
                let active = models.contains(item.id)
                Button {
                    select(active ? models.filter { $0 != item.id } : models + [item.id])
                } label: {
                    Text(verbatim: item.id.split(separator: "/").last.map(String.init) ?? item.id)
                        .lineLimit(1).truncationMode(.middle).padding(.horizontal, 9).frame(height: 26)
                        .background(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.09), in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).help(item.id).disabled(!active && models.count >= 4)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.font(.callout)
    }

    private var switchSessions: [CCSwitchAgentMetadata.Session] {
        switchMetadata.sessions.filter { $0.tool == agent.id }
    }

    /// One place to choose what this session runs on. Only the first choice
    /// follows CC Switch's global selection.
    private var switchPicker: some View {
        let accounts = switchSessions.filter(\.isAccount)
        let cards = switchSessions.filter { !$0.isAccount }
        let title = "CC Switch"
        return field(title) {
            Picker(title, selection: Binding(
                get: { draft.ccSwitch?.id ?? "" },
                set: { id in
                    let card = switchSessions.first { $0.id == id }
                    var item = draft
                    item.ccSwitch = card
                    item.model = card?.models.first.map { card?.usesOpenRouterNames == true ? "openrouter/" + $0 : $0 } ?? ""
                    item.effort = ""
                    item.profile = ""
                    drafts[agent.id] = item
                    extras[agent.id] = []
                    staleCard = false
                }
            )) {
                Text(String(format: String(localized: "personalAgent.form.ccSwitch.follow", defaultValue: "Follow current: %@"),
                            switchMetadata.tools[agent.id]?.providerAlias ?? "CLI")).tag("")
                if !accounts.isEmpty {
                    Section(String(localized: "personalAgent.form.ccSwitch.accounts", defaultValue: "Accounts, this session only")) {
                        ForEach(accounts) { Text(verbatim: $0.label).tag($0.id) }
                    }
                }
                if !cards.isEmpty {
                    Section(String(localized: "personalAgent.form.ccSwitch.cards", defaultValue: "Metered providers, this session only")) {
                        ForEach(cards) { Text(verbatim: $0.label).tag($0.id) }
                    }
                }
            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }.controlSize(.large)
    }

    private var switchText: String {
        if let card = draft.ccSwitch {
            return card.isAccount
                ? String(localized: "personalAgent.form.ccSwitch.accountHelp", defaultValue: "Only this session uses this account’s subscription. Do not make it CC Switch’s current account while the session runs, or it may have to sign in again.")
                : String(localized: "personalAgent.form.ccSwitch.cardHelp", defaultValue: "Only this session uses this provider, billed per use. Keep CC Switch open while it runs.")
        }
        if !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "personalAgent.form.modelOverride", defaultValue: "Model override for this session")
        }
        if switchSessions.isEmpty {
            return cliConfigurationText + " " + String(localized: "personalAgent.form.ccSwitch.enable", defaultValue: "To choose per session, turn on sharing with local apps in CC Switch settings.")
        }
        return cliConfigurationText
    }

    @ViewBuilder private var options: some View {
        if !switchSessions.isEmpty { switchPicker }
        // A CC Switch card replaces this OpenRouter switch, which needs a key in
        // OpenCode itself.
        if agent.id == "opencode", switchSessions.isEmpty {
            Picker(String(localized: "studio.models.provider", defaultValue: "Provider"), selection: Binding(
                get: { draft.useOpenRouter },
                set: { router in
                    var item = draft
                    item.useOpenRouter = router
                    item.model = ""
                    item.effort = ""
                    item.profile = ""
                    item.initialPrompt = ""
                    drafts[agent.id] = item
                    extras[agent.id] = []
                }
            )) {
                Text(String(localized: "personalAgent.form.openCodeProviders", defaultValue: "OpenCode’s own providers")).tag(false)
                Text(verbatim: "OpenRouter").tag(true)
            }.pickerStyle(.segmented)
        }
        HStack(alignment: .top, spacing: 14) {
            field(String(localized: "personalAgent.form.name", defaultValue: "Name")) {
                TextField(String(localized: "personalAgent.form.name.placeholder", defaultValue: "Optional"), text: binding(\.name))
            }
            if agent.modelFlag != nil { modelField }
        }.textFieldStyle(.roundedBorder).controlSize(.large)
        if !modelChoices.isEmpty { quickModels }
        if agent.id == "opencode" {
            Text(String(localized: "studio.models.openCode", defaultValue: "Selecting a model opens OpenCode Mini. OpenRouter requires a separate login via opencode auth login openrouter."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if models.count > 1 {
            Text(String(localized: "studio.models.shared", defaultValue: "Each model receives the same prompt in the same folder. Sessions may edit the same files and incur separate charges."))
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if agent.id == "codex", draft.ccSwitch == nil, !catalog.profiles.isEmpty {
            menu(String(localized: "personalAgent.form.profile", defaultValue: "Codex profile"), catalog.profiles, \.profile)
        }
        if let switchApp, agent.id == "claude" || agent.id == "codex" {
            HStack(spacing: 8) {
                Text(switchText)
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
                    menu(String(localized: "personalAgent.form.permission", defaultValue: "Permissions"), agent.permissionModes, \.permissionMode, default: cliDefaults.permission)
                }
                if !efforts.isEmpty {
                    menu(String(localized: "personalAgent.form.effort", defaultValue: "Effort"), efforts, \.effort, default: draft.model.isEmpty ? cliDefaults.effort : nil)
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
                        .frame(height: 48)
                }
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
            }
        } else {
            Text(String(format: String(localized: "personalAgent.form.ownSettings", defaultValue: "Starts with %@’s own settings."), agent.displayName))
                .foregroundStyle(.secondary)
        }
    }
}
