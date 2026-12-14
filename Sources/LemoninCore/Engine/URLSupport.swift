import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum URLMarkdownFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case domainLabel = "domainLabel"
    case autolink = "autolink"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .domainLabel: return "Domain Label ([domain/path](url))"
        case .autolink: return "Autolink (<url>)"
        }
    }

    public func format(url: URL) -> String {
        switch self {
        case .domainLabel:
            let label = Self.buildLabel(for: url)
            let escapedLabel = Self.escapeMarkdownLabel(label)
            let safeDest = Self.encodeMarkdownDestination(url.absoluteString)
            return "[\(escapedLabel)](\(safeDest))"
        case .autolink:
            let safeDest = Self.encodeMarkdownAutolink(url.absoluteString)
            return "<\(safeDest)>"
        }
    }

    public static func escapeMarkdownLabel(_ label: String) -> String {
        var result = ""
        result.reserveCapacity(label.count)
        for ch in label {
            switch ch {
            case "\\", "[", "]", "*", "_", "`", "<", ">":
                result.append("\\")
                result.append(ch)
            default:
                result.append(ch)
            }
        }
        return result
    }

    public static func encodeMarkdownDestination(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: " ", with: "%20")
    }

    public static func encodeMarkdownAutolink(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: " ", with: "%20")
    }

    public static func buildLabel(for url: URL, maxLength: Int = 60) -> String {
        let clampedMax = max(1, maxLength)
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.percentEncodedHost, !host.isEmpty else {
            return truncate(url.absoluteString, maxLength: clampedMax)
        }

        let scheme = components.scheme?.lowercased()
        let portSuffix: String
        if let port = components.port {
            let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            portSuffix = isDefaultPort ? "" : ":\(port)"
        } else {
            portSuffix = ""
        }

        let path = components.percentEncodedPath == "/" ? "" : components.percentEncodedPath
        let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
        return truncate(host + portSuffix + path + query, maxLength: clampedMax)
    }

    private static func truncate(_ string: String, maxLength: Int) -> String {
        guard string.count > maxLength else { return string }
        if maxLength <= 3 {
            return String(string.prefix(maxLength))
        }
        return String(string.prefix(maxLength - 3)) + "..."
    }
}

public enum WebURLClassifier {
    public static let maxParseUTF8Bytes: Int = 16 * 1024

    public static func isValidWebURL(_ url: URL) -> Bool {
        guard !url.isFileURL else { return false }
        let absolute = url.absoluteString
        guard !absolute.isEmpty, absolute.utf8.count <= maxParseUTF8Bytes else { return false }
        guard !containsASCIIControlScalar(absolute) else { return false }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        if components.user != nil || components.password != nil {
            return false
        }

        guard let rawHost = components.percentEncodedHost,
              !rawHost.isEmpty,
              isValidHost(rawHost) else {
            return false
        }
        return true
    }

    public static func parseWebURL(from text: String) -> URL? {
        guard !text.isEmpty, text.utf8.count <= maxParseUTF8Bytes else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowerPrefix = trimmed.prefix(8).lowercased()
        guard lowerPrefix.hasPrefix("http://") || lowerPrefix.hasPrefix("https://") else {
            return nil
        }

        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        guard !containsASCIIControlScalar(trimmed) else {
            return nil
        }

        guard let components = URLComponents(string: trimmed),
              let url = components.url,
              isValidWebURL(url) else {
            return nil
        }
        return url
    }

    public static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        guard host != "." && host != ".." else { return false }
        guard !host.hasPrefix("-") && !host.hasSuffix("-") else { return false }
        guard !host.contains("..") else { return false }
        guard !host.contains("%") else { return false }

