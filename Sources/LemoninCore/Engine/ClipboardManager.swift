import AppKit
import Foundation

/// Represents the detected content in the clipboard for conversion.
public enum ClipboardContent: Sendable, Equatable {
    case fileURLs([URL])
    case rawImageData(Data)
    case plainText(String)
    case empty
}

/// Abstract interface for clipboard operations, isolated to MainActor.
@MainActor
public protocol ClipboardManaging: Sendable {
    func copy(imageAt url: URL, isPersistent: Bool) throws
    func copy(fileAt url: URL) throws
    func copy(text: String) throws
    func readContent() -> ClipboardContent
}

/// Production clipboard manager using macOS NSPasteboard.general.
@MainActor
public final class SystemClipboardManager: ClipboardManaging {
    public static let shared = SystemClipboardManager()
    public init() {}

    public func copy(imageAt url: URL, isPersistent: Bool) throws {
        guard let image = NSImage(contentsOf: url) else {
            throw PipelineError.clipboardOperationFailed(reason: "Cannot load image from \(url.lastPathComponent)")
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let success: Bool
        if isPersistent {
            // Write both image data and persistent file URL
            success = pasteboard.writeObjects([image, url as NSURL])
        } else {
            // Ephemeral intermediate file: write ONLY image representation to prevent dangling URL
            success = pasteboard.writeObjects([image])
        }

        if !success {
            throw PipelineError.clipboardOperationFailed(reason: "NSPasteboard writeObjects failed.")
        }
    }

    public func copy(fileAt url: URL) throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let success = pasteboard.writeObjects([url as NSURL])
        if !success {
            throw PipelineError.clipboardOperationFailed(reason: "NSPasteboard writeObjects failed.")
        }
    }

    public func copy(text: String) throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let success = pasteboard.setString(text, forType: .string)
        if !success {
            throw PipelineError.clipboardOperationFailed(reason: "NSPasteboard setString failed.")
        }
    }

    public func readContent() -> ClipboardContent {
        let pasteboard = NSPasteboard.general
        // 1. Check file URLs copied in Finder (never fall through to filename string)
        if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            let existingURLs = fileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            return existingURLs.isEmpty ? .empty : .fileURLs(existingURLs)
        }

        // 2. Check raw image data (PNG / TIFF / NSImage)
        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return .rawImageData(pngData)
        }
        if let image = NSImage(pasteboard: pasteboard),
           let tiffData = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            return .rawImageData(pngData)
        }

        // 3. Check non-empty plain text
        if let rawText = pasteboard.string(forType: .string),
           !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .plainText(rawText)
        }

        // 4. Fallback to empty
        return .empty
    }
}

/// Mock clipboard manager for Unit Tests without @unchecked Sendable data races.
@MainActor
public final class MockClipboardManager: ClipboardManaging {
    public struct CopyRecord: Sendable, Equatable {
        public let url: URL
        public let isPersistent: Bool

        public init(url: URL, isPersistent: Bool) {
            self.url = url
            self.isPersistent = isPersistent
        }
    }

    public private(set) var copiedImageRecords: [CopyRecord] = []
    public private(set) var copiedFileURLs: [URL] = []
    public private(set) var copiedTexts: [String] = []
    public private(set) var copyImageCallCount: Int = 0
    public private(set) var copyFileCallCount: Int = 0
    public private(set) var copyTextCallCount: Int = 0
    public var shouldThrow: Bool = false
    public var stagedContent: ClipboardContent = .empty

    public init() {}

    public func copy(imageAt url: URL, isPersistent: Bool) throws {
        if shouldThrow {
            throw PipelineError.clipboardOperationFailed(reason: "Mock clipboard error")
        }
        copiedImageRecords.append(CopyRecord(url: url, isPersistent: isPersistent))
        copyImageCallCount += 1
    }

    public func copy(fileAt url: URL) throws {
        if shouldThrow {
            throw PipelineError.clipboardOperationFailed(reason: "Mock clipboard error")
        }
        copiedFileURLs.append(url)
        copyFileCallCount += 1
    }

    public func copy(text: String) throws {
        if shouldThrow {
            throw PipelineError.clipboardOperationFailed(reason: "Mock clipboard error")
        }
        copiedTexts.append(text)
        copyTextCallCount += 1
    }

    public func readContent() -> ClipboardContent {
        return stagedContent
    }

    public func reset() {
        copiedImageRecords.removeAll()
        copiedFileURLs.removeAll()
        copiedTexts.removeAll()
        copyImageCallCount = 0
        copyFileCallCount = 0
        copyTextCallCount = 0
        shouldThrow = false
        stagedContent = .empty
    }
}
