import AppKit
import Foundation
import LemoninApp
import LemoninCore

/// Mock permission provider for deterministic unit testing without relying on host TCC state.
@MainActor
private final class MockPermissionProvider: PermissionProviding {
    var isAccessibilityTrusted: Bool
    var isInputMonitoringGranted: Bool
    var isEventTapProbeAvailable: Bool

    private(set) var requestAccessibilityCallCount: Int = 0
    private(set) var requestInputMonitoringCallCount: Int = 0
    private(set) var probeEventTapCallCount: Int = 0

    init(
        isAccessibilityTrusted: Bool = false,
        isInputMonitoringGranted: Bool = false,
        isEventTapProbeAvailable: Bool = false
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isInputMonitoringGranted = isInputMonitoringGranted
        self.isEventTapProbeAvailable = isEventTapProbeAvailable
    }

    @discardableResult
    func requestAccessibilityPrompt() -> Bool {
        requestAccessibilityCallCount += 1
        return isAccessibilityTrusted
    }

    @discardableResult
    func requestInputMonitoring() -> Bool {
        requestInputMonitoringCallCount += 1
        return isInputMonitoringGranted
    }

    func probeKeyboardEventTapAvailability() -> Bool {
        probeEventTapCallCount += 1
        return isAccessibilityTrusted && isEventTapProbeAvailable
    }
}

@MainActor
public enum AccessibilityPermissionGatingTests {
    public static func runAll() async throws {
        print("  Running AccessibilityPermissionGatingTests...")
        // Ensure AppKit is initialized so FloatingOverlayPanel / NSPanel can be instantiated headlessly.
        _ = NSApplication.shared

        try testUntrustedStartupBlocksMonitoringAndRecording()
        try testRuntimeGrantAndRevocationPropagateToMonitorAndSettings()
        try await testDistributedAccessibilityNotificationAndDelayedTCCFlip()
        try await testAppDidBecomeActiveReconcilesPermissions()
        try testRevocationMidOverlayDismissesOverlayAndResetsState()
        try await testRevocationCancelsActiveRecordingStateInSettingsViewModel()
        try await testSettingsViewModelPollingUpdatesAndAvoidsRedundantProbes()
        try await testStopCleansUpObserversOverlayAndPreventsRestartOnNotifications()
        try testRequestActionsDelegateToPermissionProvider()
        try await testDidBecomeActiveMidDragPreservesShiftAndDismissesOnRelease()

        print("  ✔ AccessibilityPermissionGatingTests passed.")
    }

