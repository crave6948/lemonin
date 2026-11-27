import AppKit
import SwiftUI
import LemoninCore

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    public static let shared = SettingsWindowController()

    private var window: NSWindow?
    private let viewModel: SettingsViewModel

    public override init() {
        self.viewModel = SettingsViewModel()
        super.init()
    }

    public func showWindow(tab: SettingsTab? = nil) {
        if let tab {
            viewModel.selectedTab = tab
        }

        viewModel.refreshAccessibilityStatus()
        viewModel.startPermissionPolling()

        if let existingWindow = window {
            existingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsView(viewModel: viewModel)
        let hostingController = NSHostingController(rootView: settingsView)

        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 460),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        newWindow.center()
        newWindow.title = "\(AppIdentity.displayName) Preferences"
        newWindow.contentViewController = hostingController
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self

        self.window = newWindow
        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func windowWillClose(_ notification: Notification) {
        viewModel.stopPermissionPolling()
        viewModel.cancelKeybindRecording()
    }

    public func windowDidResignKey(_ notification: Notification) {
        viewModel.cancelKeybindRecording()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        viewModel.refreshAccessibilityStatus()
    }
}
