import Foundation
import AVFoundation
import CoreGraphics
import CoreVideo
import ImageIO
import UniformTypeIdentifiers

/// Converts video media into audio (M4A), MP4, or animated GIF using AVFoundation and ImageIO.
public struct MediaConverter: FormatConverter {
    public let maxGIFFrames: Int
    public let targetGIFWidth: CGFloat
    
    private let supportedTargets: Set<TargetFormat> = [
        .m4a, .mp4, .gif
    ]
    
    public init(maxGIFFrames: Int = 50, targetGIFWidth: CGFloat = 640.0) {
        self.maxGIFFrames = maxGIFFrames
        self.targetGIFWidth = targetGIFWidth
    }
    
    public func canConvert(from sourceURL: URL, to target: TargetFormat) -> Bool {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "gif" && target == .mp4 {
            return true
        }
        let category = SourceCategory.from(url: sourceURL)
        return category == .video && supportedTargets.contains(target)
    }
    
    public func convert(from sourceURL: URL, to target: TargetFormat, destinationFolder: URL? = nil) async throws -> URL {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceFileNotFound(sourceURL)
        }
        
        let category = SourceCategory.from(url: sourceURL)
        guard canConvert(from: sourceURL, to: target) else {
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
        
        switch target {
        case .m4a:
            return try await convertVideoToM4A(sourceURL: sourceURL, destinationFolder: destinationFolder)
        case .mp4:
            if sourceURL.pathExtension.lowercased() == "gif" {
                return try await convertGIFToMP4(sourceURL: sourceURL, destinationFolder: destinationFolder)
            }
            return try await convertVideoToMP4(sourceURL: sourceURL, destinationFolder: destinationFolder)
        case .gif:
            return try await convertVideoToGIF(sourceURL: sourceURL, destinationFolder: destinationFolder)
        default:
            throw ConversionError.unsupportedConversion(from: category, to: target)
        }
    }
    
    // MARK: - Video to Audio (M4A)
    
