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
public final class GlobalDragMonitor: ObservableObject {
    public static var shared: GlobalDragMonitor?
    public nonisolated static let accessibilityChangedNotificationName = Notification.Name("com.apple.accessibility.api")

    public let overlayPanel: FloatingOverlayPanel
    public let dragTargetView: DragTargetView
    public let conversionEngine: ConversionEngine
    public let preferences: AppPreferences
    public let workspaceManager: any WorkspaceManaging
    public let permissionProvider: any PermissionProviding
    public package(set) var stateMachine = DragSessionStateMachine()

    @Published public private(set) var permissionStatus: TriggerPermissionStatus
    public private(set) var isMouseMonitoringActive: Bool = false
    public private(set) var isEventTapActive: Bool = false
    public private(set) var eventTapFailed: Bool = false
    public private(set) var lastEventTapError: String?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var accessibilityNotificationObserver: NSObjectProtocol?
    private var appDidBecomeActiveObserver: NSObjectProtocol?
    private var pendingPermissionRefreshTask: Task<Void, Never>?
    private let accessibilityNotificationName: Notification.Name
    private let accessibilityRefreshDelayNanoseconds: UInt64
    private var eventTap: CFMachPort?
    private var eventTapRunLoopSource: CFRunLoopSource?
    private var preferencesCancellable: AnyCancellable?
    private var isStarted: Bool = false
    private var tapEventHandlingDepth: Int = 0
    private var isHandlingTapEvent: Bool { tapEventHandlingDepth > 0 }
    private var tapDisableReenableTimestamps: [TimeInterval] = []
    private var cachedTriggerConfig: TriggerKeybindConfig

