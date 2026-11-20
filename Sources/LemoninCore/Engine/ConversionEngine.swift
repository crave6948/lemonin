import Foundation

/// Central orchestrator coordinating conversion operations across multiple FormatConverters.
public struct ConversionEngine: Sendable {
    public let converters: [any FormatConverter]
    public let pdfConverter: PDFConverter
    
    /// Default initialization bundling image, PDF, media, and text converters.
    public init(converters: [any FormatConverter] = [
        ImageConverter(),
        PDFConverter(),
        MediaConverter(),
        TextConverter()
    ], pdfConverter: PDFConverter? = nil) {
        self.converters = converters
        self.pdfConverter = pdfConverter ?? (converters.compactMap { $0 as? PDFConverter }.first ?? PDFConverter())
    }
    
    /// Checks whether any registered converter can perform conversion from the source URL to the target format.
    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        converters.contains { $0.canConvert(from: sourceURL, to: target) }
    }
    
    /// Returns the list of valid target formats available for the given source file,
    /// filtering out the file's current extension.
    public func availableTargets(for sourceURL: URL) -> [TargetFormat] {
        let currentExt = sourceURL.pathExtension.lowercased()
        return TargetFormat.allCases.filter { target in
            !target.matches(fileExtension: currentExt) &&
            converters.contains { $0.canConvert(from: sourceURL, to: target) }
        }
    }
    
    /// Executes conversion of the given source file into the requested target format.
    ///
    /// - Parameters:
    ///   - sourceURL: The source file on disk.
    ///   - target: The requested target format.
    ///   - destinationFolder: Optional directory where the converted file should be saved (defaults to original directory).
    /// - Returns: The URL of the newly created file.
    public func convert(
        from sourceURL: URL,
        to target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> URL {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceFileNotFound(sourceURL)
        }
        
        guard let converter = converters.first(where: { $0.canConvert(from: sourceURL, to: target) }) else {
            let category = SourceCategory.from(url: sourceURL)
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
        
        return try await converter.convert(from: sourceURL, to: target, destinationFolder: destinationFolder)
    }

    /// Merges multiple image or PDF files into a single output PDF.
    public func mergeToPDF(sourceURLs: [URL], destinationFolder: URL? = nil) async throws -> URL {
        return try await pdfConverter.mergeToPDF(sourceURLs: sourceURLs, destinationFolder: destinationFolder)
    }

    /// Converts all pages of a PDF into individual image files.
    public func convertPDFToImages(
        sourceURL: URL,
        target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> [URL] {
        return try await pdfConverter.convertPDFToImages(sourceURL: sourceURL, target: target, destinationFolder: destinationFolder)
    }
}
