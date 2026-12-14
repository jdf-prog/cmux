import AppKit

/// Nests a subagent's row under the session that started it.
///
/// The link is an ordinary sidebar status entry on the child workspace, set
/// with `cmux set-status subagent.parent <parent title>`. Status entries are
/// already published, persisted with the workspace and settable from any
/// agent, so nesting needs no state of its own: a row with the entry is
/// indented one level further than its neighbours.
struct SidebarSubagentNesting {
    static let statusKey = "subagent.parent"

    @MainActor
    static func indent(_ model: SidebarWorkspaceRowModel) -> CGFloat {
        let step = SidebarWorkspaceGroupingMetrics.memberIndent
        return (model.isGrouped ? step : 0) + (model.snapshot.isSubagent ? step : 0)
    }

    /// Shows the agent's brand mark before the row title, or hides the slot.
    @MainActor
    static func configureLogo(_ view: NSImageView, assetName: String?) {
        let image = assetName.flatMap { name in
            name == "terminal" ? NSImage(systemSymbolName: name, accessibilityDescription: nil)
                : NSImage(named: name) ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        }
        view.image = image
        view.isHidden = image == nil
    }
}
