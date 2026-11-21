import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import LemoninCore

/// End-to-End Integration Tests verifying the entire lemonin conversion lifecycle:
/// File selection -> Preferences -> State Machine -> Geometry -> ConversionEngine -> FileNaming.
struct EndToEndIntegrationTests {
    
    static func runAll() async throws {
        print("  Running EndToEndIntegrationTests...")
        
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_e2e_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        
        let flow1Dir = tempDir.appendingPathComponent("flow_1")
        let flow2Dir = tempDir.appendingPathComponent("flow_2")
        let flow3Dir = tempDir.appendingPathComponent("flow_3")
        let flow4Dir = tempDir.appendingPathComponent("flow_4")
        let flow5Dir = tempDir.appendingPathComponent("flow_5")
        try FileManager.default.createDirectory(at: flow1Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: flow2Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: flow3Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: flow4Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: flow5Dir, withIntermediateDirectories: true)

        try await testFlow1_PNGToPDFPipeline(tempDir: flow1Dir)
        try await testFlow2_JPGToWebPAndPNGPipeline(tempDir: flow2Dir)
        try await testFlow3_DuplicateFilenameCollisionAvoidance(tempDir: flow3Dir)
        try testFlow4_CancelAndDropOutsideCenterHub(tempDir: flow4Dir)
        try await testFlow5_CorruptFileAndErrorHandling(tempDir: flow5Dir)
        
        print("  ✔ EndToEndIntegrationTests passed successfully (5/5 flows).")
    }
    
    // MARK: - Flow 1: PNG -> PDF End-to-End Pipeline
    private static func testFlow1_PNGToPDFPipeline(tempDir: URL) async throws {
        print("    • Flow 1: Drag PNG + Shift -> Drop on PDF -> Verified valid .pdf")
        let sourcePNG = tempDir.appendingPathComponent("e2e_photo.png")
        try createSyntheticPNG(at: sourcePNG, width: 120, height: 120)
        
        // 1. Preferences slice resolution
        let suiteName = "e2e_test_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let testPipes = tempDir.appendingPathComponent("e2e_pipes")
        let testBackups = tempDir.appendingPathComponent("e2e_backups")
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: testPipes, backupsDirectoryURL: testBackups)
        let imageSlices = prefs.enabledSlices(for: .image)
        let sourceExt = sourcePNG.pathExtension.lowercased()
        let availableSlices = imageSlices.filter { target in
            !target.matches(fileExtension: sourceExt)
        }
        assert(availableSlices.contains(.pdf), "Available slices must include .pdf for PNG input")
        
        // 2. Drag session state machine
        var stateMachine = DragSessionStateMachine()
        let centerPoint = CGPoint(x: 250, y: 250)
        stateMachine.handleDragStarted(fileURLs: [sourcePNG], isTriggerActive: true, mouseLocation: centerPoint)
        assert(stateMachine.isOverlayActive, "Overlay must be active on drag + trigger")
        
        // 3. Geometry calculation to locate PDF slice
        guard let pdfIndex = availableSlices.firstIndex(of: .pdf) else {
            fatalError("Expected .pdf in available slices")
        }
        let geometry = RadialMenuGeometry(outerRadius: 140, innerRadius: 40)
        let labelPos = geometry.labelPosition(index: pdfIndex, totalCount: availableSlices.count, center: centerPoint)
        
        stateMachine.handleMouseMoved(to: labelPos, geometry: geometry, sliceCount: availableSlices.count)
        assert(stateMachine.hoveredSliceIndex == pdfIndex, "Hovered slice must match PDF slice index")
        
        // 4. Drop on PDF slice
        stateMachine.handleDrop(target: .pdf)
        if case .converting(let urls, let target) = stateMachine.state {
            assert(urls == [sourcePNG], "Dragged URLs must match source")
            assert(target == .pdf, "Target must be .pdf")
        } else {
            assertionFailure("State must be converting after drop")
        }
        
        // 5. Conversion execution
        let engine = ConversionEngine()
        let outputPDF = try await engine.convert(from: sourcePNG, to: .pdf, destinationFolder: nil)
        
        assert(FileManager.default.fileExists(atPath: outputPDF.path), "Output PDF must exist on disk")
        assert(outputPDF.pathExtension.lowercased() == "pdf", "Output extension must be .pdf")
        
        // 6. Verify valid PDF structure via PDFKit
        guard let pdfDoc = PDFDocument(url: outputPDF) else {
            fatalError("Failed to open generated PDF document")
        }
        assert(pdfDoc.pageCount == 1, "Generated PDF must have exactly 1 page")
        
