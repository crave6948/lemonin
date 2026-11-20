import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import LemoninCore
import UniformTypeIdentifiers

struct ConversionEngineTests {
    static func runAll() async throws {
        print("  Running ConversionEngineTests...")
        
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        
        let syntheticPNG = tempDir.appendingPathComponent("sample_image.png")
        try createSyntheticPNG(at: syntheticPNG, width: 64, height: 64)
        
        try await testImageConverter(sourcePNG: syntheticPNG, tempDir: tempDir)
        try await testPDFConverter(sourcePNG: syntheticPNG, tempDir: tempDir)
        try await testWebPConverter(sourcePNG: syntheticPNG, tempDir: tempDir)
        try await testEngineCollision(sourcePNG: syntheticPNG, tempDir: tempDir)
        try testAvailableTargets(sourcePNG: syntheticPNG)
        try await testErrorHandling(tempDir: tempDir)
        
        print("  ✔ ConversionEngineTests passed.")
    }
    
    // MARK: - Helper: Create Synthetic PNG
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
            fatalError("Failed to allocate CGContext for synthetic test image")
        }
        
        // Draw yellow lemon background
        context.setFillColor(CGColor(red: 1.0, green: 0.9, blue: 0.1, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        
        // Draw inner dot
        context.setFillColor(CGColor(red: 0.2, green: 0.8, blue: 0.2, alpha: 1.0))
        context.fillEllipse(in: CGRect(x: 16, y: 16, width: 32, height: 32))
        
        guard let cgImage = context.makeImage() else {
            fatalError("Failed to make CGImage")
        }
        
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create destination for synthetic PNG")
        }
        
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize synthetic PNG write")
        }
    }
    
    // MARK: - Test Cases
    
    private static func testImageConverter(sourcePNG: URL, tempDir: URL) async throws {
        let converter = ImageConverter()
        
        // PNG -> JPEG
        let jpegOutput = try await converter.convert(from: sourcePNG, to: .jpeg, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: jpegOutput.path), "JPEG output must exist")
        assert(jpegOutput.pathExtension == "jpg", "Expected extension jpg, got \(jpegOutput.pathExtension)")
        let jpegSize = (try? FileManager.default.attributesOfItem(atPath: jpegOutput.path)[.size] as? Int) ?? 0
        assert(jpegSize > 0, "JPEG file size must be greater than 0")
        
        // PNG -> TIFF
        let tiffOutput = try await converter.convert(from: sourcePNG, to: .tiff, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: tiffOutput.path), "TIFF output must exist")
        assert(tiffOutput.pathExtension == "tiff", "Expected extension tiff, got \(tiffOutput.pathExtension)")
    }
    
    private static func testPDFConverter(sourcePNG: URL, tempDir: URL) async throws {
        let pdfConverter = PDFConverter()
        
        // Forward: PNG -> PDF
        let pdfOutput = try await pdfConverter.convert(from: sourcePNG, to: .pdf, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: pdfOutput.path), "PDF output must exist")
        assert(pdfOutput.pathExtension == "pdf", "Expected extension pdf")
        
        let pdfDocument = PDFDocument(url: pdfOutput)
        assert(pdfDocument != nil, "PDF must be openable by PDFKit")
        assert(pdfDocument?.pageCount == 1, "PDF must have exactly 1 page")
        
        // Reverse: PDF -> PNG
        let imageOutput = try await pdfConverter.convert(from: pdfOutput, to: .png, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: imageOutput.path), "PNG from PDF must exist")
        assert(imageOutput.pathExtension == "png", "Expected extension png")
    }
    
    private static func testWebPConverter(sourcePNG: URL, tempDir: URL) async throws {
        let imageConverter = ImageConverter()
        let pdfConverter = PDFConverter()
        
        // 1. PNG -> WebP
        let webpFromPNG = try await imageConverter.convert(from: sourcePNG, to: .webp, destinationFolder: tempDir)
        try verifyWebPMagicHeader(url: webpFromPNG)
        
        // 2. JPEG -> WebP
        let jpegURL = try await imageConverter.convert(from: sourcePNG, to: .jpeg, destinationFolder: tempDir)
        let webpFromJPEG = try await imageConverter.convert(from: jpegURL, to: .webp, destinationFolder: tempDir)
        try verifyWebPMagicHeader(url: webpFromJPEG)
        
        // 3. HEIC -> WebP
        let heicURL = try await imageConverter.convert(from: sourcePNG, to: .heic, destinationFolder: tempDir)
        let webpFromHEIC = try await imageConverter.convert(from: heicURL, to: .webp, destinationFolder: tempDir)
        try verifyWebPMagicHeader(url: webpFromHEIC)
        
        // 4. PDF -> WebP
        let pdfURL = try await pdfConverter.convert(from: sourcePNG, to: .pdf, destinationFolder: tempDir)
        let webpFromPDF = try await pdfConverter.convert(from: pdfURL, to: .webp, destinationFolder: tempDir)
        try verifyWebPMagicHeader(url: webpFromPDF)
        
        // 5. Read-only destination folder -> fileWriteFailed
        let readOnlyDir = tempDir.appendingPathComponent("read_only_webp")
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }
        
        do {
            _ = try await imageConverter.convert(from: sourcePNG, to: .webp, destinationFolder: readOnlyDir)
            assertionFailure("Converting WebP to read-only folder must throw fileWriteFailed")
        } catch ConversionError.fileWriteFailed {
            // Expected
        } catch {
            assertionFailure("Expected ConversionError.fileWriteFailed, got \(error)")
        }
    }
    
    private static func verifyWebPMagicHeader(url: URL) throws {
        assert(FileManager.default.fileExists(atPath: url.path), "WebP file must exist at \(url.path)")
        assert(url.pathExtension.lowercased() == "webp", "Expected webp extension, got \(url.pathExtension)")
        let data = try Data(contentsOf: url)
        assert(data.count >= 12, "WebP file size must be at least 12 bytes")
        let riff = String(data: data[0..<4], encoding: .ascii)
        let webp = String(data: data[8..<12], encoding: .ascii)
        assert(riff == "RIFF", "WebP file must start with RIFF header")
        assert(webp == "WEBP", "WebP file must have WEBP fourcc identifier")
    }
    
    private static func testEngineCollision(sourcePNG: URL, tempDir: URL) async throws {
        let engine = ConversionEngine()
        let collisionDir = tempDir.appendingPathComponent("collision_test")
        try FileManager.default.createDirectory(at: collisionDir, withIntermediateDirectories: true)
        
        let firstRun = try await engine.convert(from: sourcePNG, to: .jpeg, destinationFolder: collisionDir)
        let secondRun = try await engine.convert(from: sourcePNG, to: .jpeg, destinationFolder: collisionDir)
        
        assert(firstRun != secondRun, "Collision handling should produce distinct URLs")
        assert(firstRun.lastPathComponent == "sample_image.jpg", "Expected base name in first run, got \(firstRun.lastPathComponent)")
        assert(secondRun.lastPathComponent == "sample_image (1).jpg", "Expected (1) suffix on second collision: \(secondRun.lastPathComponent)")
        assert(FileManager.default.fileExists(atPath: firstRun.path))
        assert(FileManager.default.fileExists(atPath: secondRun.path))
    }
    
    private static func testAvailableTargets(sourcePNG: URL) throws {
        let engine = ConversionEngine()
        let available = engine.availableTargets(for: sourcePNG)
        
        assert(!available.contains(.png), "Available targets must filter out current file extension")
        assert(available.contains(.jpeg), "Available targets must include JPEG")
        assert(available.contains(.pdf), "Available targets must include PDF")
    }
    
    private static func testErrorHandling(tempDir: URL) async throws {
        let engine = ConversionEngine()
        
        // 1. Missing file -> .sourceFileNotFound
        let missingURL = tempDir.appendingPathComponent("non_existent_file.png")
        do {
            _ = try await engine.convert(from: missingURL, to: .jpeg, destinationFolder: tempDir)
            assertionFailure("Expected error for missing file")
        } catch let error as ConversionError {
            assert(error == .sourceFileNotFound(missingURL), "Expected sourceFileNotFound error, got \(error)")
        }
        
        // 2. Unsupported conversion -> .unsupportedConversion
        let zipFile = tempDir.appendingPathComponent("archive.zip")
        try "fake zip data".write(to: zipFile, atomically: true, encoding: .utf8)
        do {
            _ = try await engine.convert(from: zipFile, to: .pdf, destinationFolder: tempDir)
            assertionFailure("Expected error for unsupported zip file")
        } catch let error as ConversionError {
            assert(error == .unsupportedConversion(from: .unknown, to: .pdf), "Expected unsupportedConversion error for .unknown, got \(error)")
        }

        let textFile = tempDir.appendingPathComponent("readme.txt")
        try "lemonin text".write(to: textFile, atomically: true, encoding: .utf8)
        let pdfFromText = try await engine.convert(from: textFile, to: .pdf, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: pdfFromText.path), "Converting .txt to .pdf must succeed")
        do {
            _ = try await engine.convert(from: textFile, to: .mp4, destinationFolder: tempDir)
            assertionFailure("Expected error for unsupported text -> mp4 conversion")
        } catch let error as ConversionError {
            assert(error == .unsupportedConversion(from: .text, to: .mp4), "Expected unsupportedConversion(from: .text, to: .mp4), got \(error)")
        }
        
        // 3. Corrupted image -> .corruptedInputFile
        let corruptPNG = tempDir.appendingPathComponent("corrupted.png")
        try "Not a real png image content".write(to: corruptPNG, atomically: true, encoding: .utf8)
        do {
            _ = try await engine.convert(from: corruptPNG, to: .jpeg, destinationFolder: tempDir)
            assertionFailure("Expected error for corrupted PNG")
        } catch let error as ConversionError {
            assert(error == .corruptedInputFile(corruptPNG), "Expected corruptedInputFile error, got \(error)")
        }
    }
}
