import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Converts image files across various standard image formats using ImageIO and CoreGraphics.
public struct ImageConverter: FormatConverter {
    public let compressionQuality: Double
    
    private let supportedTargets: Set<TargetFormat> = [
        .png, .jpeg, .webp, .tiff, .heic
    ]
    
    public init(compressionQuality: Double = 0.85) {
        self.compressionQuality = compressionQuality
    }
    
    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        let category = SourceCategory.from(url: sourceURL)
        return category == .image && supportedTargets.contains(target)
    }
    
    public func convert(from sourceURL: URL, to target: TargetFormat, destinationFolder: URL? = nil) async throws -> URL {
        // 1. Verify existence of source file
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceFileNotFound(sourceURL)
        }
        
        let category = SourceCategory.from(url: sourceURL)
        guard canConvert(from: sourceURL, to: target) else {
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
        
        let cgImage: CGImage
        var orientation: Any? = nil
        let isSVG = sourceURL.pathExtension.lowercased() == "svg"
        
        if isSVG {
            guard let rasterized = SVGRasterizer.rasterize(from: sourceURL) else {
                throw ConversionError.corruptedInputFile(sourceURL)
            }
            if target == .jpeg {
                guard let flattened = flattenOverWhiteBackground(image: rasterized) else {
                    throw ConversionError.encodingFailed(target, reason: "Failed to flatten SVG onto white background")
                }
                cgImage = flattened
            } else {
                cgImage = rasterized
            }
        } else {
            // 2. Load Image Source
            guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
                  CGImageSourceGetCount(imageSource) > 0 else {
                throw ConversionError.corruptedInputFile(sourceURL)
            }
            
            // 3. Extract CGImage and metadata
            if target == .webp {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                guard let extracted = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
                        ?? CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
                    throw ConversionError.corruptedInputFile(sourceURL)
                }
                cgImage = extracted
            } else {
                guard var extracted = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
                    throw ConversionError.corruptedInputFile(sourceURL)
                }
                
                // If target is JPEG and source may contain alpha or transparency, flatten over white background
                if target == .jpeg {
                    if let flattened = flattenOverWhiteBackground(image: extracted) {
                        extracted = flattened
                    }
                }
                cgImage = extracted
            }
            
            if let sourceProperties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
               let srcOrientation = sourceProperties[kCGImagePropertyOrientation] {
                orientation = srcOrientation
            }
        }
        
        // 4. Generate collision-free destination URL
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: target.fileExtension,
            in: destinationFolder
        )
        
        // 5. If target is WebP, encode via WebPEncoder subprocess
        if target == .webp {
            return try await WebPEncoder.encode(cgImage: cgImage, to: destinationURL, quality: compressionQuality)
        }
        
        // 6. Create CGImageDestination
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            target.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw ConversionError.encodingFailed(target, reason: "Failed to initialize image destination for \(target.displayName)")
        }
        
        // 7. Configure image destination properties
        var properties: [CFString: Any] = [:]
        if target == .jpeg || target == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = compressionQuality
        }
        
        // Preserve orientation if present in source metadata
        if let orientation = orientation {
            properties[kCGImagePropertyOrientation] = orientation
        }
        
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        
        // 8. Finalize destination write
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "Image destination finalization failed")
        }
        
        return destinationURL
    }
    
    // MARK: - Helper Methods
    
    /// Flattens an image with alpha onto a solid white background (required for JPEG output).
    private func flattenOverWhiteBackground(image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        context.fill(rect)
        context.draw(image, in: rect)
        
        return context.makeImage()
    }
}
