import Foundation

/// Protocol defining a converter capable of transforming files between formats.
public protocol FormatConverter: Sendable {
    /// Determines whether this converter can handle conversion from the given source file to the target format.
    func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool
    
    /// Converts the source file to the target format, saving it in the specified destination folder or alongside the original.
    func convert(from sourceURL: URL, to target: TargetFormat, destinationFolder: URL?) async throws -> URL
}

/// Errors that can occur during format conversion operations.
public enum ConversionError: Error, LocalizedError, Sendable, Equatable {
    case sourceFileNotFound(URL)
    case unsupportedSourceFormat(URL)
    case unsupportedConversion(from: SourceCategory, to: TargetFormat)
    case corruptedInputFile(URL)
    case encodingFailed(TargetFormat, reason: String)
    case fileWriteFailed(URL, reason: String)
    case destinationNotWritable(URL)
    
    public var errorDescription: String? {
        switch self {
        case .sourceFileNotFound(let url):
            return "Source file not found at: \(url.path)"
        case .unsupportedSourceFormat(let url):
            return "Source format is unsupported: \(url.lastPathComponent)"
        case .unsupportedConversion(let from, let to):
            return "Cannot convert from \(from) to \(to.displayName) (\(to.fileExtension))"
        case .corruptedInputFile(let url):
            return "Input file appears corrupted or unreadable: \(url.lastPathComponent)"
        case .encodingFailed(let target, let reason):
            return "Failed to encode to \(target.displayName): \(reason)"
        case .fileWriteFailed(let url, let reason):
            return "Failed to write output file to \(url.path): \(reason)"
        case .destinationNotWritable(let url):
            return "Destination folder is not writable: \(url.path)"
        }
    }
}