        // Bracketed IPv6 literal, e.g. [::1] or [2001:db8::1]
        if host.hasPrefix("[") || host.hasSuffix("]") {
            guard host.hasPrefix("[") && host.hasSuffix("]") else { return false }
            let inner = host.dropFirst().dropLast()
            guard !inner.isEmpty, inner.contains(":") else { return false }
            return inner.unicodeScalars.allSatisfy { s in
                (s.value >= 0x30 && s.value <= 0x39) || // 0-9
                (s.value >= 0x41 && s.value <= 0x46) || // A-F
                (s.value >= 0x61 && s.value <= 0x66) || // a-f
                s == ":" || s == "."
            }
        }

        // Reject raw IPv6 without brackets or colons in DNS names
        if host.contains(":") {
            return false
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }

        for (idx, label) in labels.enumerated() {
            // Allow single trailing dot for FQDN only if not the only label
            if label.isEmpty {
                if idx == labels.count - 1 && labels.count > 1 {
                    continue
                }
                return false
            }
            guard label.count <= 63 else { return false }
            guard !label.hasPrefix("-") && !label.hasSuffix("-") else { return false }
            for scalar in label.unicodeScalars {
                let isASCIILetter = (scalar.value >= 0x41 && scalar.value <= 0x5A)
                    || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                let isASCIIDigit = (scalar.value >= 0x30 && scalar.value <= 0x39)
                let isHyphen = (scalar == "-")
                if !(isASCIILetter || isASCIIDigit || isHyphen) {
                    return false
                }
            }
        }

        return true
    }

    private static func containsASCIIControlScalar(_ string: String) -> Bool {
        string.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }
}

public enum WebURLCleaner {
    public static let exactTrackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid",
        "msclkid", "mc_cid", "mc_eid", "igshid", "igsh",
        "si", "spm", "ref_src", "ref_url",
        "yclid", "_hsenc", "_hsmi", "mkt_tok", "vero_id"
    ]

    public static func clean(_ url: URL) -> URL {
        guard WebURLClassifier.isValidWebURL(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        guard let existingItems = components.percentEncodedQueryItems, !existingItems.isEmpty else {
            return url
        }

        let filtered = existingItems.filter { item in
            let decodedName = (item.name.removingPercentEncoding ?? item.name).lowercased()
            if decodedName.hasPrefix("utm_") {
                return false
            }
            return !exactTrackingParameters.contains(decodedName)
        }

        components.percentEncodedQueryItems = filtered.isEmpty ? nil : filtered
        return components.url ?? url
    }
}

public struct URLConverter: FormatConverter {
    public typealias DownloadHandler = @Sendable (_ sourceURL: URL, _ destinationFolder: URL, _ maxBytes: Int64) async throws -> URL

    public static let defaultMaxDownloadBytes: Int64 = WebDownloader.defaultMaxDownloadBytes
    public static let maxQRCodeInputBytes: Int = 2331

    public let markdownFormatProvider: @Sendable () -> URLMarkdownFormat
    public let maxDownloadBytes: Int64
    public let downloadHandler: DownloadHandler

