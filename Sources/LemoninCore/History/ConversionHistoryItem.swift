import Foundation

/// Represents a single completed file conversion in lemonin's recent history.
public struct ConversionHistoryItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let sourceName: String
    public let outputURL: URL
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        sourceName: String,
        outputURL: URL,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceName = sourceName
        self.outputURL = outputURL
        self.timestamp = timestamp
    }

    public init(
        sourceURL: URL,
        outputURL: URL,
        id: UUID = UUID(),
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceName = sourceURL.lastPathComponent
        self.outputURL = outputURL
        self.timestamp = timestamp
    }

    /// Uppercased target extension derived from the output file (e.g. "PNG", "PDF").
    public var targetExtension: String {
        let ext = outputURL.pathExtension
        return ext.isEmpty ? "FILE" : ext.uppercased()
    }

    /// Formatted display string for menu items: "Source.ext ➔ TARGET"
    public var displayTitle: String {
        "\(sourceName) ➔ \(targetExtension)"
    }

    /// Returns a middle-truncated version of `sourceName` if it exceeds `maxLength` characters.
    public func compactSourceName(maxLength: Int = 22) -> String {
        Self.truncateMiddle(sourceName, maxLength: maxLength)
    }

    /// Formatted compact display string for menu items: "CompactSource ➔ TARGET"
    public func shortDisplayTitle(maxSourceLength: Int = 22) -> String {
        "\(compactSourceName(maxLength: maxSourceLength)) ➔ \(targetExtension)"
    }

    /// Truncates string in the middle with an ellipsis ("…") preserving prefix and suffix.
    public static func truncateMiddle(_ string: String, maxLength: Int = 22) -> String {
        guard string.count > maxLength else {
            return string
        }
        guard maxLength >= 3 else {
            return String(string.prefix(max(0, maxLength)))
        }
        let remaining = maxLength - 1
        let prefixCount = remaining / 2
        let suffixCount = remaining - prefixCount
        return "\(string.prefix(prefixCount))…\(string.suffix(suffixCount))"
    }

    /// Checks if the converted output file still exists on the filesystem.
    public var fileExists: Bool {
        FileManager.default.fileExists(atPath: outputURL.path)
    }
}
