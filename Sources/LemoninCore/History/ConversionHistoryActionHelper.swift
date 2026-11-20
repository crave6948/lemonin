import Foundation

/// Action to perform when repeating a conversion from recent history.
public enum ConversionHistoryRepeatAction: Sendable, Equatable {
    case format(TargetFormat)
    case mergePDF
    case pipeline(ConversionPipeline)
}

/// Menu option descriptor for a single repeat format or pipeline choice.
public struct ConversionHistoryRepeatOption: Sendable, Equatable {
    public let title: String
    public let action: ConversionHistoryRepeatAction
    public let isEnabled: Bool

    public init(
        title: String,
        action: ConversionHistoryRepeatAction,
        isEnabled: Bool = true
    ) {
        self.title = title
        self.action = action
        self.isEnabled = isEnabled
    }
}

/// Describes the Repeat submenu state for a single history entry.
public struct ConversionHistoryRepeatDescriptor: Sendable, Equatable {
    public let isAvailable: Bool
    public let menuTitle: String
    public let sameConversionTitle: String?
    public let sameConversionAction: ConversionHistoryRepeatAction?
    public let formatOptions: [ConversionHistoryRepeatOption]
    public let pipelineOptions: [ConversionHistoryRepeatOption]

    public init(
        isAvailable: Bool,
        menuTitle: String,
        sameConversionTitle: String? = nil,
        sameConversionAction: ConversionHistoryRepeatAction? = nil,
        formatOptions: [ConversionHistoryRepeatOption] = [],
        pipelineOptions: [ConversionHistoryRepeatOption] = []
    ) {
        self.isAvailable = isAvailable
        self.menuTitle = menuTitle
        self.sameConversionTitle = sameConversionTitle
        self.sameConversionAction = sameConversionAction
        self.formatOptions = formatOptions
        self.pipelineOptions = pipelineOptions
    }

    public static func unavailable(menuTitle: String) -> ConversionHistoryRepeatDescriptor {
        ConversionHistoryRepeatDescriptor(isAvailable: false, menuTitle: menuTitle)
    }
}

/// Errors thrown while repeating a conversion from history.
public enum ConversionHistoryRepeatError: Error, LocalizedError, Sendable, Equatable {
    case sourceUnavailable
    case sourceNotFound(URL)
    case noConvertibleSources(TargetFormat)

    public var errorDescription: String? {
        switch self {
        case .sourceUnavailable:
            return "This conversion came from temporary text or clipboard data whose source cannot be repeated."
        case .sourceNotFound(let url):
            return "Source file no longer exists at: \(url.lastPathComponent)"
        case .noConvertibleSources(let target):
            return "None of the recorded source files can be converted to \(target.displayName)."
        }
    }
}

/// Descriptor representing a recent conversion menu entry and its action state.
public struct ConversionHistoryMenuEntry: Sendable, Equatable {
    public let title: String
    public let toolTip: String
    public let outputURL: URL
    public let fileExists: Bool
    public let openTitle: String
    public let revealTitle: String
    public let item: ConversionHistoryItem
    public let repeatDescriptor: ConversionHistoryRepeatDescriptor

    public init(
        title: String,
        toolTip: String,
        outputURL: URL,
        fileExists: Bool,
        openTitle: String,
        revealTitle: String,
        item: ConversionHistoryItem? = nil,
        repeatDescriptor: ConversionHistoryRepeatDescriptor? = nil
    ) {
        self.title = title
        self.toolTip = toolTip
        self.outputURL = outputURL
        self.fileExists = fileExists
        self.openTitle = openTitle
        self.revealTitle = revealTitle
        self.item = item ?? ConversionHistoryItem(sourceName: title, outputURL: outputURL)
        self.repeatDescriptor = repeatDescriptor ?? .unavailable(menuTitle: "Repeat (Source Unavailable)")
    }

    @MainActor
    public init(
        item: ConversionHistoryItem,
        engine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        fileManager: FileManager = .default
    ) {
        let exists = fileManager.fileExists(atPath: item.outputURL.path)
        let descriptor = ConversionHistoryActionHelper.repeatDescriptor(
            for: item,
            engine: engine,
            preferences: preferences,
            fileManager: fileManager
        )
        self.init(
            title: item.shortDisplayTitle(),
            toolTip: item.displayTitle,
            outputURL: item.outputURL,
            fileExists: exists,
            openTitle: exists ? "Open File" : "Open File (Missing)",
            revealTitle: exists ? "Reveal in Finder" : "Reveal in Finder (Missing)",
            item: item,
            repeatDescriptor: descriptor
        )
    }
}

