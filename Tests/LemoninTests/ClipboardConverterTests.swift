import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import LemoninCore

@MainActor
struct ClipboardConverterTests {
    static func runAll() async throws {
        print("  Running ClipboardConverterTests...")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipboard_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        try await testAvailableTargetsSingleFile(tempDir: tempDir)
        try await testAvailableTargetsRawImage()
        try await testAvailableTargetsEmptyClipboard()
        try await testConvertSingleFileURL(tempDir: tempDir)
        try await testConvertRawImageDataToPDF(tempDir: tempDir)
        try await testConvertEmptyClipboardThrows()
        try await testConvertMultipleFileURLs(tempDir: tempDir)
        try await testCorruptedDataThrows(tempDir: tempDir)
        try await testCustomDestinationFolder(tempDir: tempDir)
        testMockClipboardManagerReadContent(tempDir: tempDir)

        print("  ✔ ClipboardConverterTests passed.")
    }

    // MARK: - 1. Available Targets: Single File
    static func testAvailableTargetsSingleFile(tempDir: URL) async throws {
        let samplePNG = tempDir.appendingPathComponent("test_image.png")
        try createSyntheticPNG(at: samplePNG, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .fileURLs([samplePNG])

        let converter = ClipboardConverter(clipboardManager: mockClipboard)
        let targets = converter.availableTargets()

        assert(!targets.isEmpty, "Available targets for PNG file must not be empty")
        assert(!targets.contains(.png), "Available targets for PNG must not include PNG")
        assert(targets.contains(.jpeg), "Available targets for PNG must include JPEG")
        assert(targets.contains(.pdf), "Available targets for PNG must include PDF")
        assert(targets.contains(.webp), "Available targets for PNG must include WebP")
    }

    // MARK: - 2. Available Targets: Raw Image Data
    static func testAvailableTargetsRawImage() async throws {
        let pngData = makeSyntheticPNGData(width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard)
        let targets = converter.availableTargets()

        let expected: [TargetFormat] = [.png, .jpeg, .webp, .pdf, .heic, .tiff]
        assert(targets == expected, "Available targets for raw image data must match [PNG, JPEG, WebP, PDF, HEIC, TIFF]")
    }

    // MARK: - 3. Available Targets: Empty Clipboard
    static func testAvailableTargetsEmptyClipboard() async throws {
        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .empty

        let converter = ClipboardConverter(clipboardManager: mockClipboard)
        let targets = converter.availableTargets()

        assert(targets.isEmpty, "Available targets for empty clipboard must be empty")
    }

    // MARK: - 4. Convert Single File URL
    static func testConvertSingleFileURL(tempDir: URL) async throws {
        let samplePNG = tempDir.appendingPathComponent("single_convert.png")
        try createSyntheticPNG(at: samplePNG, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .fileURLs([samplePNG])

        let outFolder = tempDir.appendingPathComponent("out_single")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let converter = ClipboardConverter(clipboardManager: mockClipboard)
        let result = try await converter.convert(to: .jpeg, destinationFolder: outFolder)

        assert(result.sourceURL == samplePNG, "Source URL must match input file")
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output JPEG file must exist")
        assert(result.outputURL.pathExtension.lowercased() == "jpg", "Output extension must be jpg")
        assert(result.outputURL.deletingLastPathComponent().path == outFolder.path, "Output file must be in destination folder")
    }

    // MARK: - 5. Convert Raw Image Data to PDF (verifying temp file cleanup)
    static func testConvertRawImageDataToPDF(tempDir: URL) async throws {
        let pngData = makeSyntheticPNGData(width: 48, height: 48)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let outFolder = tempDir.appendingPathComponent("out_raw_pdf")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let converter = ClipboardConverter(clipboardManager: mockClipboard)
        let result = try await converter.convert(to: .pdf, destinationFolder: outFolder)

        // Verify output PDF
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output PDF must exist on disk")
        assert(result.outputURL.pathExtension.lowercased() == "pdf", "Output extension must be pdf")
        let pdfDoc = PDFDocument(url: result.outputURL)
        assert(pdfDoc != nil && (pdfDoc?.pageCount ?? 0) >= 1, "Output PDF must be a valid document with at least 1 page")

        // Verify temp file naming and cleanup
        let tempSourceURL = result.sourceURL
        assert(tempSourceURL.lastPathComponent.hasPrefix("Clipboard_"), "Temp file name must start with 'Clipboard_'")
        assert(tempSourceURL.pathExtension.lowercased() == "png", "Temp file extension must be png")
        assert(!FileManager.default.fileExists(atPath: tempSourceURL.path), "Temporary intermediate file MUST be deleted by defer cleanup")
    }

    // MARK: - 6. Convert Empty Clipboard Throws
    static func testConvertEmptyClipboardThrows() async throws {
        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .empty

        let converter = ClipboardConverter(clipboardManager: mockClipboard)

        do {
            _ = try await converter.convert(to: .pdf)
            fatalError("Converting empty clipboard should have thrown ClipboardConversionError.emptyClipboard")
        } catch let error as ClipboardConversionError {
            assert(error == .emptyClipboard, "Error must be ClipboardConversionError.emptyClipboard")
        } catch {
            fatalError("Unexpected error type: \(error)")
        }
    }

    // MARK: - 7. Convert Multiple File URLs (Merge to PDF)
    static func testConvertMultipleFileURLs(tempDir: URL) async throws {
        let img1 = tempDir.appendingPathComponent("multi_1.png")
        let img2 = tempDir.appendingPathComponent("multi_2.png")
        try createSyntheticPNG(at: img1, width: 32, height: 32)
        try createSyntheticPNG(at: img2, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .fileURLs([img1, img2])

        let outFolder = tempDir.appendingPathComponent("out_multi")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let converter = ClipboardConverter(clipboardManager: mockClipboard)
        let targets = converter.availableTargets()
        assert(targets.contains(.pdf), "Multiple images should offer PDF merge target")

        let result = try await converter.convert(to: .pdf, destinationFolder: outFolder)
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Merged PDF must exist")
        let pdfDoc = PDFDocument(url: result.outputURL)
        assert(pdfDoc?.pageCount == 2, "Merged PDF must contain exactly 2 pages")
    }

    // MARK: - 8. Corrupted Data Throws
    static func testCorruptedDataThrows(tempDir: URL) async throws {
        let garbageData = Data("this is definitely not a valid image file".utf8)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(garbageData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard)

        do {
            _ = try await converter.convert(to: .pdf, destinationFolder: tempDir)
            fatalError("Corrupted data should have thrown ClipboardConversionError.corruptedData")
        } catch let error as ClipboardConversionError {
            assert(error == .corruptedData, "Error must be ClipboardConversionError.corruptedData")
        } catch {
            fatalError("Unexpected error type: \(error)")
        }
    }

    // MARK: - 9. Custom Destination Folder via Preferences
    static func testCustomDestinationFolder(tempDir: URL) async throws {
        let suiteName = "com.arako.lemonin.test.clip.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let prefs = AppPreferences(defaults: defaults)

        let customFolder = tempDir.appendingPathComponent("custom_pref_dest")
        try FileManager.default.createDirectory(at: customFolder, withIntermediateDirectories: true)
        prefs.customOutputFolderURL = customFolder

        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let pngData = makeSyntheticPNGData(width: 32, height: 32)
        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let result = try await converter.convert(to: .webp)

        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output WebP must exist")
        assert(result.outputURL.deletingLastPathComponent().path == customFolder.path, "Output must be saved inside custom preferences folder")
    }

    // MARK: - 10. MockClipboardManager Read Content
    static func testMockClipboardManagerReadContent(tempDir: URL) {
        let mock = MockClipboardManager()
        assert(mock.readContent() == .empty, "Default stagedContent must be .empty")

        let dummyURL = tempDir.appendingPathComponent("dummy.png")
        mock.stagedContent = .fileURLs([dummyURL])
        assert(mock.readContent() == .fileURLs([dummyURL]), "readContent must return staged content")

        mock.reset()
        assert(mock.readContent() == .empty, "reset() must restore stagedContent to .empty")
    }

    // MARK: - Helpers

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
        context.setFillColor(CGColor(red: 1.0, green: 0.9, blue: 0.1, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            fatalError("Failed to extract CGImage from context")
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create CGImageDestination for synthetic PNG")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize synthetic PNG write")
        }
    }

    private static func makeSyntheticPNGData(width: Int = 32, height: Int = 32) -> Data {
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
            fatalError("Failed to allocate CGContext")
        }
        context.setFillColor(CGColor(red: 1.0, green: 0.9, blue: 0.1, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            fatalError("Failed to extract CGImage")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create destination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
