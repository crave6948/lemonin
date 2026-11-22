import Foundation
import SwiftUI
import CoreGraphics
import ImageIO
import PDFKit
import AppKit
import UniformTypeIdentifiers
import LemoninCore
import LemoninApp

/// Comprehensive Unit & Integration Test Suite for Stage 9:
/// Multi-File Batch Conversion & Multi-layer Slices (TC1–TC18).
public struct Stage9MultiFileMultiLayerTests {

    public static func runAll() async throws {
        print("  Running Stage9MultiFileMultiLayerTests (TC1–TC18)...")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_stage9_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        try await testTC1_PDFMultiImageMerge(tempDir: tempDir)
        try await testTC2_PDFImageAndExistingPDFMerge(tempDir: tempDir)
        try await testTC3_PDFMergeErrorCases(tempDir: tempDir)
        try testTC4_FileNamingCombinedSuffix(tempDir: tempDir)
        try testTC5_RadialMenuGeometryMultiLayer()
        try testTC6_DefaultSliceSubOptionsProvider()
        try await testTC7_LemonRadialViewModelDwellLifecycle()
        try await testTC8_ConcentricStyleAInteractionFlow()
        try await testTC9_DrillDownStyleBInteractionFlow()
        try testTC10_AppPreferencesPersistence()
        try await testTC11_MultiFileBatchFastDrop(tempDir: tempDir)
        try testTC12_Swift6ConcurrencyAndSendable()
        try await testTC13_BackSliceDwellNavigationAndCancel()
        try await testTC14_PDFMultiPageAutomaticExtraction(tempDir: tempDir)
        try await testTC15_PipelinesHubAndPagination(tempDir: tempDir)
        try await testTC16_PaginationDwellLifecycleAndDebounce()
        try await testTC17_BackSliceInitialOverlapGuard()
        try await testTC18_RadialStylePreviewChoreography()

        print("  ✔ Stage9MultiFileMultiLayerTests passed (18/18 test cases).")
    }

    // MARK: - Helpers

    private static func createSyntheticImage(at url: URL, format: UTType, width: Int = 32, height: Int = 32) throws {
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
            fatalError("Failed to create CGContext for synthetic test image")
        }

        context.setFillColor(CGColor(red: 0.9, green: 0.8, blue: 0.2, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage() else {
            fatalError("Failed to create CGImage")
        }

        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.identifier as CFString, 1, nil) else {
            fatalError("Failed to create CGImageDestination for \(url.lastPathComponent)")
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize image at \(url.path)")
        }
    }

    private static func createSyntheticPDF(at url: URL, pageCount: Int) throws {
        let pdfDoc = PDFDocument()
        for i in 0..<pageCount {
            let pageRect = NSRect(x: 0, y: 0, width: 200, height: 200)
            let image = NSImage(size: pageRect.size)
            image.lockFocus()
            NSColor(calibratedRed: 0.1 * Double(i + 1), green: 0.7, blue: 0.3, alpha: 1.0).setFill()
            pageRect.fill()
            image.unlockFocus()

            if let page = PDFPage(image: image) {
                pdfDoc.insert(page, at: i)
            }
        }
        guard pdfDoc.write(to: url) else {
            fatalError("Failed to write synthetic PDF to \(url.path)")
        }
    }

    // MARK: - TC1: PDF Multi-Image Merge
    private static func testTC1_PDFMultiImageMerge(tempDir: URL) async throws {
        let pngURL = tempDir.appendingPathComponent("img1.png")
        let jpgURL = tempDir.appendingPathComponent("img2.jpg")
        let webpURL = tempDir.appendingPathComponent("img3.webp")

        try createSyntheticImage(at: pngURL, format: .png)
        try createSyntheticImage(at: jpgURL, format: .jpeg)
        // WebP can be created via ImageConverter or synthetic PNG/TIFF
        let imageConverter = ImageConverter()
        _ = try await imageConverter.convert(from: pngURL, to: .webp, destinationFolder: tempDir)
        try FileManager.default.moveItem(at: tempDir.appendingPathComponent("img1.webp"), to: webpURL)

        let converter = PDFConverter()
        let mergedURL = try await converter.mergeToPDF(sourceURLs: [pngURL, jpgURL, webpURL], destinationFolder: tempDir)

        assert(FileManager.default.fileExists(atPath: mergedURL.path), "Merged PDF must exist on disk")
        assert(mergedURL.lastPathComponent.contains("_combined.pdf"), "Merged PDF should contain '_combined.pdf', got \(mergedURL.lastPathComponent)")

        guard let doc = PDFDocument(url: mergedURL) else {
            fatalError("Failed to open merged PDF")
        }
        assert(doc.pageCount == 3, "Expected 3 pages in merged PDF, got \(doc.pageCount)")
        print("    TC1: PDF Multi-Image Merge passed (3 pages verified).")
    }

    // MARK: - TC2: PDF Image & Existing PDF Merge
    private static func testTC2_PDFImageAndExistingPDFMerge(tempDir: URL) async throws {
        let imgURL = tempDir.appendingPathComponent("page_one.png")
        let pdfURL = tempDir.appendingPathComponent("pages_two_three.pdf")

        try createSyntheticImage(at: imgURL, format: .png)
        try createSyntheticPDF(at: pdfURL, pageCount: 2)

        let converter = PDFConverter()
        let mergedURL = try await converter.mergeToPDF(sourceURLs: [imgURL, pdfURL], destinationFolder: tempDir)

        guard let doc = PDFDocument(url: mergedURL) else {
            fatalError("Failed to open merged PDF")
        }
        assert(doc.pageCount == 3, "Expected 1 + 2 = 3 pages in master PDF, got \(doc.pageCount)")
        print("    TC2: PDF Image & Existing PDF Merge passed.")
    }

