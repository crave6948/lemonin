import Foundation
import SwiftUI
import CoreGraphics
import ImageIO
import PDFKit
import AppKit
import UniformTypeIdentifiers
import LemoninCore
import LemoninApp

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
        try await testTC8_ConcentricStyleAInteractionFlow()
        try testTC12_Swift6ConcurrencyAndSendable()
        try await testTC14_PDFMultiPageAutomaticExtraction(tempDir: tempDir)
        try await testTC15_PipelinesHubAndPagination(tempDir: tempDir)
        try await testTC18_RadialStylePreviewChoreography()
        try await testTC19_MainLayerPaginationAndRadialSliceParity(tempDir: tempDir)

        print("  ✔ Stage9MultiFileMultiLayerTests passed (12/12 test cases).")
    }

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

    private static func testTC1_PDFMultiImageMerge(tempDir: URL) async throws {
        let pngURL = tempDir.appendingPathComponent("img1.png")
        let jpgURL = tempDir.appendingPathComponent("img2.jpg")
        let webpURL = tempDir.appendingPathComponent("img3.webp")

        try createSyntheticImage(at: pngURL, format: .png)
        try createSyntheticImage(at: jpgURL, format: .jpeg)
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

    private static func testTC3_PDFMergeErrorCases(tempDir: URL) async throws {
        let converter = PDFConverter()

        do {
            _ = try await converter.mergeToPDF(sourceURLs: [], destinationFolder: tempDir)
            fatalError("Expected unsupportedConversion error for empty sources")
        } catch let err as ConversionError {
            assert(err == .unsupportedConversion(from: .unknown, to: .pdf), "Expected unsupportedConversion error")
        }

        let missingURL = tempDir.appendingPathComponent("does_not_exist.png")
        do {
            _ = try await converter.mergeToPDF(sourceURLs: [missingURL], destinationFolder: tempDir)
            fatalError("Expected sourceFileNotFound error")
        } catch let err as ConversionError {
            assert(err == .sourceFileNotFound(missingURL), "Expected sourceFileNotFound error")
        }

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

    private static func testTC4_FileNamingCombinedSuffix(tempDir: URL) throws {
        let sourceURL = tempDir.appendingPathComponent("document.png")

        let firstDest = FileNaming.makeUniqueDestinationURL(
            from: sourceURL,
            targetExtension: "pdf",
            in: tempDir,
            suffix: "_combined"
        )
        assert(firstDest.lastPathComponent == "document_combined.pdf", "Expected document_combined.pdf, got \(firstDest.lastPathComponent)")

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

    private static func testTC5_RadialMenuGeometryMultiLayer() throws {
        let geometry = RadialMenuGeometry()

        let sub0 = geometry.concentricSubSliceAngles(parentIndex: 0, parentTotalCount: 4, subIndex: 0, subTotalCount: 2)
        let sub1 = geometry.concentricSubSliceAngles(parentIndex: 0, parentTotalCount: 4, subIndex: 1, subTotalCount: 2)

        assert(sub0.startDegrees < sub0.endDegrees, "sub0 start < end")
        assert(sub1.startDegrees < sub1.endDegrees, "sub1 start < end")
        assert(sub0.endDegrees < sub1.startDegrees, "sub0 must precede sub1 with gap")

        let center = CGPoint(x: 190, y: 190)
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

    private static func testTC6_DefaultSliceSubOptionsProvider() throws {
        let provider = DefaultSliceSubOptionsProvider()

        let dummyURL1 = URL(fileURLWithPath: "/tmp/a.png")
        let dummyURL2 = URL(fileURLWithPath: "/tmp/b.png")

        let singleOptions = provider.subOptions(for: .format(.pdf), sourceURLs: [dummyURL1])
        assert(singleOptions.isEmpty, "Single file should have no sub-options")

        let multiPDFOptions = provider.subOptions(for: .format(.pdf), sourceURLs: [dummyURL1, dummyURL2])
        assert(multiPDFOptions.count == 2, "Expected 2 options for PDF multi-file")
        assert(multiPDFOptions[0] == .pdfSingle, "First option must be 1/pdf")
        assert(multiPDFOptions[1] == .pdfMerge, "Second option must be All/pdf")

        let multiPNGOptions = provider.subOptions(for: .format(.png), sourceURLs: [dummyURL1, dummyURL2])
        assert(multiPNGOptions.isEmpty, "PNG currently has no sub-options")
        print("    TC6: DefaultSliceSubOptionsProvider Logic passed.")
    }

    @MainActor
    private static func testTC8_ConcentricStyleAInteractionFlow() async throws {
        let vm = LemonRadialViewModel(radialStyle: .concentric)
        let geometry = RadialMenuGeometry()
        let items: [LemonSliceItem] = [.format(.pdf), .format(.png), .format(.jpeg), .format(.webp)]
        let center = CGPoint(x: 190, y: 190)
        let sourceURLs = [URL(fileURLWithPath: "/tmp/1.png"), URL(fileURLWithPath: "/tmp/2.png")]

        vm.activateSubLayer(parentIndex: 0, parentItem: items[0], options: [.pdfSingle, .pdfMerge])

        let rad = (-60.0 * .pi) / 180.0
        let outerPoint = CGPoint(x: center.x + CGFloat(140.0 * cos(rad)), y: center.y + CGFloat(140.0 * sin(rad)))

        vm.updateCursor(at: outerPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.hoveredSubIndex != nil, "hoveredSubIndex should not be nil in outer ring")

        let innerOtherPoint = CGPoint(x: center.x, y: center.y + 70.0)
        vm.updateCursor(at: innerOtherPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.navigationLevel == .main, "Should reset back to .main level when moving to another inner slice")
        print("    TC8: Concentric Style A Interaction Flow passed.")
    }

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

    private static func testTC14_PDFMultiPageAutomaticExtraction(tempDir: URL) async throws {
        let converter = PDFConverter()
        let engine = ConversionEngine()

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

        let firstPageURL = try await converter.convert(from: pdf3URL, to: .png, destinationFolder: tempDir)
        assert(FileManager.default.fileExists(atPath: firstPageURL.path), "First page file must exist")
        assert(firstPageURL.lastPathComponent.contains("document3p"), "Filename must match base name")

        let pdf1URL = tempDir.appendingPathComponent("singlepage.pdf")
        try createSyntheticPDF(at: pdf1URL, pageCount: 1)

        let singleURLs = try await engine.convertPDFToImages(sourceURL: pdf1URL, target: .png, destinationFolder: tempDir)
        assert(singleURLs.count == 1, "Expected exactly 1 extracted image")
        assert(singleURLs[0].lastPathComponent == "singlepage.png", "Single page should be named singlepage.png without _1 suffix, got \(singleURLs[0].lastPathComponent)")

        let cancelTask = Task {
            try await converter.convertPDFToImages(sourceURL: pdf3URL, target: .png, destinationFolder: tempDir)
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
        } catch is CancellationError {
        } catch {
        }

        print("    TC14: PDF Multi-page Automatic Extraction passed (1-page & 3-page verified).")
    }

    @MainActor
    private static func testTC15_PipelinesHubAndPagination(tempDir: URL) async throws {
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

        let hubItem = LemonSliceItem.pipelinesHub(count: pipelines.count)
        assert(hubItem.id == "hub_pipelines", "Hub slice id must be hub_pipelines")
        assert(hubItem.displayName == "Pipelines (6)", "Hub slice title must show count: Pipelines (6)")

        let provider = DefaultSliceSubOptionsProvider(pipelines: pipelines)

        let (page0Options, totalPages0) = provider.subOptions(for: hubItem, sourceURLs: [], pageIndex: 0, pageSize: 4)
        assert(totalPages0 == 2, "Expected 2 total pages for 6 items with page size 4, got \(totalPages0)")
        assert(page0Options.count == 5, "Page 0 should have 4 pipelines + Next button = 5, got \(page0Options.count)")
        assert(page0Options.last?.action == SubSliceAction.nextPage, "Last item of page 0 should be .nextPage")

        let (page1Options, totalPages1) = provider.subOptions(for: hubItem, sourceURLs: [], pageIndex: 1, pageSize: 4)
        assert(totalPages1 == 2, "Total pages should remain 2")
        assert(page1Options.count == 3, "Page 1 should have Prev button + 2 pipelines = 3, got \(page1Options.count)")
        assert(page1Options.first?.action == SubSliceAction.previousPage, "First item of page 1 should be .previousPage")

        let vm = LemonRadialViewModel(subOptionsProvider: provider)
        vm.activateSubLayer(parentIndex: 0, parentItem: hubItem, options: page0Options, pageIndex: 0, totalPages: 2)

        vm.changePage(delta: 1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        guard case .subLayer(_, _, let newOptions, let pageIdx, let totalP) = vm.navigationLevel else {
            fatalError("Must remain in subLayer")
        }
        assert(pageIdx == 1, "Page index must be 1 after moving forward")
        assert(totalP == 2, "Total pages must be 2")
        assert(newOptions.count == 3, "Page 1 options count should be 3")

        vm.changePage(delta: 1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        if case .subLayer(_, _, _, let pIdx, _) = vm.navigationLevel {
            assert(pIdx == 1, "Page index must remain 1 when out of upper bound")
        }

        vm.changePage(delta: -1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        if case .subLayer(_, _, let p0Opts, let pIdx, _) = vm.navigationLevel {
            assert(pIdx == 0, "Page index must return to 0")
            assert(p0Opts.count == 5, "Page 0 options count should be 5")
        }

        vm.changePage(delta: -1, parentIndex: 0, parentItem: hubItem, sourceURLs: [])
        if case .subLayer(_, _, _, let pIdx, _) = vm.navigationLevel {
            assert(pIdx == 0, "Page index must remain 0 when out of lower bound")
        }

        print("    TC15: Pipelines Hub Slice & Sub-layer Pagination passed.")
    }

    @MainActor
    private static func testTC18_RadialStylePreviewChoreography() throws {
        let controller = RadialStylePreviewController()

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

        assert(controller.isLoopRunning == false, "Loop must not be running initially")
        controller.startLoop()
        assert(controller.isLoopRunning == true, "startLoop() must start loopTask")
        controller.startLoop()
        assert(controller.isLoopRunning == true, "Idempotent startLoop() must keep loop running")
        controller.stopLoop()
        assert(controller.isLoopRunning == false, "stopLoop() must cancel and clear loopTask")
        controller.stopLoop()
        assert(controller.isLoopRunning == false, "Idempotent stopLoop() must keep loop stopped")

        let zeroIntervalController = RadialStylePreviewController(stepDurationNanoseconds: 0)
        zeroIntervalController.startLoop()
        assert(zeroIntervalController.isLoopRunning == false, "Zero-interval controller must not start an unyielding spin-loop")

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

    private static func testTC19_MainLayerPaginationAndRadialSliceParity(tempDir: URL) async throws {
        // 1. JPEG slice parity (both explicit and UserDefaults fallback)
        let suiteName = "com.lemonin.tests.stage9.tc19.\(UUID().uuidString)"
        guard let testDefaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Failed to create isolated UserDefaults suite")
        }
        let testPipes = FileManager.default.temporaryDirectory.appendingPathComponent("stage9_tc19_pipes_\(UUID().uuidString)")
        let testBackups = FileManager.default.temporaryDirectory.appendingPathComponent("stage9_tc19_backups_\(UUID().uuidString)")
        defer {
            testDefaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: testPipes)
            try? FileManager.default.removeItem(at: testBackups)
        }

        let prefs = AppPreferences(defaults: testDefaults, pipelinesDirectoryURL: testPipes, backupsDirectoryURL: testBackups)
        let engine = ConversionEngine()
        let jpegURL = URL(fileURLWithPath: "/tmp/sample.jpeg")
        let gifURL = URL(fileURLWithPath: "/tmp/sample.gif")

        let fallbackSlices = prefs.enabledSlices(for: SourceCategory.from(url: jpegURL)).filter { target in
            !target.matches(fileExtension: "jpeg") && engine.canConvert(from: jpegURL, to: target)
        }
        assert(fallbackSlices == [.pdf, .webp, .png, .heic, .tiff, .gif], "JPEG fallback slices must include .heic and .gif and show 6 formats, got \(fallbackSlices)")

        prefs.setEnabledSlices(SourceCategory.image.allPossibleTargetFormats, for: .image)
        let explicitSlices = prefs.enabledSlices(for: .image).filter { target in
            !target.matches(fileExtension: "jpeg") && engine.canConvert(from: jpegURL, to: target)
        }
        assert(explicitSlices == [.pdf, .webp, .png, .heic, .tiff, .gif], "JPEG explicit slices must match fallback 6 formats")

        assert(SourceCategory.from(url: gifURL) == .video, "GIF must map to .video")
        assert(engine.canConvert(from: gifURL, to: .mp4), "GIF must convert to MP4")
        assert(!engine.canConvert(from: gifURL, to: .m4a), "GIF must not convert to M4A")
        assert(!engine.canConvert(from: gifURL, to: .png), "GIF must not convert to PNG under .video")

        // Real image-to-GIF conversions (PNG, JPEG, SVG -> GIF)
        let pngSource = tempDir.appendingPathComponent("tc19_source.png")
        let jpgSource = tempDir.appendingPathComponent("tc19_source.jpg")
        let svgSource = tempDir.appendingPathComponent("tc19_source.svg")
        try createSyntheticImage(at: pngSource, format: .png, width: 24, height: 18)
        try createSyntheticImage(at: jpgSource, format: .jpeg, width: 24, height: 18)
        try "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"18\"><rect width=\"24\" height=\"18\" fill=\"#ffcc00\"/></svg>"
            .write(to: svgSource, atomically: true, encoding: .utf8)

        for src in [pngSource, jpgSource, svgSource] {
            assert(engine.canConvert(from: src, to: .gif), "\(src.pathExtension) must be convertible to .gif")
            let gifOut = try await engine.convert(from: src, to: .gif, destinationFolder: tempDir)
            assert(gifOut.pathExtension.lowercased() == "gif", "Output extension must be .gif")
            assert(FileManager.default.fileExists(atPath: gifOut.path), "GIF output must exist")
            guard let imgSrc = CGImageSourceCreateWithURL(gifOut as CFURL, nil),
                  CGImageSourceGetType(imgSrc) as String? == UTType.gif.identifier,
                  CGImageSourceGetCount(imgSrc) >= 1,
                  let decoded = CGImageSourceCreateImageAtIndex(imgSrc, 0, nil) else {
                fatalError("Converted GIF from \(src.lastPathComponent) must be a valid decodable GIF")
            }
            if src == svgSource {
                assert(decoded.width >= 24 && decoded.height >= 18, "Decoded SVG->GIF dimensions must be at least 24x18 (got \(decoded.width)x\(decoded.height))")
            } else {
                assert(decoded.width == 24 && decoded.height == 18, "Decoded GIF dimensions must match source (got \(decoded.width)x\(decoded.height))")
            }
        }

        // 2. Main-layer pagination
        let eightItems: [LemonSliceItem] = [
            .format(.pdf), .format(.webp), .format(.jpeg), .format(.png),
            .format(.heic), .format(.tiff), .format(.m4a), .format(.mp4)
        ]
        let singlePage = LemonRadialViewModel.paginatedMainItems(from: eightItems, pageIndex: 0)
        assert(singlePage.totalPages == 1 && singlePage.items == eightItems, "8 items must fit on 1 page without nav slices")

        let tenItems = eightItems + [.format(.gif), .pipelinesHub(count: 2)]
        let page1 = LemonRadialViewModel.paginatedMainItems(from: tenItems, pageIndex: 0)
        assert(page1.totalPages == 2, "10 items must span 2 pages")
        assert(page1.items.count == 7 && page1.items.last == .nextPage, "Page 1 must have 6 items + Next")

        let page2 = LemonRadialViewModel.paginatedMainItems(from: tenItems, pageIndex: 1)
        assert(page2.items.count == 5 && page2.items.first == .previousPage, "Page 2 must have Prev + 4 items")

        let thirteenItems = tenItems + [.format(.txt), .format(.md), .format(.pdf)]
        let midPage = LemonRadialViewModel.paginatedMainItems(from: thirteenItems, pageIndex: 1)
        assert(midPage.totalPages == 3, "13 items must span 3 pages")
        assert(midPage.items.first == .previousPage && midPage.items.last == .nextPage && midPage.items.count == 8, "Middle page must have Prev + 6 items + Next")

        // 3. ViewModel page navigation, sub-layer reset, & main-layer dwell lifecycle
        let vm = await MainActor.run {
            let viewModel = LemonRadialViewModel(paginationDwellDuration: 0.05)
            assert(viewModel.mainPageIndex == 0)
            viewModel.changeMainPage(delta: 1, totalItemsCount: tenItems.count)
            assert(viewModel.mainPageIndex == 1, "changeMainPage(+1) must advance to page 1")
            viewModel.changeMainPage(delta: 1, totalItemsCount: tenItems.count)
            assert(viewModel.mainPageIndex == 1, "changeMainPage out of bounds must clamp")
            viewModel.activateSubLayer(parentIndex: 1, parentItem: .format(.pdf), options: [.pdfSingle, .pdfMerge])
            viewModel.changeMainPage(delta: -1, totalItemsCount: tenItems.count)
            assert(viewModel.mainPageIndex == 0, "changeMainPage(-1) must return to page 0")
            assert(viewModel.navigationLevel == .main, "changeMainPage must reset navigationLevel to .main")
            assert(viewModel.hoveredSubIndex == nil, "changeMainPage must clear hoveredSubIndex")
            viewModel.changeMainPage(delta: 1, totalItemsCount: tenItems.count)
            viewModel.resetState()
            assert(viewModel.mainPageIndex == 0, "resetState must reset mainPageIndex to 0")
            return viewModel
        }

        // 4. Main-layer pagination dwell arc persistence across repeated cursor updates
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)
        let nextAngles = geometry.sliceAngles(index: 6, totalCount: 7)
        let nextMidRad = ((nextAngles.startDegrees + nextAngles.endDegrees) / 2.0) * .pi / 180.0
        let nextPoint1 = CGPoint(x: center.x + CGFloat(75.0 * cos(nextMidRad)), y: center.y + CGFloat(75.0 * sin(nextMidRad)))
        let nextPoint2 = CGPoint(x: center.x + CGFloat(80.0 * cos(nextMidRad)), y: center.y + CGFloat(80.0 * sin(nextMidRad)))

        await MainActor.run {
            vm.updateCursor(at: nextPoint1, center: center, geometry: geometry, items: tenItems, sourceURLs: [])
            assert(vm.hoveredIndex == 6, "Must hover .nextPage at index 6")
            assert(vm.activeDwell?.target == .mainSlice(index: 6), "Initial hover on .nextPage must start dwell arc")

            // Repeated cursor move on the same pagination slice must NOT wipe activeDwell
            vm.updateCursor(at: nextPoint2, center: center, geometry: geometry, items: tenItems, sourceURLs: [])
            assert(vm.activeDwell?.target == .mainSlice(index: 6), "Repeated cursor updates on .nextPage must preserve activeDwell")
        }

        try await Task.sleep(nanoseconds: 90_000_000)

        await MainActor.run {
            assert(vm.mainPageIndex == 1, "Main-layer pagination dwell must advance to page 1")
            assert(vm.activeDwell == nil, "activeDwell must clear after page flip")
            assert(!vm.paginationDwellArmed, "paginationDwellArmed must disarm after page flip")
        }

        print("    TC19: Main-Layer Pagination & Radial Slice Parity passed.")
    }
}
