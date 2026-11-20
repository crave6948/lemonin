import AppKit
import Foundation

/// Errors that can occur during clipboard conversion operations.
public enum ClipboardConversionError: Error, LocalizedError, Sendable, Equatable {
    case emptyClipboard
    case corruptedData
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyClipboard:
            return "The clipboard is empty or does not contain convertible content."
        case .corruptedData:
            return "The clipboard data is corrupted or could not be decoded."
        case .conversionFailed(let reason):
            return "Clipboard conversion failed: \(reason)"
        }
    }
}

/// Represents the result of a clipboard conversion operation.
public struct ConversionResult: Sendable, Equatable {
    public let sourceURLs: [URL]
    public let outputURLs: [URL]
    public let isSourcePersistent: Bool

    public var sourceURL: URL {
        sourceURLs.first ?? outputURL
    }

    public var outputURL: URL {
        outputURLs.first ?? URL(fileURLWithPath: "/")
    }

    public init(sourceURLs: [URL], outputURLs: [URL], isSourcePersistent: Bool = true) {
        self.sourceURLs = sourceURLs
        self.outputURLs = outputURLs
        self.isSourcePersistent = isSourcePersistent
    }

    public init(sourceURL: URL, outputURL: URL, isSourcePersistent: Bool = true) {
        self.sourceURLs = [sourceURL]
        self.outputURLs = [outputURL]
        self.isSourcePersistent = isSourcePersistent
    }
}

/// Coordinates file and image conversion directly from the macOS clipboard.
@MainActor
public final class ClipboardConverter: Sendable {
    public let clipboardManager: any ClipboardManaging
    public let engine: ConversionEngine
    public let preferences: AppPreferences

    public init(
        clipboardManager: any ClipboardManaging,
        engine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared
    ) {
        self.clipboardManager = clipboardManager
        self.engine = engine
        self.preferences = preferences
    }

    public convenience init(
        engine: ConversionEngine = ConversionEngine(),
        preferences: AppPreferences = .shared
    ) {
        self.init(
            clipboardManager: SystemClipboardManager.shared,
            engine: engine,
            preferences: preferences
        )
    }

    /// Inspects the current clipboard content.
    public func inspectContent() -> ClipboardContent {
        clipboardManager.readContent()
    }