/// Pure testable helper for building recent history menu state and dispatching workspace/history actions.
@MainActor
public enum ConversionHistoryActionHelper {
    /// Builds menu entry descriptors from the current history items.
    public static func menuEntries(
        from historyManager: ConversionHistoryManager,
        engine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        fileManager: FileManager = .default
    ) -> [ConversionHistoryMenuEntry] {
        historyManager.items.map {
            ConversionHistoryMenuEntry(
                item: $0,
                engine: engine,
                preferences: preferences,
                fileManager: fileManager
            )
        }
    }

    /// Computes available repeat options (same conversion + alternative formats/pipelines) for a history item.
    public static func repeatDescriptor(
        for item: ConversionHistoryItem,
        engine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        fileManager: FileManager = .default
    ) -> ConversionHistoryRepeatDescriptor {
        guard !item.sourceURLs.isEmpty else {
            return .unavailable(menuTitle: "Repeat (Source Unavailable)")
        }
        guard item.sourceFilesExist(fileManager: fileManager) else {
            return .unavailable(menuTitle: "Repeat (Source Missing)")
        }

        var sameConversionTitle: String? = nil
        var sameConversionAction: ConversionHistoryRepeatAction? = nil
        var excludedFormat: TargetFormat? = nil
        var excludedPipelineID: String? = nil

        switch item.effectiveConversionKind {
        case .format(let target):
            let convertible = item.sourceURLs.contains { url in
                !target.matches(fileExtension: url.pathExtension.lowercased()) &&
                engine.canConvert(from: url, to: target)
            }
            if convertible {
                sameConversionTitle = "Same Conversion (\(target.displayName))"
                sameConversionAction = .format(target)
                excludedFormat = target
            } else {
                sameConversionTitle = "Same Conversion (\(target.displayName) — Unavailable)"
            }

        case .mergePDF:
            let allMergeable = item.sourceURLs.allSatisfy { url in
                let category = SourceCategory.from(url: url)
                return category == .image || category == .pdf
            }
            if allMergeable {
                sameConversionTitle = item.sourceURLs.count > 1
                    ? "Same Conversion (Merge \(item.sourceURLs.count) Files to PDF)"
                    : "Same Conversion (Merge to PDF)"
                sameConversionAction = .mergePDF
                excludedFormat = .pdf
            } else {
                sameConversionTitle = "Same Conversion (Merge to PDF — Unavailable)"
            }

        case .pipeline(let id, let name):
            excludedPipelineID = id
            if let pipeline = preferences.pipelines.first(where: { $0.id == id }) {
                if !pipeline.steps.isEmpty {
                    sameConversionTitle = "Same Pipeline (\(pipeline.name))"
                    sameConversionAction = .pipeline(pipeline)
                } else {
                    sameConversionTitle = "Same Pipeline (\(pipeline.name) — Empty)"
                }
            } else {
                sameConversionTitle = "Same Pipeline (\(name) — Deleted)"
            }

        case nil:
            break
        }

        let formatTargets = availableRepeatFormats(
            for: item.sourceURLs,
            excluding: excludedFormat,
            engine: engine,
            preferences: preferences
        )
        let formatOptions = formatTargets.map { target in
            ConversionHistoryRepeatOption(
                title: "To \(target.displayName)",
                action: .format(target)
            )
        }

        let sourceCategories = Set(item.sourceURLs.map { SourceCategory.from(url: $0) })
        let pipelineOptions = preferences.pipelines
            .filter { pipeline in
                pipeline.isEnabled &&
                pipeline.id != excludedPipelineID &&
                !pipeline.steps.isEmpty &&
                sourceCategories.isSubset(of: Set(pipeline.supportedSources))
            }
            .map { pipeline in
                ConversionHistoryRepeatOption(
                    title: pipeline.name,
                    action: .pipeline(pipeline)
                )
            }

        guard sameConversionAction != nil || !formatOptions.isEmpty || !pipelineOptions.isEmpty else {
            return .unavailable(menuTitle: "Repeat (Unavailable)")
        }

        return ConversionHistoryRepeatDescriptor(
            isAvailable: true,
            menuTitle: "Repeat",
            sameConversionTitle: sameConversionTitle,
            sameConversionAction: sameConversionAction,
            formatOptions: formatOptions,
            pipelineOptions: pipelineOptions
        )
    }

