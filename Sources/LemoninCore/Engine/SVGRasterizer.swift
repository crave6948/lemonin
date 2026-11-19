import Foundation
import AppKit
import CoreGraphics

/// Rasterizes scalable vector graphics (SVG) into CoreGraphics bitmap images using native AppKit rendering.
public enum SVGRasterizer: Sendable {
    /// Rasterizes an SVG file from the given URL to a CGImage at the specified DPI (default 144.0 DPI / 2x Retina scale).
    /// Returns `nil` if the file cannot be opened, has non-positive dimensions, or rendering fails.
    public static func rasterize(from url: URL, targetDPI: CGFloat = 144.0) -> CGImage? {
        guard let image = NSImage(contentsOf: url),
              image.isValid,
              image.size.width > 0,
              image.size.height > 0 else {
            return nil
        }
        
        let scale = max(1.0, targetDPI / 72.0)
        let width = max(1, Int(ceil(image.size.width * scale)))
        let height = max(1, Int(ceil(image.size.height * scale)))
        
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
            return nil
        }
        
        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        
        image.draw(
            in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        
        NSGraphicsContext.restoreGraphicsState()
        
        return context.makeImage()
    }
}
