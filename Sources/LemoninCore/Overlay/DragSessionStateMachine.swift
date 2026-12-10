import AppKit
import Foundation
import CoreGraphics
import UniformTypeIdentifiers

public enum DragPayload: Sendable, Equatable {
    case files([URL])
    case text(String)
    case url(URL)
}

public struct DragSessionStateMachine: Sendable {

    public enum State: Equatable, Sendable {
        case idle

        case draggingWithoutTrigger(fileURLs: [URL])

        case activeOverlay(fileURLs: [URL], centerPoint: CGPoint, hoveredSlice: Int?)

        case converting(fileURLs: [URL], target: TargetFormat)

        case draggingTextWithoutTrigger(text: String)

        case activeTextOverlay(text: String, centerPoint: CGPoint, hoveredSlice: Int?)

        case convertingText(text: String, target: TargetFormat)

        case draggingURLWithoutTrigger(url: URL)

        case activeURLOverlay(url: URL, centerPoint: CGPoint, hoveredSlice: Int?)

        case convertingURL(url: URL, target: TargetFormat)
    }

    public static let finderBundleIdentifier = "com.apple.finder"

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

    public static func isFreshDragPasteboard(currentChangeCount: Int, baselineChangeCount: Int) -> Bool {
        currentChangeCount >= 0 && baselineChangeCount >= 0 && currentChangeCount != baselineChangeCount
    }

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

    public static func filterConvertibleFileURLs(_ urls: [URL]) -> [URL] {
        urls.filter { $0.isFileURL && SourceCategory.from(url: $0) != .unknown }
    }

    public static func classifyDragPasteboard(
        localFileURLs: [URL],
        hasRawImageData: Bool,
        plainText: String?,
        webURLs: [URL] = []
    ) -> DragPayload? {
        if !localFileURLs.isEmpty {
            let validURLs = filterConvertibleFileURLs(localFileURLs)
            return validURLs.isEmpty ? nil : .files(validURLs)
        }

        if hasRawImageData {
            return nil
        }

        if let firstWebURL = webURLs.first(where: { WebURLClassifier.isValidWebURL($0) }) {
            return .url(firstWebURL)
        }

        if let text = plainText,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let parsedURL = WebURLClassifier.parseWebURL(from: text) {
                return .url(parsedURL)
            }
            return .text(text)
        }