    private static func availableRepeatFormats(
        for urls: [URL],
        excluding excludedFormat: TargetFormat?,
        engine: ConversionEngine,
        preferences: AppPreferences
    ) -> [TargetFormat] {
        guard !urls.isEmpty else { return [] }
        if urls.count == 1 {
            let sourceURL = urls[0]
            let category = SourceCategory.from(url: sourceURL)
            let currentExt = sourceURL.pathExtension.lowercased()
            return preferences.enabledSlices(for: category).filter { target in
                target != excludedFormat &&
                !target.matches(fileExtension: currentExt) &&
                engine.canConvert(from: sourceURL, to: target)
            }
        }

        let categories = Set(urls.map { SourceCategory.from(url: $0) })
        if categories == [.image] {
            return preferences.enabledSlices(for: .image).filter { target in
                target != excludedFormat &&
                !urls.allSatisfy { target.matches(fileExtension: $0.pathExtension.lowercased()) } &&
                urls.allSatisfy { engine.canConvert(from: $0, to: target) }
            }
        } else if categories == [.pdf] {
            return preferences.enabledSlices(for: .pdf).filter { target in
                target != excludedFormat &&
                urls.allSatisfy { engine.canConvert(from: $0, to: target) }
            }
        } else if categories.isSubset(of: [.image, .pdf]) {
            let pdfEnabledSet = Set(preferences.enabledSlices(for: .pdf))
            return preferences.enabledSlices(for: .image).filter { target in
                target != excludedFormat &&
                pdfEnabledSet.contains(target) &&
                !urls.allSatisfy { target.matches(fileExtension: $0.pathExtension.lowercased()) } &&
                urls.allSatisfy { engine.canConvert(from: $0, to: target) }
            }
        } else if categories.count == 1, let singleCategory = categories.first {
            return preferences.enabledSlices(for: singleCategory).filter { target in
                target != excludedFormat &&
                !urls.allSatisfy { target.matches(fileExtension: $0.pathExtension.lowercased()) } &&
                urls.allSatisfy { engine.canConvert(from: $0, to: target) }
            }
        }
        return []
    }

    /// Executes a repeat conversion (same action or new format/pipeline) on the history item's recorded source file(s).
    @discardableResult
    public static func repeatHistoryItem(
        _ item: ConversionHistoryItem,
        action: ConversionHistoryRepeatAction,
        engine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        historyManager: ConversionHistoryManager? = nil,
        destinationFolder: URL? = nil,
        clipboardManager: (any ClipboardManaging)? = nil,
        workspaceManager: (any WorkspaceManaging)? = nil,
        fileManager: FileManager = .default
    ) async throws -> [ConversionHistoryItem] {
        guard !item.sourceURLs.isEmpty else {
            throw ConversionHistoryRepeatError.sourceUnavailable
        }
        for url in item.sourceURLs {
            var isDir: ObjCBool = false
            guard url.isFileURL,
                  fileManager.fileExists(atPath: url.path, isDirectory: &isDir),
                  !isDir.boolValue else {
                throw ConversionHistoryRepeatError.sourceNotFound(url)
            }
        }

        let effectiveDestination = destinationFolder ?? preferences.customOutputFolderURL
        var recordedItems: [ConversionHistoryItem] = []

        switch action {
        case .format(let target):
            let validURLs = item.sourceURLs.filter { url in
                !target.matches(fileExtension: url.pathExtension.lowercased()) &&
                engine.canConvert(from: url, to: target)
            }
            guard !validURLs.isEmpty else {
                throw ConversionHistoryRepeatError.noConvertibleSources(target)
            }

            for url in validURLs {
                try Task.checkCancellation()
                let outputURL = try await engine.convert(
                    from: url,
                    to: target,
                    destinationFolder: effectiveDestination
                )
                let recorded = ConversionHistoryItem(
                    sourceURL: url,
                    outputURL: outputURL,
                    conversionKind: .format(target)
                )
                historyManager?.record(recorded)
                recordedItems.append(recorded)
            }

        case .mergePDF:
            try Task.checkCancellation()
            let outputURL = try await engine.mergeToPDF(
                sourceURLs: item.sourceURLs,
                destinationFolder: effectiveDestination
            )
            let recorded = ConversionHistoryItem(
                sourceURLs: item.sourceURLs,
                sourceName: item.sourceName,
                outputURL: outputURL,
                conversionKind: .mergePDF
            )
            historyManager?.record(recorded)
            recordedItems.append(recorded)

        case .pipeline(let pipeline):
            for url in item.sourceURLs {
                try Task.checkCancellation()
                let result = try await engine.execute(
                    pipeline: pipeline,
                    sourceURL: url,
                    destinationFolder: effectiveDestination,
                    isSourcePersistent: true,
                    clipboardManager: clipboardManager,
                    workspaceManager: workspaceManager
                )
                if let firstSaved = result.savedOutputURLs.first {
                    let recorded = ConversionHistoryItem(
                        sourceURL: url,
                        outputURL: firstSaved,
                        conversionKind: .pipeline(id: pipeline.id, name: pipeline.name)
                    )
                    historyManager?.record(recorded)
                    recordedItems.append(recorded)
                }
            }
        }

        return recordedItems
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
