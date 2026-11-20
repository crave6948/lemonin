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
        try await testAvailableTargetsRawImage(tempDir: tempDir)
        try await testAvailableTargetsEmptyClipboard(tempDir: tempDir)
        try await testAvailableTargetsRespectsPreferences(tempDir: tempDir)
        try await testConvertSingleFileURL(tempDir: tempDir)
        try await testConvertRawImageDataToPDF(tempDir: tempDir)
        try await testConvertEmptyClipboardThrows(tempDir: tempDir)
        try await testConvertMultipleFileURLs(tempDir: tempDir)
        try await testCorruptedDataThrows(tempDir: tempDir)
        try await testCustomDestinationFolder(tempDir: tempDir)
        testMockClipboardManagerReadContent(tempDir: tempDir)

        print("  ✔ ClipboardConverterTests passed.")
    }

    // MARK: - 1. Available Targets: Single File
    static func testAvailableTargetsSingleFile(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let samplePNG = tempDir.appendingPathComponent("test_image.png")
        try createSyntheticPNG(at: samplePNG, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .fileURLs([samplePNG])

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()

        assert(!targets.isEmpty, "Available targets for PNG file must not be empty")
        assert(!targets.contains(.png), "Available targets for PNG must not include PNG")
        assert(targets.contains(.jpeg), "Available targets for PNG must include JPEG")
        assert(targets.contains(.pdf), "Available targets for PNG must include PDF")
        assert(targets.contains(.webp), "Available targets for PNG must include WebP")
    }

    // MARK: - 2. Available Targets: Raw Image Data
    static func testAvailableTargetsRawImage(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let pngData = makeSyntheticPNGData(width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()

        let expectedDefault: [TargetFormat] = [.pdf, .webp, .jpeg, .png, .tiff]
        assert(targets == expectedDefault, "Default raw image targets must match enabled .image slices [PDF, WebP, JPEG, PNG, TIFF], got \(targets)")

        // Enabling HEIC, disabling TIFF, and reordering slices must be reflected immediately
        prefs.setEnabledSlices([.heic, .png, .webp], for: .image)
        assert(converter.availableTargets() == [.heic, .png, .webp], "Raw image targets must respect custom slice order and enabled set")

        // Empty raw image data must return empty list
        mockClipboard.stagedContent = .rawImageData(Data())
        assert(converter.availableTargets().isEmpty, "Empty raw image data must return no targets")
    }

    // MARK: - 3. Available Targets: Empty Clipboard
    static func testAvailableTargetsEmptyClipboard(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .empty

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()

        assert(targets.isEmpty, "Available targets for empty clipboard must be empty")
    }

    // MARK: - 3b. Available Targets Respects Slice Preferences
    static func testAvailableTargetsRespectsPreferences(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let mockClipboard = MockClipboardManager()
        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)

        let png1 = tempDir.appendingPathComponent("slice_a.png")
        let png2 = tempDir.appendingPathComponent("slice_b.png")
        let jpg1 = tempDir.appendingPathComponent("slice_c.jpg")
        let gif1 = tempDir.appendingPathComponent("slice_anim.gif")
        let pdf1 = tempDir.appendingPathComponent("slice_doc1.pdf")
        let pdf2 = tempDir.appendingPathComponent("slice_doc2.pdf")
        let mp41 = tempDir.appendingPathComponent("slice_vid.mp4")
        let txt1 = tempDir.appendingPathComponent("slice_note.txt")
        let md1 = tempDir.appendingPathComponent("slice_readme.markdown")
        let zip1 = tempDir.appendingPathComponent("slice_archive.zip")

        // 1. Single PNG: excludes matching .png, default-unchecked .heic, and non-convertible .mp4
        mockClipboard.stagedContent = .fileURLs([png1])
        assert(converter.availableTargets() == [.pdf, .webp, .jpeg, .tiff])
        prefs.setEnabledSlices([.heic, .webp], for: .image)
        assert(converter.availableTargets() == [.heic, .webp])
        prefs.setEnabledSlices([.png], for: .image)
        assert(converter.availableTargets().isEmpty, "Single PNG when only .png slice is enabled must have no targets")

        // 2. Single GIF: includes .mp4 only when .mp4 is enabled for .image
        mockClipboard.stagedContent = .fileURLs([gif1])
        prefs.setEnabledSlices([.mp4, .png], for: .image)
        assert(converter.availableTargets() == [.mp4, .png])
        prefs.setEnabledSlices([.png, .webp], for: .image)
        assert(converter.availableTargets() == [.png, .webp])

        // 3. Single PDF: respects .pdf slices and order
        mockClipboard.stagedContent = .fileURLs([pdf1])
        assert(converter.availableTargets() == [.png, .jpeg])
        prefs.setEnabledSlices([.webp, .png], for: .pdf)
        assert(converter.availableTargets() == [.webp, .png])

        // 4. Single MP4 video: respects .video slices
        mockClipboard.stagedContent = .fileURLs([mp41])
        assert(converter.availableTargets() == [.m4a, .gif])
        prefs.setEnabledSlices([.m4a, .mp4], for: .video)
        assert(converter.availableTargets() == [.m4a])

        // 5. Single .txt and .markdown files: respects .text slices and extension aliases
        prefs.setEnabledSlices(SourceCategory.text.defaultTargetFormats, for: .text)
        mockClipboard.stagedContent = .fileURLs([txt1])
        assert(converter.availableTargets() == [.md, .pdf])
        mockClipboard.stagedContent = .fileURLs([md1])
        assert(converter.availableTargets() == [.txt, .pdf])
        prefs.setEnabledSlices([.pdf, .txt], for: .text)
        mockClipboard.stagedContent = .fileURLs([txt1])
        assert(converter.availableTargets() == [.pdf])
        mockClipboard.stagedContent = .fileURLs([md1])
        assert(converter.availableTargets() == [.pdf, .txt])

        // 6. Unsupported single file and empty URL array
        mockClipboard.stagedContent = .fileURLs([zip1])
        assert(converter.availableTargets().isEmpty)
        mockClipboard.stagedContent = .fileURLs([])
        assert(converter.availableTargets().isEmpty)

        // 7. Multi-file all images: [png1, png2] and mixed extensions [png1, jpg1]
        prefs.setEnabledSlices(SourceCategory.image.defaultTargetFormats, for: .image)
        mockClipboard.stagedContent = .fileURLs([png1, png2])
        assert(converter.availableTargets() == [.pdf, .webp, .jpeg, .tiff])
        prefs.setEnabledSlices([.tiff, .webp], for: .image)
        assert(converter.availableTargets() == [.tiff, .webp])

        prefs.setEnabledSlices([.png, .jpeg, .webp], for: .image)
        mockClipboard.stagedContent = .fileURLs([png1, jpg1])
        assert(converter.availableTargets() == [.png, .jpeg, .webp])

        // 8. Multi-file all PDFs: preserves PDF merge + enabled .pdf slices
        prefs.setEnabledSlices(SourceCategory.pdf.defaultTargetFormats, for: .pdf)
        mockClipboard.stagedContent = .fileURLs([pdf1, pdf2])
        assert(converter.availableTargets() == [.pdf, .png, .jpeg])
        prefs.setEnabledSlices([.webp, .png], for: .pdf)
        assert(converter.availableTargets() == [.pdf, .webp, .png])

        // 9. Multi-file mixed image + PDF: order-independent, intersection of enabled .image and .pdf slices
        prefs.setEnabledSlices(SourceCategory.image.defaultTargetFormats, for: .image)
        prefs.setEnabledSlices(SourceCategory.pdf.defaultTargetFormats, for: .pdf)
        mockClipboard.stagedContent = .fileURLs([png1, pdf1])
        let mixedForward = converter.availableTargets()
        mockClipboard.stagedContent = .fileURLs([pdf1, png1])
        let mixedReverse = converter.availableTargets()
        assert(mixedForward == [.pdf, .jpeg, .png])
        assert(mixedReverse == mixedForward, "Mixed image+PDF targets must be order-independent")

        prefs.setEnabledSlices([.jpeg, .pdf, .png], for: .image)
        prefs.setEnabledSlices([.png, .jpeg], for: .pdf)
        assert(converter.availableTargets(for: .fileURLs([png1, pdf1])) == [.jpeg, .pdf, .png])
        assert(converter.availableTargets(for: .fileURLs([pdf1, png1])) == [.jpeg, .pdf, .png])

        // Unchecking .pdf from .image disables .pdf merge in mixed selections
        prefs.setEnabledSlices([.jpeg, .png], for: .image)
        assert(converter.availableTargets(for: .fileURLs([png1, pdf1])) == [.jpeg, .png])

        // 10. Plain text: whitespace-only returns empty, custom .text slices filter & order, explicit parameter works
        mockClipboard.stagedContent = .plainText("  \n\t ")
        assert(converter.availableTargets().isEmpty)

        prefs.setEnabledSlices([.pdf, .txt], for: .text)
        mockClipboard.stagedContent = .plainText("hello")
        assert(converter.availableTargets() == [.pdf, .txt])

        mockClipboard.stagedContent = .empty
        assert(converter.availableTargets(for: .plainText("hello")) == [.pdf, .txt])
    }

    // MARK: - 4. Convert Single File URL
    static func testConvertSingleFileURL(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let samplePNG = tempDir.appendingPathComponent("single_convert.png")
        try createSyntheticPNG(at: samplePNG, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .fileURLs([samplePNG])

        let outFolder = tempDir.appendingPathComponent("out_single")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let result = try await converter.convert(to: .jpeg, destinationFolder: outFolder)

        assert(result.sourceURL == samplePNG, "Source URL must match input file")
        assert(result.isSourcePersistent == true, "Single file conversion must mark source as persistent")
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output JPEG file must exist")
        assert(result.outputURL.pathExtension.lowercased() == "jpg", "Output extension must be jpg")
        assert(result.outputURL.deletingLastPathComponent().path == outFolder.path, "Output file must be in destination folder")
    }

    // MARK: - 5. Convert Raw Image Data to PDF (verifying temp file cleanup)
    static func testConvertRawImageDataToPDF(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let pngData = makeSyntheticPNGData(width: 48, height: 48)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let outFolder = tempDir.appendingPathComponent("out_raw_pdf")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let result = try await converter.convert(to: .pdf, destinationFolder: outFolder)

        // Verify output PDF
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output PDF must exist on disk")
        assert(result.outputURL.pathExtension.lowercased() == "pdf", "Output extension must be pdf")
        let pdfDoc = PDFDocument(url: result.outputURL)
        assert(pdfDoc != nil && (pdfDoc?.pageCount ?? 0) >= 1, "Output PDF must be a valid document with at least 1 page")

        // Verify temp file naming and cleanup
        assert(result.isSourcePersistent == false, "Raw clipboard image conversion must mark source as non-persistent")
        let tempSourceURL = result.sourceURL
        assert(tempSourceURL.lastPathComponent.hasPrefix("Clipboard_"), "Temp file name must start with 'Clipboard_'")
        assert(tempSourceURL.pathExtension.lowercased() == "png", "Temp file extension must be png")
        assert(!FileManager.default.fileExists(atPath: tempSourceURL.path), "Temporary intermediate file MUST be deleted by defer cleanup")
    }

    // MARK: - 6. Convert Empty Clipboard Throws
    static func testConvertEmptyClipboardThrows(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .empty

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)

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
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let img1 = tempDir.appendingPathComponent("multi_1.png")
        let img2 = tempDir.appendingPathComponent("multi_2.png")
        try createSyntheticPNG(at: img1, width: 32, height: 32)
        try createSyntheticPNG(at: img2, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .fileURLs([img1, img2])

        let outFolder = tempDir.appendingPathComponent("out_multi")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()
        assert(targets.contains(.pdf), "Multiple images should offer PDF merge target")

        let result = try await converter.convert(to: .pdf, destinationFolder: outFolder)
        assert(result.isSourcePersistent == true, "Multi-file clipboard conversion must mark source as persistent")
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Merged PDF must exist")
        let pdfDoc = PDFDocument(url: result.outputURL)
        assert(pdfDoc?.pageCount == 2, "Merged PDF must contain exactly 2 pages")
    }

    // MARK: - 8. Corrupted Data Throws
    static func testCorruptedDataThrows(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let garbageData = Data("this is definitely not a valid image file".utf8)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(garbageData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)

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
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let customFolder = tempDir.appendingPathComponent("custom_pref_dest")
        try FileManager.default.createDirectory(at: customFolder, withIntermediateDirectories: true)
        prefs.customOutputFolderURL = customFolder

        let pngData = makeSyntheticPNGData(width: 32, height: 32)
        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let result = try await converter.convert(to: .webp)

        assert(result.isSourcePersistent == false, "Raw image conversion to custom destination must mark source as non-persistent")
        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output WebP must exist")
        assert(result.outputURL.deletingLastPathComponent().path == customFolder.path, "Output must be saved inside custom preferences folder")

        mockClipboard.stagedContent = .plainText("Clipboard text check")
        let textResult = try await converter.convert(to: .txt)
        assert(textResult.isSourcePersistent == false, "Plain text clipboard conversion must mark source as non-persistent")
        assert(FileManager.default.fileExists(atPath: textResult.outputURL.path), "Output TXT must exist")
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

    private static func makeIsolatedPreferences(tempDir: URL) -> (prefs: AppPreferences, cleanup: () -> Void) {
        let id = UUID().uuidString
        let suiteName = "com.arako.lemonin.test.clip.\(id)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pipesDir = tempDir.appendingPathComponent("clip_pipes_\(id)")
        let backupsDir = tempDir.appendingPathComponent("clip_backups_\(id)")
        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: pipesDir, backupsDirectoryURL: backupsDir)
        return (prefs, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        })
    }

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