    public init(
        markdownFormatProvider: (@Sendable () -> URLMarkdownFormat)? = nil,
        maxDownloadBytes: Int64 = URLConverter.defaultMaxDownloadBytes,
        downloadHandler: DownloadHandler? = nil
    ) {
        let resolvedMaxBytes = max(1, maxDownloadBytes)
        self.markdownFormatProvider = markdownFormatProvider ?? { AppPreferences.shared.urlMarkdownFormat }
        self.maxDownloadBytes = resolvedMaxBytes
        if let downloadHandler {
            self.downloadHandler = downloadHandler
        } else {
            let downloader = WebDownloader(maxDownloadBytes: resolvedMaxBytes)
            self.downloadHandler = { sourceURL, destinationFolder, _ in
                try await downloader.download(from: sourceURL, to: destinationFolder)
            }
        }
    }

    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        WebURLClassifier.isValidWebURL(sourceURL)
            && SourceCategory.url.allPossibleTargetFormats.contains(target)
    }

    public func convert(
        from sourceURL: URL,
        to target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> URL {
        guard WebURLClassifier.isValidWebURL(sourceURL) else {
            throw ConversionError.unsupportedConversion(from: SourceCategory.from(url: sourceURL), to: target)
        }
        guard canConvert(from: sourceURL, to: target) else {
            throw ConversionError.unsupportedConversion(from: .url, to: target)
        }

        let targetFolder = destinationFolder ?? AppPreferences.shared.configuredOutputFolderURL
        try ensureDirectoryExists(targetFolder)

        let baseName = Self.safeBaseName(for: sourceURL)

        switch target {
        case .webloc:
            let destURL = FileNaming.makeUniqueDestinationURL(
                from: URL(fileURLWithPath: "/tmp/\(baseName).url"),
                targetExtension: "webloc",
                in: targetFolder
            )
            let plistDict: [String: String] = ["URL": sourceURL.absoluteString]
            let data = try PropertyListSerialization.data(
                fromPropertyList: plistDict,
                format: .xml,
                options: 0
            )
            try writeData(data, to: destURL)
            return destURL

        case .md:
            let destURL = FileNaming.makeUniqueDestinationURL(
                from: URL(fileURLWithPath: "/tmp/\(baseName).url"),
                targetExtension: "md",
                in: targetFolder
            )
            let markdown = markdownFormatProvider().format(url: sourceURL) + "\n"
            try writeData(Data(markdown.utf8), to: destURL)
            return destURL

        case .txt:
            let destURL = FileNaming.makeUniqueDestinationURL(
                from: URL(fileURLWithPath: "/tmp/\(baseName).url"),
                targetExtension: "txt",
                in: targetFolder
            )
            let content = sourceURL.absoluteString + "\n"
            try writeData(Data(content.utf8), to: destURL)
            return destURL

        case .qrCode:
            let destURL = FileNaming.makeUniqueDestinationURL(
                from: URL(fileURLWithPath: "/tmp/\(baseName)_qr.url"),
                targetExtension: "png",
                in: targetFolder
            )
            let pngData = try Self.generateQRCodePNGData(for: sourceURL.absoluteString)
            try writeData(pngData, to: destURL)
            return destURL

        case .cleanURL:
            let cleaned = WebURLCleaner.clean(sourceURL)
            let destURL = FileNaming.makeUniqueDestinationURL(
                from: URL(fileURLWithPath: "/tmp/\(baseName)_clean.url"),
                targetExtension: "txt",
                in: targetFolder
            )
            try writeData(Data(cleaned.absoluteString.utf8), to: destURL)
            return destURL

        case .download:
            try Task.checkCancellation()
            return try await downloadHandler(sourceURL, targetFolder, maxDownloadBytes)

        default:
            throw ConversionError.unsupportedConversion(from: .url, to: target)
        }
    }

    @MainActor
    public func cleanAndCopy(
        url: URL,
        clipboardManager: (any ClipboardManaging)? = nil
    ) throws -> URL {
        guard WebURLClassifier.isValidWebURL(url) else {
            throw ConversionError.unsupportedConversion(from: SourceCategory.from(url: url), to: .cleanURL)
        }
        let cleaned = WebURLCleaner.clean(url)
        let activeClipboard = clipboardManager ?? SystemClipboardManager.shared
        try activeClipboard.copy(text: cleaned.absoluteString)
        return cleaned
    }

    public static func safeBaseName(for url: URL) -> String {
        let hostPart = url.host ?? "link"
        let pathPart = url.deletingPathExtension().lastPathComponent
        let rawCombined: String
        if pathPart.isEmpty || pathPart == "/" {
            rawCombined = hostPart
        } else {
            rawCombined = "\(hostPart)_\(pathPart)"
        }
        return sanitizeFilenameComponent(rawCombined, fallback: "link", maxUTF8Bytes: 60)
    }

    public static func sanitizeFilenameComponent(
        _ raw: String,
        fallback: String = "download",
        maxUTF8Bytes: Int = 120
    ) -> String {
        let disallowed = CharacterSet(charactersIn: "/\\:%\0")
        var cleanedScalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if isUnsafeFilenameScalar(scalar, disallowed: disallowed) {
                cleanedScalars.append("_")
            } else {
                cleanedScalars.append(scalar)
            }
        }
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "._-"))
        var result = String(cleanedScalars)
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: trimSet)

        result = truncateUTF8Bytes(result, maxBytes: max(1, maxUTF8Bytes))
            .trimmingCharacters(in: trimSet)
        return result.isEmpty ? fallback : result
    }

    private static func isUnsafeFilenameScalar(_ scalar: UnicodeScalar, disallowed: CharacterSet) -> Bool {
        let v = scalar.value
        if disallowed.contains(scalar) { return true }
        if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) { return true }
        switch scalar.properties.generalCategory {
        case .format, .lineSeparator, .paragraphSeparator, .control:
            return true
        default:
            break
        }
        return false
    }

    private static func truncateUTF8Bytes(_ string: String, maxBytes: Int) -> String {
        guard string.utf8.count > maxBytes else { return string }
        var out = ""
        var usedBytes = 0
        for ch in string {
            let chBytes = ch.utf8.count
            if usedBytes + chBytes > maxBytes {
                break
            }
            out.append(ch)
            usedBytes += chBytes
        }
        return out
    }

    private func ensureDirectoryExists(_ folder: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                throw ConversionError.fileWriteFailed(folder, reason: "Destination path is not a directory.")
            }
        } else {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw ConversionError.fileWriteFailed(folder, reason: error.localizedDescription)
            }
        }
    }

    private func writeData(_ data: Data, to destinationURL: URL) throws {
        do {
            try data.write(to: destinationURL, options: .atomic)
        } catch {
            throw ConversionError.fileWriteFailed(destinationURL, reason: error.localizedDescription)
        }
    }

    public static func generateQRCodePNGData(for string: String, outputSize: Int = 512) throws -> Data {
        let messageData = Data(string.utf8)
        guard !messageData.isEmpty else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Cannot generate QR code for empty input.")
        }
        guard messageData.count <= maxQRCodeInputBytes else {
            throw ConversionError.encodingFailed(
                .qrCode,
                reason: "URL is too long for a QR code (\(messageData.count) bytes; max \(maxQRCodeInputBytes) bytes)."
            )
        }

        let clampedSize = min(max(outputSize, 64), 4096)

        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            throw ConversionError.encodingFailed(.qrCode, reason: "CIQRCodeGenerator is unavailable.")
        }
        filter.setValue(messageData, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")

        guard let ciImage = filter.outputImage else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Failed to generate QR code image.")
        }

        let extent = ciImage.extent.integral
        guard extent.width > 0, extent.height > 0 else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Generated QR code has empty extent.")
        }

        let quietModules: CGFloat = 4
        let totalModules = max(extent.width, extent.height) + quietModules * 2
        let scale = max(1, floor(CGFloat(clampedSize) / totalModules))
        let pixelWidth = Int(totalModules * scale)
        let pixelHeight = pixelWidth

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cgContext = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Failed to allocate graphics context for QR code.")
        }

        cgContext.interpolationQuality = .none
        cgContext.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cgContext.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        let ciContext = CIContext()
        guard let qrCGImage = ciContext.createCGImage(ciImage, from: extent) else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Failed to render QR code bitmap.")
        }

        let drawRect = CGRect(
            x: quietModules * scale,
            y: quietModules * scale,
            width: extent.width * scale,
            height: extent.height * scale
        )
        cgContext.draw(qrCGImage, in: drawRect)

        guard let finalCGImage = cgContext.makeImage() else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Failed to finalize QR code image.")
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Failed to create PNG image destination.")
        }
        CGImageDestinationAddImage(destination, finalCGImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.encodingFailed(.qrCode, reason: "Failed to encode QR code PNG.")
        }

        return mutableData as Data
    }
}
