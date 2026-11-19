import AppKit
import Foundation
import LemoninCore

/// Monitors global mouse drag events and the Shift modifier key to present
/// the lemon radial menu overlay above all windows.
@MainActor
public final class GlobalDragMonitor {
    public let overlayPanel: FloatingOverlayPanel
    public let dragTargetView: DragTargetView
    public let conversionEngine: ConversionEngine
    public let preferences: AppPreferences
    public let workspaceManager: any WorkspaceManaging
    public private(set) var stateMachine = DragSessionStateMachine()

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var baselineChangeCount: Int
    private var lastChangeCount: Int
    private var cachedURLs: [URL] = []
    private var isShiftPressed: Bool = false

    public convenience init(
        conversionEngine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        workspaceManager: (any WorkspaceManaging)? = nil
    ) {
        self.init(
            overlayPanel: FloatingOverlayPanel(),
            conversionEngine: conversionEngine,
            preferences: preferences,
            workspaceManager: workspaceManager
        )
    }

    public init(
        overlayPanel: FloatingOverlayPanel,
        conversionEngine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        workspaceManager: (any WorkspaceManaging)? = nil
    ) {
        self.overlayPanel = overlayPanel
        self.conversionEngine = conversionEngine
        self.preferences = preferences
        self.workspaceManager = workspaceManager ?? SystemWorkspaceManager.shared
        self.dragTargetView = DragTargetView()

        let initialChangeCount = NSPasteboard(name: .drag).changeCount
        self.baselineChangeCount = initialChangeCount
        self.lastChangeCount = initialChangeCount

        self.overlayPanel.contentView = self.dragTargetView
    }

    isolated deinit {
        stop()
    }

    /// Starts global and local event monitoring.
    public func start() {
        stop()
        syncDragSessionBaseline()

        let eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .flagsChanged, .leftMouseUp]

