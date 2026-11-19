import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import AVFoundation
import LemoninCore
import UniformTypeIdentifiers

struct ExpandFormatSupportTests {
    static func runAll() async throws {
        print("  Running ExpandFormatSupportTests (6 test cases)...")
        
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_expand_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        
        try await testHEICToJPEGAndPNG(tempDir: tempDir)
        print("    TC1: HEIC to JPEG and PNG passed.")
        
        try await testSVGToRasterFormats(tempDir: tempDir)
        print("    TC2: SVG to Raster Formats (PNG, JPEG, WebP, TIFF, HEIC) passed.")
        
        try await testSVGToPDFAndMerge(tempDir: tempDir)
        print("    TC3: SVG to PDF & Multi-File Merge passed.")
        
        try await testGIFToMP4(tempDir: tempDir)
        print("    TC4: GIF to MP4 Conversion & Routing passed.")
        
        try await testOddDimensionsGIFToMP4(tempDir: tempDir)
        print("    TC5: Odd Dimensions GIF to MP4 (101x75 -> 100x74) passed.")
        
        try await testCorruptedInputs(tempDir: tempDir)
        print("    TC6: Corrupted SVG & GIF Error Handling passed.")
        
        print("  ✔ ExpandFormatSupportTests passed (6/6 test cases).")
    }
    
    // MARK: - TC1: HEIC to JPEG and PNG
    static func testHEICToJPEGAndPNG(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let imageConverter = ImageConverter()
        
        // 1. Generate synthetic source PNG and convert to HEIC
        let sourcePNG = tempDir.appendingPathComponent("source_for_heic.png")
        try createSyntheticPNG(at: sourcePNG, width: 80, height: 80)
        
        let heicURL = try await imageConverter.convert(from: sourcePNG, to: .heic, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: heicURL.path), "HEIC file must exist")
        assert(heicURL.pathExtension.lowercased() == "heic", "Expected extension heic")
        assert(SourceCategory.from(url: heicURL) == .image, "HEIC must categorize as image")
        