        stateMachine.finishConverting()
        assert(stateMachine.state == .idle, "State must return to idle after conversion")
    }
    
    // MARK: - Flow 2: JPG -> Image Formats Pipeline
    private static func testFlow2_JPGToWebPAndPNGPipeline(tempDir: URL) async throws {
        print("    • Flow 2: Drag JPG + Shift -> Drop on PNG & TIFF -> Verified output files")
        let sourceJPG = tempDir.appendingPathComponent("e2e_photo.jpg")
        try createSyntheticJPG(at: sourceJPG, width: 80, height: 80)
        
        let engine = ConversionEngine()
        
        // Verify available targets excludes JPG/JPEG aliases
        let targets = engine.availableTargets(for: sourceJPG)
        assert(!targets.contains(.jpeg), "Available targets for JPG must not contain JPEG")
        assert(targets.contains(.png), "Available targets for JPG must contain PNG")
        assert(targets.contains(.tiff), "Available targets for JPG must contain TIFF")
        
        // Convert to PNG
        let outputPNG = try await engine.convert(from: sourceJPG, to: .png, destinationFolder: nil)
        assert(FileManager.default.fileExists(atPath: outputPNG.path), "PNG output must exist")
        assert(outputPNG.pathExtension.lowercased() == "png", "Output extension must be .png")
        
        // Verify PNG can be decoded by ImageIO
        guard let imageSource = CGImageSourceCreateWithURL(outputPNG as CFURL, nil),
              let _ = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            fatalError("Failed to decode generated PNG image")
        }

        // Convert to TIFF
        let outputTIFF = try await engine.convert(from: sourceJPG, to: .tiff, destinationFolder: nil)
        assert(FileManager.default.fileExists(atPath: outputTIFF.path), "TIFF output must exist")
        assert(outputTIFF.pathExtension.lowercased() == "tiff", "Output extension must be .tiff")

        // Convert to WebP and verify valid WebP output
        let outputWebP = try await engine.convert(from: sourceJPG, to: .webp, destinationFolder: nil)
        assert(FileManager.default.fileExists(atPath: outputWebP.path), "WebP output must exist on disk")
        assert(outputWebP.pathExtension.lowercased() == "webp", "Output extension must be .webp")
        let webpData = try Data(contentsOf: outputWebP)
        assert(webpData.count >= 12, "WebP file size must be at least 12 bytes")
        let riff = String(data: webpData[0..<4], encoding: .ascii)
        let webp = String(data: webpData[8..<12], encoding: .ascii)
        assert(riff == "RIFF" && webp == "WEBP", "WebP file must contain valid RIFF/WEBP magic header")
    }
    
    // MARK: - Flow 3: Duplicate Filename Auto-Collision Avoidance
    private static func testFlow3_DuplicateFilenameCollisionAvoidance(tempDir: URL) async throws {
        print("    • Flow 3: Duplicate conversions preserve existing files with (1), (2)")
        let sourcePNG = tempDir.appendingPathComponent("document.png")
        try createSyntheticPNG(at: sourcePNG, width: 64, height: 64)
        
        let engine = ConversionEngine()
        
        // First conversion -> document.pdf
        let firstOutput = try await engine.convert(from: sourcePNG, to: .pdf, destinationFolder: nil)
        assert(firstOutput.lastPathComponent == "document.pdf", "First output must be document.pdf")
        assert(FileManager.default.fileExists(atPath: firstOutput.path))
        
        // Second conversion -> document (1).pdf
        let secondOutput = try await engine.convert(from: sourcePNG, to: .pdf, destinationFolder: nil)
        assert(secondOutput.lastPathComponent == "document (1).pdf", "Second output must be document (1).pdf")
        assert(FileManager.default.fileExists(atPath: secondOutput.path))
        
        // Third conversion -> document (2).pdf
        let thirdOutput = try await engine.convert(from: sourcePNG, to: .pdf, destinationFolder: nil)
        assert(thirdOutput.lastPathComponent == "document (2).pdf", "Third output must be document (2).pdf")
        assert(FileManager.default.fileExists(atPath: thirdOutput.path))
        
        // Verify all 3 files exist simultaneously and have independent valid content
        let count1 = try Data(contentsOf: firstOutput).count
        let count2 = try Data(contentsOf: secondOutput).count
        let count3 = try Data(contentsOf: thirdOutput).count
        assert(count1 > 0 && count2 > 0 && count3 > 0, "All 3 files must have valid data")
    }
    
    // MARK: - Flow 4: Cancel and Drop Outside / Center Hub
    private static func testFlow4_CancelAndDropOutsideCenterHub(tempDir: URL) throws {
        print("    • Flow 4: Center hub hover & cancel does not create spurious files")
        let sourcePNG = tempDir.appendingPathComponent("cancel_sample.png")
        try createSyntheticPNG(at: sourcePNG, width: 64, height: 64)
        
        var stateMachine = DragSessionStateMachine()
        let centerPoint = CGPoint(x: 300, y: 300)
        let geometry = RadialMenuGeometry(outerRadius: 140, innerRadius: 40)
        
        // Start drag session
        stateMachine.handleDragStarted(fileURLs: [sourcePNG], isTriggerActive: true, mouseLocation: centerPoint)
        assert(stateMachine.isOverlayActive)
        
        // Move mouse into Center Hub (radius < 40)
        let mouseInHub = CGPoint(x: centerPoint.x + 10, y: centerPoint.y + 10)
        let hubSlice = geometry.hoveredSliceIndex(at: mouseInHub, center: centerPoint, sliceCount: 4)
        assert(hubSlice == nil, "Center Hub coordinates must return nil hoveredSliceIndex")
        
        stateMachine.handleMouseMoved(to: mouseInHub, geometry: geometry, sliceCount: 4)
        assert(stateMachine.hoveredSliceIndex == nil, "Hovered slice must be nil in center hub")
        
        // User releases trigger keybind while still dragging
        stateMachine.handleTriggerDeactivated()
        assert(!stateMachine.isOverlayActive, "Overlay must dismiss on trigger release")
        assert(stateMachine.state == .draggingWithoutTrigger(fileURLs: [sourcePNG]), "State must transition to draggingWithoutTrigger")
        
        // Drag finishes or cancelled
        stateMachine.cancel()
        assert(stateMachine.state == .idle, "State must be idle after cancel")
        
        // Verify no converted files created in directory
        let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        let pdfs = contents.filter { $0.hasSuffix(".pdf") }
        assert(pdfs.isEmpty, "No PDF should be created on cancelled session")
    }
    
    // MARK: - Flow 5: Corrupt File and Error Handling
    private static func testFlow5_CorruptFileAndErrorHandling(tempDir: URL) async throws {
        print("    • Flow 5: Corrupted file & missing file return ConversionError without crash")
        let corruptPNG = tempDir.appendingPathComponent("corrupted_image.png")
        let garbageBytes = "THIS_IS_DEFINITELY_NOT_A_VALID_PNG_OR_IMAGE_FILE".data(using: .utf8)!
        try garbageBytes.write(to: corruptPNG)
        
        let engine = ConversionEngine()
        
        // Attempt converting corrupted file -> should throw ConversionError.corruptedInputFile
        do {
            _ = try await engine.convert(from: corruptPNG, to: .pdf, destinationFolder: nil)
            assertionFailure("Converting corrupt image must throw an error")
        } catch ConversionError.corruptedInputFile {
            // Expected
        } catch {
            assertionFailure("Expected ConversionError.corruptedInputFile, got \(error)")
        }
        
        // Attempt converting non-existent file
        let missingURL = tempDir.appendingPathComponent("non_existent_file.png")
        do {
            _ = try await engine.convert(from: missingURL, to: .pdf, destinationFolder: nil)
            assertionFailure("Converting missing file must throw sourceFileNotFound")
        } catch ConversionError.sourceFileNotFound {
            // Expected
        } catch {
            assertionFailure("Expected ConversionError.sourceFileNotFound but got \(error)")
        }

        // Attempt converting to a read-only destination folder
        let validPNG = tempDir.appendingPathComponent("valid_source.png")
        try createSyntheticPNG(at: validPNG, width: 64, height: 64)

        let readOnlyDir = tempDir.appendingPathComponent("read_only_folder")
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }

        do {
            _ = try await engine.convert(from: validPNG, to: .pdf, destinationFolder: readOnlyDir)
            assertionFailure("Converting to read-only folder must throw fileWriteFailed")
        } catch ConversionError.fileWriteFailed {
            // Expected
        } catch {
            assertionFailure("Expected ConversionError.fileWriteFailed, got \(error)")
        }
    }
    
    // MARK: - Helpers: Synthetic Image Creation
    private static func createSyntheticPNG(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fatalError("Failed to allocate CGContext")
        }
        
        context.setFillColor(CGColor(red: 1.0, green: 0.85, blue: 0.1, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        
        guard let cgImage = context.makeImage() else {
            fatalError("Failed to make CGImage")
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create destination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
    }
    
    private static func createSyntheticJPG(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            fatalError("Failed to allocate CGContext")
        }
        
        context.setFillColor(CGColor(red: 0.9, green: 0.5, blue: 0.2, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        
        guard let cgImage = context.makeImage() else {
            fatalError("Failed to make CGImage")
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            fatalError("Failed to create destination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
    }
}
