import Foundation
import UniformTypeIdentifiers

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
    case webloc = "webloc"
    case qrCode = "qr"
    case cleanURL = "cleanurl"
    case download = "download"
    
    public var id: String { rawValue }
    
    public var fileExtension: String {
        switch self {
        case .qrCode: return "png"
        case .cleanURL: return "txt"
        case .download: return ""
        default: return rawValue
        }
    }
    
    public func matches(fileExtension ext: String) -> Bool {
        let lower = ext.lowercased()
        switch self {
        case .jpeg:
            return lower == "jpg" || lower == "jpeg"
        case .tiff:
            return lower == "tiff" || lower == "tif"
        case .md:
            return lower == "md" || lower == "markdown"
        case .qrCode, .cleanURL, .download:
            return false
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
        case .webloc: return "Webloc"
        case .qrCode: return "QR Code"
        case .cleanURL: return "Clean URL"
        case .download: return "Download"
        }
    }
    
    public var sliceBadgeLabel: String? {
        switch self {
        case .download: return nil
        case .cleanURL: return "clipboard"
        default: return fileExtension.isEmpty ? nil : fileExtension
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
        case .webloc: return "link"
        case .qrCode: return "qrcode"
        case .cleanURL: return "sparkles"
        case .download: return "arrow.down.circle"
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
        case .webloc: return UTType(filenameExtension: "webloc") ?? .url
        case .qrCode: return .png
        case .cleanURL: return .plainText
        case .download: return .data
        }
    }
}

public enum SourceCategory: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case image = "image"
    case pdf = "pdf"
    case video = "video"
    case text = "text"
    case url = "url"
    case unknown = "unknown"
    
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .image: return "Image"
        case .pdf: return "PDF"
        case .video: return "Video"
        case .text: return "Text"
        case .url: return "URL"
        case .unknown: return "Unknown"
        }
    }
    
    public static func from(url: URL) -> SourceCategory {
        if WebURLClassifier.isValidWebURL(url) {
            return .url
        }
        guard url.isFileURL else {
            return .unknown
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "bmp", "svg":
            return .image
        case "pdf":
            return .pdf
        case "mp4", "mov", "m4v", "mkv", "avi", "gif":
            return .video
        case "txt", "md", "markdown":
            return .text
        default:
            return .unknown
        }
    }
    
    public var defaultTargetFormats: [TargetFormat] {
        switch self {
        case .image:
            return [.pdf, .webp, .jpeg, .png, .heic, .tiff, .gif]
        case .pdf:
            return [.png, .jpeg]
        case .video:
            return [.m4a, .gif, .mp4]
        case .text:
            return [.txt, .md, .pdf]
        case .url:
            return [.webloc, .md, .txt, .qrCode, .cleanURL]
        case .unknown:
            return [.pdf, .png, .jpeg]
        }
    }

    public var allPossibleTargetFormats: [TargetFormat] {
        switch self {
        case .image:
            return [.pdf, .webp, .jpeg, .png, .heic, .tiff, .gif]
        case .pdf:
            return [.png, .jpeg, .tiff, .webp, .heic]
        case .video:
            return [.m4a, .gif, .mp4]
        case .text:
            return [.txt, .md, .pdf]
        case .url:
            return [.webloc, .md, .txt, .qrCode, .cleanURL, .download]
        case .unknown:
            return [.pdf, .png, .jpeg]
        }
    }
}
