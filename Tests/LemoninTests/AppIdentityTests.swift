import AppKit
import Foundation
import LemoninCore
import LemoninApp

@MainActor
enum AppIdentityTests {
    static func runAll() throws {
        testProductionIdentity()
        testTestBuildIdentity()
        try testAllowedSourceAppRejectsTestApp()
        testMenuBarIconVariants()
        print("  ✔ AppIdentity tests passed")
    }

    static func testProductionIdentity() {
        assert(!AppIdentity.isTestBuild(bundleIdentifier: nil), "Nil bundle ID should default to production")
        assert(!AppIdentity.isTestBuild(bundleIdentifier: "com.arako.lemonin"), "Production bundle ID should not be test build")
        assert(AppIdentity.displayName(bundleIdentifier: "com.arako.lemonin") == "lemonin")
        assert(AppIdentity.applicationSupportFolderName(bundleIdentifier: "com.arako.lemonin") == "Lemonin")
        assert(AppIdentity.isKnownLemoninBundleIdentifier("com.arako.lemonin"))
    }

    static func testTestBuildIdentity() {
        assert(AppIdentity.isTestBuild(bundleIdentifier: "com.arako.lemonin.test"), "Test bundle ID should be detected")
        assert(AppIdentity.isTestBuild(bundleIdentifier: " COM.ARAKO.LEMONIN.TEST "), "Test bundle ID check should be case/whitespace insensitive")
        assert(AppIdentity.displayName(bundleIdentifier: "com.arako.lemonin.test") == "Lemonin Test")
        assert(AppIdentity.applicationSupportFolderName(bundleIdentifier: "com.arako.lemonin.test") == "Lemonin Test")
        assert(AppIdentity.isKnownLemoninBundleIdentifier("com.arako.lemonin.test"))
        assert(!AppIdentity.isKnownLemoninBundleIdentifier("com.apple.finder"))
    }

    static func testAllowedSourceAppRejectsTestApp() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin_identity_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let testAppURL = tempDir.appendingPathComponent("Lemonin Test.app", isDirectory: true)
        let contentsDir = testAppURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>com.arako.lemonin.test</string>
            <key>CFBundleName</key>
            <string>Lemonin Test</string>
        </dict>
        </plist>
        """
        try plist.write(to: contentsDir.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let suiteName = "com.arako.lemonin.test.identity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = AppPreferences(
            defaults: defaults,
            pipelinesDirectoryURL: tempDir.appendingPathComponent("Pipelines", isDirectory: true),
            backupsDirectoryURL: tempDir.appendingPathComponent("Backups", isDirectory: true)
        )

        let result = AllowedSourceAppHelper.addApplication(
            at: testAppURL,
            to: prefs,
            selfBundleIdentifier: "com.arako.lemonin"
        )
        assert(result == .selfApplicationRejected, "Lemonin Test.app must be rejected as a source application")
    }

    static func testMenuBarIconVariants() {
        let prodIcon = MenuBarController.createLemonIcon(isTestBuild: false)
        let testIcon = MenuBarController.createLemonIcon(isTestBuild: true)
        assert(prodIcon.isTemplate, "Production menu bar icon should be a template image")
        assert(testIcon.isTemplate, "Test menu bar icon should be a template image")
        assert(prodIcon.size == NSSize(width: 18, height: 18), "Production menu bar icon size should remain 18x18")
        assert(testIcon.size == NSSize(width: 26, height: 18), "Test menu bar icon should include the T badge width")
    }
}
