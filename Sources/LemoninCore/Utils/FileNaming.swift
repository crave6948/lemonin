import Foundation

public enum FileNaming {
    public static func makeUniqueDestinationURL(
        from sourceURL: URL,
        targetExtension: String,
        in destinationDirectory: URL? = nil,
        suffix: String? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let directory = destinationDirectory ?? sourceURL.deletingLastPathComponent()
        let cleanExt = targetExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        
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
