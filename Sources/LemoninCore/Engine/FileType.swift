import Foundation
import UniformTypeIdentifiers

/// Represents supported target formats for conversion.
public enum TargetFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case pdf = "pdf"
    case webp = "webp"
    case jpeg = "jpg"
    case png = "png"
    case heic = "heic"
    case tiff = "tiff"
    case m4a = "m4a"
    case mp4 = "mp4"
    case gif = "gif"
    case txt = "txt"
    case md = "md"
    
    public var id: String { rawValue }
    
    public var fileExtension: String {
        rawValue
    }
    
    /// Checks whether this target format matches the given file extension, handling common aliases (e.g. jpg/jpeg, tif/tiff, md/markdown).
    public func matches(fileExtension ext: String) -> Bool {
        let lower = ext.lowercased()
        switch self {
        case .jpeg:
            return lower == "jpg" || lower == "jpeg"
        case .tiff:
            return lower == "tiff" || lower == "tif"
        case .md:
            return lower == "md" || lower == "markdown"
        default:
            return lower == rawValue
        }
    }
    
    public var displayName: String {
        switch self {
        case .pdf: return "PDF"
        case .webp: return "WebP"
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .m4a: return "M4A"
        case .mp4: return "MP4"
        case .gif: return "GIF"
        case .txt: return "TXT"
        case .md: return "Markdown"
        }
    }
    
    public var systemImageName: String {
        switch self {
        case .pdf: return "doc.richtext"
        case .webp, .jpeg, .png, .heic, .tiff: return "photo"
        case .m4a: return "waveform"
        case .mp4, .gif: return "video"
        case .txt: return "doc.plaintext"
        case .md: return "doc.text"
        }
    }
    
    public var utType: UTType {
        switch self {
        case .pdf: return .pdf
        case .webp: return UTType("org.webmproject.webp") ?? .image
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        case .m4a: return .mpeg4Audio
        case .mp4: return .mpeg4Movie
        case .gif: return .gif
        case .txt: return .plainText
        case .md: return UTType(filenameExtension: "md") ?? .plainText
        }
    }
}

/// Categorizes the incoming source file to determine contextual lemon slices.
public enum SourceCategory: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case image = "image"
    case pdf = "pdf"
    case video = "video"
    case text = "text"
    case unknown = "unknown"
    
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .image: return "Image"
        case .pdf: return "PDF"
        case .video: return "Video"
        case .text: return "Text"
        case .unknown: return "Unknown"
        }
    }
    
    /// Detects category from URL extension.
    public static func from(url: URL) -> SourceCategory {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "bmp", "gif", "svg":
            return .image
        case "pdf":
            return .pdf
        case "mp4", "mov", "m4v", "mkv", "avi":
            return .video
        case "txt", "md", "markdown":
            return .text
        default:
            return .unknown
        }
    }
    
    /// Dynamic slices recommended for this file category.
    public var defaultTargetFormats: [TargetFormat] {
        switch self {
        case .image:
            return [.pdf, .webp, .jpeg, .png, .tiff, .mp4]
        case .pdf:
            return [.png, .jpeg]
        case .video:
            return [.m4a, .gif, .mp4]
        case .text:
            return [.txt, .md, .pdf]
        case .unknown:
            return [.pdf, .png, .jpeg]
        }
    }

    /// All potential target formats applicable to this category.
    public var allPossibleTargetFormats: [TargetFormat] {
        switch self {
        case .image:
            return [.pdf, .webp, .jpeg, .png, .heic, .tiff, .mp4]
        case .pdf:
            return [.png, .jpeg, .tiff, .webp, .heic]
        case .video:
            return [.m4a, .gif, .mp4]
        case .text:
            return [.txt, .md, .pdf]
        case .unknown:
            return [.pdf, .png, .jpeg]
        }
    }
}
