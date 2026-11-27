import AppKit
import Foundation
import UniformTypeIdentifiers

/// Metadata describing an application in the Allowed Source Applications allowlist.
public struct AllowedSourceAppDescriptor: Identifiable, Sendable, Equatable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let displayName: String
    public let applicationURL: URL?
    public let isInstalled: Bool
    public let isPinnedDefault: Bool

    public init(
        bundleIdentifier: String,
        displayName: String,
        applicationURL: URL?,
        isInstalled: Bool,
        isPinnedDefault: Bool
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.applicationURL = applicationURL
        self.isInstalled = isInstalled
        self.isPinnedDefault = isPinnedDefault
    }
}

/// Outcome of attempting to add a user-selected `.app` bundle to the allowed source list.
public enum AllowedSourceAppSelectionResult: Sendable, Equatable {
    case added(bundleIdentifier: String, displayName: String)
    case alreadyExists(bundleIdentifier: String, displayName: String)
    case invalidBundle
    case selfApplicationRejected
}

/// Pure helpers for statically inspecting `.app` bundles, validating selections, and resolving UI metadata.
public enum AllowedSourceAppHelper {
    public static let lemoninBundleIdentifier = AppIdentity.productionBundleIdentifier

    /// Extracts a valid non-empty `CFBundleIdentifier` from an `.app` bundle URL.
    /// Resolves symlinks and reads `Info.plist` statically via `Bundle(url:)` without executing the app.
    public static func bundleIdentifier(forApplicationURL url: URL) -> String? {
        guard url.isFileURL else { return nil }
        let resolvedURL = url.resolvingSymlinksInPath()
        let isAppExtension = url.pathExtension.lowercased() == "app" || resolvedURL.pathExtension.lowercased() == "app"
        guard isAppExtension,
              let bundle = Bundle(url: resolvedURL),
              let rawID = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawID.isEmpty else {
            return nil
        }
        return rawID
    }

    /// Resolves localized display name (`CFBundleDisplayName` / `CFBundleName`) with filename fallback.
    public static func displayName(forApplicationURL url: URL) -> String {
        let resolvedURL = url.resolvingSymlinksInPath()
        if let bundle = Bundle(url: resolvedURL) {
            let candidates: [Any?] = [
                bundle.localizedInfoDictionary?["CFBundleDisplayName"],
                bundle.infoDictionary?["CFBundleDisplayName"],
                bundle.localizedInfoDictionary?["CFBundleName"],
                bundle.infoDictionary?["CFBundleName"]
            ]
            for candidate in candidates {
                if let name = (candidate as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty {
                    return name
                }
            }
        }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Resolves UI metadata for a persisted bundle identifier, falling back to the bundle ID when uninstalled.
    public static func resolveDescriptor(
        bundleIdentifier: String,
        fileManager: FileManager = .default,
        appURLResolver: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> AllowedSourceAppDescriptor {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPinned = trimmed.lowercased() == DragSessionStateMachine.finderBundleIdentifier.lowercased()

        if let appURL = appURLResolver(trimmed) {
            let resolvedPath = appURL.resolvingSymlinksInPath().path
            if fileManager.fileExists(atPath: resolvedPath) {
                return AllowedSourceAppDescriptor(
                    bundleIdentifier: trimmed,
                    displayName: displayName(forApplicationURL: appURL),
                    applicationURL: appURL,
                    isInstalled: true,
                    isPinnedDefault: isPinned
                )
            }
        }

        return AllowedSourceAppDescriptor(
            bundleIdentifier: trimmed,
            displayName: trimmed,
            applicationURL: nil,
            isInstalled: false,
            isPinnedDefault: isPinned
        )
    }

    /// Validates an `.app` URL selected by the user and adds its bundle ID to `preferences`.
    public static func addApplication(
        at url: URL,
        to preferences: AppPreferences,
        selfBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> AllowedSourceAppSelectionResult {
        guard let bundleID = bundleIdentifier(forApplicationURL: url) else {
            return .invalidBundle
        }

        let normalizedID = bundleID.lowercased()
        let selfID = selfBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if AppIdentity.isKnownLemoninBundleIdentifier(normalizedID) || (selfID != nil && !selfID!.isEmpty && normalizedID == selfID) {
            return .selfApplicationRejected
        }

        let name = displayName(forApplicationURL: url)
        if preferences.addAllowedSourceApplication(bundleIdentifier: bundleID) {
            return .added(bundleIdentifier: bundleID, displayName: name)
        } else {
            return .alreadyExists(bundleIdentifier: bundleID, displayName: name)
        }
    }

    /// Returns the application's icon on MainActor, falling back to a generic `.applicationBundle` icon when uninstalled.
    @MainActor
    public static func icon(for descriptor: AllowedSourceAppDescriptor) -> NSImage {
        if descriptor.isInstalled, let url = descriptor.applicationURL {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}
