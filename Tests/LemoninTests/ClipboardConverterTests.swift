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
        try await testAvailablePipelinesForFilesAndRawImage(tempDir: tempDir)
        try await testExecutePipelineForFilesAndRawImage(tempDir: tempDir)
        testMockClipboardManagerReadContent(tempDir: tempDir)

        print("  ✔ ClipboardConverterTests passed.")
    }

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

    static func testAvailableTargetsRawImage(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let pngData = makeSyntheticPNGData(width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .rawImageData(pngData)

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()

        let expectedDefault: [TargetFormat] = [.pdf, .webp, .jpeg, .png, .heic, .tiff, .gif]
        assert(targets == expectedDefault, "Default raw image targets must match enabled .image slices [PDF, WebP, JPEG, PNG, HEIC, TIFF, GIF], got \(targets)")

        prefs.setEnabledSlices([.heic, .png, .webp], for: .image)
        assert(converter.availableTargets() == [.heic, .png, .webp], "Raw image targets must respect custom slice order and enabled set")

        mockClipboard.stagedContent = .rawImageData(Data())
        assert(converter.availableTargets().isEmpty, "Empty raw image data must return no targets")
    }

    static func testAvailableTargetsEmptyClipboard(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .empty

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        let targets = converter.availableTargets()

        assert(targets.isEmpty, "Available targets for empty clipboard must be empty")
    }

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

        mockClipboard.stagedContent = .fileURLs([png1])
        assert(converter.availableTargets() == [.pdf, .webp, .jpeg, .heic, .tiff, .gif])
        prefs.setEnabledSlices([.heic, .webp], for: .image)
        assert(converter.availableTargets() == [.heic, .webp])
        prefs.setEnabledSlices([.png], for: .image)
        assert(converter.availableTargets().isEmpty, "Single PNG when only .png slice is enabled must have no targets")

        mockClipboard.stagedContent = .fileURLs([gif1])
        assert(converter.availableTargets() == [.mp4], "GIF in .video category should offer MP4")
        prefs.setEnabledSlices([.m4a], for: .video)
        assert(converter.availableTargets().isEmpty, "GIF when only .m4a is enabled in .video must have no targets")
        prefs.setEnabledSlices(SourceCategory.video.defaultTargetFormats, for: .video)

        mockClipboard.stagedContent = .fileURLs([pdf1])
        assert(converter.availableTargets() == [.png, .jpeg])
        prefs.setEnabledSlices([.webp, .png], for: .pdf)
        assert(converter.availableTargets() == [.webp, .png])

        mockClipboard.stagedContent = .fileURLs([mp41])
        assert(converter.availableTargets() == [.m4a, .gif])
        prefs.setEnabledSlices([.m4a, .mp4], for: .video)
        assert(converter.availableTargets() == [.m4a])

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

        mockClipboard.stagedContent = .fileURLs([zip1])
        assert(converter.availableTargets().isEmpty)
        mockClipboard.stagedContent = .fileURLs([])
        assert(converter.availableTargets().isEmpty)

        prefs.setEnabledSlices(SourceCategory.image.defaultTargetFormats, for: .image)
        mockClipboard.stagedContent = .fileURLs([png1, png2])
        assert(converter.availableTargets() == [.pdf, .webp, .jpeg, .heic, .tiff, .gif])
        prefs.setEnabledSlices([.tiff, .webp], for: .image)
        assert(converter.availableTargets() == [.tiff, .webp])

        prefs.setEnabledSlices([.png, .jpeg, .webp], for: .image)
        mockClipboard.stagedContent = .fileURLs([png1, jpg1])
        assert(converter.availableTargets() == [.png, .jpeg, .webp])

        prefs.setEnabledSlices(SourceCategory.pdf.defaultTargetFormats, for: .pdf)
        mockClipboard.stagedContent = .fileURLs([pdf1, pdf2])
        assert(converter.availableTargets() == [.pdf, .png, .jpeg])
        prefs.setEnabledSlices([.webp, .png], for: .pdf)
        assert(converter.availableTargets() == [.pdf, .webp, .png])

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

        prefs.setEnabledSlices([.jpeg, .png], for: .image)
        assert(converter.availableTargets(for: .fileURLs([png1, pdf1])) == [.jpeg, .png])

        mockClipboard.stagedContent = .plainText("  \n\t ")
        assert(converter.availableTargets().isEmpty)

        prefs.setEnabledSlices([.pdf, .txt], for: .text)
        mockClipboard.stagedContent = .plainText("hello")
        assert(converter.availableTargets() == [.pdf, .txt])

        mockClipboard.stagedContent = .empty
        assert(converter.availableTargets(for: .plainText("hello")) == [.pdf, .txt])
    }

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

        assert(FileManager.default.fileExists(atPath: result.outputURL.path), "Output PDF must exist on disk")
        assert(result.outputURL.pathExtension.lowercased() == "pdf", "Output extension must be pdf")
        let pdfDoc = PDFDocument(url: result.outputURL)
        assert(pdfDoc != nil && (pdfDoc?.pageCount ?? 0) >= 1, "Output PDF must be a valid document with at least 1 page")

        assert(result.isSourcePersistent == false, "Raw clipboard image conversion must mark source as non-persistent")
        let tempSourceURL = result.sourceURL
        assert(tempSourceURL.lastPathComponent.hasPrefix("Clipboard_"), "Temp file name must start with 'Clipboard_'")
        assert(tempSourceURL.pathExtension.lowercased() == "png", "Temp file extension must be png")
        assert(!FileManager.default.fileExists(atPath: tempSourceURL.path), "Temporary intermediate file MUST be deleted by defer cleanup")
    }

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

    static func testAvailablePipelinesForFilesAndRawImage(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let imagePipeline = ConversionPipeline(
            id: "test-img-pipe",
            name: "Image Pipe",
            icon: "photo",
            description: "Converts image to JPEG",
            supportedSources: [.image],
            steps: [
                .convert(target: .jpeg, saveOutput: true)
            ],
            isEnabled: true
        )
        let imageAndPdfPipeline = ConversionPipeline(
            id: "test-img-pdf-pipe",
            name: "Image + PDF Pipe",
            icon: "doc",
            description: "Converts image or PDF to PNG",
            supportedSources: [.image, .pdf],
            steps: [
                .convert(target: .png, saveOutput: true)
            ],
            isEnabled: true
        )
        let disabledImagePipeline = ConversionPipeline(
            id: "test-disabled-img-pipe",
            name: "Disabled Image Pipe",
            icon: "photo",
            description: "Disabled",
            supportedSources: [.image],
            steps: [
                .convert(target: .webp, saveOutput: true)
            ],
            isEnabled: false
        )
        for p in prefs.pipelines {
            prefs.deletePipeline(id: p.id)
        }
        prefs.addPipeline(imagePipeline)
        prefs.addPipeline(imageAndPdfPipeline)
        prefs.addPipeline(disabledImagePipeline)

        let png1 = tempDir.appendingPathComponent("pipe_1.png")
        let png2 = tempDir.appendingPathComponent("pipe_2.png")
        let pdf1 = tempDir.appendingPathComponent("pipe_1.pdf")
        try createSyntheticPNG(at: png1, width: 32, height: 32)
        try createSyntheticPNG(at: png2, width: 32, height: 32)
        let pdfDoc = PDFDocument()
        _ = pdfDoc.write(to: pdf1)

        let mockClipboard = MockClipboardManager()
        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)

        // Single image file
        mockClipboard.stagedContent = .fileURLs([png1])
        assert(converter.availablePipelines().map(\.id) == ["test-img-pipe", "test-img-pdf-pipe"])

        // Multiple image files
        mockClipboard.stagedContent = .fileURLs([png1, png2])
        assert(converter.availablePipelines().map(\.id) == ["test-img-pipe", "test-img-pdf-pipe"])

        // Mixed image + PDF files -> only intersection
        mockClipboard.stagedContent = .fileURLs([png1, pdf1])
        assert(converter.availablePipelines().map(\.id) == ["test-img-pdf-pipe"])

        // Raw image data
        let pngData = makeSyntheticPNGData(width: 32, height: 32)
        mockClipboard.stagedContent = .rawImageData(pngData)
        assert(converter.availablePipelines().map(\.id) == ["test-img-pipe", "test-img-pdf-pipe"])

        // Empty raw image data & empty clipboard
        mockClipboard.stagedContent = .rawImageData(Data())
        assert(converter.availablePipelines().isEmpty)
        mockClipboard.stagedContent = .empty
        assert(converter.availablePipelines().isEmpty)
    }

    static func testExecutePipelineForFilesAndRawImage(tempDir: URL) async throws {
        let (prefs, cleanup) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanup() }

        let imageToJpegPipeline = ConversionPipeline(
            id: "test-exec-img-jpeg",
            name: "Image to JPEG",
            icon: "photo",
            description: "Convert image to JPEG and save",
            supportedSources: [.image],
            steps: [
                .convert(target: .jpeg, saveOutput: true)
            ],
            isEnabled: true
        )
        for p in prefs.pipelines {
            prefs.deletePipeline(id: p.id)
        }
        prefs.addPipeline(imageToJpegPipeline)

        let outFolder = tempDir.appendingPathComponent("out_pipeline")
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let png1 = tempDir.appendingPathComponent("exec_1.png")
        let png2 = tempDir.appendingPathComponent("exec_2.png")
        try createSyntheticPNG(at: png1, width: 32, height: 32)
        try createSyntheticPNG(at: png2, width: 32, height: 32)

        let mockClipboard = MockClipboardManager()
        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)

        // Single file URL
        mockClipboard.stagedContent = .fileURLs([png1])
        let singleResult = try await converter.execute(pipeline: imageToJpegPipeline, destinationFolder: outFolder)
        assert(singleResult.savedOutputURLs.count == 1)
        assert(FileManager.default.fileExists(atPath: singleResult.savedOutputURLs[0].path))
        assert(singleResult.savedOutputURLs[0].pathExtension.lowercased() == "jpg")

        // Multiple file URLs
        mockClipboard.stagedContent = .fileURLs([png1, png2])
        let multiResult = try await converter.execute(pipeline: imageToJpegPipeline, destinationFolder: outFolder)
        assert(multiResult.savedOutputURLs.count == 2)
        assert(multiResult.savedOutputURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        // Raw image data
        let pngData = makeSyntheticPNGData(width: 32, height: 32)
        mockClipboard.stagedContent = .rawImageData(pngData)
        let rawResult = try await converter.execute(pipeline: imageToJpegPipeline, destinationFolder: outFolder)
        assert(rawResult.savedOutputURLs.count == 1)
        assert(FileManager.default.fileExists(atPath: rawResult.savedOutputURLs[0].path))
        assert(!FileManager.default.fileExists(atPath: rawResult.sourceURL.path), "Temp clipboard image must be cleaned up")
    }

    static func testMockClipboardManagerReadContent(tempDir: URL) {
        let mock = MockClipboardManager()
        assert(mock.readContent() == .empty, "Default stagedContent must be .empty")

        let dummyURL = tempDir.appendingPathComponent("dummy.png")
        mock.stagedContent = .fileURLs([dummyURL])
        assert(mock.readContent() == .fileURLs([dummyURL]), "readContent must return staged content")

        mock.reset()
        assert(mock.readContent() == .empty, "reset() must restore stagedContent to .empty")
    }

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
