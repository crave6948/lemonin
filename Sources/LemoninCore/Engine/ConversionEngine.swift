import Foundation

public struct ConversionEngine: Sendable {
    public let converters: [any FormatConverter]
    public let pdfConverter: PDFConverter
    
    public init(converters: [any FormatConverter] = [
        ImageConverter(),
        PDFConverter(),
        MediaConverter(),
        TextConverter(),
        URLConverter()
    ], pdfConverter: PDFConverter? = nil) {
        self.converters = converters
        self.pdfConverter = pdfConverter ?? (converters.compactMap { $0 as? PDFConverter }.first ?? PDFConverter())
    }
    
    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        converters.contains { $0.canConvert(from: sourceURL, to: target) }
    }
    
    public func availableTargets(for sourceURL: URL) -> [TargetFormat] {
        let isWebURL = WebURLClassifier.isValidWebURL(sourceURL)
        let currentExt = sourceURL.pathExtension.lowercased()
        return TargetFormat.allCases.filter { target in
            (isWebURL || !target.matches(fileExtension: currentExt)) &&
            converters.contains { $0.canConvert(from: sourceURL, to: target) }
        }
    }

    @MainActor
    public func cleanAndCopyURL(
        _ url: URL,
        clipboardManager: (any ClipboardManaging)? = nil
    ) throws -> URL {
        let urlConverter = converters.compactMap { $0 as? URLConverter }.first ?? URLConverter()
        return try urlConverter.cleanAndCopy(url: url, clipboardManager: clipboardManager)
    }
    
    public func convert(
        from sourceURL: URL,
        to target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> URL {
        if !WebURLClassifier.isValidWebURL(sourceURL) {
            guard sourceURL.isFileURL, FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw ConversionError.sourceFileNotFound(sourceURL)
            }
        }
        
        guard let converter = converters.first(where: { $0.canConvert(from: sourceURL, to: target) }) else {
            let category = SourceCategory.from(url: sourceURL)
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
        
        return try await converter.convert(from: sourceURL, to: target, destinationFolder: destinationFolder)
    }

    public func mergeToPDF(sourceURLs: [URL], destinationFolder: URL? = nil) async throws -> URL {
        return try await pdfConverter.mergeToPDF(sourceURLs: sourceURLs, destinationFolder: destinationFolder)
    }

    public func convertPDFToImages(
        sourceURL: URL,
        target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> [URL] {
        return try await pdfConverter.convertPDFToImages(sourceURL: sourceURL, target: target, destinationFolder: destinationFolder)
    }
}
