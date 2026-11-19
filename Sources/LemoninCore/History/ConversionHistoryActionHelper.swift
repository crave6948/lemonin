import Foundation

/// Descriptor representing a recent conversion menu entry and its action state.
public struct ConversionHistoryMenuEntry: Sendable, Equatable {
    public let title: String
    public let toolTip: String
    public let outputURL: URL
    public let fileExists: Bool
    public let openTitle: String
    public let revealTitle: String

    public init(
        title: String,
        toolTip: String,
        outputURL: URL,
        fileExists: Bool,
        openTitle: String,
        revealTitle: String
    ) {
        self.title = title
        self.toolTip = toolTip
        self.outputURL = outputURL
        self.fileExists = fileExists
        self.openTitle = openTitle
        self.revealTitle = revealTitle
    }

    public init(item: ConversionHistoryItem) {
        let exists = item.fileExists
        self.init(
            title: item.shortDisplayTitle(),
            toolTip: item.displayTitle,
            outputURL: item.outputURL,
            fileExists: exists,
            openTitle: exists ? "Open File" : "Open File (Missing)",
            revealTitle: exists ? "Reveal in Finder" : "Reveal in Finder (Missing)"
        )
    }
}

/// Pure testable helper for building recent history menu state and dispatching workspace/history actions.
@MainActor
public enum ConversionHistoryActionHelper {
    /// Builds menu entry descriptors from the current history items.
    public static func menuEntries(from historyManager: ConversionHistoryManager) -> [ConversionHistoryMenuEntry] {
        historyManager.items.map(ConversionHistoryMenuEntry.init(item:))
    }

    /// Opens the converted output file if it still exists on disk.
    @discardableResult
    public static func openHistoryItem(
        outputURL: URL,
        workspaceManager: any WorkspaceManaging,
        fileManager: FileManager = .default
    ) -> Bool {
        guard fileManager.fileExists(atPath: outputURL.path) else {
            return false
        }
        return workspaceManager.open(outputURL)
    }

    /// Reveals the converted output file in Finder if it still exists on disk.
    @discardableResult
    public static func revealHistoryItem(
        outputURL: URL,
        workspaceManager: any WorkspaceManaging,
        fileManager: FileManager = .default
    ) -> Bool {
        guard fileManager.fileExists(atPath: outputURL.path) else {
            return false
        }
        workspaceManager.activateFileViewerSelecting([outputURL])
        return true
    }

    /// Clears all recorded history items from the manager and persistent storage.
    public static func clearHistory(using historyManager: ConversionHistoryManager) {
        historyManager.clear()
    }
}
