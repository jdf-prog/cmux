import AppKit
import Foundation

/// The New Agent form: which harness, and the options that harness takes.
///
/// Fields a harness does not support are disabled rather than hidden, so the
/// form keeps one shape. Every menu's first entry means "the tool's own
/// default", which adds no flag to the command.
@MainActor
final class PersonalAgentFormPresenter: NSObject {
    private let harnesses: [PersonalAgentHarness]
    private let directory: String

    private let harnessPopup = NSPopUpButton()
    private let nameField = NSTextField()
    private let modelField = NSTextField()
    private let permissionPopup = NSPopUpButton()
    private let effortPopup = NSPopUpButton()
    private let promptField = NSTextField()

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
        let alert = NSAlert()
        alert.messageText = String(localized: "personalAgent.form.title", defaultValue: "New Agent")
        alert.informativeText = String(
            format: String(localized: "personalAgent.form.directory", defaultValue: "Starts in %@"),
            (directory as NSString).abbreviatingWithTildeInPath
        )
        alert.addButton(withTitle: String(localized: "personalAgent.form.start", defaultValue: "Start"))
        alert.addButton(withTitle: String(localized: "personalAgent.form.cancel", defaultValue: "Cancel"))
        alert.accessoryView = makeForm()
        harnessChanged()
        guard alert.runCmuxModal() == .alertFirstButtonReturn else { return nil }

        let harness = selectedHarness
        return PersonalAgentLaunchRequest(
            harnessID: harness.id,
            name: nameField.isEnabled ? nameField.stringValue : "",
            model: modelField.isEnabled ? modelField.stringValue : "",
            workingDirectory: directory,
            permissionMode: selection(of: permissionPopup),
            effort: selection(of: effortPopup),
            initialPrompt: promptField.isEnabled ? promptField.stringValue : ""
        )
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

    private var selectedHarness: PersonalAgentHarness {
        harnesses[max(0, min(harnessPopup.indexOfSelectedItem, harnesses.count - 1))]
    }

    /// The chosen value of an options menu; the first entry is "default".
    private func selection(of popup: NSPopUpButton) -> String {
        guard popup.isEnabled, popup.indexOfSelectedItem > 0 else { return "" }
        return popup.selectedItem?.representedObject as? String ?? ""
    }

    private func makeForm() -> NSView {
        harnessPopup.addItems(withTitles: harnesses.map(\.displayName))
        harnessPopup.target = self
        harnessPopup.action = #selector(harnessChanged)
        nameField.placeholderString = String(
            localized: "personalAgent.form.name.placeholder", defaultValue: "Optional"
        )
        modelField.placeholderString = String(
            localized: "personalAgent.form.model.placeholder", defaultValue: "Tool default"
        )
        promptField.placeholderString = String(
            localized: "personalAgent.form.prompt.placeholder", defaultValue: "Optional first message"
        )
        let rows: [(String, NSView)] = [
            (String(localized: "personalAgent.form.agent", defaultValue: "Agent"), harnessPopup),
            (String(localized: "personalAgent.form.name", defaultValue: "Name"), nameField),
            (String(localized: "personalAgent.form.model", defaultValue: "Model"), modelField),
            (String(localized: "personalAgent.form.permission", defaultValue: "Permissions"), permissionPopup),
            (String(localized: "personalAgent.form.effort", defaultValue: "Effort"), effortPopup),
            (String(localized: "personalAgent.form.prompt", defaultValue: "Prompt"), promptField),
        ]
        let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        for row in rows {
            row.1.translatesAutoresizingMaskIntoConstraints = false
            row.1.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 190))
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            grid.topAnchor.constraint(equalTo: container.topAnchor),
        ])
        return container
    }

    @objc private func harnessChanged() {
        let harness = selectedHarness
        nameField.isEnabled = harness.sessionNameFlag != nil
        modelField.isEnabled = harness.modelFlag != nil
        promptField.isEnabled = harness.acceptsInitialPrompt
        fill(permissionPopup, with: harness.permissionFlag == nil ? [] : harness.permissionModes)
        fill(effortPopup, with: harness.effortArguments.isEmpty ? [] : harness.effortLevels)
    }

    private func fill(_ popup: NSPopUpButton, with values: [String]) {
        popup.removeAllItems()
        popup.addItem(withTitle: String(localized: "personalAgent.form.default", defaultValue: "Tool default"))
        for value in values {
            popup.addItem(withTitle: value)
            popup.lastItem?.representedObject = value
        }
        popup.isEnabled = !values.isEmpty
    }
}
