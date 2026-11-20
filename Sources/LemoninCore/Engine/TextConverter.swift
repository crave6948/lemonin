import Foundation
import CoreGraphics
import CoreText

/// Converts plain text and Markdown files into `.txt`, `.md`, or paginated `.pdf` documents.
public struct TextConverter: FormatConverter {
    public let fontSize: CGFloat
    public let lineSpacing: CGFloat
    public let margin: CGFloat
    public let pageSize: CGSize

    private let supportedTargets: Set<TargetFormat> = [.txt, .md, .pdf]

    public init(
        fontSize: CGFloat = 12.0,
        lineSpacing: CGFloat = 4.0,
        margin: CGFloat = 54.0,
        pageSize: CGSize = CGSize(width: 612.0, height: 792.0)
    ) {
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.margin = margin
        self.pageSize = pageSize
    }

    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        let category = SourceCategory.from(url: sourceURL)
        return category == .text && supportedTargets.contains(target)
    }

    /// Decodes strict UTF-8 or BOM-detected UTF-16 text, rejecting 0-byte, binary NUL, or invalid encodings.
    public static func decodeStrictText(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }

        // Check UTF-16 BE BOM (FE FF) or UTF-16 LE BOM (FF FE)
        if data.starts(with: [0xFE, 0xFF]) {
            let payload = Data(data.dropFirst(2))
            guard !payload.isEmpty, payload.count % 2 == 0,
                  let decoded = String(data: payload, encoding: .utf16BigEndian),
                  !decoded.isEmpty,
                  !decoded.contains("\u{0}") else {
                return nil
            }
            return decoded
        }

        if data.starts(with: [0xFF, 0xFE]) {
            let payload = Data(data.dropFirst(2))
            guard !payload.isEmpty, payload.count % 2 == 0,
                  let decoded = String(data: payload, encoding: .utf16LittleEndian),
                  !decoded.isEmpty,
                  !decoded.contains("\u{0}") else {
                return nil
            }
            return decoded
        }

        // Reject binary data containing NUL bytes
        guard !data.contains(0x00) else { return nil }

        // Strip optional UTF-8 BOM (EF BB BF)
        let utf8Data: Data
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            utf8Data = Data(data.dropFirst(3))
        } else {
            utf8Data = Data(data)
        }

        guard !utf8Data.isEmpty,
              let decoded = String(data: utf8Data, encoding: .utf8),
              !decoded.isEmpty else {
            return nil
        }
        return decoded
    }

    public func convert(from sourceURL: URL, to target: TargetFormat, destinationFolder: URL? = nil) async throws -> URL {
        var isSourceDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isSourceDir) else {
            throw ConversionError.sourceFileNotFound(sourceURL)
        }
        guard !isSourceDir.boolValue else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }

        let category = SourceCategory.from(url: sourceURL)
        guard canConvert(from: sourceURL, to: target) else {
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }

        let rawData: Data
        do {
            rawData = try Data(contentsOf: sourceURL)
        } catch {
            throw ConversionError.corruptedInputFile(sourceURL)
        }

        guard let text = Self.decodeStrictText(from: rawData) else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }

        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: target.fileExtension,
            in: destinationFolder
        )

        let parentFolder = destinationURL.deletingLastPathComponent()
        var isParentDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parentFolder.path, isDirectory: &isParentDir),
              isParentDir.boolValue,
              FileManager.default.isWritableFile(atPath: parentFolder.path) else {
            throw ConversionError.destinationNotWritable(parentFolder)
        }

        try Task.checkCancellation()

        switch target {
        case .txt, .md:
            do {
                try Data(text.utf8).write(to: destinationURL, options: .atomic)
                return destinationURL
            } catch {
                throw ConversionError.fileWriteFailed(destinationURL, reason: error.localizedDescription)
            }

        case .pdf:
            try renderPDF(text: text, to: destinationURL)
            return destinationURL

        default:
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
    }

    // MARK: - CoreText Multi-Page PDF Renderer

    private func renderPDF(text: String, to destinationURL: URL) throws {
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)

        let lineBreakMode = CTLineBreakMode.byWordWrapping
        let spacing = lineSpacing
        let paragraphStyle: CTParagraphStyle = withUnsafePointer(to: lineBreakMode) { lineBreakPtr in
            withUnsafePointer(to: spacing) { spacingPtr in
                let settings = [
                    CTParagraphStyleSetting(
                        spec: .lineBreakMode,
                        valueSize: MemoryLayout<CTLineBreakMode>.size,
                        value: lineBreakPtr
                    ),
                    CTParagraphStyleSetting(
                        spec: .lineSpacingAdjustment,
                        valueSize: MemoryLayout<CGFloat>.size,
                        value: spacingPtr
                    )
                ]
                return settings.withUnsafeBufferPointer { buffer in
                    CTParagraphStyleCreate(buffer.baseAddress!, buffer.count)
                }
            }
        }

        let textColor = CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTParagraphStyleAttributeName: paragraphStyle,
            kCTForegroundColorAttributeName: textColor
        ]

        guard let attrString = CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            attributes as CFDictionary
        ) else {
            throw ConversionError.encodingFailed(.pdf, reason: "Failed to build attributed string for PDF rendering.")
        }

        let framesetter = CTFramesetterCreateWithAttributedString(attrString)
        let totalLength = CFAttributedStringGetLength(attrString)
        guard totalLength > 0 else {
            throw ConversionError.encodingFailed(.pdf, reason: "Text content produced empty attributed string.")
        }

        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(url: destinationURL as CFURL),
              let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw ConversionError.encodingFailed(.pdf, reason: "Failed to initialize CoreGraphics PDF context.")
        }

        var isClosed = false
        let textRect = mediaBox.insetBy(dx: margin, dy: margin)
        guard textRect.width > 1 && textRect.height > 1 else {
            pdfContext.closePDF()
            try? FileManager.default.removeItem(at: destinationURL)
            throw ConversionError.encodingFailed(.pdf, reason: "Page margins exceed page dimensions.")
        }

        do {
            var currentOffset: CFIndex = 0
            while currentOffset < totalLength {
                try Task.checkCancellation()

                var visibleLength: CFIndex = 0
                autoreleasepool {
                    pdfContext.beginPDFPage(nil)
                    pdfContext.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                    pdfContext.fill(mediaBox)
                    pdfContext.textMatrix = .identity

                    let path = CGMutablePath()
                    path.addRect(textRect)

                    let frame = CTFramesetterCreateFrame(
                        framesetter,
                        CFRange(location: currentOffset, length: 0),
                        path,
                        nil
                    )
                    CTFrameDraw(frame, pdfContext)
                    pdfContext.endPDFPage()

                    let visibleRange = CTFrameGetVisibleStringRange(frame)
                    visibleLength = visibleRange.length
                }

                guard visibleLength > 0 else {
                    throw ConversionError.encodingFailed(.pdf, reason: "Page text area is too small to fit a single character.")
                }
                currentOffset += visibleLength
            }

            pdfContext.closePDF()
            isClosed = true
        } catch {
            if !isClosed {
                pdfContext.closePDF()
            }
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        }
    }
}