        // 2. HEIC -> JPEG
        let jpegOutput = try await engine.convert(from: heicURL, to: .jpeg, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: jpegOutput.path), "JPEG output from HEIC must exist")
        assert(jpegOutput.pathExtension.lowercased() == "jpg", "Expected extension jpg")
        let jpegSize = (try? FileManager.default.attributesOfItem(atPath: jpegOutput.path)[.size] as? Int) ?? 0
        assert(jpegSize > 0, "JPEG output size must be > 0")
        
        guard let jpegSource = CGImageSourceCreateWithURL(jpegOutput as CFURL, nil),
              CGImageSourceGetCount(jpegSource) > 0,
              let _ = CGImageSourceCreateImageAtIndex(jpegSource, 0, nil) else {
            fatalError("Failed to decode JPEG generated from HEIC")
        }
        
        // 3. HEIC -> PNG
        let pngOutput = try await engine.convert(from: heicURL, to: .png, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: pngOutput.path), "PNG output from HEIC must exist")
        assert(pngOutput.pathExtension.lowercased() == "png", "Expected extension png")
        let pngSize = (try? FileManager.default.attributesOfItem(atPath: pngOutput.path)[.size] as? Int) ?? 0
        assert(pngSize > 0, "PNG output size must be > 0")
        
        guard let pngSource = CGImageSourceCreateWithURL(pngOutput as CFURL, nil),
              CGImageSourceGetCount(pngSource) > 0,
              let _ = CGImageSourceCreateImageAtIndex(pngSource, 0, nil) else {
            fatalError("Failed to decode PNG generated from HEIC")
        }
    }
    
    // MARK: - TC2: SVG to Raster Formats
    static func testSVGToRasterFormats(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let svgURL = tempDir.appendingPathComponent("sample_vector.svg")
        try createSyntheticSVG(at: svgURL, width: 120, height: 80)
        
        assert(SourceCategory.from(url: svgURL) == .image, "SVG must categorize as image")
        
        let available = engine.availableTargets(for: svgURL)
        assert(available.contains(.png), "Available targets for SVG must contain PNG")
        assert(available.contains(.jpeg), "Available targets for SVG must contain JPEG")
        assert(available.contains(.webp), "Available targets for SVG must contain WebP")
        assert(available.contains(.tiff), "Available targets for SVG must contain TIFF")
        assert(available.contains(.heic), "Available targets for SVG must contain HEIC")
        assert(available.contains(.pdf), "Available targets for SVG must contain PDF")
        assert(!available.contains(.mp4), "Static SVG must NOT offer MP4")
        
        // 1. SVG -> PNG
        let pngOutput = try await engine.convert(from: svgURL, to: .png, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: pngOutput.path))
        assert(pngOutput.pathExtension.lowercased() == "png")
        guard let pngSrc = CGImageSourceCreateWithURL(pngOutput as CFURL, nil),
              let _ = CGImageSourceCreateImageAtIndex(pngSrc, 0, nil) else {
            fatalError("Failed to decode PNG generated from SVG")
        }
        
        // 2. SVG -> JPEG
        let jpegOutput = try await engine.convert(from: svgURL, to: .jpeg, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: jpegOutput.path))
        assert(jpegOutput.pathExtension.lowercased() == "jpg")
        guard let jpgSrc = CGImageSourceCreateWithURL(jpegOutput as CFURL, nil),
              let _ = CGImageSourceCreateImageAtIndex(jpgSrc, 0, nil) else {
            fatalError("Failed to decode JPEG generated from SVG")
        }
        
        // 3. SVG -> WebP
        let webpOutput = try await engine.convert(from: svgURL, to: .webp, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: webpOutput.path))
        assert(webpOutput.pathExtension.lowercased() == "webp")
        let webpData = try Data(contentsOf: webpOutput)
        assert(webpData.count >= 12)
        assert(String(data: webpData[0..<4], encoding: .ascii) == "RIFF")
        assert(String(data: webpData[8..<12], encoding: .ascii) == "WEBP")
        
        // 4. SVG -> TIFF
        let tiffOutput = try await engine.convert(from: svgURL, to: .tiff, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: tiffOutput.path))
        assert(tiffOutput.pathExtension.lowercased() == "tiff")
        guard let tiffSrc = CGImageSourceCreateWithURL(tiffOutput as CFURL, nil),
              let _ = CGImageSourceCreateImageAtIndex(tiffSrc, 0, nil) else {
            fatalError("Failed to decode TIFF generated from SVG")
        }
        
        // 5. SVG -> HEIC
        let heicOutput = try await engine.convert(from: svgURL, to: .heic, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: heicOutput.path))
        assert(heicOutput.pathExtension.lowercased() == "heic")
        guard let heicSrc = CGImageSourceCreateWithURL(heicOutput as CFURL, nil),
              let _ = CGImageSourceCreateImageAtIndex(heicSrc, 0, nil) else {
            fatalError("Failed to decode HEIC generated from SVG")
        }
    }
    
    // MARK: - TC3: SVG to PDF and Merge
    static func testSVGToPDFAndMerge(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let svgURL = tempDir.appendingPathComponent("single_vector.svg")
        try createSyntheticSVG(at: svgURL, width: 100, height: 100)
        
        // Single: SVG -> PDF
        let pdfOutput = try await engine.convert(from: svgURL, to: .pdf, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: pdfOutput.path))
        assert(pdfOutput.pathExtension.lowercased() == "pdf")
        guard let singleDoc = PDFDocument(url: pdfOutput) else {
            fatalError("Could not open converted SVG PDF document")
        }
        assert(singleDoc.pageCount == 1, "Expected 1 page in SVG PDF, got \(singleDoc.pageCount)")
        
        // Multi-file merge: [SVG, PNG] -> combined.pdf
        let companionPNG = tempDir.appendingPathComponent("companion.png")
        try createSyntheticPNG(at: companionPNG, width: 64, height: 64)
        
        let mergedPDF = try await engine.mergeToPDF(sourceURLs: [svgURL, companionPNG], destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: mergedPDF.path))
        assert(mergedPDF.pathExtension.lowercased() == "pdf")
        guard let mergedDoc = PDFDocument(url: mergedPDF) else {
            fatalError("Could not open merged PDF document containing SVG and PNG")
        }
        assert(mergedDoc.pageCount == 2, "Expected 2 pages in merged PDF, got \(mergedDoc.pageCount)")
    }
    
    // MARK: - TC4: GIF to MP4 Conversion & Routing
    static func testGIFToMP4(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let gifURL = tempDir.appendingPathComponent("animated_sample.gif")
        try createSyntheticAnimatedGIF(at: gifURL, width: 120, height: 80, frameCount: 3, delay: 0.1)
        
        let staticPNG = tempDir.appendingPathComponent("static_check.png")
        try createSyntheticPNG(at: staticPNG, width: 64, height: 64)
        
        let staticSVG = tempDir.appendingPathComponent("static_check.svg")
        try createSyntheticSVG(at: staticSVG, width: 64, height: 64)
        
        // Routing checks
        assert(engine.canConvert(from: gifURL, to: .mp4), "GIF must be convertible to MP4")
        assert(!engine.canConvert(from: staticPNG, to: .mp4), "Static PNG must NOT be convertible to MP4")
        assert(!engine.canConvert(from: staticSVG, to: .mp4), "Static SVG must NOT be convertible to MP4")
        
        let gifTargets = engine.availableTargets(for: gifURL)
        assert(gifTargets.contains(.mp4), "Available targets for GIF must contain MP4")
        
        let pngTargets = engine.availableTargets(for: staticPNG)
        assert(!pngTargets.contains(.mp4), "Available targets for PNG must NOT contain MP4")
        
        // Execute GIF -> MP4 conversion
        let mp4Output = try await engine.convert(from: gifURL, to: .mp4, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: mp4Output.path), "Output MP4 must exist")
        assert(mp4Output.pathExtension.lowercased() == "mp4")
        
        let mp4Size = (try? FileManager.default.attributesOfItem(atPath: mp4Output.path)[.size] as? Int) ?? 0
        assert(mp4Size > 0, "Output MP4 size must be > 0")
        
        // Verify video track and duration with AVURLAsset
        let asset = AVURLAsset(url: mp4Output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        assert(videoTracks.count == 1, "MP4 must contain exactly 1 video track")
        
        let duration = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(duration)
        assert(seconds >= 0.25 && seconds <= 0.35, "Expected ~0.3s duration for 3 frames @ 0.1s delay, got \(seconds)")
    }
    
    // MARK: - TC5: Odd Dimensions GIF to MP4
    static func testOddDimensionsGIFToMP4(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let oddGIFURL = tempDir.appendingPathComponent("odd_sample.gif")
        // 101x75 odd dimensions
        try createSyntheticAnimatedGIF(at: oddGIFURL, width: 101, height: 75, frameCount: 3, delay: 0.1)
        
        let mp4Output = try await engine.convert(from: oddGIFURL, to: .mp4, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: mp4Output.path))
        assert(mp4Output.pathExtension.lowercased() == "mp4")
        
        let asset = AVURLAsset(url: mp4Output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        assert(!videoTracks.isEmpty, "MP4 must have video tracks")
        
        let track = videoTracks[0]
        let naturalSize = try await track.load(.naturalSize)
        let width = Int(naturalSize.width)
        let height = Int(naturalSize.height)
        
        assert(width % 2 == 0, "Output video width must be even, got \(width)")
        assert(height % 2 == 0, "Output video height must be even, got \(height)")
        assert(width == 100, "Expected width 100, got \(width)")
        assert(height == 74, "Expected height 74, got \(height)")
    }
    
    // MARK: - TC6: Corrupted Inputs Error Handling
    static func testCorruptedInputs(tempDir: URL) async throws {
        let engine = ConversionEngine()
        
        // 1. Corrupted SVG -> PNG
        let corruptSVG = tempDir.appendingPathComponent("corrupted.svg")
        try "not a valid svg image content".write(to: corruptSVG, atomically: true, encoding: .utf8)
        
        do {
            _ = try await engine.convert(from: corruptSVG, to: .png, destinationFolder: tempDir)
            assertionFailure("Expected error for corrupted SVG to PNG")
        } catch let error as ConversionError {
            assert(error == .corruptedInputFile(corruptSVG), "Expected corruptedInputFile, got \(error)")
        }
        
        // 2. Corrupted SVG -> PDF
        do {
            _ = try await engine.convert(from: corruptSVG, to: .pdf, destinationFolder: tempDir)
            assertionFailure("Expected error for corrupted SVG to PDF")
        } catch let error as ConversionError {
            assert(error == .corruptedInputFile(corruptSVG), "Expected corruptedInputFile, got \(error)")
        }
        
        // 3. Corrupted GIF -> MP4
        let corruptGIF = tempDir.appendingPathComponent("corrupted.gif")
        try "not a valid gif file content".write(to: corruptGIF, atomically: true, encoding: .utf8)
        
        do {
            _ = try await engine.convert(from: corruptGIF, to: .mp4, destinationFolder: tempDir)
            assertionFailure("Expected error for corrupted GIF to MP4")
        } catch let error as ConversionError {
            assert(error == .corruptedInputFile(corruptGIF), "Expected corruptedInputFile, got \(error)")
        }
        
        // Verify no orphaned partial file
        let expectedPartial = tempDir.appendingPathComponent("corrupted.mp4")
        assert(!FileManager.default.fileExists(atPath: expectedPartial.path), "Partial file must be cleaned up on failure")
    }
    
    // MARK: - Synthetic Generators
    
    private static func createSyntheticPNG(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            fatalError("Failed to allocate CGContext for synthetic PNG")
        }
        
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.3, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        
        guard let cgImage = context.makeImage() else {
            fatalError("Failed to make CGImage for synthetic PNG")
        }
        
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create destination for synthetic PNG")
        }
        
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize synthetic PNG write")
        }
    }
    
    private static func createSyntheticSVG(at url: URL, width: Int, height: Int) throws {
        let content = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)">
          <rect width="\(width)" height="\(height)" fill="#FFEE55" />
          <circle cx="\(width / 2)" cy="\(height / 2)" r="\(min(width, height) / 3)" fill="#E53935" />
        </svg>
        """
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
    
    private static func createSyntheticAnimatedGIF(
        at url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        delay: Double
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            fatalError("Failed to create GIF destination")
        }
        
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay
            ]
        ]
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for i in 0..<frameCount {
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                fatalError("Failed to create CGContext for frame \(i)")
            }
            
            let red = CGFloat(i) / CGFloat(max(1, frameCount - 1))
            context.setFillColor(CGColor(red: red, green: 0.6, blue: 0.9, alpha: 1.0))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            
            guard let frameImage = context.makeImage() else {
                fatalError("Failed to create frame \(i) image")
            }
            
            CGImageDestinationAddImage(destination, frameImage, frameProperties as CFDictionary)
        }
        
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize GIF creation")
        }
    }
}
