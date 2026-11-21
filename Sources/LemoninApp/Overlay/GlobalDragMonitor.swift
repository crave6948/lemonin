import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import LemoninCore

/// Snapshot of macOS permissions required for drag monitoring and custom trigger keybinds.
public struct TriggerPermissionStatus: Equatable, Sendable {
    public let isAccessibilityTrusted: Bool
    public let isInputMonitoringGranted: Bool
    public let isEventTapAvailable: Bool

    public init(
        isAccessibilityTrusted: Bool,
        isInputMonitoringGranted: Bool,
        isEventTapAvailable: Bool
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isInputMonitoringGranted = isInputMonitoringGranted
        self.isEventTapAvailable = isEventTapAvailable
    }

    /// Custom keybind configuration and capture require Accessibility and a working `CGEventTap`.
    public var canUseCustomKeybind: Bool {
        isAccessibilityTrusted && isEventTapAvailable
    }
}

/// Monitors global mouse drag events and the configured trigger keybind (default Shift or custom 1–4 key combo)
/// to present the lemon radial menu overlay above all windows.
@MainActor
public final class GlobalDragMonitor {
    public static var shared: GlobalDragMonitor?

    public let overlayPanel: FloatingOverlayPanel
    public let dragTargetView: DragTargetView
    public let conversionEngine: ConversionEngine
    public let preferences: AppPreferences
    public let workspaceManager: any WorkspaceManaging
    public private(set) var stateMachine = DragSessionStateMachine()

    public private(set) var isEventTapActive: Bool = false
    public private(set) var eventTapFailed: Bool = false
    public private(set) var lastEventTapError: String?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var eventTap: CFMachPort?
    private var eventTapRunLoopSource: CFRunLoopSource?
    private var preferencesCancellable: AnyCancellable?
    private var isStarted: Bool = false
    private var isHandlingTapEvent: Bool = false
    private var cachedTriggerConfig: TriggerKeybindConfig

    private var baselineChangeCount: Int
    private var lastChangeCount: Int
    private var cachedPayload: DragPayload? = nil
    private var dragSourceApplication: NSRunningApplication? = nil
    private var triggerMatcher = TriggerKeyMatcher()
    private var isTriggerCurrentlyActive: Bool = false
    private var suppressedKeyCodes: Set<UInt16> = []

    /// Active recording callbacks installed while Settings is capturing a new custom keybind.
    private var keybindRecordingHandler: ((CGEventType, UInt16, UInt64, Bool) -> Void)?
    private var keybindRecordingInterruptedHandler: ((String?) -> Void)?

    public static let keyboardTapEventMask: CGEventMask =
        (1 << CGEventType.keyDown.rawValue)
        | (1 << CGEventType.keyUp.rawValue)
        | (1 << CGEventType.flagsChanged.rawValue)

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
        self.cachedTriggerConfig = preferences.triggerKeybindConfig

        let initialChangeCount = NSPasteboard(name: .drag).changeCount
        self.baselineChangeCount = initialChangeCount
        self.lastChangeCount = initialChangeCount