    // MARK: - TC3: PDF Merge Error Cases
    private static func testTC3_PDFMergeErrorCases(tempDir: URL) async throws {
        let converter = PDFConverter()

        // 1. Empty array
        do {
            _ = try await converter.mergeToPDF(sourceURLs: [], destinationFolder: tempDir)
            fatalError("Expected unsupportedConversion error for empty sources")
        } catch let err as ConversionError {
            assert(err == .unsupportedConversion(from: .unknown, to: .pdf), "Expected unsupportedConversion error")
        }

        // 2. Non-existent file
        let missingURL = tempDir.appendingPathComponent("does_not_exist.png")
        do {
            _ = try await converter.mergeToPDF(sourceURLs: [missingURL], destinationFolder: tempDir)
            fatalError("Expected sourceFileNotFound error")
        } catch let err as ConversionError {
            assert(err == .sourceFileNotFound(missingURL), "Expected sourceFileNotFound error")
        }

        // 3. Unwritable folder check
        let unwritableDir = tempDir.appendingPathComponent("unwritable_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: unwritableDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: unwritableDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unwritableDir.path)
        }

        let validImg = tempDir.appendingPathComponent("valid.png")
        if !FileManager.default.fileExists(atPath: validImg.path) {
            try createSyntheticImage(at: validImg, format: .png)
        }

        if !FileManager.default.isWritableFile(atPath: unwritableDir.path) {
            do {
                _ = try await converter.mergeToPDF(sourceURLs: [validImg], destinationFolder: unwritableDir)
                fatalError("Expected destinationNotWritable error")
            } catch let err as ConversionError {
                switch err {
                case .destinationNotWritable(let folder):
                    assert(
                        folder.path == unwritableDir.path ||
                        folder.resolvingSymlinksInPath().path == unwritableDir.resolvingSymlinksInPath().path,
                        "Expected unwritable dir, got \(folder.path) vs \(unwritableDir.path)"
                    )
                default:
                    fatalError("Expected destinationNotWritable error, got \(err)")
                }
            }
        }
        print("    TC3: PDF Merge Error Cases passed.")
    }

    // MARK: - TC4: FileNaming Combined Suffix Handling
    private static func testTC4_FileNamingCombinedSuffix(tempDir: URL) throws {
        let sourceURL = tempDir.appendingPathComponent("document.png")

        let firstDest = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: "pdf",
            in: tempDir,
            suffix: "_combined"
        )
        assert(firstDest.lastPathComponent == "document_combined.pdf", "Expected document_combined.pdf, got \(firstDest.lastPathComponent)")

        // Simulate file existing on disk
        try "test".write(to: firstDest, atomically: true, encoding: .utf8)