        // Global monitor for events when other apps are active (Finder, Desktop, etc.)
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleEvent(event)
            }
        }

        // Local monitor for events within lemonin
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleEvent(event)
            }
            return event
        }
    }

    /// Stops monitoring and cleans up registered monitors to prevent memory leaks.
    public func stop() {
        if let gm = globalMonitor {
            NSEvent.removeMonitor(gm)
            globalMonitor = nil
        }
        if let lm = localMonitor {
            NSEvent.removeMonitor(lm)
            localMonitor = nil
        }
        cachedURLs = []
        isShiftPressed = false
        stateMachine.cancel()
    }

    private func handleEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            handleMouseDown(event)
        case .flagsChanged:
            handleFlagsChanged(event)
        case .leftMouseDragged:
            handleMouseDragged(event)
        case .leftMouseUp:
            handleMouseUp(event)
        default:
            break
        }
    }

    private func handleMouseDown(_ event: NSEvent) {
        stateMachine.cancel()
        dismissOverlay()
        isShiftPressed = event.modifierFlags.contains(.shift)
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let shiftNowPressed = event.modifierFlags.contains(.shift)
        if shiftNowPressed != isShiftPressed {
            isShiftPressed = shiftNowPressed
            let mouseLoc = NSEvent.mouseLocation

            if isShiftPressed {
                // Ensure left mouse button is actively held down (Finding #4)
                guard (NSEvent.pressedMouseButtons & 1) != 0 else { return }

                let urls = inspectDraggedURLs()
                if !urls.isEmpty {
                    let clampedCenter = presentOverlay(for: urls, at: mouseLoc)
                    stateMachine.handleDragStarted(fileURLs: urls, isShiftPressed: true, mouseLocation: clampedCenter)
                }
            } else {
                stateMachine.handleShiftKeyUp()
                dismissOverlay(endingSession: false)
            }
        }
    }

    private func handleMouseDragged(_ event: NSEvent) {
        let mouseLoc = NSEvent.mouseLocation
        let shiftActive = event.modifierFlags.contains(.shift)
        isShiftPressed = shiftActive

        let urls = inspectDraggedURLs()
        guard !urls.isEmpty else {
            if stateMachine.isOverlayActive {
                stateMachine.cancel()
                dismissOverlay()
            }
            return
        }

        if shiftActive {
            if !stateMachine.isOverlayActive {
                let clampedCenter = presentOverlay(for: urls, at: mouseLoc)
                stateMachine.handleDragStarted(fileURLs: urls, isShiftPressed: true, mouseLocation: clampedCenter)
            } else {
                let availableItems = dragTargetView.items
                stateMachine.handleMouseMoved(to: mouseLoc, geometry: dragTargetView.geometry, sliceCount: availableItems.count)
            }
        } else {
            if stateMachine.isOverlayActive {
                stateMachine.handleShiftKeyUp()
                dismissOverlay(endingSession: false)
            } else {
                stateMachine.handleDragStarted(fileURLs: urls, isShiftPressed: false, mouseLocation: mouseLoc)
            }
        }
    }

    private func handleMouseUp(_ event: NSEvent) {
        stateMachine.cancel()
        dismissOverlay()
    }

    /// Inspects the system drag pasteboard efficiently, checking frontmost app, baseline freshness, and changeCount before reading objects.
    public func inspectDraggedURLs() -> [URL] {
        let frontmostBundleID = workspaceManager.frontmostApplicationBundleIdentifier
        let allowedBundleIDs = preferences.allowedSourceBundleIdentifierSet
        guard DragSessionStateMachine.isAllowedSourceApplication(
            bundleIdentifier: frontmostBundleID,
            allowedBundleIdentifiers: allowedBundleIDs
        ) else {
            cachedURLs = []
            lastChangeCount = baselineChangeCount
            return []
        }

        let pboard = NSPasteboard(name: .drag)
        let currentChangeCount = pboard.changeCount

        guard DragSessionStateMachine.isFreshDragPasteboard(
            currentChangeCount: currentChangeCount,
            baselineChangeCount: baselineChangeCount
        ) else {
            cachedURLs = []
            lastChangeCount = baselineChangeCount
            return []
        }

        if currentChangeCount == lastChangeCount {
            return cachedURLs
        }

        lastChangeCount = currentChangeCount
        let objects = pboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []

        let validURLs = DragSessionStateMachine.evaluateDragCandidate(
            urls: objects,
            frontmostBundleIdentifier: frontmostBundleID,
            currentChangeCount: currentChangeCount,
            baselineChangeCount: baselineChangeCount,
            allowedBundleIdentifiers: allowedBundleIDs
        )

        cachedURLs = validURLs
        return cachedURLs
    }

    @discardableResult
    private func presentOverlay(for urls: [URL], at point: CGPoint) -> CGPoint {
        guard let primaryURL = urls.first else { return point }
        let category = SourceCategory.from(url: primaryURL)
        let configuredSlices = preferences.enabledSlices(for: category)
        let currentExt = primaryURL.pathExtension.lowercased()

        let availableFormats = configuredSlices.filter { target in
            !target.matches(fileExtension: currentExt) &&
            conversionEngine.canConvert(from: primaryURL, to: target)
        }

        let enabledPipelines = preferences.enabledPipelines(for: category)

        var items: [LemonSliceItem] = availableFormats.map { .format($0) }
        if !enabledPipelines.isEmpty {
            // Main wheel consolidates all pipelines into a single clean Pipelines Hub slice
            items.append(.pipelinesHub(count: enabledPipelines.count))
        }

        guard !items.isEmpty else { return point }

        dragTargetView.hostView.viewModel.radialStyle = preferences.radialMenuStyle
        dragTargetView.hostView.viewModel.subOptionsProvider = DefaultSliceSubOptionsProvider(pipelines: enabledPipelines)

        dragTargetView.configure(
            items: items,
            sourceURL: primaryURL,
            sourceURLs: urls,
            onDropItem: { [weak self] droppedURLs, item in
                guard let self = self else { return }
                self.dismissOverlay()
                switch item {
                case .format(let target):
                    self.stateMachine.handleDrop(target: target)
                    self.performConversion(urls: droppedURLs, target: target)
                case .pipeline(let pipeline):
                    self.stateMachine.handleDrop(target: .png)
                    self.performPipeline(urls: droppedURLs, pipeline: pipeline)
                case .pipelinesHub:
                    // Pipelines Hub is an entryway to Layer 2; fast drop on the hub cancels safely
                    self.stateMachine.cancel()
                }
            },
            onDropSubOption: { [weak self] droppedURLs, subOption in
                guard let self = self else { return }
                self.dismissOverlay()
                switch subOption.action {
                case .separateConvert(let target):
                    self.stateMachine.handleDrop(target: target)
                    self.performConversion(urls: droppedURLs, target: target)
                case .mergePDF:
                    self.stateMachine.handleDrop(target: .pdf)
                    self.performMergePDF(urls: droppedURLs)
                case .customPipeline(let id):
                    if let pipeline = self.preferences.pipelines.first(where: { $0.id == id }) {
                        self.stateMachine.handleDrop(target: .png)
                        self.performPipeline(urls: droppedURLs, pipeline: pipeline)
                    }
                case .previousPage, .nextPage:
                    // Handled within radial view model
                    break
                case .custom(let identifier):
                    if identifier == "nav_back" {
                        self.dragTargetView.hostView.viewModel.navigateBackToMain()
                    }
                }
            },
            onCancel: { [weak self] in
                guard let self = self else { return }
                self.stateMachine.cancel()
                self.dismissOverlay()
            }
        )

        return overlayPanel.present(at: point)
    }

    private func performPipeline(urls: [URL], pipeline: ConversionPipeline) {
        let destinationFolder = preferences.customOutputFolderURL
        Task {
            defer {
                self.stateMachine.finishConverting()
            }

            var successfulURLs: [URL] = []
            var pipelineErrors: [(url: URL, error: Error)] = []

            for url in urls {
                do {
                    let result = try await conversionEngine.execute(
                        pipeline: pipeline,
                        sourceURL: url,
                        destinationFolder: destinationFolder
                    )
                    print("🍋 Pipeline '\(pipeline.name)' executed for \(url.lastPathComponent) -> final: \(result.finalURL.lastPathComponent)")
                    if let firstSaved = result.savedOutputURLs.first {
                        MenuBarController.shared?.recordLastConversion(sourceURL: url, outputURL: firstSaved)
                    }
                    successfulURLs.append(result.finalURL)
                } catch {
                    print("❌ Pipeline execution failed for \(url.lastPathComponent): \(error.localizedDescription)")
                    pipelineErrors.append((url: url, error: error))
                }
            }

            if !successfulURLs.isEmpty {
                SoundFeedback.shared.playSuccessSound()
            }

            if !pipelineErrors.isEmpty {
                showConversionErrorAlert(errors: pipelineErrors)
            }
        }
    }

    private func syncDragSessionBaseline(resetShift: Bool = true) {
        let currentCount = NSPasteboard(name: .drag).changeCount
        baselineChangeCount = currentCount
        lastChangeCount = currentCount
        cachedURLs = []
        if resetShift {
            isShiftPressed = false
        }
    }

    private func dismissOverlay(endingSession: Bool = true) {
        overlayPanel.dismiss()
        if endingSession {
            syncDragSessionBaseline()
        }
    }

    private func performMergePDF(urls: [URL]) {
        let destinationFolder = preferences.customOutputFolderURL
        Task {
            defer {
                self.stateMachine.finishConverting()
            }
            do {
                let outputURL = try await conversionEngine.mergeToPDF(
                    sourceURLs: urls,
                    destinationFolder: destinationFolder
                )
                print("🍋 Merged \(urls.count) files into single PDF -> \(outputURL.lastPathComponent)")
                MenuBarController.shared?.recordLastConversion(sourceURL: urls.first!, outputURL: outputURL)
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ PDF Merge failed: \(error)")
                showConversionErrorAlert(errors: [(url: urls.first!, error: error)])
            }
        }
    }

    private func performConversion(urls: [URL], target: TargetFormat) {
        let destinationFolder = preferences.customOutputFolderURL
        Task {
            defer {
                self.stateMachine.finishConverting()
            }

            // Filter to only convertible URLs that do not already match target format
            let validURLs = urls.filter { url in
                !target.matches(fileExtension: url.pathExtension.lowercased()) &&
                conversionEngine.canConvert(from: url, to: target)
            }
            guard !validURLs.isEmpty else {
                print("🍋 No convertible files in batch for target: \(target.displayName)")
                return
            }

            var successfulURLs: [URL] = []
            var conversionErrors: [(url: URL, error: Error)] = []

            for url in validURLs {
                do {
                    let outputURL = try await conversionEngine.convert(
                        from: url,
                        to: target,
                        destinationFolder: destinationFolder
                    )
                    print("🍋 Converted \(url.lastPathComponent) -> \(outputURL.lastPathComponent)")
                    MenuBarController.shared?.recordLastConversion(sourceURL: url, outputURL: outputURL)
                    successfulURLs.append(outputURL)
                } catch {
                    print("❌ Conversion error for \(url.lastPathComponent): \(error)")
                    conversionErrors.append((url: url, error: error))
                }
            }

            if !successfulURLs.isEmpty {
                SoundFeedback.shared.playSuccessSound()
            }

            if !conversionErrors.isEmpty {
                showConversionErrorAlert(errors: conversionErrors)
            }
        }
    }

    private func showConversionErrorAlert(errors: [(url: URL, error: Error)]) {
        let alert = NSAlert()
        alert.messageText = "Lemonin: Conversion Incomplete"
        let errorDetails = errors.map { "- \($0.url.lastPathComponent): \($0.error.localizedDescription)" }.joined(separator: "\n")
        alert.informativeText = "Could not convert the following file(s):\n\(errorDetails)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
