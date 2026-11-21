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
    private var cachedPayload: DragPayload? = nil
    private var isShiftPressed: Bool = false
    private var dragSourceApplication: NSRunningApplication? = nil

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
        cachedPayload = nil
        isShiftPressed = false
        dragSourceApplication = nil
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

                if let payload = inspectDraggedPayload(),
                   let clampedCenter = presentOverlay(for: payload, at: mouseLoc) {
                    stateMachine.handleDragStarted(payload: payload, isShiftPressed: true, mouseLocation: clampedCenter)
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

        guard let payload = inspectDraggedPayload() else {
            if stateMachine.isOverlayActive {
                stateMachine.cancel()
                dismissOverlay()
            }
            return
        }

        if shiftActive {
            if !stateMachine.isOverlayActive {
                if let clampedCenter = presentOverlay(for: payload, at: mouseLoc) {
                    stateMachine.handleDragStarted(payload: payload, isShiftPressed: true, mouseLocation: clampedCenter)
                }
            } else {
                let availableItems = dragTargetView.items
                stateMachine.handleMouseMoved(to: mouseLoc, geometry: dragTargetView.geometry, sliceCount: availableItems.count)
            }
        } else {
            if stateMachine.isOverlayActive {
                stateMachine.handleShiftKeyUp()
                dismissOverlay(endingSession: false)
            } else {
                stateMachine.handleDragStarted(payload: payload, isShiftPressed: false, mouseLocation: mouseLoc)
            }
        }
    }

    private func handleMouseUp(_ event: NSEvent) {
        stateMachine.cancel()
        dismissOverlay()
    }

    /// Inspects the system drag pasteboard efficiently, checking baseline freshness, active validated session cache,
    /// frontmost app (when validating a new drag pasteboard), and changeCount before reading objects.
    public func inspectDraggedPayload() -> DragPayload? {
        let pboard = NSPasteboard(name: .drag)
        let currentChangeCount = pboard.changeCount

        guard DragSessionStateMachine.isFreshDragPasteboard(
            currentChangeCount: currentChangeCount,
            baselineChangeCount: baselineChangeCount
        ) else {
            cachedPayload = nil
            dragSourceApplication = nil
            lastChangeCount = baselineChangeCount
            return nil
        }

        // Preserve an already-validated drag session even if macOS transiently reports
        // a different or nil frontmostApplication mid-drag (e.g. drag spring-loading).
        if DragSessionStateMachine.shouldReuseValidatedDragSession(
            currentChangeCount: currentChangeCount,
            baselineChangeCount: baselineChangeCount,
            lastValidatedChangeCount: lastChangeCount,
            hasCachedPayload: cachedPayload != nil
        ) {
            return cachedPayload
        }

        let frontmostBundleID = workspaceManager.frontmostApplicationBundleIdentifier
        let allowedBundleIDs = preferences.allowedSourceBundleIdentifierSet
        guard DragSessionStateMachine.isAllowedSourceApplication(
            bundleIdentifier: frontmostBundleID,
            allowedBundleIdentifiers: allowedBundleIDs
        ) else {
            cachedPayload = nil
            dragSourceApplication = nil
            lastChangeCount = baselineChangeCount
            return nil
        }

        if currentChangeCount == lastChangeCount {
            return cachedPayload
        }

        lastChangeCount = currentChangeCount

        // Capture source app before pasteboard IPC and verify it matches the validated frontmost bundle ID.
        let normalizedBundleID = frontmostBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidateSourceApp: NSRunningApplication?
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           frontmost.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedBundleID {
            candidateSourceApp = frontmost
        } else {
            candidateSourceApp = nil
        }

        let (evaluated, _) = DragSessionStateMachine.readDragPayload(from: pboard)

        dragSourceApplication = (evaluated != nil) ? candidateSourceApp : nil

        cachedPayload = evaluated
        return cachedPayload
    }

    /// Returns dragged convertible local file URLs if the active drag payload contains files.
    public func inspectDraggedURLs() -> [URL] {
        guard case .files(let urls) = inspectDraggedPayload() else { return [] }
        return urls
    }

    @discardableResult
    private func presentOverlay(for payload: DragPayload, at point: CGPoint) -> CGPoint? {
        let availableFormats: [TargetFormat]
        let enabledPipelines: [ConversionPipeline]

        switch payload {
        case .files(let urls):
            guard let primaryURL = urls.first else { return nil }
            let category = SourceCategory.from(url: primaryURL)
            let configuredSlices = preferences.enabledSlices(for: category)
            let currentExt = primaryURL.pathExtension.lowercased()

            availableFormats = configuredSlices.filter { target in
                !target.matches(fileExtension: currentExt) &&
                conversionEngine.canConvert(from: primaryURL, to: target)
            }
            enabledPipelines = preferences.enabledPipelines(for: category)

        case .text:
            let configuredSlices = preferences.enabledSlices(for: .text)
            let syntheticTextURL = URL(fileURLWithPath: "/tmp/text.txt")
            availableFormats = configuredSlices.filter { target in
                conversionEngine.canConvert(from: syntheticTextURL, to: target)
            }
            enabledPipelines = preferences.enabledPipelines(for: .text)
        }

        var items: [LemonSliceItem] = availableFormats.map { .format($0) }
        if !enabledPipelines.isEmpty {
            // Main wheel consolidates all pipelines into a single clean Pipelines Hub slice
            items.append(.pipelinesHub(count: enabledPipelines.count))
        }

        guard !items.isEmpty else { return nil }

        dragTargetView.hostView.viewModel.resetState()
        dragTargetView.hostView.viewModel.radialStyle = preferences.radialMenuStyle
        dragTargetView.hostView.viewModel.subOptionsProvider = DefaultSliceSubOptionsProvider(pipelines: enabledPipelines)

        dragTargetView.configure(
            items: items,
            payload: payload,
            onDropItem: { [weak self] droppedPayload, item in
                guard let self = self else { return }
                self.dismissOverlay()
                switch item {
                case .format(let target):
                    self.stateMachine.handleDrop(target: target)
                    switch droppedPayload {
                    case .files(let droppedURLs):
                        self.performConversion(urls: droppedURLs, target: target)
                    case .text(let rawText):
                        self.performTextConversion(text: rawText, target: target)
                    }
                case .pipeline(let pipeline):
                    self.stateMachine.handleDrop(target: .png)
                    switch droppedPayload {
                    case .files(let droppedURLs):
                        self.performPipeline(urls: droppedURLs, pipeline: pipeline)
                    case .text(let rawText):
                        self.performTextPipeline(text: rawText, pipeline: pipeline)
                    }
                case .pipelinesHub:
                    // Pipelines Hub is an entryway to Layer 2; fast drop on the hub cancels safely
                    self.stateMachine.cancel()
                }
            },
            onDropSubOption: { [weak self] droppedPayload, subOption in
                guard let self = self else { return }
                self.dismissOverlay()
                switch subOption.action {
                case .separateConvert(let target):
                    self.stateMachine.handleDrop(target: target)
                    switch droppedPayload {
                    case .files(let droppedURLs):
                        self.performConversion(urls: droppedURLs, target: target)
                    case .text(let rawText):
                        self.performTextConversion(text: rawText, target: target)
                    }
                case .mergePDF:
                    guard case .files(let droppedURLs) = droppedPayload else {
                        self.stateMachine.cancel()
                        return
                    }
                    self.stateMachine.handleDrop(target: .pdf)
                    self.performMergePDF(urls: droppedURLs)
                case .customPipeline(let id):
                    if let pipeline = self.preferences.pipelines.first(where: { $0.id == id }) {
                        self.stateMachine.handleDrop(target: .png)
                        switch droppedPayload {
                        case .files(let droppedURLs):
                            self.performPipeline(urls: droppedURLs, pipeline: pipeline)
                        case .text(let rawText):
                            self.performTextPipeline(text: rawText, pipeline: pipeline)
                        }
                    }
                case .previousPage, .nextPage:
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

    private func performTextConversion(text: String, target: TargetFormat) {
        let destinationFolder = preferences.configuredOutputFolderURL
        Task {
            defer {
                self.stateMachine.finishConverting()
            }

            do {
                let staged = try TextStaging.stage(text, prefix: "Text")
                defer { staged.cleanup() }

                let outputURL = try await conversionEngine.convert(
                    from: staged.fileURL,
                    to: target,
                    destinationFolder: destinationFolder
                )
                print("🍋 Converted dragged text -> \(outputURL.lastPathComponent)")
                MenuBarController.shared?.recordLastConversion(
                    sourceURLs: [],
                    sourceName: staged.fileURL.lastPathComponent,
                    outputURL: outputURL,
                    conversionKind: .format(target)
                )
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ Text conversion error: \(error)")
                showConversionErrorAlert(errors: [(url: URL(fileURLWithPath: "/Text"), error: error)])
            }
        }
    }

    private func performTextPipeline(text: String, pipeline: ConversionPipeline) {
        let destinationFolder = preferences.configuredOutputFolderURL
        Task {
            defer {
                self.stateMachine.finishConverting()
            }

            do {
                let staged = try TextStaging.stage(text, prefix: "Text")
                defer { staged.cleanup() }

                let result = try await conversionEngine.execute(
                    pipeline: pipeline,
                    sourceURL: staged.fileURL,
                    destinationFolder: destinationFolder,
                    isSourcePersistent: false
                )
                print("🍋 Pipeline '\(pipeline.name)' executed for dragged text")
                if let firstSaved = result.savedOutputURLs.first {
                    MenuBarController.shared?.recordLastConversion(
                        sourceURLs: [],
                        sourceName: staged.fileURL.lastPathComponent,
                        outputURL: firstSaved,
                        conversionKind: .pipeline(id: pipeline.id, name: pipeline.name)
                    )
                }
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ Text pipeline execution failed: \(error.localizedDescription)")
                showConversionErrorAlert(errors: [(url: URL(fileURLWithPath: "/Text"), error: error)])
            }
        }
    }

    private func performPipeline(urls: [URL], pipeline: ConversionPipeline) {
        let destinationFolder = preferences.customOutputFolderURL
        Task {
            defer {
                self.stateMachine.finishConverting()
            }

            var successCount = 0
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
                        MenuBarController.shared?.recordLastConversion(
                            sourceURL: url,
                            outputURL: firstSaved,
                            conversionKind: .pipeline(id: pipeline.id, name: pipeline.name)
                        )
                    }
                    successCount += 1
                } catch {
                    print("❌ Pipeline execution failed for \(url.lastPathComponent): \(error.localizedDescription)")
                    pipelineErrors.append((url: url, error: error))
                }
            }

            if successCount > 0 {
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
        cachedPayload = nil
        if resetShift {
            isShiftPressed = false
        }
    }

    private func dismissOverlay(endingSession: Bool = true) {
        if endingSession {
            // Cancel pending dwell timers immediately without clearing hoveredIndex/navigationLevel,
            // because macOS delivers global leftMouseUp a few ms before DragTargetView.prepareForDragOperation.
            dragTargetView.hostView.viewModel.cancelDwell()
            dragTargetView.hostView.viewModel.cancelBackDwell()
            dragTargetView.hostView.viewModel.cancelPaginationDwell()
        } else {
            // Trigger key released mid-drag (no drop pending): ignore further drag hits and reset hover/sub-layer
            // state immediately so cursor motion or mouse release during fade-out cannot re-arm dwell or trigger a drop.
            overlayPanel.ignoresMouseEvents = true
            dragTargetView.hostView.viewModel.clearHover()
        }

        let wasVisible = overlayPanel.isVisible
        let appToRestore = wasVisible ? dragSourceApplication : nil
        if endingSession {
            dragSourceApplication = nil
        }

        overlayPanel.dismiss { [weak self] in
            guard let self,
                  let appToRestore,
                  !appToRestore.isTerminated,
                  NSApp.isActive,
                  !self.overlayPanel.isVisible,
                  NSApp.modalWindow == nil,
                  NSApp.keyWindow == nil else {
                return
            }
            if #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: appToRestore)
            }
            appToRestore.activate(options: [])
        }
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
                MenuBarController.shared?.recordLastConversion(
                    sourceURLs: urls,
                    outputURL: outputURL,
                    conversionKind: .mergePDF
                )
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
                    MenuBarController.shared?.recordLastConversion(
                        sourceURL: url,
                        outputURL: outputURL,
                        conversionKind: .format(target)
                    )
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