        return nil
    }

    public static func evaluateDragPayloadCandidate(
        localFileURLs: [URL],
        hasRawImageData: Bool,
        plainText: String?,
        webURLs: [URL] = [],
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
            plainText: plainText,
            webURLs: webURLs
        )
    }

    public static func pasteboardContainsRawImage(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return types.contains { type in
            if type == .png || type == .tiff {
                return true
            }
            return UTType(type.rawValue)?.conforms(to: .image) ?? false
        }
    }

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

        let anyURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        if !anyURLs.isEmpty {
            let validWebURLs = anyURLs.filter { WebURLClassifier.isValidWebURL($0) }
            if let firstWebURL = validWebURLs.first {
                return (.url(firstWebURL), false)
            }
            if anyURLs.contains(where: { $0.isFileURL }) {
                return (nil, true)
            }
        }

        let plainText = pasteboard.string(forType: .string)
        if let classified = classifyDragPasteboard(
            localFileURLs: [],
            hasRawImageData: false,
            plainText: plainText
        ) {
            return (classified, false)
        }

        if !anyURLs.isEmpty {
            return (nil, true)
        }

        return (nil, false)
    }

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
        case .url(let webURL):
            guard WebURLClassifier.isValidWebURL(webURL) else {
                state = .idle
                return
            }
            if isTriggerActive {
                state = .activeURLOverlay(url: webURL, centerPoint: mouseLocation, hoveredSlice: nil)
            } else {
                state = .draggingURLWithoutTrigger(url: webURL)
            }
        }
    }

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
        case .draggingURLWithoutTrigger(let currentURL):
            if let urls = fileURLs {
                let validURLs = Self.filterConvertibleFileURLs(urls)
                guard !validURLs.isEmpty else {
                    state = .idle
                    return
                }
                state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
            } else {
                state = .activeURLOverlay(url: currentURL, centerPoint: mouseLocation, hoveredSlice: nil)
            }
        case .idle:
            if let urls = fileURLs {
                let validURLs = Self.filterConvertibleFileURLs(urls)
                if !validURLs.isEmpty {
                    state = .activeOverlay(fileURLs: validURLs, centerPoint: mouseLocation, hoveredSlice: nil)
                }
            }
        case .activeOverlay, .activeTextOverlay, .activeURLOverlay, .converting, .convertingText, .convertingURL:
            break
        }
    }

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
            case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger:
                state = .activeTextOverlay(text: rawText, centerPoint: mouseLocation, hoveredSlice: nil)
            case .activeOverlay, .activeTextOverlay, .activeURLOverlay, .converting, .convertingText, .convertingURL:
                break
            }
        case .url(let webURL):
            guard WebURLClassifier.isValidWebURL(webURL) else {
                state = .idle
                return
            }
            switch state {
            case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger:
                state = .activeURLOverlay(url: webURL, centerPoint: mouseLocation, hoveredSlice: nil)
            case .activeOverlay, .activeTextOverlay, .activeURLOverlay, .converting, .convertingText, .convertingURL:
                break
            }
        }
    }

    public mutating func handleDrop(target: TargetFormat) {
        switch state {
        case .activeOverlay(let fileURLs, _, _):
            state = .converting(fileURLs: fileURLs, target: target)
        case .activeTextOverlay(let text, _, _):
            state = .convertingText(text: text, target: target)
        case .activeURLOverlay(let url, _, _):
            state = .convertingURL(url: url, target: target)
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger, .converting, .convertingText, .convertingURL:
            break
        }
    }

    public mutating func handleTriggerDeactivated() {
        switch state {
        case .activeOverlay(let fileURLs, _, _):
            state = .draggingWithoutTrigger(fileURLs: fileURLs)
        case .activeTextOverlay(let text, _, _):
            state = .draggingTextWithoutTrigger(text: text)
        case .activeURLOverlay(let url, _, _):
            state = .draggingURLWithoutTrigger(url: url)
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger, .converting, .convertingText, .convertingURL:
            break
        }
    }

    public mutating func handleMouseMoved(to location: CGPoint, geometry: RadialMenuGeometry = RadialMenuGeometry(), sliceCount: Int) {
        switch state {
        case .activeOverlay(let fileURLs, let centerPoint, _):
            let slice = geometry.hoveredSliceIndex(at: location, center: centerPoint, sliceCount: sliceCount)
            state = .activeOverlay(fileURLs: fileURLs, centerPoint: centerPoint, hoveredSlice: slice)
        case .activeTextOverlay(let text, let centerPoint, _):
            let slice = geometry.hoveredSliceIndex(at: location, center: centerPoint, sliceCount: sliceCount)
            state = .activeTextOverlay(text: text, centerPoint: centerPoint, hoveredSlice: slice)
        case .activeURLOverlay(let url, let centerPoint, _):
            let slice = geometry.hoveredSliceIndex(at: location, center: centerPoint, sliceCount: sliceCount)
            state = .activeURLOverlay(url: url, centerPoint: centerPoint, hoveredSlice: slice)
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger, .converting, .convertingText, .convertingURL:
            break
        }
    }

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
        case .activeURLOverlay(let url, let centerPoint, let hoveredSlice):
            var finalIndex = hoveredSlice
            if let loc = location, !availableSlices.isEmpty {
                finalIndex = geometry.hoveredSliceIndex(at: loc, center: centerPoint, sliceCount: availableSlices.count) ?? hoveredSlice
            }
            if let index = finalIndex, index >= 0, index < availableSlices.count {
                state = .convertingURL(url: url, target: availableSlices[index])
            } else {
                state = .idle
            }
        case .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger:
            state = .idle
        case .idle, .converting, .convertingText, .convertingURL:
            break
        }
    }

    public mutating func cancel() {
        state = .idle
    }

    public mutating func finishConverting() {
        state = .idle
    }

    public var isOverlayActive: Bool {
        switch state {
        case .activeOverlay, .activeTextOverlay, .activeURLOverlay:
            return true
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger, .converting, .convertingText, .convertingURL:
            return false
        }
    }

    public var isDragging: Bool {
        switch state {
        case .draggingWithoutTrigger, .activeOverlay, .draggingTextWithoutTrigger, .activeTextOverlay, .draggingURLWithoutTrigger, .activeURLOverlay:
            return true
        case .idle, .converting, .convertingText, .convertingURL:
            return false
        }
    }

    public var currentFileURLs: [URL] {
        switch state {
        case .draggingWithoutTrigger(let urls), .activeOverlay(let urls, _, _), .converting(let urls, _):
            return urls
        case .idle, .draggingTextWithoutTrigger, .activeTextOverlay, .convertingText, .draggingURLWithoutTrigger, .activeURLOverlay, .convertingURL:
            return []
        }
    }

    public var currentPayload: DragPayload? {
        switch state {
        case .idle:
            return nil
        case .draggingWithoutTrigger(let urls), .activeOverlay(let urls, _, _), .converting(let urls, _):
            return .files(urls)
        case .draggingTextWithoutTrigger(let text), .activeTextOverlay(let text, _, _), .convertingText(let text, _):
            return .text(text)
        case .draggingURLWithoutTrigger(let url), .activeURLOverlay(let url, _, _), .convertingURL(let url, _):
            return .url(url)
        }
    }

    public var hoveredSliceIndex: Int? {
        switch state {
        case .activeOverlay(_, _, let slice), .activeTextOverlay(_, _, let slice), .activeURLOverlay(_, _, let slice):
            return slice
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger, .converting, .convertingText, .convertingURL:
            return nil
        }
    }

    public var centerPoint: CGPoint? {
        switch state {
        case .activeOverlay(_, let center, _), .activeTextOverlay(_, let center, _), .activeURLOverlay(_, let center, _):
            return center
        case .idle, .draggingWithoutTrigger, .draggingTextWithoutTrigger, .draggingURLWithoutTrigger, .converting, .convertingText, .convertingURL:
            return nil
        }
    }
}