    private static func makeIsolatedPreferences() -> (preferences: AppPreferences, suiteName: String, tempDir: URL) {
        let suiteName = "com.arako.lemonin.tests.permissions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin-perm-tests-\(UUID().uuidString)", isDirectory: true)
        let prefs = AppPreferences(
            defaults: defaults,
            pipelinesDirectoryURL: tempDir.appendingPathComponent("Pipelines", isDirectory: true),
            backupsDirectoryURL: tempDir.appendingPathComponent("Backups", isDirectory: true)
        )
        return (prefs, suiteName, tempDir)
    }

    private static func cleanupPreferences(suiteName: String, tempDir: URL) {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private static func makeTestNotificationName() -> Notification.Name {
        Notification.Name("com.arako.lemonin.tests.accessibility.\(UUID().uuidString)")
    }

    private static func testUntrustedStartupBlocksMonitoringAndRecording() throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: false,
            isInputMonitoringGranted: false,
            isEventTapProbeAvailable: false
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        monitor.start()

        assert(!monitor.isMouseMonitoringActive, "Mouse monitors must NOT be installed when Accessibility is untrusted")
        assert(!monitor.isEventTapActive, "Event tap must NOT be active when Accessibility is untrusted")
        assert(!monitor.permissionStatus.isAccessibilityTrusted, "Permission status must reflect untrusted AX")
        assert(!monitor.permissionStatus.canUseCustomKeybind, "Custom keybind must be unavailable when untrusted")

        let recordingStarted = monitor.beginKeybindRecording(handler: { _, _, _, _ in })
        assert(!recordingStarted, "beginKeybindRecording must fail when Accessibility is untrusted")
        assert(monitor.eventTapFailed, "eventTapFailed must be true after blocked recording attempt")
        assert(monitor.lastEventTapError != nil, "lastEventTapError must be preserved after blocked recording attempt")
    }

    private static func testRuntimeGrantAndRevocationPropagateToMonitorAndSettings() throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: false,
            isInputMonitoringGranted: false,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        let viewModel = SettingsViewModel(
            preferences: prefs,
            dragMonitor: monitor,
            permissionProvider: mockPerms
        )

        monitor.start()
        assert(!monitor.isMouseMonitoringActive, "Initially untrusted: mouse monitors must be inactive")
        assert(!viewModel.isAccessibilityTrusted, "SettingsViewModel should initially show untrusted")

        // Simulate user granting Accessibility in System Settings
        mockPerms.isAccessibilityTrusted = true
        mockPerms.isInputMonitoringGranted = true
        _ = monitor.refreshPermissionAndTriggerState()

        assert(monitor.isMouseMonitoringActive, "Granting Accessibility must install mouse monitors")
        assert(monitor.permissionStatus.isAccessibilityTrusted, "Monitor permissionStatus must flip to trusted")
        assert(monitor.permissionStatus.canUseCustomKeybind, "Monitor permissionStatus should report custom keybind available")
        assert(viewModel.isAccessibilityTrusted, "SettingsViewModel must automatically receive trusted update from monitor")
        assert(viewModel.canUseCustomKeybind, "SettingsViewModel.canUseCustomKeybind must update automatically")

        // Simulate user revoking Accessibility in System Settings
        mockPerms.isAccessibilityTrusted = false
        _ = monitor.refreshPermissionAndTriggerState()

        assert(!monitor.isMouseMonitoringActive, "Revoking Accessibility must tear down mouse monitors")
        assert(!monitor.isEventTapActive, "Revoking Accessibility must tear down event tap")
        assert(!monitor.permissionStatus.isAccessibilityTrusted, "Monitor permissionStatus must flip back to untrusted")
        assert(!viewModel.isAccessibilityTrusted, "SettingsViewModel must automatically reflect revocation")
        assert(!viewModel.canUseCustomKeybind, "SettingsViewModel.canUseCustomKeybind must become false on revocation")
    }

    private static func testDistributedAccessibilityNotificationAndDelayedTCCFlip() async throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let testNotification = makeTestNotificationName()
        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: false,
            isInputMonitoringGranted: false,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: testNotification,
            accessibilityRefreshDelayNanoseconds: 60_000_000 // 60ms delayed follow-up check
        )
        defer { monitor.stop() }

        let viewModel = SettingsViewModel(
            preferences: prefs,
            dragMonitor: monitor,
            permissionProvider: mockPerms
        )

        monitor.start()
        assert(!monitor.isMouseMonitoringActive, "Must start with mouse monitoring off")

        // Post test-scoped distributed notification *before* trust flips to simulate macOS TCC lag
        // without broadcasting the system-wide `com.apple.accessibility.api` notification to other apps.
        DistributedNotificationCenter.default().post(
            name: testNotification,
            object: nil
        )

        // Flip trust slightly after notification delivery, before the 60ms debounced re-check fires.
        try await Task.sleep(nanoseconds: 15_000_000)
        mockPerms.isAccessibilityTrusted = true

        // Wait for the debounced follow-up refresh to run on MainActor.
        try await Task.sleep(nanoseconds: 150_000_000)

        assert(monitor.isMouseMonitoringActive, "Debounced accessibility notification handler must enable mouse monitoring after delayed TCC flip")
        assert(monitor.permissionStatus.isAccessibilityTrusted, "Monitor status must update after distributed notification")
        assert(viewModel.isAccessibilityTrusted, "SettingsViewModel must automatically update after distributed notification")
    }

    private static func testAppDidBecomeActiveReconcilesPermissions() async throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: false,
            isInputMonitoringGranted: false,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        let viewModel = SettingsViewModel(
            preferences: prefs,
            dragMonitor: monitor,
            permissionProvider: mockPerms
        )

        monitor.start()
        assert(!monitor.isMouseMonitoringActive, "Must start untrusted")

        mockPerms.isAccessibilityTrusted = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 50_000_000)

        assert(monitor.isMouseMonitoringActive, "didBecomeActiveNotification must reconcile and install mouse monitors")
        assert(viewModel.isAccessibilityTrusted, "SettingsViewModel must automatically reflect trust after didBecomeActive")
    }

    private static func testRevocationMidOverlayDismissesOverlayAndResetsState() throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: true,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        monitor.start()
        assert(monitor.isMouseMonitoringActive, "Trusted startup must activate mouse monitoring")

        // Present overlay directly to simulate an active visible radial menu when Accessibility is revoked
        _ = monitor.overlayPanel.present(at: CGPoint(x: 200, y: 200))
        assert(monitor.overlayPanel.isVisible, "Overlay panel should be visible prior to revocation")

        // Revoke Accessibility while overlay is visible
        mockPerms.isAccessibilityTrusted = false
        _ = monitor.refreshPermissionAndTriggerState()

        assert(!monitor.isMouseMonitoringActive, "Revocation must uninstall mouse monitors")
        assert(!monitor.overlayPanel.isVisible, "Revocation must immediately dismiss an open overlay panel")
        assert(monitor.stateMachine.state == .idle, "Revocation must reset drag state machine to .idle")
    }

    private static func testRevocationCancelsActiveRecordingStateInSettingsViewModel() async throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: true,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        let viewModel = SettingsViewModel(
            preferences: prefs,
            dragMonitor: monitor,
            permissionProvider: mockPerms
        )

        monitor.start()
        assert(viewModel.canUseCustomKeybind, "Should initially allow custom keybind")

        // Simulate Settings being mid-recording when permission is revoked via monitor publish
        viewModel.isRecordingKeybind = true
        mockPerms.isAccessibilityTrusted = false
        _ = monitor.refreshPermissionAndTriggerState()

        // Allow deferred Combine cancel hop to run on main queue
        try await Task.sleep(nanoseconds: 30_000_000)

        assert(!viewModel.isAccessibilityTrusted, "SettingsViewModel must reflect revocation")
        assert(!viewModel.isRecordingKeybind, "Revocation must cancel active recording state in SettingsViewModel")
    }

    private static func testSettingsViewModelPollingUpdatesAndAvoidsRedundantProbes() async throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: false,
            isInputMonitoringGranted: false,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        let viewModel = SettingsViewModel(
            preferences: prefs,
            dragMonitor: monitor,
            permissionProvider: mockPerms,
            pollingIntervalNanoseconds: 30_000_000 // 30ms for fast test
        )
        defer { viewModel.stopPermissionPolling() }

        monitor.start()
        viewModel.startPermissionPolling()
        assert(viewModel.isPermissionPollingActive, "Polling should be active after startPermissionPolling()")

        // Flip permission without posting any notification (simulates side-by-side System Settings toggle)
        mockPerms.isAccessibilityTrusted = true
        mockPerms.isInputMonitoringGranted = true

        try await Task.sleep(nanoseconds: 100_000_000)

        assert(viewModel.isAccessibilityTrusted, "Polling must detect permission grant automatically")
        assert(viewModel.canUseCustomKeybind, "Polling must detect event tap availability")
        assert(monitor.isMouseMonitoringActive, "Polling refresh must reconcile GlobalDragMonitor")

        // Once granted and unchanged, subsequent polling ticks must NOT repeatedly invoke CGEvent.tapCreate probe
        let probeCountAfterGrant = mockPerms.probeEventTapCallCount
        try await Task.sleep(nanoseconds: 120_000_000)
        assert(
            mockPerms.probeEventTapCallCount == probeCountAfterGrant,
            "Polling should not churn CGEvent.tapCreate probes when permission state is already granted and unchanged (was \(probeCountAfterGrant), now \(mockPerms.probeEventTapCallCount))"
        )

        // Stop polling and verify changes are no longer polled
        viewModel.stopPermissionPolling()
        assert(!viewModel.isPermissionPollingActive, "Polling must report inactive after stopPermissionPolling()")

        mockPerms.isAccessibilityTrusted = false
        try await Task.sleep(nanoseconds: 100_000_000)
        assert(viewModel.isAccessibilityTrusted, "Stopped polling must not poll in the background")
    }

    private static func testStopCleansUpObserversOverlayAndPreventsRestartOnNotifications() async throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let testNotification = makeTestNotificationName()
        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: true,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: testNotification,
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )

        monitor.start()
        _ = monitor.overlayPanel.present(at: CGPoint(x: 150, y: 150))
        assert(monitor.overlayPanel.isVisible, "Overlay should be visible before stop()")

        monitor.stop()
        assert(!monitor.overlayPanel.isVisible, "stop() must dismiss any visible overlay panel")
        assert(!monitor.isMouseMonitoringActive, "stop() must tear down mouse monitors")

        DistributedNotificationCenter.default().post(
            name: testNotification,
            object: nil
        )
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 80_000_000)

        assert(!monitor.isMouseMonitoringActive, "Stopped monitor must not re-install monitors on notifications")
        assert(!monitor.isEventTapActive, "Stopped monitor must not re-install event tap on notifications")
    }

    private static func testRequestActionsDelegateToPermissionProvider() throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: false,
            isInputMonitoringGranted: false,
            isEventTapProbeAvailable: false
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        let viewModel = SettingsViewModel(
            preferences: prefs,
            dragMonitor: monitor,
            permissionProvider: mockPerms
        )

        viewModel.requestAccessibility()
        viewModel.requestInputMonitoring()

        assert(mockPerms.requestAccessibilityCallCount == 1, "requestAccessibility must call permissionProvider.requestAccessibilityPrompt()")
        assert(mockPerms.requestInputMonitoringCallCount == 1, "requestInputMonitoring must call permissionProvider.requestInputMonitoring()")
    }

    private static func testDidBecomeActiveMidDragPreservesShiftAndDismissesOnRelease() async throws {
        let (prefs, suite, tempDir) = makeIsolatedPreferences()
        defer { cleanupPreferences(suiteName: suite, tempDir: tempDir) }

        let mockPerms = MockPermissionProvider(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: true,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: mockPerms,
            accessibilityNotificationName: makeTestNotificationName(),
            accessibilityRefreshDelayNanoseconds: 20_000_000
        )
        defer { monitor.stop() }

        monitor.start()

        // Simulate an active Shift-drag overlay in default Shift mode (no CGEventTap installed).
        let sampleFile = URL(fileURLWithPath: "/tmp/sample.mp4")
        let center = CGPoint(x: 240, y: 240)
        monitor.stateMachine.handleDragStarted(fileURLs: [sampleFile], isTriggerActive: true, mouseLocation: center)
        _ = monitor.overlayPanel.present(at: center)
        monitor.handlePassiveFlagsChanged(
            keyCode: TriggerKey.leftShift.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceLeftShift,
            isLeftMouseDown: true
        )
        assert(monitor.isTriggerCurrentlyActive, "Shift trigger should be active while held")
        assert(monitor.stateMachine.isOverlayActive, "State machine should be in active overlay")
        assert(monitor.overlayPanel.isVisible, "Overlay panel should be visible")

        // Simulate macOS drag spring-loading activating Lemonin mid-drag.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 50_000_000)

        assert(
            monitor.isTriggerCurrentlyActive,
            "didBecomeActiveNotification in default Shift mode must NOT reset active Shift trigger state"
        )
        assert(monitor.stateMachine.isOverlayActive, "Overlay should remain active while Shift is still held")

        // Simulate releasing Shift mid-drag -> overlay must dismiss cleanly.
        monitor.handlePassiveFlagsChanged(
            keyCode: TriggerKey.leftShift.keyCode,
            flagsRawValue: 0,
            isLeftMouseDown: true
        )
        assert(!monitor.isTriggerCurrentlyActive, "Shift trigger should deactivate on release")
        assert(!monitor.stateMachine.isOverlayActive, "Releasing Shift after didBecomeActive must deactivate overlay state")
        assert(monitor.overlayPanel.ignoresMouseEvents, "Dismissing mid-drag must disable overlay hit-testing immediately")

        // Wait for the 0.12s fade-out animation to order the panel out.
        try await Task.sleep(nanoseconds: 250_000_000)
        assert(!monitor.overlayPanel.isVisible, "Overlay panel must order out after Shift release")
    }
}
