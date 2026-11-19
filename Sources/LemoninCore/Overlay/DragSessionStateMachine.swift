import Foundation
import CoreGraphics

/// Manages the state machine for global drag-and-drop sessions, trigger key (Shift) interception,
/// and radial menu interaction.
public struct DragSessionStateMachine: Sendable {
    
    /// Possible states of a drag session.
    public enum State: Equatable, Sendable {
        /// No drag session is active.
        case idle
        
        /// Files are being dragged across macOS, but the trigger modifier key (Shift) is not active.
        case draggingWithoutTrigger(fileURLs: [URL])
        
        /// Shift is held while dragging files; the radial overlay is active centered at `centerPoint`.
        case activeOverlay(fileURLs: [URL], centerPoint: CGPoint, hoveredSlice: Int?)
        
        /// The user released the drag over a slice; conversion is in progress.
        case converting(fileURLs: [URL], target: TargetFormat)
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

    /// Keeps only local file URLs whose extension maps to a supported SourceCategory.
    public static func filterConvertibleFileURLs(_ urls: [URL]) -> [URL] {
        urls.filter { $0.isFileURL && SourceCategory.from(url: $0) != .unknown }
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
    public mutating func handleDragStarted(fileURLs: [URL], isShiftPressed: Bool, mouseLocation: CGPoint) {
        let validURLs = Self.filterConvertibleFileURLs(fileURLs)
        guard !validURLs.isEmpty else {
            state = .idle
            return
        }

        if isShiftPressed {
            state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
        } else {
            state = .draggingWithoutTrigger(fileURLs: validURLs)
        }
    }

    /// Handles Shift key press event, optionally providing file URLs if transitioning from idle.
    public mutating func handleShiftKeyDown(mouseLocation: CGPoint, fileURLs: [URL]? = nil) {
        switch state {
        case .draggingWithoutTrigger(let currentURLs):
            let validURLs = Self.filterConvertibleFileURLs(fileURLs ?? currentURLs)
            guard !validURLs.isEmpty else {
                state = .idle
                return
            }
            state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
        case .idle:
            if let urls = fileURLs {
                let validURLs = Self.filterConvertibleFileURLs(urls)
                if !validURLs.isEmpty {
                    state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
                }
            }
        case .activeOverlay, .converting:
            break
        }
    }

    /// Handles a direct drop onto a selected target format.
    public mutating func handleDrop(target: TargetFormat) {
        switch state {
        case .activeOverlay(let fileURLs, _, _):
            state = .converting(fileURLs: fileURLs, target: target)
        case .idle, .draggingWithoutTrigger, .converting:
            break
        }
    }

    /// Handles Shift key release event.
    public mutating func handleShiftKeyUp() {
        switch state {
        case .activeOverlay(let fileURLs, _, _):
            state = .draggingWithoutTrigger(fileURLs: fileURLs)
        case .idle, .draggingWithoutTrigger, .converting:
            break
        }
    }

    /// Handles cursor movement during an active overlay session.
    public mutating func handleMouseMoved(to location: CGPoint, geometry: RadialMenuGeometry = RadialMenuGeometry(), sliceCount: Int) {
        switch state {
        case .activeOverlay(let fileURLs, let centerPoint, _):
            let slice = geometry.hoveredSliceIndex(at: location, center: centerPoint, sliceCount: sliceCount)
            state = .activeOverlay(fileURLs: fileURLs, centerPoint: centerPoint, hoveredSlice: slice)
        case .idle, .draggingWithoutTrigger, .converting:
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
        case .draggingWithoutTrigger:
            state = .idle
        case .idle, .converting:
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
        if case .activeOverlay = state { return true }
        return false
    }

    /// The list of URLs currently associated with the drag session.
    public var currentFileURLs: [URL] {
        switch state {
        case .idle:
            return []
        case .draggingWithoutTrigger(let urls):
            return urls
        case .activeOverlay(let urls, _, _):
            return urls
        case .converting(let urls, _):
            return urls
        }
    }

    /// The currently hovered slice index, if overlay is active.
    public var hoveredSliceIndex: Int? {
        if case .activeOverlay(_, _, let slice) = state {
            return slice
        }
        return nil
    }

    /// The center point of the overlay, if active.
    public var centerPoint: CGPoint? {
        if case .activeOverlay(_, let center, _) = state {
            return center
        }
        return nil
    }
}