        self.overlayPanel.contentView = self.dragTargetView
    }

    isolated deinit {
        stop()
    }

    /// The trigger configuration currently enforced at runtime (read from in-memory cache; zero I/O).
    /// Falls back safely to default Shift if custom mode is configured but the keyboard event tap is unavailable.
    public var effectiveTriggerConfig: TriggerKeybindConfig {
        if cachedTriggerConfig.isCustomActive && !isEventTapActive {
            return .defaultShift
        }
        return cachedTriggerConfig
    }

    /// Starts global and local event monitoring (and installs the keyboard `CGEventTap` if custom trigger is active).
    public func start() {
        stop()
        isStarted = true
        cachedTriggerConfig = preferences.triggerKeybindConfig
        syncDragSessionBaseline(resetMatcher: true)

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

        // Observe preference changes on the next main run-loop turn (after defaults have been written),
        // short-circuiting unrelated preference edits (sound, slices, folder) so we don't churn the event tap.
        preferencesCancellable = preferences.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let updated = self.preferences.triggerKeybindConfig
                guard updated != self.cachedTriggerConfig else { return }
                self.cachedTriggerConfig = updated
                self.syncEventTapForCurrentState()
            }

        syncEventTapForCurrentState()
    }

    /// Stops monitoring and cleans up registered monitors and event taps to prevent memory leaks.
    public func stop() {
        isStarted = false
        preferencesCancellable?.cancel()
        preferencesCancellable = nil
        keybindRecordingHandler = nil
        keybindRecordingInterruptedHandler = nil
        teardownEventTap()

        if let gm = globalMonitor {
            NSEvent.removeMonitor(gm)
            globalMonitor = nil
        }
        if let lm = localMonitor {
            NSEvent.removeMonitor(lm)
            localMonitor = nil
        }
        cachedPayload = nil
        dragSourceApplication = nil
        triggerMatcher.reset()
        suppressedKeyCodes.removeAll()
        isTriggerCurrentlyActive = false
        eventTapFailed = false
        lastEventTapError = nil
        stateMachine.cancel()
    }

    /// Re-evaluates trigger preferences and retries creating the keyboard event tap if needed
    /// (for example after the user grants or revokes permissions in System Settings).
    public func refreshTriggerMonitoring() {
        cachedTriggerConfig = preferences.triggerKeybindConfig
        guard isStarted else { return }
        syncEventTapForCurrentState()
    }

    /// Enters keybind recording mode using the shared `CGEventTap`, swallowing all keyboard events
    /// (including `⌘Q`, `⌘Tab`, and regular letters) until `endKeybindRecording()` is called.
    /// - Returns: `true` if the event tap is active and recording started; `false` if permission/tap creation failed.
    @discardableResult
    public func beginKeybindRecording(
        handler: @escaping @MainActor (CGEventType, UInt16, UInt64, Bool) -> Void,
        onInterrupted: (@MainActor (String?) -> Void)? = nil
    ) -> Bool {
        guard AXIsProcessTrusted() else {
            teardownEventTap()
            eventTapFailed = true
            lastEventTapError = "Accessibility permission is required to record a custom keybind."
            return false
        }

        // Dismiss any active overlay before capturing keys.
        stateMachine.cancel()
        dismissOverlay()
        triggerMatcher.reset()
        suppressedKeyCodes.removeAll()
        isTriggerCurrentlyActive = false

        keybindRecordingHandler = handler
        keybindRecordingInterruptedHandler = onInterrupted
        let ready = ensureEventTapInstalled()
        if !ready {
            keybindRecordingHandler = nil
            keybindRecordingInterruptedHandler = nil
        }
        return ready
    }

    /// Exits keybind recording mode and reconciles event tap state with the active trigger preference.
    /// Safely defers tap teardown when called synchronously from inside `handleTapEvent`.
    public func endKeybindRecording() {
        keybindRecordingHandler = nil
        keybindRecordingInterruptedHandler = nil
        cachedTriggerConfig = preferences.triggerKeybindConfig
        triggerMatcher.reset()
        suppressedKeyCodes.removeAll()
        isTriggerCurrentlyActive = false

        if isHandlingTapEvent {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.isStarted {
                    self.syncEventTapForCurrentState()
                } else {
                    self.teardownEventTap()
                }
            }
        } else if isStarted {
            syncEventTapForCurrentState()
        } else {
            teardownEventTap()
        }
    }

    // MARK: - Permission Checks

    /// Checks Accessibility, Input Monitoring, and whether a keyboard `.defaultTap` can currently be created.
    /// Does not prompt the user for permissions.
    public static func checkPermissionStatus(activeMonitor: GlobalDragMonitor? = nil) -> TriggerPermissionStatus {
        let isAX = AXIsProcessTrusted()
        let isInputMonitoring = CGPreflightListenEventAccess()
        let monitor = activeMonitor ?? shared

        guard isAX else {
            return TriggerPermissionStatus(
                isAccessibilityTrusted: false,
                isInputMonitoringGranted: isInputMonitoring,
                isEventTapAvailable: false
            )
        }

        if let monitor, monitor.isEventTapActive, let tap = monitor.eventTap,
           CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) {
            return TriggerPermissionStatus(
                isAccessibilityTrusted: true,
                isInputMonitoringGranted: isInputMonitoring,
                isEventTapAvailable: true
            )
        }

        let probeSucceeded = probeKeyboardEventTapAvailability()
        return TriggerPermissionStatus(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: isInputMonitoring,
            isEventTapAvailable: probeSucceeded
        )
    }

    private static let probeTapCallback: CGEventTapCallBack = { _, _, event, _ in
        Unmanaged.passUnretained(event)
    }

    private static func probeKeyboardEventTapAvailability() -> Bool {
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: keyboardTapEventMask,
            callback: probeTapCallback,
            userInfo: nil
        ) else {
            return false
        }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        return true
    }

    // MARK: - CGEventTap Lifecycle

    private func syncEventTapForCurrentState() {
        let needsTap = (keybindRecordingHandler != nil) || cachedTriggerConfig.isCustomActive

        if needsTap {
            _ = ensureEventTapInstalled()
        } else {
            teardownEventTap()
            eventTapFailed = false
            lastEventTapError = nil
        }
    }

    @discardableResult
    private func ensureEventTapInstalled() -> Bool {
        // Always verify live Accessibility trust BEFORE reusing an existing tap so runtime revocation
        // tears down the tap and falls back cleanly to default Shift.
        guard AXIsProcessTrusted() else {
            teardownEventTap()
            eventTapFailed = true
            lastEventTapError = "Accessibility permission is required for custom trigger keybinds."
            return false
        }

        if let existingTap = eventTap, CFMachPortIsValid(existingTap) {
            CGEvent.tapEnable(tap: existingTap, enable: true)
            if CGEvent.tapIsEnabled(tap: existingTap) {
                isEventTapActive = true
                eventTapFailed = false
                lastEventTapError = nil
                return true
            }
            teardownEventTap()
        }

        teardownEventTap()

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.keyboardTapEventMask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            isEventTapActive = false
            eventTapFailed = true
            lastEventTapError = "Unable to start keyboard event tap. Check Accessibility and Input Monitoring permissions."
            print("⚠️ [Lemonin] Failed to create CGEventTap; falling back to default Shift trigger.")
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            isEventTapActive = false
            eventTapFailed = true
            lastEventTapError = "Unable to attach keyboard event tap to run loop."
            return false
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        guard CGEvent.tapIsEnabled(tap: tap) else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(tap)
            isEventTapActive = false
            eventTapFailed = true
            lastEventTapError = "Keyboard event tap was disabled by macOS. Check Accessibility and Input Monitoring permissions."
            return false
        }

        self.eventTap = tap
        self.eventTapRunLoopSource = source
        self.isEventTapActive = true
        self.eventTapFailed = false
        self.lastEventTapError = nil
        return true
    }

    private func teardownEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = eventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            eventTapRunLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isEventTapActive = false
        suppressedKeyCodes.removeAll()
    }

    private static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let monitor = Unmanaged<GlobalDragMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            monitor.handleTapEvent(proxy: proxy, type: type, event: event)
        }
    }

    private func handleTapEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        isHandlingTapEvent = true
        defer { isHandlingTapEvent = false }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            triggerMatcher.reset()
            suppressedKeyCodes.removeAll()

            // Cancel any in-progress recording so a dropped keyUp can never trap Esc while swallowing all keys.
            if let interrupted = keybindRecordingInterruptedHandler {
                keybindRecordingHandler = nil
                keybindRecordingInterruptedHandler = nil
                DispatchQueue.main.async {
                    interrupted("Key capture was interrupted by macOS. Click Record to try again.")
                }
            }

            if isTriggerCurrentlyActive {
                isTriggerCurrentlyActive = false
                if stateMachine.isOverlayActive {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.isTriggerCurrentlyActive else { return }
                        self.stateMachine.handleTriggerDeactivated()
                        self.dismissOverlay(endingSession: false)
                    }
                }
            }

            var reenabled = false
            if AXIsProcessTrusted(), let tap = eventTap, CFMachPortIsValid(tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                reenabled = CGEvent.tapIsEnabled(tap: tap)
            }
            if !reenabled {
                isEventTapActive = false
                eventTapFailed = true
                lastEventTapError = "Keyboard event tap was disabled by macOS. Falling back to default Shift."
                DispatchQueue.main.async { [weak self] in
                    self?.teardownEventTap()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown || type == .keyUp || type == .flagsChanged else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flagsRaw = event.flags.rawValue
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if let recordingHandler = keybindRecordingHandler {
            recordingHandler(type, keyCode, flagsRaw, isAutorepeat)
            return nil
        }

        switch type {
        case .flagsChanged:
            triggerMatcher.handleFlagsChanged(keyCode: keyCode, flagsRawValue: flagsRaw)
        case .keyDown:
            if isAutorepeat {
                triggerMatcher.reconcileModifiers(flagsRawValue: flagsRaw)
            } else {
                triggerMatcher.handleKeyDown(keyCode: keyCode, flagsRawValue: flagsRaw)
            }
        case .keyUp:
            triggerMatcher.handleKeyUp(keyCode: keyCode, flagsRawValue: flagsRaw)
        default:
            break
        }

        let config = effectiveTriggerConfig
        let isLeftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0

        // Only inspect the drag pasteboard on the fast path when a combo non-modifier key is pressed during a mouse hold.
        var shouldSuppress = false
        if type == .keyDown || type == .keyUp {
            let isComboNonModifierKeyDown = (type == .keyDown)
                && isLeftMouseDown
                && config.isCustomActive
                && (config.customCombo?.nonModifierKeyCodes.contains(keyCode) == true)
            let isDragActive = isComboNonModifierKeyDown
                && (stateMachine.isDragging || (inspectDraggedPayload() != nil))

            shouldSuppress = TriggerKeyMatcher.shouldSuppressNonModifierKey(
                keyCode: keyCode,
                isKeyDown: type == .keyDown,
                isAutorepeat: isAutorepeat,
                isDragActive: isDragActive,
                config: config,
                suppressedKeyCodes: &suppressedKeyCodes
            )
        }

        let triggerNowActive = triggerMatcher.isTriggered(for: config)
        handleTriggerStateTransition(isNowActive: triggerNowActive, isLeftMouseDown: isLeftMouseDown, deferUI: true)

        return shouldSuppress ? nil : Unmanaged.passUnretained(event)
    }

    // MARK: - Passive NSEvent Handlers

    private func handleEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            handleMouseDown(event)
        case .flagsChanged:
            // Avoid double-processing when the active CGEventTap is already handling flagsChanged.
            guard !isEventTapActive, keybindRecordingHandler == nil else { return }
            handlePassiveFlagsChanged(event)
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
        dismissOverlay(endingSession: true)

        // Prune stale non-modifier keys whose keyUp was missed (e.g. during macOS Secure Input or sleep/wake).
        // Modifier keys are excluded by `pruneReleasedKeys` because macOS HID keyState reports false for right modifiers.
        let hidCheck: (UInt16) -> Bool = { keyCode in
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode(keyCode))
        }
        triggerMatcher.pruneReleasedKeys(isKeyDown: hidCheck)
        suppressedKeyCodes = suppressedKeyCodes.filter(hidCheck)

        // Only reconcile from NSEvent.modifierFlags in passive mode; when CGEventTap is active it is the
        // single synchronous source of truth (avoids stale async NSEvent flags wiping Fn or recent modifiers).
        if !isEventTapActive {
            triggerMatcher.reconcileModifiers(flagsRawValue: UInt64(NSEvent.modifierFlags.rawValue))
        }
        isTriggerCurrentlyActive = triggerMatcher.isTriggered(for: effectiveTriggerConfig)
    }

    private func handlePassiveFlagsChanged(_ event: NSEvent) {
        triggerMatcher.handleFlagsChanged(
            keyCode: event.keyCode,
            flagsRawValue: UInt64(event.modifierFlags.rawValue)
        )
        let triggerNowActive = triggerMatcher.isTriggered(for: effectiveTriggerConfig)
        let isLeftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
        handleTriggerStateTransition(isNowActive: triggerNowActive, isLeftMouseDown: isLeftMouseDown, deferUI: false)
    }

    private func handleTriggerStateTransition(isNowActive: Bool, isLeftMouseDown: Bool, deferUI: Bool) {
        guard isNowActive != isTriggerCurrentlyActive else { return }
        isTriggerCurrentlyActive = isNowActive

        if isNowActive {
            // Ensure left mouse button is actively held down
            guard isLeftMouseDown else { return }
            if deferUI {
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.keybindRecordingHandler == nil,
                          self.isTriggerCurrentlyActive,
                          (NSEvent.pressedMouseButtons & 1) != 0,
                          !self.stateMachine.isOverlayActive else { return }
                    let mouseLoc = NSEvent.mouseLocation
                    if let payload = self.inspectDraggedPayload(),
                       let clampedCenter = self.presentOverlay(for: payload, at: mouseLoc) {
                        self.stateMachine.handleDragStarted(payload: payload, isTriggerActive: true, mouseLocation: clampedCenter)
                    }
                }
            } else {
                let mouseLoc = NSEvent.mouseLocation
                if let payload = inspectDraggedPayload(),
                   let clampedCenter = presentOverlay(for: payload, at: mouseLoc) {
                    stateMachine.handleDragStarted(payload: payload, isTriggerActive: true, mouseLocation: clampedCenter)
                }
            }
        } else if stateMachine.isOverlayActive {
            if deferUI {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isTriggerCurrentlyActive, self.stateMachine.isOverlayActive else { return }
                    self.stateMachine.handleTriggerDeactivated()
                    self.dismissOverlay(endingSession: false)
                }
            } else {
                stateMachine.handleTriggerDeactivated()
                dismissOverlay(endingSession: false)
            }
        }
    }

    private func handleMouseDragged(_ event: NSEvent) {
        guard keybindRecordingHandler == nil else { return }

        let mouseLoc = NSEvent.mouseLocation
        // When CGEventTap is active, keep it as the single authoritative source of truth for modifier state
        // so queued async mouse drag events never revert recent key/Fn transitions.
        if !isEventTapActive {
            triggerMatcher.reconcileModifiers(flagsRawValue: UInt64(NSEvent.modifierFlags.rawValue))
        }
        let triggerActive = triggerMatcher.isTriggered(for: effectiveTriggerConfig)
        isTriggerCurrentlyActive = triggerActive

        guard let payload = inspectDraggedPayload() else {
            if stateMachine.isOverlayActive {
                stateMachine.cancel()
                dismissOverlay()
            }
            return
        }

        if triggerActive {
            if !stateMachine.isOverlayActive {
                if let clampedCenter = presentOverlay(for: payload, at: mouseLoc) {
                    stateMachine.handleDragStarted(payload: payload, isTriggerActive: true, mouseLocation: clampedCenter)
                }
            } else {
                let availableItems = dragTargetView.items
                stateMachine.handleMouseMoved(to: mouseLoc, geometry: dragTargetView.geometry, sliceCount: availableItems.count)
            }
        } else {
            if stateMachine.isOverlayActive {
                stateMachine.handleTriggerDeactivated()
                dismissOverlay(endingSession: false)
            } else {
                stateMachine.handleDragStarted(payload: payload, isTriggerActive: false, mouseLocation: mouseLoc)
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

    private func syncDragSessionBaseline(resetMatcher: Bool = false) {
        let currentCount = NSPasteboard(name: .drag).changeCount
        baselineChangeCount = currentCount
        lastChangeCount = currentCount
        cachedPayload = nil
        isTriggerCurrentlyActive = false
        if resetMatcher {
            triggerMatcher.reset()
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