    private func convertVideoToM4A(sourceURL: URL, destinationFolder: URL?) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw ConversionError.encodingFailed(.m4a, reason: "No audio track found in the source video")
        }
        
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: TargetFormat.m4a.fileExtension,
            in: destinationFolder
        )
        
        guard let exportSession = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw ConversionError.encodingFailed(.m4a, reason: "Failed to initialize AVAssetExportSession for M4A")
        }
        
        exportSession.outputURL = destinationURL
        exportSession.outputFileType = .m4a
        
        await exportSession.export()
        
        switch exportSession.status {
        case .completed:
            return destinationURL
        case .failed, .cancelled:
            let errorMsg = exportSession.error?.localizedDescription ?? "Export failed"
            throw ConversionError.encodingFailed(.m4a, reason: errorMsg)
        default:
            throw ConversionError.encodingFailed(.m4a, reason: "Export concluded with status: \(exportSession.status.rawValue)")
        }
    }
    
    // MARK: - Video to MP4
    
    private func convertVideoToMP4(sourceURL: URL, destinationFolder: URL?) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: TargetFormat.mp4.fileExtension,
            in: destinationFolder
        )
        
        guard let exportSession = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw ConversionError.encodingFailed(.mp4, reason: "Failed to initialize AVAssetExportSession for MP4")
        }
        
        exportSession.outputURL = destinationURL
        exportSession.outputFileType = .mp4
        
        await exportSession.export()
        
        switch exportSession.status {
        case .completed:
            return destinationURL
        case .failed, .cancelled:
            let errorMsg = exportSession.error?.localizedDescription ?? "Export failed"
            throw ConversionError.encodingFailed(.mp4, reason: errorMsg)
        default:
            throw ConversionError.encodingFailed(.mp4, reason: "Export concluded with status: \(exportSession.status.rawValue)")
        }
    }
    
    // MARK: - Video to Animated GIF
    
    private func convertVideoToGIF(sourceURL: URL, destinationFolder: URL?) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
        } catch {
            throw ConversionError.corruptedInputFile(sourceURL)
        }
        
        let durationSeconds = CMTimeGetSeconds(duration)
        guard durationSeconds > 0, !durationSeconds.isNaN else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }
        
        let targetFPS: Double = 10.0
        let calculatedFrames = Int(durationSeconds * targetFPS)
        let frameCount = max(1, min(maxGIFFrames, calculatedFrames))
        let frameInterval = durationSeconds / Double(frameCount)
        
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: targetGIFWidth, height: targetGIFWidth)
        
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: TargetFormat.gif.fileExtension,
            in: destinationFolder
        )
        
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw ConversionError.encodingFailed(.gif, reason: "Failed to initialize GIF image destination")
        }
        
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0 // Infinite loop
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameInterval
            ]
        ]
        
        var addedFrames = 0
        for i in 0..<frameCount {
            let time = CMTime(seconds: Double(i) * frameInterval, preferredTimescale: 600)
            if let (cgImage, _) = try? await generator.image(at: time) {
                CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
                addedFrames += 1
            }
        }
        
        guard addedFrames > 0 else {
            throw ConversionError.encodingFailed(.gif, reason: "Could not extract any frames from video")
        }
        
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.fileWriteFailed(destinationURL, reason: "GIF destination finalization failed")
        }
        
        return destinationURL
    }
    
    // MARK: - Animated GIF to MP4
    
    private func convertGIFToMP4(sourceURL: URL, destinationFolder: URL?) async throws -> URL {
        // 1. Load Image Source
        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }
        let frameCount = CGImageSourceGetCount(imageSource)
        guard frameCount > 0 else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }
        
        // 2. Extract frames, delays, and dimensions
        var frames: [(image: CGImage, delay: Double)] = []
        frames.reserveCapacity(frameCount)
        
        for i in 0..<frameCount {
            guard let cgImage = CGImageSourceCreateImageAtIndex(imageSource, i, nil) else {
                continue
            }
            var frameDelay: Double = 0.1
            if let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, i, nil) as? [CFString: Any],
               let gifProps = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                if let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0 {
                    frameDelay = unclamped
                } else if let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0 {
                    frameDelay = clamped
                }
            }
            // Clamping < 0.02s to 0.1s
            if frameDelay < 0.02 {
                frameDelay = 0.1
            }
            frames.append((image: cgImage, delay: frameDelay))
        }
        
        guard !frames.isEmpty, let firstFrame = frames.first else {
            throw ConversionError.corruptedInputFile(sourceURL)
        }
        
        // 3. Enforce even dimensions for H.264
        let rawWidth = firstFrame.image.width
        let rawHeight = firstFrame.image.height
        let videoWidth = max(2, (rawWidth / 2) * 2)
        let videoHeight = max(2, (rawHeight / 2) * 2)
        
        // 4. Collision-free destination URL
        let destinationURL = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: TargetFormat.mp4.fileExtension,
            in: destinationFolder
        )
        
        // If file exists at destinationURL, remove it
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try? FileManager.default.removeItem(at: destinationURL)
        }
        
        do {
            let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: videoWidth,
                AVVideoHeightKey: videoHeight
            ]
            let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            writerInput.expectsMediaDataInRealTime = false
            
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: writerInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
                    kCVPixelBufferWidthKey as String: videoWidth,
                    kCVPixelBufferHeightKey as String: videoHeight
                ]
            )
            
            guard writer.canAdd(writerInput) else {
                throw ConversionError.encodingFailed(.mp4, reason: "Cannot add video input to asset writer")
            }
            writer.add(writerInput)
            
            guard writer.startWriting() else {
                let reason = writer.error?.localizedDescription ?? "Failed to start writing MP4"
                throw ConversionError.encodingFailed(.mp4, reason: reason)
            }
            writer.startSession(atSourceTime: .zero)
            
            var currentTime = CMTime.zero
            for (index, frame) in frames.enumerated() {
                try Task.checkCancellation()
                
                var retryCount = 0
                while !writerInput.isReadyForMoreMediaData && retryCount < 100 {
                    try await Task.sleep(nanoseconds: 10_000_000)
                    retryCount += 1
                }
                
                guard writerInput.isReadyForMoreMediaData else {
                    throw ConversionError.encodingFailed(.mp4, reason: "Asset writer input not ready for frame \(index)")
                }
                
                guard let pixelBuffer = makePixelBuffer(from: frame.image, width: videoWidth, height: videoHeight, pool: adaptor.pixelBufferPool) else {
                    throw ConversionError.encodingFailed(.mp4, reason: "Failed to create pixel buffer for frame \(index)")
                }
                
                guard adaptor.append(pixelBuffer, withPresentationTime: currentTime) else {
                    let reason = writer.error?.localizedDescription ?? "Failed to append frame \(index) to MP4"
                    throw ConversionError.encodingFailed(.mp4, reason: reason)
                }
                
                let durationTime = CMTime(seconds: frame.delay, preferredTimescale: 600)
                currentTime = CMTimeAdd(currentTime, durationTime)
            }
            
            writer.endSession(atSourceTime: currentTime)
            writerInput.markAsFinished()
            
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                writer.finishWriting {
                    continuation.resume()
                }
            }
            
            guard writer.status == .completed else {
                let reason = writer.error?.localizedDescription ?? "Asset writer failed with status: \(writer.status.rawValue)"
                throw ConversionError.encodingFailed(.mp4, reason: reason)
            }
            
            return destinationURL
        } catch {
            // Clean up partial file on failure
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        }
    }
    
    private func makePixelBuffer(
        from cgImage: CGImage,
        width: Int,
        height: Int,
        pool: CVPixelBufferPool?
    ) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        
        if let pool = pool {
            let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            if poolStatus == kCVReturnSuccess && pixelBuffer != nil {
                // Succeeded from pool
            } else {
                pixelBuffer = nil
            }
        }
        
        if pixelBuffer == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ]
            let createStatus = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32ARGB,
                attributes as CFDictionary,
                &pixelBuffer
            )
            guard createStatus == kCVReturnSuccess else { return nil }
        }
        
        guard let buffer = pixelBuffer else { return nil }
        
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        
        guard let pxdata = CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        
        guard let context = CGContext(
            data: pxdata,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else {
            return nil
        }
        
        // Fill white background for transparent frames, then draw scaled image
        context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        
        return buffer
    }
}