    private var baselineChangeCount: Int
    private var lastChangeCount: Int
    private var cachedPayload: DragPayload? = nil
    private var dragSourceApplication: NSRunningApplication? = nil
    private var triggerMatcher = TriggerKeyMatcher()
    package var isTriggerCurrentlyActive: Bool = false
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
        workspaceManager: (any WorkspaceManaging)? = nil,
        permissionProvider: (any PermissionProviding)? = nil,
        accessibilityNotificationName: Notification.Name = GlobalDragMonitor.accessibilityChangedNotificationName,
        accessibilityRefreshDelayNanoseconds: UInt64 = 350_000_000
    ) {
        self.init(
            overlayPanel: FloatingOverlayPanel(),
            conversionEngine: conversionEngine,
            preferences: preferences,
            workspaceManager: workspaceManager,
            permissionProvider: permissionProvider,
            accessibilityNotificationName: accessibilityNotificationName,
            accessibilityRefreshDelayNanoseconds: accessibilityRefreshDelayNanoseconds
        )
    }

    public init(
        overlayPanel: FloatingOverlayPanel,
        conversionEngine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared,
        workspaceManager: (any WorkspaceManaging)? = nil,
        permissionProvider: (any PermissionProviding)? = nil,
        accessibilityNotificationName: Notification.Name = GlobalDragMonitor.accessibilityChangedNotificationName,
        accessibilityRefreshDelayNanoseconds: UInt64 = 350_000_000
    ) {
        let resolvedPermissionProvider = permissionProvider ?? SystemPermissionProvider.shared
        self.overlayPanel = overlayPanel
        self.conversionEngine = conversionEngine
        self.preferences = preferences
        self.workspaceManager = workspaceManager ?? SystemWorkspaceManager.shared
        self.permissionProvider = resolvedPermissionProvider
        self.accessibilityNotificationName = accessibilityNotificationName
        self.accessibilityRefreshDelayNanoseconds = accessibilityRefreshDelayNanoseconds
        self.dragTargetView = DragTargetView()
        self.cachedTriggerConfig = preferences.triggerKeybindConfig
        self.permissionStatus = TriggerPermissionStatus(
            isAccessibilityTrusted: resolvedPermissionProvider.isAccessibilityTrusted,
            isInputMonitoringGranted: resolvedPermissionProvider.isInputMonitoringGranted,
            isEventTapAvailable: false
        )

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

    /// Starts permission observation and, when Accessibility is trusted, global/local event monitoring
    /// (plus the keyboard `CGEventTap` if custom trigger is active).
    public func start() {
        stop()
        isStarted = true
        cachedTriggerConfig = preferences.triggerKeybindConfig
        syncDragSessionBaseline(resetMatcher: true)

        // Reset tracked key/modifier state across sleep, wake, display-sleep, and session-switch boundaries
        // where macOS stops delivering flagsChanged/keyUp events to the session event tap.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let boundaryNotifications: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        workspaceObservers = boundaryNotifications.map { name in
            workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let isWake = (name == NSWorkspace.didWakeNotification)
                Task { @MainActor [weak self] in
                    self?.resetInputAndSessionStateForSystemBoundary(resyncTap: isWake)
                }
            }
        }

        // Observe system-wide Accessibility TCC changes even while lemonin runs in the background as an accessory app.
        accessibilityNotificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: accessibilityNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedPermissionRefresh()
            }
        }

        // Reconcile permission state whenever the app becomes active (e.g. returning from System Settings).
        appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = self?.refreshPermissionAndTriggerState()
            }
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
                _ = self.refreshPermissionAndTriggerState()
            }

        _ = refreshPermissionAndTriggerState()
    }

    /// Stops monitoring and cleans up registered monitors, observers, tasks, and event taps to prevent memory leaks.
    public func stop() {
        isStarted = false
        pendingPermissionRefreshTask?.cancel()
        pendingPermissionRefreshTask = nil

        if let observer = accessibilityNotificationObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            accessibilityNotificationObserver = nil
        }
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            appDidBecomeActiveObserver = nil
        }

        preferencesCancellable?.cancel()
        preferencesCancellable = nil
        keybindRecordingHandler = nil
        keybindRecordingInterruptedHandler = nil

        if !workspaceObservers.isEmpty {
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
            workspaceObservers.removeAll()
        }

        if isHandlingTapEvent {
            detachAndDeferEventTapInvalidation()
        } else {
            teardownEventTap()
        }

        teardownMouseMonitors()
        if overlayPanel.isVisible {
            dismissOverlay(endingSession: true, animated: false)
        }
        cachedPayload = nil
        dragSourceApplication = nil
        triggerMatcher.reset()
        suppressedKeyCodes.removeAll()
        tapDisableReenableTimestamps.removeAll()
        isTriggerCurrentlyActive = false
        eventTapFailed = false
        lastEventTapError = nil
        stateMachine.cancel()
    }

    private func installMouseMonitorsIfNeeded() {
        guard globalMonitor == nil && localMonitor == nil else {
            isMouseMonitoringActive = true
            return
        }

        syncDragSessionBaseline(resetMatcher: true)
        let eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .flagsChanged, .leftMouseUp]

        // Global monitor for events when other apps are active (Finder, Desktop, etc.).
        // Dispatch synchronously when already on the main thread so mouse state stays chronologically
        // aligned with the main-run-loop CGEventTap without an async Task hop.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated { [weak self] in
                    self?.handleEvent(event)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleEvent(event)
                }
            }
        }

        // Local monitor for events within lemonin
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated { [weak self] in
                    self?.handleEvent(event)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleEvent(event)
                }
            }
            return event
        }

        isMouseMonitoringActive = (globalMonitor != nil || localMonitor != nil)
    }

    private func teardownMouseMonitors() {
        if let gm = globalMonitor {
            NSEvent.removeMonitor(gm)
            globalMonitor = nil
        }
        if let lm = localMonitor {
            NSEvent.removeMonitor(lm)
            localMonitor = nil
        }
        isMouseMonitoringActive = false
    }

    private func scheduleDebouncedPermissionRefresh() {
        guard isStarted else { return }
        // Refresh immediately in case TCC already flipped, then re-check after a short delay because
        // macOS frequently posts `com.apple.accessibility.api` slightly before `AXIsProcessTrusted()` updates.
        _ = refreshPermissionAndTriggerState()

        pendingPermissionRefreshTask?.cancel()
        let delay = accessibilityRefreshDelayNanoseconds
        pendingPermissionRefreshTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self, self.isStarted else { return }
            _ = self.refreshPermissionAndTriggerState()
            self.pendingPermissionRefreshTask = nil
        }
    }

    private func teardownActiveMonitoringForUntrustedOrStopped(interruptMessage: String?) {
        teardownMouseMonitors()

        let interrupted = keybindRecordingInterruptedHandler
        keybindRecordingHandler = nil
        keybindRecordingInterruptedHandler = nil

        if isHandlingTapEvent {
            detachAndDeferEventTapInvalidation {
                if let interruptMessage {
                    interrupted?(interruptMessage)
                }
            }
        } else {
            teardownEventTap()
            if let interruptMessage {
                interrupted?(interruptMessage)
            }
        }

        if stateMachine.isOverlayActive || stateMachine.isDragging || overlayPanel.isVisible {
            stateMachine.cancel()
            dismissOverlay(endingSession: true, animated: false)
        }

        cachedPayload = nil
        dragSourceApplication = nil
        triggerMatcher.reset()
        suppressedKeyCodes.removeAll()
        isTriggerCurrentlyActive = false
    }

    private func reconcileMonitoringState() {
        guard isStarted else {
            teardownActiveMonitoringForUntrustedOrStopped(interruptMessage: nil)
            return
        }

        guard permissionProvider.isAccessibilityTrusted else {
            teardownActiveMonitoringForUntrustedOrStopped(
                interruptMessage: "Accessibility permission is required to record a custom keybind."
            )
            if cachedTriggerConfig.isCustomActive {
                eventTapFailed = true
                lastEventTapError = "Accessibility permission is required for custom trigger keybinds."
            } else {
                eventTapFailed = false
                lastEventTapError = nil
            }
            return
        }

        installMouseMonitorsIfNeeded()
        syncEventTapForCurrentState()
        if keybindRecordingHandler == nil {
            isTriggerCurrentlyActive = triggerMatcher.isTriggered(for: effectiveTriggerConfig)
        }
    }

    private func resetInputAndSessionStateForSystemBoundary(resyncTap: Bool = false) {
        triggerMatcher.reset()
        suppressedKeyCodes.removeAll()
        isTriggerCurrentlyActive = false

        if stateMachine.isOverlayActive || stateMachine.isDragging {
            stateMachine.cancel()
            dismissOverlay(endingSession: true)
        }

        if keybindRecordingHandler != nil || keybindRecordingInterruptedHandler != nil {
            let interrupted = keybindRecordingInterruptedHandler
            keybindRecordingHandler = nil
            keybindRecordingInterruptedHandler = nil
            if isStarted {
                _ = refreshPermissionAndTriggerState()
            } else {
                teardownEventTap()
            }
            interrupted?("Key capture was cancelled when the session became inactive.")
        } else if resyncTap && isStarted {
            _ = refreshPermissionAndTriggerState()
        }
    }

    /// Re-evaluates Accessibility/Input Monitoring permissions, reconciles mouse monitors and `CGEventTap`,
    /// and publishes the latest `TriggerPermissionStatus`.
    @discardableResult
    public func refreshPermissionAndTriggerState(forceTapProbe: Bool = true) -> TriggerPermissionStatus {
        cachedTriggerConfig = preferences.triggerKeybindConfig
        if isStarted {
            reconcileMonitoringState()
        } else if !permissionProvider.isAccessibilityTrusted {
            teardownActiveMonitoringForUntrustedOrStopped(
                interruptMessage: "Accessibility permission is required to record a custom keybind."
            )
        }

        let updated = Self.checkPermissionStatus(
            activeMonitor: self,
            permissionProvider: permissionProvider,
            previousStatus: forceTapProbe ? nil : permissionStatus
        )
        if updated != permissionStatus {
            permissionStatus = updated
        }
        return updated
    }

    /// Re-evaluates trigger preferences and reconciles monitoring/tap state
    /// (for example after the user grants or revokes permissions in System Settings).
    public func refreshTriggerMonitoring() {
        _ = refreshPermissionAndTriggerState()
    }

    /// Enters keybind recording mode using the shared `CGEventTap`, swallowing all keyboard events
    /// (including `⌘Q`, `⌘Tab`, and regular letters) until `endKeybindRecording()` is called.
    /// - Returns: `true` if the event tap is active and recording started; `false` if permission/tap creation failed.
    @discardableResult
    public func beginKeybindRecording(
        handler: @escaping @MainActor (CGEventType, UInt16, UInt64, Bool) -> Void,
        onInterrupted: (@MainActor (String?) -> Void)? = nil
    ) -> Bool {
        guard permissionProvider.isAccessibilityTrusted else {
            _ = refreshPermissionAndTriggerState()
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
            let failureError = lastEventTapError
            keybindRecordingHandler = nil
            keybindRecordingInterruptedHandler = nil
            _ = refreshPermissionAndTriggerState()
            eventTapFailed = true
            lastEventTapError = failureError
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
        isTriggerCurrentlyActive = false
        // Intentionally preserve `suppressedKeyCodes` across recording exit when the tap stays active,
        // so any trailing autorepeat / keyUp (e.g. Esc cancel) remains balanced with its swallowed keyDown.

        if isHandlingTapEvent {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.isStarted {
                    _ = self.refreshPermissionAndTriggerState()
                } else if self.keybindRecordingHandler == nil {
                    self.teardownEventTap()
                }
            }
        } else if isStarted {
            _ = refreshPermissionAndTriggerState()
        } else {
            teardownEventTap()
        }
    }

    // MARK: - Permission Checks

    /// Checks Accessibility, Input Monitoring, and whether a keyboard `.defaultTap` can currently be created.
    /// Does not prompt the user for permissions.
    public static func checkPermissionStatus(
        activeMonitor: GlobalDragMonitor? = nil,
        permissionProvider: (any PermissionProviding)? = nil,
        previousStatus: TriggerPermissionStatus? = nil
    ) -> TriggerPermissionStatus {
        let monitor = activeMonitor ?? shared
        let provider = permissionProvider ?? monitor?.permissionProvider ?? SystemPermissionProvider.shared
        let isAX = provider.isAccessibilityTrusted
        let isInputMonitoring = provider.isInputMonitoringGranted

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

        if let previousStatus,
           previousStatus.isAccessibilityTrusted,
           previousStatus.isEventTapAvailable,
           previousStatus.isInputMonitoringGranted == isInputMonitoring {
            return previousStatus
        }

        let probeSucceeded = provider.probeKeyboardEventTapAvailability()
        return TriggerPermissionStatus(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: isInputMonitoring,
            isEventTapAvailable: probeSucceeded
        )
    }

    // MARK: - CGEventTap Lifecycle

    private func syncEventTapForCurrentState() {
        let needsTap = (keybindRecordingHandler != nil) || cachedTriggerConfig.isCustomActive

        if needsTap {
            _ = ensureEventTapInstalled()
        } else {
            // Only tear down if an event tap is actually installed; unconditional teardown in default Shift mode
            // wipes `triggerMatcher` and `isTriggerCurrentlyActive` when drag spring-loading activates the app.
            if eventTap != nil || eventTapRunLoopSource != nil || isEventTapActive {
                teardownEventTap()
            }
            eventTapFailed = false
            lastEventTapError = nil
        }
    }

    @discardableResult
    private func ensureEventTapInstalled() -> Bool {
        // Always verify live Accessibility trust BEFORE reusing an existing tap so runtime revocation
        // tears down the tap cleanly.
        guard permissionProvider.isAccessibilityTrusted else {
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
        self.tapDisableReenableTimestamps.removeAll()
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
        triggerMatcher.reset()
        isTriggerCurrentlyActive = false
        suppressedKeyCodes.removeAll()
        tapDisableReenableTimestamps.removeAll()
    }

    /// Synchronously disables and detaches the current `CFMachPort` and `CFRunLoopSource` from `self`,
    /// then defers `CFRunLoopRemoveSource` / `CFMachPortInvalidate` onto the next main-queue turn so
    /// invalidation never happens mid-callback, `ensureEventTapInstalled()` can never resurrect a doomed
    /// tap, and port cleanup still runs even if `self` deallocates before the async block executes.
    private func detachAndDeferEventTapInvalidation(afterCleanup: (@MainActor () -> Void)? = nil) {
        let tapToInvalidate = eventTap
        let sourceToRemove = eventTapRunLoopSource
        if let tapToInvalidate {
            CGEvent.tapEnable(tap: tapToInvalidate, enable: false)
        }
        eventTap = nil
        eventTapRunLoopSource = nil
        isEventTapActive = false
        triggerMatcher.reset()
        isTriggerCurrentlyActive = false
        suppressedKeyCodes.removeAll()
        tapDisableReenableTimestamps.removeAll()

        DispatchQueue.main.async {
            if let sourceToRemove {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), sourceToRemove, .commonModes)
            }
            if let tapToInvalidate {
                CFMachPortInvalidate(tapToInvalidate)
            }
            afterCleanup?()
        }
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
        tapEventHandlingDepth += 1
        defer { tapEventHandlingDepth -= 1 }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            triggerMatcher.reset()
            suppressedKeyCodes.removeAll()

            // Always clear recording handlers unconditionally (even if onInterrupted is nil) so a
            // tap-disabled event can never leave global key capture stuck active.
            let interrupted = keybindRecordingInterruptedHandler
            keybindRecordingHandler = nil
            keybindRecordingInterruptedHandler = nil

            if isTriggerCurrentlyActive {
                isTriggerCurrentlyActive = false
                if stateMachine.isOverlayActive {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.isTriggerCurrentlyActive, self.stateMachine.isOverlayActive else { return }
                        self.stateMachine.handleTriggerDeactivated()
                        self.dismissOverlay(endingSession: false)
                    }
                }
            }

            let failedTap = eventTap
            let stillNeedsTap = isStarted && cachedTriggerConfig.isCustomActive

            // Only re-enable on transient timeouts when custom trigger still needs the tap, with a
            // bounded monotonic retry budget (<= 3 within 5s). Never blindly re-enable on .tapDisabledByUserInput.
            var reenabled = false
            if type == .tapDisabledByTimeout,
               stillNeedsTap,
               permissionProvider.isAccessibilityTrusted,
               let tap = failedTap,
               CFMachPortIsValid(tap) {
                let now = ProcessInfo.processInfo.systemUptime
                tapDisableReenableTimestamps = tapDisableReenableTimestamps.filter { now - $0 < 5.0 }
                if tapDisableReenableTimestamps.count < 3 {
                    tapDisableReenableTimestamps.append(now)
                    CGEvent.tapEnable(tap: tap, enable: true)
                    reenabled = CGEvent.tapIsEnabled(tap: tap)
                }
            }

            if !reenabled {
                if stillNeedsTap {
                    eventTapFailed = true
                    lastEventTapError = "Keyboard event tap was disabled by macOS. Falling back to default Shift."
                }
                // Synchronously detach the doomed tap so ensureEventTapInstalled() cannot resurrect it,
                // then invalidate on the next main-queue turn before notifying any interrupted recording.
                detachAndDeferEventTapInvalidation {
                    interrupted?("Key capture was interrupted by macOS. Click Record to try again.")
                }
            } else if let interrupted {
                DispatchQueue.main.async {
                    interrupted("Key capture was interrupted by macOS. Click Record to try again.")
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown || type == .keyUp || type == .flagsChanged else {
            return Unmanaged.passUnretained(event)
        }

        guard permissionProvider.isAccessibilityTrusted else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.refreshPermissionAndTriggerState()
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flagsRaw = event.flags.rawValue
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if let recordingHandler = keybindRecordingHandler {
            // Track swallowed non-modifier keyDowns so exiting recording (e.g. Esc cancel) while
            // the tap stays active still swallows matching autorepeat and orphan keyUp cleanly.
            if !TriggerKey.holdableModifierKeyCodes.contains(keyCode) && keyCode != TriggerKey.capsLock.keyCode {
                if type == .keyDown && !isAutorepeat {
                    suppressedKeyCodes.insert(keyCode)
                } else if type == .keyUp {
                    suppressedKeyCodes.remove(keyCode)
                }
            }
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

        // Avoid synchronous NSPasteboard/NSWorkspace IPC inside the .defaultTap callback (which risks
        // .tapDisabledByTimeout if a source app stalls promise resolution). Mouse monitors run
        // synchronously on the main thread and keep `stateMachine.isDragging` and `cachedPayload` fresh.
        var shouldSuppress = false
        if type == .keyDown || type == .keyUp {
            let isComboNonModifierKeyDown = (type == .keyDown)
                && isLeftMouseDown
                && config.isCustomActive
                && (config.customCombo?.nonModifierKeyCodes.contains(keyCode) == true)
            let hasCachedFreshDragPayload = (cachedPayload != nil) && (lastChangeCount != baselineChangeCount)
            let isDragActive = isComboNonModifierKeyDown
                && (stateMachine.isDragging || hasCachedFreshDragPayload)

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
        guard isStarted, permissionProvider.isAccessibilityTrusted else {
            if isMouseMonitoringActive || stateMachine.isOverlayActive || stateMachine.isDragging || overlayPanel.isVisible {
                _ = refreshPermissionAndTriggerState()
            }
            return
        }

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
        // Clear any modifier families whose coarse session flag is 0 (recovers from Lock Screen / Secure Input
        // missed flagsChanged events while preserving held right-side modifiers, active Fn, and session-injected modifiers).
        triggerMatcher.pruneReleasedModifiers(coarseFlagsRawValue: CGEventSource.flagsState(.combinedSessionState).rawValue)
        suppressedKeyCodes = suppressedKeyCodes.filter(hidCheck)

        // Only reconcile from NSEvent.modifierFlags in passive mode; when CGEventTap is active it is the
        // single synchronous source of truth (avoids stale async NSEvent flags wiping Fn or recent modifiers).
        if !isEventTapActive {
            triggerMatcher.reconcileModifiers(flagsRawValue: UInt64(NSEvent.modifierFlags.rawValue))
        }
        isTriggerCurrentlyActive = triggerMatcher.isTriggered(for: effectiveTriggerConfig)
    }

    private func handlePassiveFlagsChanged(_ event: NSEvent) {
        handlePassiveFlagsChanged(
            keyCode: event.keyCode,
            flagsRawValue: UInt64(event.modifierFlags.rawValue),
            isLeftMouseDown: (NSEvent.pressedMouseButtons & 1) != 0
        )
    }

    package func handlePassiveFlagsChanged(keyCode: UInt16, flagsRawValue: UInt64, isLeftMouseDown: Bool) {
        triggerMatcher.handleFlagsChanged(
            keyCode: keyCode,
            flagsRawValue: flagsRawValue
        )
        let triggerNowActive = triggerMatcher.isTriggered(for: effectiveTriggerConfig)
        handleTriggerStateTransition(isNowActive: triggerNowActive, isLeftMouseDown: isLeftMouseDown, deferUI: false)
    }

    private func handleTriggerStateTransition(isNowActive: Bool, isLeftMouseDown: Bool, deferUI: Bool) {
        let wasActive = isTriggerCurrentlyActive
        isTriggerCurrentlyActive = isNowActive

        if isNowActive {
            guard !wasActive else { return }
            // Ensure left mouse button is actively held down
            guard isLeftMouseDown else { return }
            if deferUI {
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.isStarted,
                          self.permissionProvider.isAccessibilityTrusted,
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
                guard permissionProvider.isAccessibilityTrusted else { return }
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
            } else if stateMachine.isDragging {
                stateMachine.cancel()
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
        guard permissionProvider.isAccessibilityTrusted else { return nil }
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

    private func dismissOverlay(endingSession: Bool = true, animated: Bool = true) {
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

        overlayPanel.dismiss(animated: animated) { [weak self] in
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
