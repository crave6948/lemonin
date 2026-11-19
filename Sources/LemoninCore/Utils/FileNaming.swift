import Foundation

public enum FileNaming {
    /// Generates a non-conflicting destination file URL in the specified directory with the target extension.
    /// If a file with the target name already exists, appends " (1)", " (2)", etc.
    ///
    /// - Parameters:
    ///   - sourceURL: The source file URL (used for the base filename).
    ///   - targetExtension: The desired file extension (without dot, e.g. "pdf", "webp").
    ///   - destinationDirectory: The folder where the file will be saved. If nil, uses sourceURL's parent directory.
    ///   - suffix: Optional suffix string appended directly to baseName (e.g. "_combined").
    ///   - fileManager: The FileManager instance (defaults to .default for testability).
    /// - Returns: A unique URL ready for writing.
    public static func makeUniqueDestinationURL(
        from sourceURL: URL,
        targetExtension: String,
        in destinationDirectory: URL? = nil,
        suffix: String? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let directory = destinationDirectory ?? sourceURL.deletingLastPathComponent()
        let cleanExt = targetExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        
        // Base filename without extension
        var baseName = sourceURL.deletingPathExtension().lastPathComponent
        if let suffix = suffix, !suffix.isEmpty {
            baseName += suffix
        }
        
        var candidateURL = directory.appendingPathComponent(baseName).appendingPathExtension(cleanExt)
        
        var counter = 1
        while fileManager.fileExists(atPath: candidateURL.path) {
            let uniqueName = "\(baseName) (\(counter))"
            candidateURL = directory.appendingPathComponent(uniqueName).appendingPathExtension(cleanExt)
            counter += 1
        }
        
        return candidateURL
    }
}
