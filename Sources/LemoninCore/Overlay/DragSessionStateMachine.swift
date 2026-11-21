import AppKit
import Foundation
import CoreGraphics
import UniformTypeIdentifiers

/// Represents a convertible payload carried by a global drag session.
public enum DragPayload: Sendable, Equatable {
    case files([URL])
    case text(String)
}

/// Manages the state machine for global drag-and-drop sessions, trigger keybind interception,
/// and radial menu interaction.
public struct DragSessionStateMachine: Sendable {

    /// Possible states of a drag session.
    public enum State: Equatable, Sendable {
        /// No drag session is active.
        case idle

        /// Files are being dragged across macOS, but the trigger keybind is not active.
        case draggingWithoutTrigger(fileURLs: [URL])

        /// Trigger keybind is held while dragging files; the radial overlay is active centered at `centerPoint`.
        case activeOverlay(fileURLs: [URL], centerPoint: CGPoint, hoveredSlice: Int?)

        /// The user released the file drag over a slice; conversion is in progress.
        case converting(fileURLs: [URL], target: TargetFormat)

        /// Highlighted text is being dragged across macOS without the trigger keybind active.
        case draggingTextWithoutTrigger(text: String)

        /// Trigger keybind is held while dragging text; the radial overlay is active centered at `centerPoint`.
        case activeTextOverlay(text: String, centerPoint: CGPoint, hoveredSlice: Int?)

        /// The user released the text drag over a slice; conversion is in progress.
        case convertingText(text: String, target: TargetFormat)
    }

    public static let finderBundleIdentifier = "com.apple.finder"

    /// Returns true when `bundleIdentifier` is macOS Finder (including Desktop)
    /// or matches an entry in `allowedBundleIdentifiers` (trimmed, case-insensitive).
    public static func isAllowedSourceApplication(
        bundleIdentifier: String?,
        allowedBundleIdentifiers: Set<String> = [finderBundleIdentifier]
    ) -> Bool {
        guard let candidate = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !candidate.isEmpty else {
            return false
        }
        let normalizedCandidate = candidate.lowercased()
        if normalizedCandidate == finderBundleIdentifier.lowercased() {
            return true
        }
        return allowedBundleIdentifiers.contains { rawAllowed in
            let trimmed = rawAllowed.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed.lowercased() == normalizedCandidate
        }
    }

    /// Returns true only when the drag pasteboard has a valid non-negative baseline and has advanced since baseline.
    public static func isFreshDragPasteboard(currentChangeCount: Int, baselineChangeCount: Int) -> Bool {
        currentChangeCount >= 0 && baselineChangeCount >= 0 && currentChangeCount != baselineChangeCount
    }

    /// Returns true when the current drag pasteboard belongs to an already-validated active drag session
    /// and should be preserved even if `frontmostApplication` transiently changes or becomes `nil` mid-drag.
    public static func shouldReuseValidatedDragSession(
        currentChangeCount: Int,
        baselineChangeCount: Int,
        lastValidatedChangeCount: Int,
        hasCachedPayload: Bool
    ) -> Bool {
        hasCachedPayload &&
        isFreshDragPasteboard(currentChangeCount: currentChangeCount, baselineChangeCount: baselineChangeCount) &&
        currentChangeCount == lastValidatedChangeCount
    }

    /// Keeps only local file URLs whose extension maps to a supported SourceCategory.
    public static func filterConvertibleFileURLs(_ urls: [URL]) -> [URL] {
        urls.filter { $0.isFileURL && SourceCategory.from(url: $0) != .unknown }
    }

    /// Pure pasteboard classifier with strict precedence:
    /// 1. Local file URLs: keep convertible ones or return nil (never fall through to `.string`).
    /// 2. Raw image data: return nil (never misclassify browser images carrying alt/URL strings as text).
    /// 3. Plain text: return `.text(rawString)` when non-empty after trimming whitespace/newlines.
    public static func classifyDragPasteboard(
        localFileURLs: [URL],
        hasRawImageData: Bool,
        plainText: String?
    ) -> DragPayload? {
        if !localFileURLs.isEmpty {
            let validURLs = filterConvertibleFileURLs(localFileURLs)
            return validURLs.isEmpty ? nil : .files(validURLs)
        }

        if hasRawImageData {
            return nil
        }

        if let text = plainText,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }

