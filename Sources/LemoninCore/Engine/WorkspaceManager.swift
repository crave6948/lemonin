import AppKit
import Foundation

/// Abstract interface for system workspace operations (Finder revealing, application opening), isolated to MainActor.
@MainActor
public protocol WorkspaceManaging: Sendable {
    var frontmostApplicationBundleIdentifier: String? { get }
    func activateFileViewerSelecting(_ fileURLs: [URL])
    func open(_ url: URL) -> Bool
}

/// Production workspace manager using macOS NSWorkspace.shared.
@MainActor
public final class SystemWorkspaceManager: WorkspaceManaging {
    public static let shared = SystemWorkspaceManager()
    public init() {}

    public var frontmostApplicationBundleIdentifier: String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    public func activateFileViewerSelecting(_ fileURLs: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(fileURLs)
    }

    public func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

/// Mock workspace manager for Unit Tests to prevent system popups (Finder / Preview).
@MainActor
public final class MockWorkspaceManager: WorkspaceManaging {
    public var frontmostApplicationBundleIdentifier: String? = "com.apple.finder"
    public private(set) var revealedURLs: [[URL]] = []
    public private(set) var openedURLs: [URL] = []
    public private(set) var activateFileViewerCallCount: Int = 0
    public private(set) var openCallCount: Int = 0
    public var openReturnValue: Bool = true

    public init() {}

    public func activateFileViewerSelecting(_ fileURLs: [URL]) {
        revealedURLs.append(fileURLs)
        activateFileViewerCallCount += 1
    }

    public func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        openCallCount += 1
        return openReturnValue
    }

    public func reset() {
        frontmostApplicationBundleIdentifier = "com.apple.finder"
        revealedURLs.removeAll()
        openedURLs.removeAll()
        activateFileViewerCallCount = 0
        openCallCount = 0
        openReturnValue = true
    }
}
