import Foundation

/// Represents an isolated temporary `.txt` file staged inside a `0o700` per-run directory.
public struct StagedTextFile: Sendable, Equatable {
    public let directoryURL: URL
    public let fileURL: URL

    public init(directoryURL: URL, fileURL: URL) {
        self.directoryURL = directoryURL
        self.fileURL = fileURL
    }

    /// Removes the isolated staging directory and its contents unconditionally.
    public func cleanup(fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: directoryURL)
    }
}

/// Stages raw dragged or clipboard text into a short-lived isolated `.txt` file with restricted permissions.
public enum TextStaging {
    /// Writes UTF-8 text into a `0o700` per-run directory under `fileManager.temporaryDirectory`
    /// as `<prefix>_yyyy-MM-dd_HHmmss.txt` (`0o600`).
    public static func stage(
        _ text: String,
        prefix: String = "Text",
        fileManager: FileManager = .default
    ) throws -> StagedTextFile {
        let directoryURL = fileManager.temporaryDirectory.appendingPathComponent(
            "lemonin_text_\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let dateStr = formatter.string(from: Date())

        let allowedScalars = prefix.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) ||
            (scalar.value >= 0x41 && scalar.value <= 0x5A) ||
            (scalar.value >= 0x61 && scalar.value <= 0x7A) ||
            scalar == "_" || scalar == "-"
        }
        let sanitizedPrefix = String(String.UnicodeScalarView(allowedScalars))
            .trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        let effectivePrefix = sanitizedPrefix.isEmpty ? "Text" : sanitizedPrefix
        let fileURL = directoryURL.appendingPathComponent("\(effectivePrefix)_\(dateStr).txt")
        guard fileURL.standardizedFileURL.deletingLastPathComponent() == directoryURL.standardizedFileURL else {
            try? fileManager.removeItem(at: directoryURL)
            throw ConversionError.fileWriteFailed(fileURL, reason: "Invalid staging file prefix.")
        }

        let data = Data(text.utf8)
        let created = fileManager.createFile(
            atPath: fileURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            try? fileManager.removeItem(at: directoryURL)
            throw ConversionError.fileWriteFailed(fileURL, reason: "Failed to stage temporary text file.")
        }
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        return StagedTextFile(directoryURL: directoryURL, fileURL: fileURL)
    }

    /// Stages `text` into an isolated temp `.txt` file, executes `operation`, and cleans up in `defer`.
    public static func withStagedTextFile<T>(
        _ text: String,
        prefix: String = "Text",
        fileManager: FileManager = .default,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: (URL) async throws -> T
    ) async throws -> T {
        let staged = try stage(text, prefix: prefix, fileManager: fileManager)
        defer { staged.cleanup(fileManager: fileManager) }
        return try await operation(staged.fileURL)
    }
}
