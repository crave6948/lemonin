import Foundation

public enum ConversionHistoryKind: Codable, Sendable, Equatable {
    case format(TargetFormat)
    case mergePDF
    case pipeline(id: String, name: String)
}

public struct ConversionHistoryItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let sourceName: String
    public let sourceURLs: [URL]
    public let outputURL: URL
    public let conversionKind: ConversionHistoryKind?
    public let timestamp: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceName
        case sourceURLs
        case outputURL
        case conversionKind
        case timestamp
    }

    public var sourceURL: URL? {
        sourceURLs.first
    }

    public init(
        id: UUID = UUID(),
        sourceName: String,
        sourceURLs: [URL] = [],
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceName = sourceName
        self.sourceURLs = sourceURLs
        self.outputURL = outputURL
        self.conversionKind = conversionKind
        self.timestamp = timestamp
    }

    public init(
        sourceURL: URL,
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil,
        id: UUID = UUID(),
        timestamp: Date = Date()
    ) {
        self.id = id
        if WebURLClassifier.isValidWebURL(sourceURL) {
            self.sourceName = sourceURL.host ?? sourceURL.absoluteString
        } else {
            self.sourceName = sourceURL.lastPathComponent
        }
        self.sourceURLs = [sourceURL]
        self.outputURL = outputURL
        self.conversionKind = conversionKind
        self.timestamp = timestamp
    }

    public init(
        sourceURLs: [URL],
        sourceName: String? = nil,
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil,
        id: UUID = UUID(),
        timestamp: Date = Date()
    ) {
        self.id = id
        if let explicitName = sourceName {
            self.sourceName = explicitName
        } else if let first = sourceURLs.first {
            self.sourceName = WebURLClassifier.isValidWebURL(first) ? (first.host ?? first.absoluteString) : first.lastPathComponent
        } else {
            self.sourceName = outputURL.lastPathComponent
        }
        self.sourceURLs = sourceURLs
        self.outputURL = outputURL
        self.conversionKind = conversionKind
        self.timestamp = timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.sourceName = try container.decode(String.self, forKey: .sourceName)
        self.sourceURLs = try container.decodeIfPresent([URL].self, forKey: .sourceURLs) ?? []
        self.outputURL = try container.decode(URL.self, forKey: .outputURL)
        self.conversionKind = try? container.decodeIfPresent(ConversionHistoryKind.self, forKey: .conversionKind)
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceName, forKey: .sourceName)
        try container.encode(sourceURLs, forKey: .sourceURLs)
        try container.encode(outputURL, forKey: .outputURL)
        try container.encodeIfPresent(conversionKind, forKey: .conversionKind)
        try container.encode(timestamp, forKey: .timestamp)
    }

    public var effectiveConversionKind: ConversionHistoryKind? {
        if let conversionKind {
            return conversionKind
        }
        if isWebURLOutput {
            return .format(.cleanURL)
        }
        let outputExt = outputURL.pathExtension.lowercased()
        if sourceURLs.count > 1 && outputExt == "pdf" {
            return .mergePDF
        }
        if let inferred = TargetFormat.allCases.first(where: { $0.matches(fileExtension: outputExt) }) {
            return .format(inferred)
        }
        return nil
    }

    public var isWebURLSource: Bool {
        !sourceURLs.isEmpty && sourceURLs.allSatisfy { WebURLClassifier.isValidWebURL($0) }
    }

    public func sourceFilesExist(fileManager: FileManager = .default) -> Bool {
        guard !sourceURLs.isEmpty else { return false }
        if isWebURLSource {
            return true
        }
        return sourceURLs.allSatisfy { url in
            guard url.isFileURL else { return false }
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
    }

    public var sourceFilesExist: Bool {
        sourceFilesExist()
    }

    public var targetExtension: String {
        if WebURLClassifier.isValidWebURL(outputURL) {
            return "URL"
        }
        let ext = outputURL.pathExtension
        return ext.isEmpty ? "FILE" : ext.uppercased()
    }

    public var displayTitle: String {
        "\(sourceName) ➔ \(targetExtension)"
    }

    public func compactSourceName(maxLength: Int = 22) -> String {
        Self.truncateMiddle(sourceName, maxLength: maxLength)
    }

    public func shortDisplayTitle(maxSourceLength: Int = 22) -> String {
        "\(compactSourceName(maxLength: maxSourceLength)) ➔ \(targetExtension)"
    }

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

    public var isWebURLOutput: Bool {
        WebURLClassifier.isValidWebURL(outputURL)
    }

    public var fileExists: Bool {
        outputURL.isFileURL && FileManager.default.fileExists(atPath: outputURL.path)
    }
}