    /// Returns the target formats available for current clipboard content,
    /// filtered and ordered by the user's enabled slices in `AppPreferences`.
    public func availableTargets(for content: ClipboardContent? = nil) -> [TargetFormat] {
        let resolvedContent = content ?? inspectContent()
        switch resolvedContent {
        case .fileURLs(let urls):
            guard !urls.isEmpty else { return [] }
            if urls.count == 1 {
                let sourceURL = urls[0]
                let category = SourceCategory.from(url: sourceURL)
                let currentExt = sourceURL.pathExtension.lowercased()
                return preferences.enabledSlices(for: category).filter { target in
                    !target.matches(fileExtension: currentExt) &&
                    engine.canConvert(from: sourceURL, to: target)
                }
            } else {
                let allImagesOrPDF = urls.allSatisfy { url in
                    let cat = SourceCategory.from(url: url)
                    return cat == .image || cat == .pdf
                }
                guard allImagesOrPDF else { return [] }

                let categories = Set(urls.map { SourceCategory.from(url: $0) })
                let hasImage = categories.contains(.image)
                let hasPDF = categories.contains(.pdf)

                if hasImage && !hasPDF {
                    return preferences.enabledSlices(for: .image).filter { target in
                        if target == .pdf {
                            return true
                        }
                        return !urls.allSatisfy { target.matches(fileExtension: $0.pathExtension.lowercased()) } &&
                            urls.allSatisfy { engine.canConvert(from: $0, to: target) }
                    }
                } else if hasPDF && !hasImage {
                    let imageTargets = preferences.enabledSlices(for: .pdf).filter { target in
                        urls.allSatisfy { engine.canConvert(from: $0, to: target) }
                    }
                    return [.pdf] + imageTargets
                } else {
                    let pdfEnabledSet = Set(preferences.enabledSlices(for: .pdf))
                    return preferences.enabledSlices(for: .image).filter { target in
                        if target == .pdf {
                            return true
                        }
                        return pdfEnabledSet.contains(target) &&
                            !urls.allSatisfy { target.matches(fileExtension: $0.pathExtension.lowercased()) } &&
                            urls.allSatisfy { engine.canConvert(from: $0, to: target) }
                    }
                }
            }
        case .rawImageData(let data):
            guard !data.isEmpty else { return [] }
            let syntheticImageURL = URL(fileURLWithPath: "/tmp/clipboard.png")
            return preferences.enabledSlices(for: .image).filter { target in
                engine.canConvert(from: syntheticImageURL, to: target)
            }
        case .plainText(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            let syntheticTextURL = URL(fileURLWithPath: "/tmp/clipboard.txt")
            return preferences.enabledSlices(for: .text).filter { target in
                engine.canConvert(from: syntheticTextURL, to: target)
            }
        case .empty:
            return []
        }
    }

    /// Returns enabled text pipelines when the clipboard holds non-empty plain text.
    public func availablePipelines(for content: ClipboardContent? = nil) -> [ConversionPipeline] {
        let resolvedContent = content ?? inspectContent()
        switch resolvedContent {
        case .plainText(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            return preferences.enabledPipelines(for: .text)
        case .fileURLs, .rawImageData, .empty:
            return []
        }
    }

    /// Executes a text-capable pipeline on plain text currently in the clipboard.
    public func execute(
        pipeline: ConversionPipeline,
        destinationFolder: URL? = nil
    ) async throws -> PipelineExecutionResult {
        let content = inspectContent()
        guard case .plainText(let text) = content,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ClipboardConversionError.emptyClipboard
        }

        let staged: StagedTextFile
        do {
            staged = try TextStaging.stage(text, prefix: "Clipboard")
        } catch {
            throw ClipboardConversionError.conversionFailed(error.localizedDescription)
        }
        defer { staged.cleanup() }

        let effectiveDestination = destinationFolder ?? preferences.configuredOutputFolderURL

        do {
            return try await engine.execute(
                pipeline: pipeline,
                sourceURL: staged.fileURL,
                destinationFolder: effectiveDestination,
                isSourcePersistent: false,
                clipboardManager: clipboardManager
            )
        } catch let pError as PipelineError {
            throw pError
        } catch {
            throw ClipboardConversionError.conversionFailed(error.localizedDescription)
        }
    }

    /// Converts the current clipboard content to the requested target format.
    ///
    /// - Parameters:
    ///   - target: The destination format.
    ///   - destinationFolder: Optional destination directory. If omitted, uses preferences.customOutputFolderURL
    ///                        (or source file directory for files, or ~/Downloads for raw images).
    /// - Returns: A ConversionResult containing the source and converted output URLs.
    public func convert(
        to target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> ConversionResult {
        let content = inspectContent()

        switch content {
        case .empty:
            throw ClipboardConversionError.emptyClipboard

        case .rawImageData(let data):
            guard !data.isEmpty else {
                throw ClipboardConversionError.emptyClipboard
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HHmmss"
            let dateStr = formatter.string(from: Date())
            let tempDir = FileManager.default.temporaryDirectory
            let tempFilename = "Clipboard_\(dateStr).png"
            let tempFileURL = tempDir.appendingPathComponent(tempFilename)

            if FileManager.default.fileExists(atPath: tempFileURL.path) {
                try? FileManager.default.removeItem(at: tempFileURL)
            }

            do {
                try data.write(to: tempFileURL)
            } catch {
                throw ClipboardConversionError.corruptedData
            }

            defer {
                try? FileManager.default.removeItem(at: tempFileURL)
            }

            let effectiveDestination = destinationFolder
                ?? preferences.resolveDestinationFolder(for: nil)

            do {
                let outputURL = try await engine.convert(
                    from: tempFileURL,
                    to: target,
                    destinationFolder: effectiveDestination
                )
                return ConversionResult(sourceURL: tempFileURL, outputURL: outputURL, isSourcePersistent: false)
            } catch let error as ConversionError {
                switch error {
                case .corruptedInputFile:
                    throw ClipboardConversionError.corruptedData
                default:
                    throw ClipboardConversionError.conversionFailed(error.localizedDescription)
                }
            } catch {
                throw ClipboardConversionError.conversionFailed(error.localizedDescription)
            }

        case .plainText(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ClipboardConversionError.emptyClipboard
            }

            let staged: StagedTextFile
            do {
                staged = try TextStaging.stage(text, prefix: "Clipboard")
            } catch {
                throw ClipboardConversionError.conversionFailed(error.localizedDescription)
            }
            defer { staged.cleanup() }

            let effectiveDestination = destinationFolder ?? preferences.configuredOutputFolderURL

            do {
                let outputURL = try await engine.convert(
                    from: staged.fileURL,
                    to: target,
                    destinationFolder: effectiveDestination
                )
                return ConversionResult(sourceURL: staged.fileURL, outputURL: outputURL, isSourcePersistent: false)
            } catch let error as ConversionError {
                switch error {
                case .corruptedInputFile:
                    throw ClipboardConversionError.corruptedData
                default:
                    throw ClipboardConversionError.conversionFailed(error.localizedDescription)
                }
            } catch {
                throw ClipboardConversionError.conversionFailed(error.localizedDescription)
            }

        case .fileURLs(let urls):
            guard !urls.isEmpty else {
                throw ClipboardConversionError.emptyClipboard
            }

            let effectiveDestination = destinationFolder ?? preferences.customOutputFolderURL

            if urls.count == 1 {
                let source = urls[0]
                guard FileManager.default.fileExists(atPath: source.path) else {
                    throw ClipboardConversionError.conversionFailed("Source file does not exist: \(source.lastPathComponent)")
                }
                do {
                    let outputURL = try await engine.convert(
                        from: source,
                        to: target,
                        destinationFolder: effectiveDestination
                    )
                    return ConversionResult(sourceURL: source, outputURL: outputURL)
                } catch {
                    throw ClipboardConversionError.conversionFailed(error.localizedDescription)
                }
            } else {
                // Multiple files
                if target == .pdf {
                    do {
                        let outputURL = try await engine.mergeToPDF(
                            sourceURLs: urls,
                            destinationFolder: effectiveDestination
                        )
                        return ConversionResult(sourceURLs: urls, outputURLs: [outputURL])
                    } catch {
                        throw ClipboardConversionError.conversionFailed(error.localizedDescription)
                    }
                } else {
                    var outputs: [URL] = []
                    for url in urls {
                        guard FileManager.default.fileExists(atPath: url.path) else {
                            throw ClipboardConversionError.conversionFailed("Source file does not exist: \(url.lastPathComponent)")
                        }
                        do {
                            let out = try await engine.convert(
                                from: url,
                                to: target,
                                destinationFolder: effectiveDestination
                            )
                            outputs.append(out)
                        } catch {
                            throw ClipboardConversionError.conversionFailed(error.localizedDescription)
                        }
                    }
                    return ConversionResult(sourceURLs: urls, outputURLs: outputs)
                }
            }
        }
    }
}