        return nil
    }

    /// Evaluates whether a drag candidate should activate the overlay and returns the classified payload.
    public static func evaluateDragPayloadCandidate(
        localFileURLs: [URL],
        hasRawImageData: Bool,
        plainText: String?,
        frontmostBundleIdentifier: String?,
        currentChangeCount: Int,
        baselineChangeCount: Int,
        allowedBundleIdentifiers: Set<String> = [finderBundleIdentifier]
    ) -> DragPayload? {
        guard isAllowedSourceApplication(
            bundleIdentifier: frontmostBundleIdentifier,
            allowedBundleIdentifiers: allowedBundleIdentifiers
        ),
              isFreshDragPasteboard(currentChangeCount: currentChangeCount, baselineChangeCount: baselineChangeCount) else {
            return nil
        }
        return classifyDragPasteboard(
            localFileURLs: localFileURLs,
            hasRawImageData: hasRawImageData,
            plainText: plainText
        )
    }

    /// Returns true if the pasteboard advertises raw image data (PNG, TIFF, or any UTType conforming to `.image`).
    public static func pasteboardContainsRawImage(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return types.contains { type in
            if type == .png || type == .tiff {
                return true
            }
            return UTType(type.rawValue)?.conforms(to: .image) ?? false
        }
    }

    /// Reads and classifies an AppKit drag pasteboard using strict precedence.
    /// `hasRejectedContent` is `true` when the pasteboard explicitly contains non-convertible local files,
    /// raw image data, or non-file URLs without convertible text so fallback to cached payloads is suppressed.
    public static func readDragPayload(from pasteboard: NSPasteboard) -> (payload: DragPayload?, hasRejectedContent: Bool) {
        let localFileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        if !localFileURLs.isEmpty {
            if let classified = classifyDragPasteboard(
                localFileURLs: localFileURLs,
                hasRawImageData: false,
                plainText: nil
            ) {
                return (classified, false)
            }
            return (nil, true)
        }

        let hasRawImageData = pasteboardContainsRawImage(pasteboard)
        if hasRawImageData {
            return (nil, true)
        }

        let plainText = pasteboard.string(forType: .string)
        if let classified = classifyDragPasteboard(
            localFileURLs: [],
            hasRawImageData: false,
            plainText: plainText
        ) {
            return (classified, false)
        }

        if let anyURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           !anyURLs.isEmpty {
            return (nil, true)
        }

        return (nil, false)
    }

    /// Evaluates whether a drag candidate should activate the overlay and returns valid local file URLs.
    public static func evaluateDragCandidate(
        urls: [URL],
        frontmostBundleIdentifier: String?,
        currentChangeCount: Int,
        baselineChangeCount: Int,
        allowedBundleIdentifiers: Set<String> = [finderBundleIdentifier]
    ) -> [URL] {
        guard isAllowedSourceApplication(
            bundleIdentifier: frontmostBundleIdentifier,
            allowedBundleIdentifiers: allowedBundleIdentifiers
        ),
              isFreshDragPasteboard(currentChangeCount: currentChangeCount, baselineChangeCount: baselineChangeCount) else {
            return []
        }
        return filterConvertibleFileURLs(urls)
    }

    public private(set) var state: State

    public init(initialState: State = .idle) {
        self.state = initialState
    }

    /// Handles detection of a file drag operation.
    public mutating func handleDragStarted(fileURLs: [URL], isTriggerActive: Bool, mouseLocation: CGPoint) {
        let validURLs = Self.filterConvertibleFileURLs(fileURLs)
        guard !validURLs.isEmpty else {
            state = .idle
            return
        }

        if isTriggerActive {
            state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
        } else {
            state = .draggingWithoutTrigger(fileURLs: validURLs)
        }
    }

    /// Handles detection of either a file or highlighted-text drag operation.
    public mutating func handleDragStarted(payload: DragPayload, isTriggerActive: Bool, mouseLocation: CGPoint) {
        switch payload {
        case .files(let urls):
            handleDragStarted(fileURLs: urls, isTriggerActive: isTriggerActive, mouseLocation: mouseLocation)
        case .text(let rawText):
            guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                state = .idle
                return
            }
            if isTriggerActive {
                state = .activeTextOverlay(text: rawText, centerPoint: mouseLocation, hoveredSlice: nil)
            } else {
                state = .draggingTextWithoutTrigger(text: rawText)
            }
        }
    }

    /// Handles trigger activation event, optionally providing file URLs if transitioning from idle.
    public mutating func handleTriggerActivated(mouseLocation: CGPoint, fileURLs: [URL]? = nil) {
        switch state {
        case .draggingWithoutTrigger(let currentURLs):
            let validURLs = Self.filterConvertibleFileURLs(fileURLs ?? currentURLs)
            guard !validURLs.isEmpty else {
                state = .idle
                return
            }
            state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
        case .draggingTextWithoutTrigger(let currentText):
            if let urls = fileURLs {
                let validURLs = Self.filterConvertibleFileURLs(urls)
                guard !validURLs.isEmpty else {
                    state = .idle
                    return
                }
                state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
            } else {
                state = .activeTextOverlay(text: currentText, centerPoint: mouseLocation, hoveredSlice: nil)
            }
        case .idle:
            if let urls = fileURLs {
                let validURLs = Self.filterConvertibleFileURLs(urls)
                if !validURLs.isEmpty {
                    state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
                }
            }
        case .activeOverlay, .activeTextOverlay, .converting, .convertingText:
            break
        }
    }

    /// Handles trigger activation event with an explicit drag payload.
    public mutating func handleTriggerActivated(mouseLocation: CGPoint, payload: DragPayload?) {
        guard let payload else {
            handleTriggerActivated(mouseLocation: mouseLocation, fileURLs: nil)
            return
        }
        switch payload {
        case .files(let urls):
            handleTriggerActivated(mouseLocation: mouseLocation, fileURLs: urls)
        case .text(let rawText):
            guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                state = .idle
                return
            }
            switch state {
            case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger:
                state = .activeTextOverlay(text: rawText, centerPoint: mouseLocation, hoveredSlice: nil)
            case .activeOverlay, .activeTextOverlay, .converting, .convertingText:
                break
            }
        }
    }

    /// Handles a direct drop onto a selected target format.
    public mutating func handleDrop(target: TargetFormat) {
        switch state {
        case .activeOverlay(let fileURLs, _, _):
            state = .converting(fileURLs: fileURLs, target: target)
        case .activeTextOverlay(let text, _, _):
            state = .convertingText(text: text, target: target)
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .converting, .convertingText:
            break
        }
    }

    /// Handles trigger deactivation event (releasing any key in the trigger combo or pressing an extra key).
    public mutating func handleTriggerDeactivated() {
        switch state {
        case .activeOverlay(let fileURLs, _, _):
            state = .draggingWithoutTrigger(fileURLs: fileURLs)
        case .activeTextOverlay(let text, _, _):
            state = .draggingTextWithoutTrigger(text: text)
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .converting, .convertingText:
            break
        }
    }

    /// Handles cursor movement during an active overlay session.
    public mutating func handleMouseMoved(to location: CGPoint, geometry: RadialMenuGeometry = RadialMenuGeometry(), sliceCount: Int) {
        switch state {
        case .activeOverlay(let fileURLs, let centerPoint, _):
            let slice = geometry.hoveredSliceIndex(at: location, center: centerPoint, sliceCount: sliceCount)
            state = .activeOverlay(fileURLs: fileURLs, centerPoint: centerPoint, hoveredSlice: slice)
        case .activeTextOverlay(let text, let centerPoint, _):
            let slice = geometry.hoveredSliceIndex(at: location, center: centerPoint, sliceCount: sliceCount)
            state = .activeTextOverlay(text: text, centerPoint: centerPoint, hoveredSlice: slice)
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .converting, .convertingText:
            break
        }
    }

    /// Handles mouse release (drop or cancel).
    public mutating func handleMouseUp(
        at location: CGPoint? = nil,
        availableSlices: [TargetFormat] = [],
        geometry: RadialMenuGeometry = RadialMenuGeometry()
    ) {
        switch state {
        case .activeOverlay(let fileURLs, let centerPoint, let hoveredSlice):
            var finalIndex = hoveredSlice
            if let loc = location, !availableSlices.isEmpty {
                finalIndex = geometry.hoveredSliceIndex(at: loc, center: centerPoint, sliceCount: availableSlices.count) ?? hoveredSlice
            }
            if let index = finalIndex, index >= 0, index < availableSlices.count {
                state = .converting(fileURLs: fileURLs, target: availableSlices[index])
            } else {
                state = .idle
            }
        case .activeTextOverlay(let text, let centerPoint, let hoveredSlice):
            var finalIndex = hoveredSlice
            if let loc = location, !availableSlices.isEmpty {
                finalIndex = geometry.hoveredSliceIndex(at: loc, center: centerPoint, sliceCount: availableSlices.count) ?? hoveredSlice
            }
            if let index = finalIndex, index >= 0, index < availableSlices.count {
                state = .convertingText(text: text, target: availableSlices[index])
            } else {
                state = .idle
            }
        case .draggingWithoutTrigger, .draggingTextWithoutTrigger:
            state = .idle
        case .idle, .converting, .convertingText:
            break
        }
    }

    /// Explicitly cancels the session and resets to idle.
    public mutating func cancel() {
        state = .idle
    }

    /// Marks conversion as completed and returns to idle.
    public mutating func finishConverting() {
        state = .idle
    }

    // MARK: - Convenient Accessors

    /// Whether the radial overlay should currently be visible.
    public var isOverlayActive: Bool {
        switch state {
        case .activeOverlay, .activeTextOverlay:
            return true
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .converting, .convertingText:
            return false
        }
    }

    /// Whether a live drag session is currently in progress (excludes `.idle` and post-drop `.converting` states).
    public var isDragging: Bool {
        switch state {
        case .draggingWithoutTrigger, .activeOverlay, .draggingTextWithoutTrigger, .activeTextOverlay:
            return true
        case .idle, .converting, .convertingText:
            return false
        }
    }

    /// The list of URLs currently associated with the drag session.
    public var currentFileURLs: [URL] {
        switch state {
        case .draggingWithoutTrigger(let urls), .activeOverlay(let urls, _, _), .converting(let urls, _):
            return urls
        case .idle, .draggingTextWithoutTrigger, .activeTextOverlay, .convertingText:
            return []
        }
    }

    /// The active payload (files or text) associated with the drag session, if any.
    public var currentPayload: DragPayload? {
        switch state {
        case .idle:
            return nil
        case .draggingWithoutTrigger(let urls), .activeOverlay(let urls, _, _), .converting(let urls, _):
            return .files(urls)
        case .draggingTextWithoutTrigger(let text), .activeTextOverlay(let text, _, _), .convertingText(let text, _):
            return .text(text)
        }
    }

    /// The currently hovered slice index, if overlay is active.
    public var hoveredSliceIndex: Int? {
        switch state {
        case .activeOverlay(_, _, let slice), .activeTextOverlay(_, _, let slice):
            return slice
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .converting, .convertingText:
            return nil
        }
    }

    /// The center point of the overlay, if active.
    public var centerPoint: CGPoint? {
        switch state {
        case .activeOverlay(_, let center, _), .activeTextOverlay(_, let center, _):
            return center
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .converting, .convertingText:
            return nil
        }
    }
}
