import AppKit
import Foundation

public final class AppDelegate: NSObject, NSApplicationDelegate {
    public static let shared = AppDelegate()
    
    public var onDidFinishLaunching: (@MainActor () -> Void)?
    public var onWillTerminate: (@MainActor () -> Void)?
    
    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        print("🍋 \(AppIdentity.displayName) app launched in accessory mode.")
        onDidFinishLaunching?()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        print("🍋 \(AppIdentity.displayName) app terminating...")
        onWillTerminate?()
    }
}
