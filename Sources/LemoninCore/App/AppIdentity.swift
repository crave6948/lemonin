import Foundation

/// Central runtime identity for lemonin builds (production vs. isolated test app).
public enum AppIdentity: Sendable {
    public static let productionBundleIdentifier = "com.arako.lemonin"
    public static let testBundleIdentifier = "com.arako.lemonin.test"

    public static let productionAppName = "Lemonin"
    public static let testAppName = "Lemonin Test"

    public static func isTestBuild(bundleIdentifier: String?) -> Bool {
        guard let normalized = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return normalized == testBundleIdentifier
    }

    public static var isTestBuild: Bool {
        isTestBuild(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    public static func displayName(bundleIdentifier: String?) -> String {
        isTestBuild(bundleIdentifier: bundleIdentifier) ? testAppName : "lemonin"
    }

    public static var displayName: String {
        displayName(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    public static func applicationSupportFolderName(bundleIdentifier: String?) -> String {
        isTestBuild(bundleIdentifier: bundleIdentifier) ? testAppName : productionAppName
    }

    public static var applicationSupportFolderName: String {
        applicationSupportFolderName(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    public static func isKnownLemoninBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == productionBundleIdentifier || normalized == testBundleIdentifier
    }
}