        let secondDest = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: "pdf",
            in: tempDir,
            suffix: "_combined"
        )
        assert(secondDest.lastPathComponent == "document_combined (1).pdf", "Expected collision suffix (1), got \(secondDest.lastPathComponent)")
        print("    TC4: FileNaming Combined Suffix Handling passed.")
    }

    // MARK: - TC5: RadialMenuGeometry Multi-Layer Calculations
    private static func testTC5_RadialMenuGeometryMultiLayer() throws {
        let geometry = RadialMenuGeometry()

        // 1. Concentric Sub-slice angles for 2 sub-slices under parent index 0 of 4
        let sub0 = geometry.concentricSubSliceAngles(parentIndex: 0, parentTotalCount: 4, subIndex: 0, subTotalCount: 2)
        let sub1 = geometry.concentricSubSliceAngles(parentIndex: 0, parentTotalCount: 4, subIndex: 1, subTotalCount: 2)

        assert(sub0.startDegrees < sub0.endDegrees, "sub0 start < end")
        assert(sub1.startDegrees < sub1.endDegrees, "sub1 start < end")
        assert(sub0.endDegrees < sub1.startDegrees, "sub0 must precede sub1 with gap")

        // 2. Hit-testing concentric outer ring
        let center = CGPoint(x: 190, y: 190)
        // Parent index 0 spans -90 to 0 degrees (North-East quadrant). Mid angle ~ -45 degrees.
        // Outer radius band is 116.0 to 168.0. Test radius 140.0.
        let rad = (-45.0 * .pi) / 180.0
        let testPoint = CGPoint(x: center.x + CGFloat(140.0 * cos(rad)), y: center.y + CGFloat(140.0 * sin(rad)))

        let hitSub = geometry.hoveredConcentricSubSliceIndex(
            at: testPoint,
            center: center,
            parentIndex: 0,
            parentTotalCount: 4,
            subTotalCount: 2
        )
        assert(hitSub != nil, "Outer point in sector must hit concentric sub-slice")

        // Point outside outer ring (> 188 pt) must return nil
        let farPoint = CGPoint(x: center.x + 220, y: center.y)
        assert(geometry.hoveredConcentricSubSliceIndex(
            at: farPoint,
            center: center,
            parentIndex: 0,
            parentTotalCount: 4,
            subTotalCount: 2
        ) == nil, "Far point must return nil")
        print("    TC5: RadialMenuGeometry Multi-Layer Calculations passed.")
    }

    // MARK: - TC6: DefaultSliceSubOptionsProvider Logic
    private static func testTC6_DefaultSliceSubOptionsProvider() throws {
        let provider = DefaultSliceSubOptionsProvider()

        let dummyURL1 = URL(fileURLWithPath: "/tmp/a.png")
        let dummyURL2 = URL(fileURLWithPath: "/tmp/b.png")

        // Single file: no sub-options
        let singleOptions = provider.subOptions(for: .format(.pdf), sourceURLs: [dummyURL1])
        assert(singleOptions.isEmpty, "Single file should have no sub-options")

        // Multi files + PDF: gives [pdfSingle, pdfMerge]
        let multiPDFOptions = provider.subOptions(for: .format(.pdf), sourceURLs: [dummyURL1, dummyURL2])
        assert(multiPDFOptions.count == 2, "Expected 2 options for PDF multi-file")
        assert(multiPDFOptions[0] == .pdfSingle, "First option must be 1/pdf")
        assert(multiPDFOptions[1] == .pdfMerge, "Second option must be All/pdf")

        // Multi files + PNG: empty
        let multiPNGOptions = provider.subOptions(for: .format(.png), sourceURLs: [dummyURL1, dummyURL2])
        assert(multiPNGOptions.isEmpty, "PNG currently has no sub-options")
        print("    TC6: DefaultSliceSubOptionsProvider Logic passed.")
    }

    // MARK: - TC7: LemonRadialViewModel Dwell Timer Lifecycle
    @MainActor
    private static func testTC7_LemonRadialViewModelDwellLifecycle() async throws {
        let vm = LemonRadialViewModel(dwellDuration: 0.05) // Fast 50ms for tests
        let geometry = RadialMenuGeometry()
        let items: [LemonSliceItem] = [.format(.pdf), .format(.png), .format(.jpeg)]
        let center = CGPoint(x: 190, y: 190)
        let sourceURLs = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.png")]

        // 1. Hover on PDF (index 0) and immediately cancel before dwell triggers
        let rad = (-45.0 * .pi) / 180.0
        let pdfPoint = CGPoint(x: center.x + CGFloat(70.0 * cos(rad)), y: center.y + CGFloat(70.0 * sin(rad)))

        vm.updateCursor(at: pdfPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.hoveredIndex == 0, "Hovered index should be 0 (PDF)")
        assert(vm.navigationLevel == .main, "Should still be in main level immediately")

        // Immediately move out to cancel
        vm.updateCursor(at: CGPoint(x: center.x, y: center.y), center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.hoveredIndex == nil, "Hovered index should be nil")
        try await Task.sleep(nanoseconds: 70_000_000)
        assert(vm.navigationLevel == .main, "Navigation level must remain .main after cancellation")

        // 2. Hover and let Dwell fire
        vm.updateCursor(at: pdfPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        try await Task.sleep(nanoseconds: 80_000_000)

        guard case .subLayer(let pIdx, _, let subOptions, _, _) = vm.navigationLevel else {
            fatalError("Expected .subLayer after dwelling 80ms, got \(vm.navigationLevel)")
        }
        assert(pIdx == 0, "Parent index should be 0")
        assert(subOptions.count == 2, "Expected 2 subOptions")
        print("    TC7: LemonRadialViewModel Dwell Timer Lifecycle passed.")
    }

    // MARK: - TC8: Concentric Style A Interaction Flow
    @MainActor
    private static func testTC8_ConcentricStyleAInteractionFlow() async throws {
        let vm = LemonRadialViewModel(radialStyle: .concentric)
        let geometry = RadialMenuGeometry()
        let items: [LemonSliceItem] = [.format(.pdf), .format(.png), .format(.jpeg), .format(.webp)]
        let center = CGPoint(x: 190, y: 190)
        let sourceURLs = [URL(fileURLWithPath: "/tmp/1.png"), URL(fileURLWithPath: "/tmp/2.png")]

        // Activate subLayer directly
        vm.activateSubLayer(parentIndex: 0, parentItem: items[0], options: [.pdfSingle, .pdfMerge])

        // Move cursor to outer concentric ring
        let rad = (-60.0 * .pi) / 180.0
        let outerPoint = CGPoint(x: center.x + CGFloat(140.0 * cos(rad)), y: center.y + CGFloat(140.0 * sin(rad)))

        vm.updateCursor(at: outerPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.hoveredSubIndex != nil, "hoveredSubIndex should not be nil in outer ring")

        // Move cursor back inside to another slice (e.g. South quadrant, index 2)
        let innerOtherPoint = CGPoint(x: center.x, y: center.y + 70.0)
        vm.updateCursor(at: innerOtherPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.navigationLevel == .main, "Should reset back to .main level when moving to another inner slice")
        print("    TC8: Concentric Style A Interaction Flow passed.")
    }

    // MARK: - TC9: Drill-down Style B Interaction Flow & Back Slice
    @MainActor
    private static func testTC9_DrillDownStyleBInteractionFlow() async throws {
        let vm = LemonRadialViewModel(radialStyle: .drillDown)
        let geometry = RadialMenuGeometry()
        let subOptions: [SubSliceOption] = [.pdfSingle, .pdfMerge]
        let center = CGPoint(x: 190, y: 190)

        vm.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: subOptions)
        guard case .subLayer = vm.navigationLevel else {
            fatalError("Must be in subLayer")
        }

        // In drill-down, total slices = 3 (0: 1/pdf, 1: All/pdf, 2: Back)
        // Slice 2 spans 150 to 270 degrees (West/North-West quadrant). Test at (-150 degrees).
        let backRad = (150.0 * .pi) / 180.0
        let backPoint = CGPoint(x: center.x + CGFloat(70.0 * cos(backRad)), y: center.y + CGFloat(70.0 * sin(backRad)))

        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: [.format(.pdf)], sourceURLs: [])
        assert(vm.hoveredSubIndex == 2, "Back slice index should be 2")

        // Navigate back
        vm.navigateBackToMain()
        assert(vm.navigationLevel == .main, "Should navigate back to .main")
        print("    TC9: Drill-down Style B Interaction Flow & Back Slice passed.")
    }

    // MARK: - TC10: AppPreferences Persistence for RadialMenuStyle
    private static func testTC10_AppPreferencesPersistence() throws {
        let suiteName = "test_pref_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let testPipes = FileManager.default.temporaryDirectory.appendingPathComponent("stage9_tc10_pipes_\(UUID().uuidString)")
        let testBackups = FileManager.default.temporaryDirectory.appendingPathComponent("stage9_tc10_backups_\(UUID().uuidString)")
        defer {
            defaults.removeSuite(named: suiteName)
            try? FileManager.default.removeItem(at: testPipes)
            try? FileManager.default.removeItem(at: testBackups)
        }

        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: testPipes, backupsDirectoryURL: testBackups)
        assert(prefs.radialMenuStyle == .concentric, "Default style should be .concentric")

        prefs.radialMenuStyle = .drillDown
        assert(prefs.radialMenuStyle == .drillDown, "Should persist .drillDown")

        prefs.resetToDefaults()
        assert(prefs.radialMenuStyle == .concentric, "Reset should revert to .concentric")
        print("    TC10: AppPreferences Persistence for RadialMenuStyle passed.")
    }

    // MARK: - TC11: Multi-File Batch Fast Drop (< 1.0s) Execution
    private static func testTC11_MultiFileBatchFastDrop(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let file1 = tempDir.appendingPathComponent("batch1.png")
        let file2 = tempDir.appendingPathComponent("batch2.png")
        try createSyntheticImage(at: file1, format: .png)
        try createSyntheticImage(at: file2, format: .png)

        // Fast drop 1:1 separate conversion simulation
        let urls = [file1, file2]
        var convertedOutputs: [URL] = []
        for url in urls {
            let out = try await engine.convert(from: url, to: .pdf, destinationFolder: tempDir)
            convertedOutputs.append(out)
        }

        assert(convertedOutputs.count == 2, "Expected 2 output files")
        for out in convertedOutputs {
            assert(FileManager.default.fileExists(atPath: out.path), "Output file must exist on disk: \(out.path)")
        }
        print("    TC11: Multi-File Batch Fast Drop Execution passed.")
    }

    // MARK: - TC12: Swift 6 Concurrency & Sendable Verification
    private static func testTC12_Swift6ConcurrencyAndSendable() throws {
        func verifySendable<T: Sendable>(_ value: T) {}

        let style: RadialMenuStyle = .concentric
        let action: SubSliceAction = .mergePDF
        let option: SubSliceOption = .pdfMerge
        let provider: SliceSubOptionsProvider = DefaultSliceSubOptionsProvider()
        let level: RadialNavigationLevel = .main

        verifySendable(style)
        verifySendable(action)
        verifySendable(option)
        verifySendable(provider)
        verifySendable(level)

        print("    TC12: Swift 6 Concurrency & Sendable Verification passed.")
    }

    // MARK: - TC13: Back Slice 0.5s Dwell Navigation & Cancellation
    @MainActor
    private static func testTC13_BackSliceDwellNavigationAndCancel() async throws {
        let vm = LemonRadialViewModel(backDwellDuration: 0.05, radialStyle: .drillDown)
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)
        let subOptions: [SubSliceOption] = [.pdfSingle, .pdfMerge]
        let items: [LemonSliceItem] = [.format(.pdf)]

        vm.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: subOptions, pageIndex: 0, totalPages: 1)
        guard case .subLayer = vm.navigationLevel else {
            fatalError("Must be in subLayer")
        }

        // Move to safe area (Center Hub) first to re-arm back dwell
        let safePoint = CGPoint(x: center.x, y: center.y) // Center Hub (Display-Only)
        vm.updateCursor(at: safePoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.backDwellArmed == true, "Moving away from Back slice arms back dwell")

        // Back slice in drill-down (index 2 for 2 sub-options)
        let backRad = (150.0 * .pi) / 180.0
        let backPoint = CGPoint(x: center.x + CGFloat(70.0 * cos(backRad)), y: center.y + CGFloat(70.0 * sin(backRad)))

        // 1. Move to Back slice for 20ms and exit -> Timer must be cancelled
        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 2, "Back slice should be hovered")
        try await Task.sleep(nanoseconds: 20_000_000)

        // Move away from Back slice to Center Hub before 50ms dwell completes
        vm.updateCursor(at: safePoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == nil, "Hovered sub index must be nil in center hub")
        try await Task.sleep(nanoseconds: 60_000_000)
        guard case .subLayer = vm.navigationLevel else {
            fatalError("Navigation level must remain .subLayer when cursor moved out before dwell")
        }

        // 2. Move to Back slice and dwell full 50ms -> Returns to .main
        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 2, "Back slice hovered again")
        try await Task.sleep(nanoseconds: 70_000_000)
        assert(vm.navigationLevel == .main, "Dwell timer should trigger navigateBackToMain() to .main")
        print("    TC13: Back Slice 0.5s Dwell Navigation & Cancellation passed.")
    }

    // MARK: - TC14: PDF Multi-page Automatic Extraction
    private static func testTC14_PDFMultiPageAutomaticExtraction(tempDir: URL) async throws {
        let converter = PDFConverter()
        let engine = ConversionEngine()

        // 1. Multi-page PDF (3 pages)
        let pdf3URL = tempDir.appendingPathComponent("document3p.pdf")
        try createSyntheticPDF(at: pdf3URL, pageCount: 3)

        let extractedURLs = try await converter.convertPDFToImages(sourceURL: pdf3URL, target: .png, destinationFolder: tempDir)
        assert(extractedURLs.count == 3, "Expected 3 extracted page images, got \(extractedURLs.count)")
        assert(extractedURLs[0].lastPathComponent == "document3p_1.png", "Expected document3p_1.png, got \(extractedURLs[0].lastPathComponent)")
        assert(extractedURLs[1].lastPathComponent == "document3p_2.png", "Expected document3p_2.png, got \(extractedURLs[1].lastPathComponent)")
        assert(extractedURLs[2].lastPathComponent == "document3p_3.png", "Expected document3p_3.png, got \(extractedURLs[2].lastPathComponent)")

        for url in extractedURLs {
            assert(FileManager.default.fileExists(atPath: url.path), "Extracted file must exist: \(url.path)")
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
                fatalError("Corrupted extracted image file at \(url.path)")
            }
        }

        // Backward compatibility: convert(...) returns URL of first page
        let firstPageURL = try await converter.convert(from: pdf3URL, to: .png, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: firstPageURL.path), "First page file must exist")
        assert(firstPageURL.lastPathComponent.contains("document3p"), "Filename must match base name")

        // 2. Single-page PDF (1 page) -> No page suffix
        let pdf1URL = tempDir.appendingPathComponent("singlepage.pdf")
        try createSyntheticPDF(at: pdf1URL, pageCount: 1)

        let singleURLs = try await engine.convertPDFToImages(sourceURL: pdf1URL, target: .png, destinationFolder: tempDir)
        assert(singleURLs.count == 1, "Expected exactly 1 extracted image")
        assert(singleURLs[0].lastPathComponent == "singlepage.png", "Single page should be named singlepage.png without _1 suffix, got \(singleURLs[0].lastPathComponent)")

        // 3. Cancellation test
        let cancelTask = Task {
            try await converter.convertPDFToImages(sourceURL: pdf3URL, target: .png, destinationFolder: tempDir)
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
        } catch is CancellationError {
            // Expected
        } catch {
            // Early return or cancellation caught
        }

        print("    TC14: PDF Multi-page Automatic Extraction passed (1-page & 3-page verified).")
    }

    // MARK: - TC15: Pipelines Hub Slice & Sub-layer Pagination
    @MainActor
    private static func testTC15_PipelinesHubAndPagination(tempDir: URL) async throws {
        // Create 6 dummy pipelines
        let pipelines = (1...6).map { i in
            ConversionPipeline(
                id: "pipeline-\(i)",
                name: "Pipeline \(i)",
                icon: "gearshape",
                description: "Test pipeline \(i)",
                supportedSources: [.image],
                steps: [],
                isEnabled: true
            )
        }

        // 1. Hub slice item verification
        let hubItem = LemonSliceItem.pipelinesHub(count: pipelines.count)
        assert(hubItem.id == "hub_pipelines", "Hub slice id must be hub_pipelines")
        assert(hubItem.displayName == "Pipelines (6)", "Hub slice title must show count: Pipelines (6)")

        // 2. DefaultSliceSubOptionsProvider pagination logic
        let provider = DefaultSliceSubOptionsProvider(pipelines: pipelines)

        // Page 0 (items 0..<4 + next button)
        let (page0Options, totalPages0) = provider.subOptions(for: hubItem, sourceURLs: [], pageIndex: 0, pageSize: 4)
        assert(totalPages0 == 2, "Expected 2 total pages for 6 items with page size 4, got \(totalPages0)")
        assert(page0Options.count == 5, "Page 0 should have 4 pipelines + Next button = 5, got \(page0Options.count)")
        assert(page0Options.last?.action == SubSliceAction.nextPage, "Last item of page 0 should be .nextPage")

        // Page 1 (prev button + items 4..<6)
        let (page1Options, totalPages1) = provider.subOptions(for: hubItem, sourceURLs: [], pageIndex: 1, pageSize: 4)
        assert(totalPages1 == 2, "Total pages should remain 2")
        assert(page1Options.count == 3, "Page 1 should have Prev button + 2 pipelines = 3, got \(page1Options.count)")
        assert(page1Options.first?.action == SubSliceAction.previousPage, "First item of page 1 should be .previousPage")

        // 3. ViewModel Pagination State Machine
        let vm = LemonRadialViewModel(subOptionsProvider: provider)
        vm.activateSubLayer(parentIndex: 0, parentItem: hubItem, options: page0Options, pageIndex: 0, totalPages: 2)

        // Navigate forward
        vm.changePage(delta: 1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        guard case .subLayer(_, _, let newOptions, let pageIdx, let totalP) = vm.navigationLevel else {
            fatalError("Must remain in subLayer")
        }
        assert(pageIdx == 1, "Page index must be 1 after moving forward")
        assert(totalP == 2, "Total pages must be 2")
        assert(newOptions.count == 3, "Page 1 options count should be 3")

        // Try navigating past end -> should stay at page 1
        vm.changePage(delta: 1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        if case .subLayer(_, _, _, let pIdx, _) = vm.navigationLevel {
            assert(pIdx == 1, "Page index must remain 1 when out of upper bound")
        }

        // Navigate backward
        vm.changePage(delta: -1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        if case .subLayer(_, _, let p0Opts, let pIdx, _) = vm.navigationLevel {
            assert(pIdx == 0, "Page index must return to 0")
            assert(p0Opts.count == 5, "Page 0 options count should be 5")
        }

        // Try navigating before start -> should stay at page 0
        vm.changePage(delta: -1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        if case .subLayer(_, _, _, let pIdx, _) = vm.navigationLevel {
            assert(pIdx == 0, "Page index must remain 0 when out of lower bound")
        }

        print("    TC15: Pipelines Hub Slice & Sub-layer Pagination passed.")
    }

    // MARK: - TC16: Pagination Dwell Timer Lifecycle & Anti-Repeat Protection
    @MainActor
    private static func testTC16_PaginationDwellLifecycleAndDebounce() async throws {
        // Create 6 dummy pipelines
        let pipelines = (1...6).map { i in
            ConversionPipeline(
                id: "pipeline-\(i)",
                name: "Pipeline \(i)",
                icon: "gearshape",
                description: "Test pipeline \(i)",
                supportedSources: [.image],
                steps: [],
                isEnabled: true
            )
        }
        let provider = DefaultSliceSubOptionsProvider(pipelines: pipelines)
        let hubItem = LemonSliceItem.pipelinesHub(count: pipelines.count)
        let (page0Options, totalPages0) = provider.subOptions(for: hubItem, sourceURLs: [], pageIndex: 0, pageSize: 4)

        // Drill-down style: total slices = page0Options.count (5) + 1 (Back) = 6 slices
        let vm = LemonRadialViewModel(
            paginationDwellDuration: 0.05,
            radialStyle: .drillDown,
            subOptionsProvider: provider
        )
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)
        let items: [LemonSliceItem] = [hubItem]

        vm.activateSubLayer(parentIndex: 0, parentItem: hubItem, options: page0Options, pageIndex: 0, totalPages: totalPages0)
        assert(vm.paginationDwellArmed == true, "Pagination dwell must be armed initially")

        // In Page 0 (6 slices total: index 0..3 pipelines, index 4 Next, index 5 Back):
        let nextPoint = geometry.labelPosition(index: 4, totalCount: 6, center: center)
        let safePoint = CGPoint(x: center.x, y: center.y)

        // 1. Cancel on Exit: Hover on Next for 20ms (< 50ms) and exit -> Timer cancelled, pageIndex remains 0
        vm.updateCursor(at: nextPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 4, "Next slice should be hovered")
        try await Task.sleep(nanoseconds: 20_000_000)

        // Move away to Center Hub before 50ms dwell completes
        vm.updateCursor(at: safePoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == nil, "Hovered sub index must be nil in center hub")
        try await Task.sleep(nanoseconds: 60_000_000)

        guard case .subLayer(_, _, _, let pIdx0, _) = vm.navigationLevel else {
            fatalError("Must remain in subLayer")
        }
        assert(pIdx0 == 0, "Page index must remain 0 after cancelled dwell")

        // 2. Dwell Trigger: Hover on Next for 70ms (> 50ms) -> Automatically advances to page 1
        vm.updateCursor(at: nextPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 4, "Next slice hovered again")
        try await Task.sleep(nanoseconds: 70_000_000)

        guard case .subLayer(_, _, _, let pIdx1, let totalP1) = vm.navigationLevel else {
            fatalError("Must remain in subLayer after dwell page change")
        }
        assert(pIdx1 == 1, "Page index must advance to 1")
        assert(totalP1 == 2, "Total pages must remain 2")
        assert(vm.paginationDwellArmed == false, "Pagination dwell must be disarmed after firing (Anti-Repeat)")

        // 3. One-shot Anti-Repeat Debounce: Mouse stays still on same coordinates for 100ms -> Still on page 1
        try await Task.sleep(nanoseconds: 100_000_000)
        if case .subLayer(_, _, _, let pIdxStill1, _) = vm.navigationLevel {
            assert(pIdxStill1 == 1, "Must not repeatedly trigger page change while mouse stays still")
        }

        // 4. Re-arm & Navigate Backward:
        // Move to safe area (Center Hub) to re-arm pagination dwell
        vm.updateCursor(at: safePoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.paginationDwellArmed == true, "Moving out of slice must re-arm pagination dwell")

        // In Page 1, p1Options has 3 items: [.previousPage, Pipe 5, Pipe 6]
        // Total slices in drillDown = 3 + 1 (Back) = 4 slices
        // index 0: Prev button (action: .previousPage)
        let prevPoint = geometry.labelPosition(index: 0, totalCount: 4, center: center)
        vm.updateCursor(at: prevPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 0, "Prev slice hovered")
        try await Task.sleep(nanoseconds: 70_000_000)

        guard case .subLayer(_, _, _, let pIdxBack0, _) = vm.navigationLevel else {
            fatalError("Must remain in subLayer")
        }
        assert(pIdxBack0 == 0, "Dwell on Prev must return to page 0")

        print("    TC16: Pagination Dwell Timer Lifecycle & Anti-Repeat Protection passed.")
    }

    // MARK: - TC17: Back Slice Initial Overlap Guard
    @MainActor
    private static func testTC17_BackSliceInitialOverlapGuard() async throws {
        let vm = LemonRadialViewModel(backDwellDuration: 0.05, radialStyle: .drillDown)
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)
        let subOptions: [SubSliceOption] = [.pdfSingle, .pdfMerge]
        let items: [LemonSliceItem] = [.format(.pdf)]

        // Activate SubLayer -> Must initialize backDwellArmed = false
        vm.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: subOptions, pageIndex: 0, totalPages: 1)
        guard case .subLayer = vm.navigationLevel else {
            fatalError("Must be in subLayer")
        }
        assert(vm.backDwellArmed == false, "backDwellArmed must be false immediately after activateSubLayer")

        // In DrillDown with 2 subOptions, Back slice is at index 2 (totalCount = 3)
        let backPoint = geometry.labelPosition(index: 2, totalCount: 3, center: center)

        // 1. Initial Overlap: Cursor lands on Back slice immediately
        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 2, "Back slice should be hovered")
        assert(vm.backDwellArmed == false, "backDwellArmed must remain false while cursor stays on initial Back slice")

        // Dwell longer than backDwellDuration (80ms > 50ms)
        try await Task.sleep(nanoseconds: 80_000_000)
        guard case .subLayer = vm.navigationLevel else {
            fatalError("Guard Failed: SubLayer accidentally navigated back to main wheel while disarmed!")
        }

        // 2. Move away from Back slice to another option (slice 0: .pdfSingle) -> Re-arm!
        let slice0Point = geometry.labelPosition(index: 0, totalCount: 3, center: center)
        vm.updateCursor(at: slice0Point, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 0, "Slice 0 hovered")
        assert(vm.backDwellArmed == true, "Moving to another slice must re-arm backDwellArmed to true")

        // 3. Move back to Back slice and dwell full 50ms (wait 70ms) -> Now triggers navigation back!
        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 2, "Back slice hovered again")
        try await Task.sleep(nanoseconds: 70_000_000)
        assert(vm.navigationLevel == .main, "Re-armed Back dwell must trigger navigateBackToMain() to .main")

        print("    TC17: Back Slice Initial Overlap Guard passed.")
    }

    // MARK: - TC18: Settings Radial Style Preview Choreography & Binding
    @MainActor
    private static func testTC18_RadialStylePreviewChoreography() throws {
        let controller = RadialStylePreviewController()
        let geometry = controller.geometry
        let center = RadialStylePreviewController.previewCenter
        let expectedSubLevel: RadialNavigationLevel = .subLayer(
            parentIndex: 0,
            parentItem: .format(.pdf),
            subOptions: [.pdfSingle, .pdfMerge],
            pageIndex: 0,
            totalPages: 1
        )

        func assertPoint(_ actual: CGPoint, matches expected: CGPoint, label: String) {
            assert(
                abs(actual.x - expected.x) < 0.01 && abs(actual.y - expected.y) < 0.01,
                "\(label): expected \(expected), got \(actual)"
            )
        }

        // Step 0: Main layer, parent slice 0 (PDF) hovered
        controller.applyStep(0)
        assert(controller.currentStep == 0, "Step must be 0")
        assert(controller.concentricViewModel.navigationLevel == .main, "Concentric must start on .main")
        assert(controller.drillDownViewModel.navigationLevel == .main, "Drill-down must start on .main")
        assert(controller.concentricViewModel.hoveredIndex == 0, "Concentric hoveredIndex must be 0")
        assert(controller.drillDownViewModel.hoveredIndex == 0, "Drill-down hoveredIndex must be 0")
        assert(controller.concentricViewModel.hoveredSubIndex == nil, "Concentric hoveredSubIndex must be nil")
        assert(controller.drillDownViewModel.hoveredSubIndex == nil, "Drill-down hoveredSubIndex must be nil")
        let expectedStep0Pos = geometry.labelPosition(index: 0, totalCount: 6, center: center)
        assertPoint(controller.concentricCursorPosition, matches: expectedStep0Pos, label: "Step 0 concentric cursor")
        assertPoint(controller.drillDownCursorPosition, matches: expectedStep0Pos, label: "Step 0 drill-down cursor")

        // Step 1: Sub-layer activated, hoveredSubIndex nil
        controller.applyStep(1)
        assert(controller.currentStep == 1, "Step must be 1")
        assert(controller.concentricViewModel.navigationLevel == expectedSubLevel, "Concentric must enter subLayer")
        assert(controller.drillDownViewModel.navigationLevel == expectedSubLevel, "Drill-down must enter subLayer")
        assert(controller.concentricViewModel.hoveredIndex == 0, "Concentric hoveredIndex must remain 0")
        assert(controller.drillDownViewModel.hoveredIndex == 0, "Drill-down hoveredIndex must remain 0")
        assert(controller.concentricViewModel.hoveredSubIndex == nil, "Step 1 concentric hoveredSubIndex must be nil")
        assert(controller.drillDownViewModel.hoveredSubIndex == nil, "Step 1 drill-down hoveredSubIndex must be nil")

        // Step 2: Hover sub-option 0 (1/pdf)
        controller.applyStep(2)
        assert(controller.currentStep == 2, "Step must be 2")
        assert(controller.concentricViewModel.hoveredSubIndex == 0, "Step 2 concentric hoveredSubIndex must be 0")
        assert(controller.drillDownViewModel.hoveredSubIndex == 0, "Step 2 drill-down hoveredSubIndex must be 0")
        assertPoint(
            controller.concentricCursorPosition,
            matches: geometry.concentricSubLabelPosition(parentIndex: 0, parentTotalCount: 6, subIndex: 0, subTotalCount: 2, center: center),
            label: "Step 2 concentric cursor"
        )
        assertPoint(
            controller.drillDownCursorPosition,
            matches: geometry.labelPosition(index: 0, totalCount: 3, center: center),
            label: "Step 2 drill-down cursor"
        )

        // Step 3: Hover sub-option 1 (All/pdf)
        controller.applyStep(3)
        assert(controller.currentStep == 3, "Step must be 3")
        assert(controller.concentricViewModel.hoveredSubIndex == 1, "Step 3 concentric hoveredSubIndex must be 1")
        assert(controller.drillDownViewModel.hoveredSubIndex == 1, "Step 3 drill-down hoveredSubIndex must be 1")
        assertPoint(
            controller.concentricCursorPosition,
            matches: geometry.concentricSubLabelPosition(parentIndex: 0, parentTotalCount: 6, subIndex: 1, subTotalCount: 2, center: center),
            label: "Step 3 concentric cursor"
        )
        assertPoint(
            controller.drillDownCursorPosition,
            matches: geometry.labelPosition(index: 1, totalCount: 3, center: center),
            label: "Step 3 drill-down cursor"
        )

        // Step 4: Concentric stays on sub-option 1; Drill-down hovers Back slice (index 2)
        controller.applyStep(4)
        assert(controller.currentStep == 4, "Step must be 4")
        assert(controller.concentricViewModel.hoveredSubIndex == 1, "Step 4 concentric hoveredSubIndex must remain 1")
        assert(controller.drillDownViewModel.hoveredSubIndex == 2, "Step 4 drill-down hoveredSubIndex must be 2 (Back)")
        assertPoint(
            controller.concentricCursorPosition,
            matches: geometry.concentricSubLabelPosition(parentIndex: 0, parentTotalCount: 6, subIndex: 1, subTotalCount: 2, center: center),
            label: "Step 4 concentric cursor"
        )
        assertPoint(
            controller.drillDownCursorPosition,
            matches: geometry.labelPosition(index: 2, totalCount: 3, center: center),
            label: "Step 4 drill-down cursor"
        )

        // Wrap-around (5 -> 0, 7 -> 2) and negative (-1 -> 4) step normalization
        controller.applyStep(5)
        assert(controller.currentStep == 0, "Step 5 must wrap around to 0")
        assert(controller.concentricViewModel.navigationLevel == .main, "Wrap to step 0 must reset concentric to .main")
        assert(controller.drillDownViewModel.navigationLevel == .main, "Wrap to step 0 must reset drill-down to .main")
        assert(controller.concentricViewModel.hoveredSubIndex == nil, "Wrap to step 0 must clear concentric hoveredSubIndex")
        assert(controller.drillDownViewModel.hoveredSubIndex == nil, "Wrap to step 0 must clear drill-down hoveredSubIndex")

        controller.applyStep(-1)
        assert(controller.currentStep == 4, "Step -1 must normalize to 4")
        assert(controller.drillDownViewModel.hoveredSubIndex == 2, "Step -1 (4) must hover drill-down Back slice")

        controller.applyStep(7)
        assert(controller.currentStep == 2, "Step 7 must normalize to 2")
        assert(controller.concentricViewModel.hoveredSubIndex == 0, "Step 7 (2) must hover concentric sub-option 0")

        // Loop lifecycle & zero-duration safety guard
        assert(controller.isLoopRunning == false, "Loop must not be running initially")
        controller.startLoop()
        assert(controller.isLoopRunning == true, "startLoop() must start loopTask")
        controller.startLoop() // Idempotent second call
        assert(controller.isLoopRunning == true, "Idempotent startLoop() must keep loop running")
        controller.stopLoop()
        assert(controller.isLoopRunning == false, "stopLoop() must cancel and clear loopTask")
        controller.stopLoop() // Idempotent second call
        assert(controller.isLoopRunning == false, "Idempotent stopLoop() must keep loop stopped")

        let zeroIntervalController = RadialStylePreviewController(stepDurationNanoseconds: 0)
        zeroIntervalController.startLoop()
        assert(zeroIntervalController.isLoopRunning == false, "Zero-interval controller must not start an unyielding spin-loop")

        // Style selection binding check with isolated temp directories
        let suiteName = "com.lemonin.tests.stage9.tc18.\(UUID().uuidString)"
        guard let testDefaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Failed to create isolated UserDefaults suite")
        }
        let testPipes = FileManager.default.temporaryDirectory.appendingPathComponent("stage9_tc18_pipes_\(UUID().uuidString)")
        let testBackups = FileManager.default.temporaryDirectory.appendingPathComponent("stage9_tc18_backups_\(UUID().uuidString)")
        defer {
            testDefaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: testPipes)
            try? FileManager.default.removeItem(at: testBackups)
        }

        let prefs = AppPreferences(defaults: testDefaults, pipelinesDirectoryURL: testPipes, backupsDirectoryURL: testBackups)
        assert(prefs.radialMenuStyle == .concentric, "Default style must be .concentric")
        let styleBinding = SwiftUI.Binding<RadialMenuStyle>(
            get: { prefs.radialMenuStyle },
            set: { prefs.radialMenuStyle = $0 }
        )
        let preview = RadialStyleComparisonPreview(selectedStyle: styleBinding)
        preview.selectStyle(.drillDown)
        assert(prefs.radialMenuStyle == .drillDown, "selectStyle(.drillDown) must update preferences.radialMenuStyle to .drillDown")
        preview.selectStyle(.concentric)
        assert(prefs.radialMenuStyle == .concentric, "selectStyle(.concentric) must update preferences.radialMenuStyle to .concentric")

        print("    TC18: Settings Radial Style Preview Choreography & Binding passed.")
    }
}
