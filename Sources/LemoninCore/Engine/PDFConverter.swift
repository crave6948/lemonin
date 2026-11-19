import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import AppKit
import UniformTypeIdentifiers

/// Converts between Image and PDF formats using PDFKit, CoreGraphics, and AppKit.
public struct PDFConverter: FormatConverter {
    public let renderDPI: Double
    public let compressionQuality: Double
    
    private let supportedImageOutputs: Set<TargetFormat> = [
        .png, .jpeg, .tiff, .webp, .heic
    ]
    
    public init(renderDPI: Double = 144.0, compressionQuality: Double = 0.85) {
        self.renderDPI = renderDPI
        self.compressionQuality = compressionQuality
    }
    
    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        let category = SourceCategory.from(url: sourceURL)
        if category == .image && target == .pdf {
            return true
        }
        if category == .pdf && supportedImageOutputs.contains(target) {
            return true
        }
        return false
    }
    
    public func convert(from sourceURL: URL, to target: TargetFormat, destinationFolder: URL? = nil) async throws -> URL {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceFileNotFound(sourceURL)
        }
        
        let category = SourceCategory.from(url: sourceURL)
        guard canConvert(from: sourceURL, to: target) else {
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
        
        if category == .image && target == .pdf {
            return try await convertImageToPDF(sourceURL: sourceURL, destinationFolder: destinationFolder)
        } else if category == .pdf && supportedImageOutputs.contains(target) {
            let urls = try await convertPDFToImages(sourceURL: sourceURL, target: target, destinationFolder: destinationFolder)
            return urls.first!
        } else {
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
    }
    
    // MARK: - Multi-File Merge to PDF

    /// Merges multiple images or existing PDF documents into a single master PDF document.
    public func mergeToPDF(sourceURLs: [URL], destinationFolder: URL? = nil) async throws -> URL {
        guard !sourceURLs.isEmpty else {
            throw ConversionError.unsupportedConversion(from: .unknown, to: .pdf)
        }

        // Verify all source files exist
        for url in sourceURLs {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw ConversionError.sourceFileNotFound(url)
            }
        }

        let masterDocument = PDFDocument()

        for url in sourceURLs {
            // Cooperative cancellation check
            try Task.checkCancellation()

            let category = SourceCategory.from(url: url)

            try autoreleasepool {
                switch category {
                case .image:
                    let nsImage: NSImage
                    if url.pathExtension.lowercased() == "svg" {
                        guard let cgImage = SVGRasterizer.rasterize(from: url, targetDPI: renderDPI) else {
                            throw ConversionError.corruptedInputFile(url)
                        }
                        let imageSize = NSSize(width: cgImage.width, height: cgImage.height)
                        nsImage = NSImage(cgImage: cgImage, size: imageSize)
                    } else {
                        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                              CGImageSourceGetCount(source) > 0,
                              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                            throw ConversionError.corruptedInputFile(url)
                        }
                        let imageSize = NSSize(width: cgImage.width, height: cgImage.height)
                        nsImage = NSImage(cgImage: cgImage, size: imageSize)
                    }
                    guard let page = PDFPage(image: nsImage) else {
                        throw ConversionError.encodingFailed(.pdf, reason: "Failed to generate PDF page from \(url.lastPathComponent)")
                    }
                    masterDocument.insert(page, at: masterDocument.pageCount)

                case .pdf:
                    guard let subDoc = PDFDocument(url: url), subDoc.pageCount > 0 else {
                        throw ConversionError.corruptedInputFile(url)
                    }
                    for pageIndex in 0..<subDoc.pageCount {
                        if let page = subDoc.page(at: pageIndex) {
                            masterDocument.insert(page, at: masterDocument.pageCount)
                        }
                    }

                default:
                    throw ConversionError.unsupportedConversion(from: category, to: .pdf)
                }
            }
        }

        guard masterDocument.pageCount > 0 else {
            throw ConversionError.corruptedInputFile(sourceURLs.first!)
        }

        // Destination naming: {FirstFile}_combined.pdf
        let firstURL = sourceURLs.first!
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: firstURL,
            targetExtension: TargetFormat.pdf.fileExtension,
            in: destinationFolder,
            suffix: "_combined"
        )

        // Security & Write Permission Check
        let parentFolder = destinationURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentFolder.path) else {
            throw ConversionError.destinationNotWritable(parentFolder)
        }

        guard masterDocument.write(to: destinationURL) else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "PDF document write failed")
        }

        return destinationURL
    }
    
    // MARK: - Image to PDF
    
    private func convertImageToPDF(sourceURL: URL, destinationFolder: URL?) async throws -> URL {
        let nsImage: NSImage
        if sourceURL.pathExtension.lowercased() == "svg" {
            guard let cgImage = SVGRasterizer.rasterize(from: sourceURL, targetDPI: renderDPI) else {
                throw ConversionError.corruptedInputFile(sourceURL)
            }
            let imageSize = NSSize(width: cgImage.width, height: cgImage.height)
            nsImage = NSImage(cgImage: cgImage, size: imageSize)
        } else {
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
                  CGImageSourceGetCount(source) > 0,
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ConversionError.corruptedInputFile(sourceURL)
            }
            let imageSize = NSSize(width: cgImage.width, height: cgImage.height)
            nsImage = NSImage(cgImage: cgImage, size: imageSize)
        }
        
        guard let page = PDFPage(image: nsImage) else {
            throw ConversionError.encodingFailed(.pdf, reason: "Could not create PDF page from image")
        }
        
        let pdfDocument = PDFDocument()
        pdfDocument.insert(page, at: 0)
        
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: TargetFormat.pdf.fileExtension,
            in: destinationFolder
        )
        
        guard pdfDocument.write(to: destinationURL) else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "PDF document write failed")
        }
        
        return destinationURL
    }
    
    // MARK: - PDF to Image (All Pages Extraction)

    /// Converts all pages of a PDF document into individual image files.
    /// Returns an array of URLs for all generated image pages.
    public func convertPDFToImages(
        sourceURL: URL,
        target: TargetFormat,
        destinationFolder: URL? = nil
    ) async throws -> [URL] {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceFileNotFound(sourceURL)
        }

        guard let pdfDocument = PDFDocument(url: sourceURL), pdfDocument.pageCount > 0 else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }

        let pageCount = pdfDocument.pageCount
        var generatedURLs: [URL] = []
        generatedURLs.reserveCapacity(pageCount)

        for pageIndex in 0..<pageCount {
            try Task.checkCancellation()

            guard let page = pdfDocument.page(at: pageIndex) else {
                continue
            }

            // Determine destination file URL
            // If single page: {filename}.ext
            // If multi-page: {filename}_1.ext, {filename}_2.ext, ...
            let pageSuffix = (pageCount > 1) ? "_\(pageIndex + 1)" : nil
            let destinationURL = FileNaming.makeUniqueDestinationURL(
                from: sourceURL,
                targetExtension: target.fileExtension,
                in: destinationFolder,
                suffix: pageSuffix
            )

            var renderedImage: CGImage?

            // Memory-safe page rendering in autoreleasepool
            try autoreleasepool {
                let mediaBox = page.bounds(for: .mediaBox)
                let scale = max(1.0, renderDPI / 72.0)
                let width = max(1, Int(mediaBox.width * scale))
                let height = max(1, Int(mediaBox.height * scale))

                let colorSpace = CGColorSpaceCreateDeviceRGB()
                let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

                guard let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo.rawValue
                ) else {
                    throw ConversionError.encodingFailed(target, reason: "Failed to allocate CGContext for PDF page \(pageIndex + 1)")
                }

                // Fill white background for cleaner image output
                context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))

                // Render PDF page scaled onto context
                context.saveGState()
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context)
                context.restoreGState()

                guard let img = context.makeImage() else {
                    throw ConversionError.encodingFailed(target, reason: "Failed to render PDF page \(pageIndex + 1) into CGImage")
                }

                renderedImage = img

                if target != .webp {
                    guard let destination = CGImageDestinationCreateWithURL(
                        destinationURL as CFURL,
                        target.utType.identifier as CFString,
                        1,
                        nil
                    ) else {
                        throw ConversionError.encodingFailed(target, reason: "Failed to create CGImageDestination for page \(pageIndex + 1)")
                    }

                    var properties: [CFString: Any] = [:]
                    if target == .jpeg || target == .heic {
                        properties[kCGImageDestinationLossyCompressionQuality] = compressionQuality
                    }

                    CGImageDestinationAddImage(destination, img, properties as CFDictionary)
                    guard CGImageDestinationFinalize(destination) else {
                        throw ConversionError.fileWriteFailed(destinationURL, reason: "Image destination finalization failed for page \(pageIndex + 1)")
                    }
                }
            }

            // WebP encoding called asynchronously outside autoreleasepool
            if target == .webp, let img = renderedImage {
                _ = try await WebPEncoder.encode(cgImage: img, to: destinationURL, quality: compressionQuality)
            }

            generatedURLs.append(destinationURL)
        }

        guard !generatedURLs.isEmpty else {
            throw ConversionError.encodingFailed(target, reason: "No pages could be extracted from PDF")
        }

        return generatedURLs
    }
}
