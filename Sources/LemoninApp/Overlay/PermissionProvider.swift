import ApplicationServices
import CoreGraphics
import Foundation

/// Abstract interface for macOS Accessibility and Input Monitoring permission checks, isolated to MainActor.
@MainActor
public protocol PermissionProviding: Sendable {
    var isAccessibilityTrusted: Bool { get }
    var isInputMonitoringGranted: Bool { get }
    @discardableResult func requestAccessibilityPrompt() -> Bool
    @discardableResult func requestInputMonitoring() -> Bool
    func probeKeyboardEventTapAvailability() -> Bool
}

/// Production permission provider backed by macOS ApplicationServices and CoreGraphics TCC APIs.
@MainActor
public final class SystemPermissionProvider: PermissionProviding {
    public static let shared = SystemPermissionProvider()

    public init() {}

    public var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public var isInputMonitoringGranted: Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    public func requestAccessibilityPrompt() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    public func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    private static let probeTapCallback: CGEventTapCallBack = { _, _, event, _ in
        Unmanaged.passUnretained(event)
    }

    public func probeKeyboardEventTapAvailability() -> Bool {
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: GlobalDragMonitor.keyboardTapEventMask,
            callback: Self.probeTapCallback,
            userInfo: nil
        ) else {
            return false
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        let isEnabled = CGEvent.tapIsEnabled(tap: tap)
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        return isEnabled
    }
}
