import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import LemoninCore

@MainActor
struct RecentHistoryTests {
    static func runAll() async throws {
        print("  Running RecentHistoryTests...")
        testConversionHistoryItemInitialization()
        try testHistoryItemCodableAndEquality()
        try testLegacyHistoryDecodingAndNewFieldsRoundTrip()
        testMiddleTruncationAndCompactTitles()
        testRecordSingleItem()
        testRecordMultipleItemsNewestFirst()
        testMaxCapacityPruning()
        testMRUDeduplication()
        testClearHistory()
        testUserDefaultsPersistence()
        try testHistoryActionHelperAndWorkspaceInteractions()
        try testRepeatDescriptorStates()
        try await testRepeatExecutionSameAndNewFormat()
        try await testRepeatExecutionMergePDFAndPipeline()
        try await testRepeatExecutionErrorPaths()
        testEmptyHistoryState()
        print("  ✔ RecentHistoryTests passed.")
    }

    private static func makeIsolatedSuite() -> (UserDefaults, String) {
        let suiteName = "com.lemonin.test.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    private static func makeIsolatedPreferences(tempDir: URL) -> (prefs: AppPreferences, defaults: UserDefaults, cleanup: () -> Void) {
        let id = UUID().uuidString
        let suiteName = "com.lemonin.test.history.prefs.\(id)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pipesDir = tempDir.appendingPathComponent("history_pipes_\(id)", isDirectory: true)
        let backupsDir = tempDir.appendingPathComponent("history_backups_\(id)", isDirectory: true)
        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: pipesDir, backupsDirectoryURL: backupsDir)
        return (prefs, defaults, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        })
    }

    private static func createSyntheticPNG(at url: URL, width: Int = 32, height: Int = 32) throws {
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
        context.setFillColor(CGColor(red: 1.0, green: 0.85, blue: 0.1, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            fatalError("Failed to extract CGImage for synthetic PNG")
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create CGImageDestination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize synthetic PNG write")
        }
    }

    static func testConversionHistoryItemInitialization() {
        let tempDir = FileManager.default.temporaryDirectory
        let tempSource = tempDir.appendingPathComponent("document.pdf")
        let tempOutput = tempDir.appendingPathComponent("converted.png")

        let item = ConversionHistoryItem(sourceURL: tempSource, outputURL: tempOutput)
        assert(item.sourceName == "document.pdf", "Item should extract sourceName from URL")
        assert(item.targetExtension == "PNG", "Item targetExtension should be capitalized PNG")
        assert(item.displayTitle == "document.pdf ➔ PNG", "Display title mismatch")

        // File exists test
        let dummyData = Data("hello".utf8)
        try? dummyData.write(to: tempOutput)
        assert(item.fileExists == true, "fileExists should be true when file exists on disk")
        try? FileManager.default.removeItem(at: tempOutput)
        assert(item.fileExists == false, "fileExists should be false when file is removed")

        // Test fallback extension
        let noExtItem = ConversionHistoryItem(
            sourceName: "unknown",
            outputURL: tempDir.appendingPathComponent("noext")
        )
        assert(noExtItem.targetExtension == "FILE", "targetExtension should fallback to FILE when empty")
    }

    static func testHistoryItemCodableAndEquality() throws {
        let id = UUID()
        let now = Date()
        let item1 = ConversionHistoryItem(
            id: id,
            sourceName: "sample.jpg",
            outputURL: URL(fileURLWithPath: "/tmp/sample.webp"),
            timestamp: now
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(item1)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(ConversionHistoryItem.self, from: data)

        assert(decoded.id == item1.id, "Decoded id mismatch")
        assert(decoded.sourceName == item1.sourceName, "Decoded sourceName mismatch")
        assert(decoded.outputURL == item1.outputURL, "Decoded outputURL mismatch")
        assert(decoded.displayTitle == item1.displayTitle, "Decoded displayTitle mismatch")
        assert(abs(decoded.timestamp.timeIntervalSince(item1.timestamp)) < 0.001, "Timestamp mismatch")

        let item2 = ConversionHistoryItem(
            id: UUID(),
            sourceName: "sample.jpg",
            outputURL: URL(fileURLWithPath: "/tmp/sample.webp"),
            timestamp: now
        )
        assert(item1 != item2, "Items with different IDs should not be equal")
    }

    static func testLegacyHistoryDecodingAndNewFieldsRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_legacy_decode_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (prefs, _, cleanupPrefs) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanupPrefs() }

        // 1. Legacy JSON without sourceURLs or conversionKind must decode cleanly
        let legacyID = UUID()
        let legacyJSON = """
        {
          "id": "\(legacyID.uuidString)",
          "sourceName": "legacy.png",
          "outputURL": "file:///tmp/legacy.pdf",
          "timestamp": 1000.0
        }
        """
        let legacyData = Data(legacyJSON.utf8)
        let decodedLegacy = try JSONDecoder().decode(ConversionHistoryItem.self, from: legacyData)
        assert(decodedLegacy.id == legacyID, "Legacy ID mismatch")
        assert(decodedLegacy.sourceName == "legacy.png", "Legacy sourceName mismatch")
        assert(decodedLegacy.sourceURLs.isEmpty, "Legacy decoded item should have empty sourceURLs")
        assert(decodedLegacy.sourceURL == nil, "Legacy decoded item sourceURL should be nil")
        assert(decodedLegacy.conversionKind == nil, "Legacy decoded item conversionKind should be nil")
        assert(decodedLegacy.effectiveConversionKind == .format(.pdf), "Legacy item should infer .format(.pdf)")

        let legacyRepeat = ConversionHistoryActionHelper.repeatDescriptor(for: decodedLegacy, preferences: prefs)
        assert(legacyRepeat.isAvailable == false, "Legacy item without sourceURLs should not be repeatable")
        assert(legacyRepeat.menuTitle == "Repeat (Source Unavailable)", "Legacy item menuTitle mismatch: \(legacyRepeat.menuTitle)")

        // 2. Round-trip .format(.webp), .mergePDF, and .pipeline(id:name:)
        let formatItem = ConversionHistoryItem(
            sourceURL: URL(fileURLWithPath: "/tmp/a.png"),
            outputURL: URL(fileURLWithPath: "/tmp/a.webp"),
            conversionKind: .format(.webp)
        )
        let mergeItem = ConversionHistoryItem(
            sourceURLs: [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.png")],
            outputURL: URL(fileURLWithPath: "/tmp/a_combined.pdf"),
            conversionKind: .mergePDF
        )
        let pipeItem = ConversionHistoryItem(
            sourceURL: URL(fileURLWithPath: "/tmp/a.png"),
            outputURL: URL(fileURLWithPath: "/tmp/a_out.png"),
            conversionKind: .pipeline(id: "custom-pipe", name: "Custom Pipe")
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for item in [formatItem, mergeItem, pipeItem] {
            let data = try encoder.encode(item)
            let roundTripped = try decoder.decode(ConversionHistoryItem.self, from: data)
            assert(roundTripped == item, "Round-trip failed for \(item)")
        }

        // 3. Unknown future conversionKind payload must fall back cleanly to nil instead of failing decode
        let unknownKindJSON = """
        {
          "id": "\(UUID().uuidString)",
          "sourceName": "future.png",
          "sourceURLs": ["file:///tmp/future.png"],
          "outputURL": "file:///tmp/future.pdf",
          "conversionKind": {"unknownFutureCase": {"detail": 42}},
          "timestamp": 2000.0
        }
        """
        let decodedUnknownKind = try decoder.decode(ConversionHistoryItem.self, from: Data(unknownKindJSON.utf8))
        assert(decodedUnknownKind.conversionKind == nil, "Unknown conversionKind should fall back to nil")
        assert(decodedUnknownKind.effectiveConversionKind == .format(.pdf), "Should infer .format(.pdf) when conversionKind falls back to nil")
    }

    static func testMiddleTruncationAndCompactTitles() {
        // 1. Short filename (< 22 characters)
        let shortItem = ConversionHistoryItem(
            sourceName: "short.png",
            outputURL: URL(fileURLWithPath: "/tmp/short.pdf")
        )
        assert(shortItem.compactSourceName() == "short.png", "Short filename should not be truncated")
        assert(shortItem.shortDisplayTitle() == "short.png ➔ PDF", "Short title mismatch")
        assert(shortItem.displayTitle == "short.png ➔ PDF", "Full display title mismatch")

        // 2. Exact 22-character filename
        let exact22 = "123456789012345678.png" // 18 + 4 = 22 characters
        assert(exact22.count == 22, "Precondition failed: exact22 must be exactly 22 chars")
        let exactItem = ConversionHistoryItem(
            sourceName: exact22,
            outputURL: URL(fileURLWithPath: "/tmp/exact.pdf")
        )
        assert(exactItem.compactSourceName() == exact22, "Exact 22-character name should not be truncated")
        assert(exactItem.shortDisplayTitle() == "\(exact22) ➔ PDF", "Exact 22 title mismatch")

        // 3. Long filename (> 22 characters)
        let longName = "Screen Shot 2026-11-15 at 17.50.01.png" // 39 characters
        let longItem = ConversionHistoryItem(
            sourceName: longName,
            outputURL: URL(fileURLWithPath: "/tmp/long.png")
        )
        let compactLong = longItem.compactSourceName(maxLength: 22)
        assert(compactLong.count == 22, "Compact name must be exactly 22 chars (was \(compactLong.count): \(compactLong))")
        assert(compactLong == "Screen Sho…7.50.01.png", "Middle truncation mismatch: \(compactLong)")
        assert(longItem.shortDisplayTitle() == "Screen Sho…7.50.01.png ➔ PNG", "Short display title mismatch")
        assert(longItem.displayTitle == "Screen Shot 2026-11-15 at 17.50.01.png ➔ PNG", "Full displayTitle must remain untruncated")

        // 4. Edge cases: maxLength < 3
        assert(ConversionHistoryItem.truncateMiddle("abcdef", maxLength: 2) == "ab", "maxLength 2 should take prefix")
        assert(ConversionHistoryItem.truncateMiddle("abcdef", maxLength: 1) == "a", "maxLength 1 should take prefix")
        assert(ConversionHistoryItem.truncateMiddle("abcdef", maxLength: 0) == "", "maxLength 0 should return empty")
        assert(ConversionHistoryItem.truncateMiddle("abcdef", maxLength: -3) == "", "Negative maxLength should return empty")
        assert(ConversionHistoryItem.truncateMiddle("abcdef", maxLength: 3) == "a…f", "maxLength 3 should be 1 char + … + 1 char")

        // 5. Unicode / Thai characters handling
        let thaiLong = "รายงานการประชุมประจำปี_2026_แก้ไขล่าสุด.pdf" // > 22 characters
        let compactThai = ConversionHistoryItem.truncateMiddle(thaiLong, maxLength: 22)
        assert(compactThai.count == 22, "Thai compact count must be 22 characters")
        assert(compactThai.contains("…"), "Thai compact must contain ellipsis")
        assert(compactThai.hasSuffix(".pdf"), "Thai compact must preserve extension suffix")
    }

    static func testRecordSingleItem() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ConversionHistoryManager(defaults: defaults)
        let src = URL(fileURLWithPath: "/tmp/test.png")
        let out = URL(fileURLWithPath: "/tmp/test.pdf")

        manager.record(sourceURL: src, outputURL: out)

        assert(manager.items.count == 1, "History should contain exactly 1 item")
        assert(manager.items[0].sourceName == "test.png", "Source name mismatch")
        assert(manager.items[0].outputURL == out, "Output URL mismatch")
        assert(manager.items[0].targetExtension == "PDF", "Target extension mismatch")
    }

    static func testRecordMultipleItemsNewestFirst() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ConversionHistoryManager(defaults: defaults)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/a.jpg"), outputURL: URL(fileURLWithPath: "/tmp/a.png"))
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/b.jpg"), outputURL: URL(fileURLWithPath: "/tmp/b.pdf"))
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/c.jpg"), outputURL: URL(fileURLWithPath: "/tmp/c.webp"))

        assert(manager.items.count == 3, "History should contain 3 items")
        assert(manager.items[0].sourceName == "c.jpg", "Newest item should be at index 0")
        assert(manager.items[1].sourceName == "b.jpg", "Second newest item should be at index 1")
        assert(manager.items[2].sourceName == "a.jpg", "Oldest item should be at index 2")
    }

    static func testMaxCapacityPruning() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ConversionHistoryManager(defaults: defaults, maxItems: 10)
        for i in 1...15 {
            manager.record(
                sourceURL: URL(fileURLWithPath: "/tmp/source_\(i).png"),
                outputURL: URL(fileURLWithPath: "/tmp/output_\(i).pdf")
            )
        }

        assert(manager.items.count == 10, "History must be pruned to max 10 items (was \(manager.items.count))")
        assert(manager.items[0].sourceName == "source_15.png", "Newest recorded item should be at index 0")
        assert(manager.items[9].sourceName == "source_6.png", "Oldest kept item should be item 6")

        // Custom capacity test
        let smallManager = ConversionHistoryManager(defaults: defaults, maxItems: 3, storageKey: "custom_key")
        for i in 1...5 {
            smallManager.record(
                sourceURL: URL(fileURLWithPath: "/tmp/item_\(i).png"),
                outputURL: URL(fileURLWithPath: "/tmp/out_\(i).pdf")
            )
        }
        assert(smallManager.items.count == 3, "Small manager should cap at 3 items")
        assert(smallManager.items[0].sourceName == "item_5.png", "Newest item should be item_5")
    }

    static func testMRUDeduplication() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ConversionHistoryManager(defaults: defaults)
        let out1 = URL(fileURLWithPath: "/tmp/common_output.pdf")
        let out2 = URL(fileURLWithPath: "/tmp/other_output.webp")
        let out3 = URL(fileURLWithPath: "/tmp/third_output.png")

        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/src1.png"), outputURL: out1)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/src2.png"), outputURL: out2)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/src3.png"), outputURL: out3)

        assert(manager.items.count == 3, "Initial count should be 3")
        assert(manager.items[0].outputURL == out3, "Newest should be out3")

        // Re-record out1 (same outputURL)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/src1_updated.png"), outputURL: out1)

        assert(manager.items.count == 3, "Count should remain 3 after re-recording existing outputURL")
        assert(manager.items[0].outputURL == out1, "Re-recorded item out1 should move to index 0 (MRU)")
        assert(manager.items[0].sourceName == "src1_updated.png", "Updated source name should be preserved")
        assert(manager.items[1].outputURL == out3, "Previous index 0 item should shift to index 1")
        assert(manager.items[2].outputURL == out2, "Previous index 1 item should shift to index 2")
    }

    static func testClearHistory() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ConversionHistoryManager(defaults: defaults)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/a.png"), outputURL: URL(fileURLWithPath: "/tmp/a.pdf"))
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/b.png"), outputURL: URL(fileURLWithPath: "/tmp/b.pdf"))
        assert(manager.items.count == 2, "Should have 2 items before clear")

        manager.clear()
        assert(manager.items.isEmpty, "Items must be empty after clear")
        assert(defaults.data(forKey: manager.storageKey) == nil, "Defaults key must be removed after clear")
    }

    static func testUserDefaultsPersistence() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storageKey = "lemonin.test.persistence"
        let manager1 = ConversionHistoryManager(defaults: defaults, storageKey: storageKey)
        manager1.record(sourceURL: URL(fileURLWithPath: "/tmp/1.png"), outputURL: URL(fileURLWithPath: "/tmp/1.pdf"))
        manager1.record(sourceURL: URL(fileURLWithPath: "/tmp/2.png"), outputURL: URL(fileURLWithPath: "/tmp/2.pdf"))

        // Create new manager instance referencing the same defaults
        let manager2 = ConversionHistoryManager(defaults: defaults, storageKey: storageKey)
        assert(manager2.items.count == 2, "Manager 2 should reload 2 persisted items")
        assert(manager2.items[0].sourceName == "2.png", "Item 2 should be at index 0")
        assert(manager2.items[1].sourceName == "1.png", "Item 1 should be at index 1")
    }

    static func testHistoryActionHelperAndWorkspaceInteractions() throws {
        let (defaults, suiteName) = makeIsolatedSuite()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_history_helper_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let existingOut = tempDir.appendingPathComponent("existing.pdf")
        try Data("pdf-bytes".utf8).write(to: existingOut)
        let missingOut = tempDir.appendingPathComponent("missing.webp")

        let manager = ConversionHistoryManager(defaults: defaults)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/missing.png"), outputURL: missingOut)
        manager.record(sourceURL: URL(fileURLWithPath: "/tmp/existing.png"), outputURL: existingOut)

        // 1. Verify menu entry descriptors reflect file existence accurately
        let entries = ConversionHistoryActionHelper.menuEntries(from: manager)
        assert(entries.count == 2, "Expected 2 menu entries")

        let existingEntry = entries[0]
        assert(existingEntry.title == "existing.png ➔ PDF", "Existing entry title mismatch")
        assert(existingEntry.toolTip == "existing.png ➔ PDF", "Existing entry toolTip mismatch")
        assert(existingEntry.fileExists == true, "Existing file entry should have fileExists == true")
        assert(existingEntry.openTitle == "Open File", "Existing openTitle mismatch")
        assert(existingEntry.revealTitle == "Reveal in Finder", "Existing revealTitle mismatch")

        let missingEntry = entries[1]
        assert(missingEntry.title == "missing.png ➔ WEBP", "Missing entry title mismatch")
        assert(missingEntry.toolTip == "missing.png ➔ WEBP", "Missing entry toolTip mismatch")
        assert(missingEntry.fileExists == false, "Missing file entry should have fileExists == false")
        assert(missingEntry.openTitle == "Open File (Missing)", "Missing openTitle mismatch")
        assert(missingEntry.revealTitle == "Reveal in Finder (Missing)", "Missing revealTitle mismatch")

        // Test long filename in ConversionHistoryMenuEntry
        let longSourceItem = ConversionHistoryItem(
            sourceName: "A_Very_Long_Document_Filename_That_Exceeds_Twenty_Two_Chars.pdf",
            outputURL: URL(fileURLWithPath: "/tmp/out.png")
        )
        let longMenuEntry = ConversionHistoryMenuEntry(item: longSourceItem)
        assert(longMenuEntry.title == "A_Very_Lon…o_Chars.pdf ➔ PNG", "Long entry title should be middle truncated: \(longMenuEntry.title)")
        assert(longMenuEntry.toolTip == "A_Very_Long_Document_Filename_That_Exceeds_Twenty_Two_Chars.pdf ➔ PNG", "Long entry toolTip must retain full untruncated display title")

        // 2. Verify workspace dispatching for existing vs missing files
        let mock = MockWorkspaceManager()

        let openedExisting = ConversionHistoryActionHelper.openHistoryItem(outputURL: existingEntry.outputURL, workspaceManager: mock)
        assert(openedExisting == true, "Opening existing file should succeed")
        assert(mock.openCallCount == 1, "openCallCount should be 1")
        assert(mock.openedURLs == [existingOut], "openedURLs should contain existingOut")

        let revealedExisting = ConversionHistoryActionHelper.revealHistoryItem(outputURL: existingEntry.outputURL, workspaceManager: mock)
        assert(revealedExisting == true, "Revealing existing file should succeed")
        assert(mock.activateFileViewerCallCount == 1, "activateFileViewerCallCount should be 1")
        assert(mock.revealedURLs == [[existingOut]], "revealedURLs should contain [existingOut]")

        let openedMissing = ConversionHistoryActionHelper.openHistoryItem(outputURL: missingEntry.outputURL, workspaceManager: mock)
        assert(openedMissing == false, "Opening missing file must return false")
        assert(mock.openCallCount == 1, "Missing file must not invoke workspaceManager.open")

        let revealedMissing = ConversionHistoryActionHelper.revealHistoryItem(outputURL: missingEntry.outputURL, workspaceManager: mock)
        assert(revealedMissing == false, "Revealing missing file must return false")
        assert(mock.activateFileViewerCallCount == 1, "Missing file must not invoke workspaceManager.activateFileViewerSelecting")

        // 3. Verify clear history helper
        ConversionHistoryActionHelper.clearHistory(using: manager)
        assert(manager.items.isEmpty, "History manager items should be empty after clearHistory")
        assert(ConversionHistoryActionHelper.menuEntries(from: manager).isEmpty, "Menu entries should be empty after clearHistory")
        assert(defaults.data(forKey: manager.storageKey) == nil, "Persisted storage key should be cleared")
    }

    static func testEmptyHistoryState() {
        let (defaults, suiteName) = makeIsolatedSuite()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ConversionHistoryManager(defaults: defaults)
        assert(manager.items.isEmpty, "Fresh manager should have empty items")
        assert(manager.items.first == nil, "items.first should be nil on empty manager")

        // Clear on empty manager should not crash or throw
        manager.clear()
        assert(manager.items.isEmpty, "Items should still be empty after clear")

        // Reload on empty should remain empty
        manager.reload()
        assert(manager.items.isEmpty, "Items should still be empty after reload")
    }

    static func testRepeatDescriptorStates() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_repeat_desc_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (prefs, _, cleanupPrefs) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanupPrefs() }

        // Configure custom enabled slices and pipelines
        prefs.setEnabledSlices([.webp, .jpeg, .pdf, .heic], for: .image)

        let imagePipe = ConversionPipeline(
            id: "png-and-reveal",
            name: "PNG & Reveal",
            supportedSources: [.image],
            steps: [.convert(target: .png, saveOutput: true), .action(.revealInFinder)],
            isEnabled: true
        )
        let secondaryImagePipe = ConversionPipeline(
            id: "save-tiff",
            name: "Save TIFF",
            supportedSources: [.image],
            steps: [.convert(target: .tiff, saveOutput: true)],
            isEnabled: true
        )
        let disabledImagePipe = ConversionPipeline(
            id: "disabled-pipe",
            name: "Disabled Pipe",
            supportedSources: [.image],
            steps: [.convert(target: .png, saveOutput: true)],
            isEnabled: false
        )
        let videoPipe = ConversionPipeline(
            id: "video-only",
            name: "Video Only",
            supportedSources: [.video],
            steps: [.convert(target: .mp4, saveOutput: true)],
            isEnabled: true
        )
        let emptyPipe = ConversionPipeline(
            id: "empty-pipe",
            name: "Empty Pipe",
            supportedSources: [.image],
            steps: [],
            isEnabled: true
        )
        prefs.addPipeline(imagePipe)
        prefs.addPipeline(secondaryImagePipe)
        prefs.addPipeline(disabledImagePipe)
        prefs.addPipeline(videoPipe)
        prefs.addPipeline(emptyPipe)

        let pngSource = tempDir.appendingPathComponent("photo.png")
        try createSyntheticPNG(at: pngSource)

        // 1. Existing single PNG -> PDF
        let pdfOut = tempDir.appendingPathComponent("photo.pdf")
        let pdfHistoryItem = ConversionHistoryItem(
            sourceURL: pngSource,
            outputURL: pdfOut,
            conversionKind: .format(.pdf)
        )
        let desc1 = ConversionHistoryActionHelper.repeatDescriptor(for: pdfHistoryItem, preferences: prefs)
        assert(desc1.isAvailable == true, "Existing PNG should have repeat available")
        assert(desc1.menuTitle == "Repeat", "Menu title should be Repeat")
        assert(desc1.sameConversionTitle == "Same Conversion (PDF)", "Same title mismatch: \(String(describing: desc1.sameConversionTitle))")
        assert(desc1.sameConversionAction == .format(.pdf), "Same action should be .format(.pdf)")
        assert(desc1.formatOptions.map(\.action) == [.format(.webp), .format(.jpeg), .format(.heic)],
               "Format options should exclude .pdf and .png and respect slice order, got \(desc1.formatOptions)")
        assert(desc1.pipelineOptions.map(\.title) == ["PNG & Reveal", "Save TIFF"],
               "Pipeline options should include only enabled image pipelines, got \(desc1.pipelineOptions)")

        // 2. Original target format disabled in Settings: sameConversionAction STILL works!
        prefs.setEnabledSlices([.webp, .jpeg], for: .image)
        let descDisabledTarget = ConversionHistoryActionHelper.repeatDescriptor(for: pdfHistoryItem, preferences: prefs)
        assert(descDisabledTarget.isAvailable == true, "Repeat should still be available")
        assert(descDisabledTarget.sameConversionAction == .format(.pdf), "Same conversion must still work when target slice is unchecked")
        assert(descDisabledTarget.formatOptions.map(\.action) == [.format(.webp), .format(.jpeg)],
               "Format options must reflect currently enabled slices")

        // 3. Pipeline history item excludes itself from pipelineOptions, keeps formatOptions
        let pipeHistoryItem = ConversionHistoryItem(
            sourceURL: pngSource,
            outputURL: tempDir.appendingPathComponent("photo_out.png"),
            conversionKind: .pipeline(id: imagePipe.id, name: imagePipe.name)
        )
        let descPipe = ConversionHistoryActionHelper.repeatDescriptor(for: pipeHistoryItem, preferences: prefs)
        assert(descPipe.isAvailable == true, "Pipeline repeat should be available")
        assert(descPipe.sameConversionTitle == "Same Pipeline (PNG & Reveal)", "Pipeline title mismatch")
        assert(descPipe.sameConversionAction == .pipeline(imagePipe), "Pipeline same action mismatch")
        assert(descPipe.pipelineOptions.map(\.title) == ["Save TIFF"], "Same pipeline must be excluded from new pipeline options")
        assert(descPipe.formatOptions.map(\.action) == [.format(.webp), .format(.jpeg)], "Enabled format options should be offered")

        // 4. Deleted pipeline history item
        let deletedPipeItem = ConversionHistoryItem(
            sourceURL: pngSource,
            outputURL: tempDir.appendingPathComponent("deleted.png"),
            conversionKind: .pipeline(id: "removed-pipe", name: "Removed Pipe")
        )
        let descDeletedPipe = ConversionHistoryActionHelper.repeatDescriptor(for: deletedPipeItem, preferences: prefs)
        assert(descDeletedPipe.isAvailable == true, "Deleted pipeline item should still allow repeating with new formats")
        assert(descDeletedPipe.sameConversionTitle == "Same Pipeline (Removed Pipe — Deleted)", "Deleted pipeline title mismatch")
        assert(descDeletedPipe.sameConversionAction == nil, "Deleted pipeline same action must be nil")
        assert(!descDeletedPipe.formatOptions.isEmpty, "Alternative format options should still be available")

        // 5. Missing source file on disk
        let missingItem = ConversionHistoryItem(
            sourceURL: tempDir.appendingPathComponent("gone.png"),
            outputURL: pdfOut,
            conversionKind: .format(.pdf)
        )
        let descMissing = ConversionHistoryActionHelper.repeatDescriptor(for: missingItem, preferences: prefs)
        assert(descMissing.isAvailable == false, "Missing source must disable Repeat")
        assert(descMissing.menuTitle == "Repeat (Source Missing)", "Missing source menu title mismatch")

        // 6. Ephemeral source (sourceURLs == [])
        let ephemeralItem = ConversionHistoryItem(
            sourceURLs: [],
            sourceName: "Text_2026-11-20.txt",
            outputURL: pdfOut,
            conversionKind: .format(.pdf)
        )
        let descEphemeral = ConversionHistoryActionHelper.repeatDescriptor(for: ephemeralItem, preferences: prefs)
        assert(descEphemeral.isAvailable == false, "Ephemeral item must disable Repeat")
        assert(descEphemeral.menuTitle == "Repeat (Source Unavailable)", "Ephemeral menu title mismatch")

        // 7. Directory URL in sourceURLs must be rejected safely
        let folderURL = tempDir.appendingPathComponent("some_folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let dirItem = ConversionHistoryItem(
            sourceURL: folderURL,
            outputURL: pdfOut,
            conversionKind: .format(.pdf)
        )
        assert(dirItem.sourceFilesExist() == false, "Directory URL must not be treated as an existing source file")
        let descDir = ConversionHistoryActionHelper.repeatDescriptor(for: dirItem, preferences: prefs)
        assert(descDir.isAvailable == false, "Directory source must disable Repeat")
        assert(descDir.menuTitle == "Repeat (Source Missing)", "Directory source should report missing")

        // 8. Disabled, incompatible, and empty pipelines must disable Same Pipeline while keeping alternative formats
        let disabledPipeItem = ConversionHistoryItem(
            sourceURL: pngSource,
            outputURL: tempDir.appendingPathComponent("disabled_pipe.png"),
            conversionKind: .pipeline(id: disabledImagePipe.id, name: disabledImagePipe.name)
        )
        let descDisabledPipe = ConversionHistoryActionHelper.repeatDescriptor(for: disabledPipeItem, preferences: prefs)
        assert(descDisabledPipe.isAvailable == true, "Disabled pipeline item should still allow repeating with formats")
        assert(descDisabledPipe.sameConversionTitle == "Same Pipeline (Disabled Pipe — Disabled)",
               "Disabled pipeline title mismatch: \(String(describing: descDisabledPipe.sameConversionTitle))")
        assert(descDisabledPipe.sameConversionAction == nil, "Disabled pipeline must not offer Same Pipeline action")

        let incompatiblePipeItem = ConversionHistoryItem(
            sourceURL: pngSource,
            outputURL: tempDir.appendingPathComponent("incompat_pipe.mp4"),
            conversionKind: .pipeline(id: videoPipe.id, name: videoPipe.name)
        )
        let descIncompatiblePipe = ConversionHistoryActionHelper.repeatDescriptor(for: incompatiblePipeItem, preferences: prefs)
        assert(descIncompatiblePipe.isAvailable == true, "Incompatible pipeline item should still allow repeating with formats")
        assert(descIncompatiblePipe.sameConversionTitle == "Same Pipeline (Video Only — Incompatible)",
               "Incompatible pipeline title mismatch: \(String(describing: descIncompatiblePipe.sameConversionTitle))")
        assert(descIncompatiblePipe.sameConversionAction == nil, "Incompatible pipeline must not offer Same Pipeline action")

        let emptyPipeItem = ConversionHistoryItem(
            sourceURL: pngSource,
            outputURL: tempDir.appendingPathComponent("empty_pipe.png"),
            conversionKind: .pipeline(id: emptyPipe.id, name: emptyPipe.name)
        )
        let descEmptyPipe = ConversionHistoryActionHelper.repeatDescriptor(for: emptyPipeItem, preferences: prefs)
        assert(descEmptyPipe.isAvailable == true, "Empty pipeline item should still allow repeating with formats")
        assert(descEmptyPipe.sameConversionTitle == "Same Pipeline (Empty Pipe — Empty)",
               "Empty pipeline title mismatch: \(String(describing: descEmptyPipe.sameConversionTitle))")
        assert(descEmptyPipe.sameConversionAction == nil, "Empty pipeline must not offer Same Pipeline action")

        // 9. Mixed [.image, .pdf] multi-file history entry computes intersection in .image order
        let pdfSource = tempDir.appendingPathComponent("source_doc.pdf")
        let dummyPDF = PDFDocument()
        dummyPDF.insert(PDFPage(), at: 0)
        assert(dummyPDF.write(to: pdfSource), "Failed to write synthetic PDF source")

        prefs.setEnabledSlices([.webp, .jpeg, .pdf, .tiff], for: .image)
        prefs.setEnabledSlices([.jpeg, .png, .webp], for: .pdf)
        let mixedMergeItem = ConversionHistoryItem(
            sourceURLs: [pngSource, pdfSource],
            outputURL: tempDir.appendingPathComponent("mixed_combined.pdf"),
            conversionKind: .mergePDF
        )
        let descMixed = ConversionHistoryActionHelper.repeatDescriptor(for: mixedMergeItem, preferences: prefs)
        assert(descMixed.isAvailable == true, "Mixed image+PDF item should have repeat available")
        assert(descMixed.sameConversionAction == .mergePDF, "Mixed image+PDF merge should support Same Conversion mergePDF")
        assert(descMixed.formatOptions.map(\.action) == [.format(.webp), .format(.jpeg)],
               "Mixed image+PDF format options should be [.webp, .jpeg], got \(descMixed.formatOptions)")
    }

    static func testRepeatExecutionSameAndNewFormat() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_repeat_exec_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (prefs, defaults, cleanupPrefs) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanupPrefs() }

        let sourceDir = tempDir.appendingPathComponent("src", isDirectory: true)
        let outDir = tempDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        prefs.saveInSameFolderAsSource = false
        prefs.customOutputFolderPath = outDir.path

        let sourcePNG = sourceDir.appendingPathComponent("photo.png")
        try createSyntheticPNG(at: sourcePNG, width: 48, height: 32)

        let engine = ConversionEngine()
        let firstJPG = try await engine.convert(from: sourcePNG, to: .jpeg, destinationFolder: outDir)
        assert(firstJPG.lastPathComponent == "photo.jpg", "Expected initial JPEG output photo.jpg")

        let historyManager = ConversionHistoryManager(defaults: defaults, storageKey: "repeat_exec_history")
        historyManager.record(sourceURL: sourcePNG, outputURL: firstJPG, conversionKind: .format(.jpeg))
        let originalItem = historyManager.items[0]

        // 1. Repeat same conversion -> collision-free photo (1).jpg recorded at index 0
        let sameResults = try await ConversionHistoryActionHelper.repeatHistoryItem(
            originalItem,
            action: .format(.jpeg),
            engine: engine,
            preferences: prefs,
            historyManager: historyManager
        )
        assert(sameResults.count == 1, "Repeat same format should record 1 item")
        let secondJPG = sameResults[0].outputURL
        assert(secondJPG.lastPathComponent == "photo (1).jpg", "Repeated JPEG should avoid collision, got \(secondJPG.lastPathComponent)")
        assert(FileManager.default.fileExists(atPath: secondJPG.path), "Repeated JPEG file must exist on disk")
        assert(historyManager.items.count == 2, "History should keep both original and repeated entries")
        assert(historyManager.items[0].outputURL == secondJPG, "Newest repeated item must be at index 0")
        assert(historyManager.items[0].sourceURLs == [sourcePNG], "Repeated item must preserve original sourceURL")
        assert(historyManager.items[0].conversionKind == .format(.jpeg), "Repeated item must preserve conversionKind")

        // Remove JPEG outputs to prove repeating onto PDF uses original sourcePNG (not JPEG)
        try? FileManager.default.removeItem(at: firstJPG)
        try? FileManager.default.removeItem(at: secondJPG)

        // 2. Repeat same source file on a new conversion type (.pdf)
        let newFormatResults = try await ConversionHistoryActionHelper.repeatHistoryItem(
            originalItem,
            action: .format(.pdf),
            engine: engine,
            preferences: prefs,
            historyManager: historyManager
        )
        assert(newFormatResults.count == 1, "Repeat new format should record 1 item")
        let pdfOut = newFormatResults[0].outputURL
        assert(pdfOut.lastPathComponent == "photo.pdf", "Expected photo.pdf from original PNG")
        assert(FileManager.default.fileExists(atPath: pdfOut.path), "PDF output must exist on disk")
        let pdfDoc = PDFDocument(url: pdfOut)
        assert((pdfDoc?.pageCount ?? 0) == 1, "Converted PDF must contain 1 page")
        assert(historyManager.items[0].displayTitle == "photo.png ➔ PDF", "History title mismatch: \(historyManager.items[0].displayTitle)")
        assert(historyManager.items[0].conversionKind == .format(.pdf), "Conversion kind must be .format(.pdf)")
    }

    static func testRepeatExecutionMergePDFAndPipeline() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_repeat_multi_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (prefs, defaults, cleanupPrefs) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanupPrefs() }

        let sourceDir = tempDir.appendingPathComponent("src", isDirectory: true)
        let outDir = tempDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        prefs.saveInSameFolderAsSource = false
        prefs.customOutputFolderPath = outDir.path

        let pngA = sourceDir.appendingPathComponent("a.png")
        let pngB = sourceDir.appendingPathComponent("b.png")
        try createSyntheticPNG(at: pngA)
        try createSyntheticPNG(at: pngB)

        let engine = ConversionEngine()
        let historyManager = ConversionHistoryManager(defaults: defaults, storageKey: "repeat_multi_history")
        let mockWorkspace = MockWorkspaceManager()
        let mockClipboard = MockClipboardManager()

        // 1. Multi-file PDF merge repeat (same + new format)
        let firstCombined = try await engine.mergeToPDF(sourceURLs: [pngA, pngB], destinationFolder: outDir)
        historyManager.record(sourceURLs: [pngA, pngB], outputURL: firstCombined, conversionKind: .mergePDF)
        let mergeItem = historyManager.items[0]

        let descriptor = ConversionHistoryActionHelper.repeatDescriptor(for: mergeItem, engine: engine, preferences: prefs)
        assert(descriptor.sameConversionTitle == "Same Conversion (Merge 2 Files to PDF)", "Merge title mismatch: \(String(describing: descriptor.sameConversionTitle))")
        assert(descriptor.sameConversionAction == .mergePDF, "Merge same action mismatch")
        assert(!descriptor.formatOptions.contains(where: { $0.action == .format(.pdf) }), "Format options should exclude .pdf when same conversion is mergePDF")

        let repeatedMerge = try await ConversionHistoryActionHelper.repeatHistoryItem(
            mergeItem,
            action: .mergePDF,
            engine: engine,
            preferences: prefs,
            historyManager: historyManager
        )
        assert(repeatedMerge.count == 1, "Repeated merge should produce 1 combined PDF item")
        let secondCombined = repeatedMerge[0].outputURL
        assert(secondCombined.lastPathComponent == "a_combined (1).pdf", "Expected collision-free combined PDF, got \(secondCombined.lastPathComponent)")
        assert((PDFDocument(url: secondCombined)?.pageCount ?? 0) == 2, "Repeated combined PDF must contain 2 pages")
        assert(historyManager.items[0].sourceURLs == [pngA, pngB], "Repeated merge must preserve all sourceURLs")
        assert(historyManager.items[0].conversionKind == .mergePDF, "Repeated merge must preserve .mergePDF")

        let multiFormatResults = try await ConversionHistoryActionHelper.repeatHistoryItem(
            mergeItem,
            action: .format(.jpeg),
            engine: engine,
            preferences: prefs,
            historyManager: historyManager
        )
        assert(multiFormatResults.count == 2, "Repeating multi-file history entry as JPEG should convert both files")
        assert(multiFormatResults.allSatisfy { FileManager.default.fileExists(atPath: $0.outputURL.path) }, "All repeated JPEG files must exist")

        // 2. Pipeline repeat using MockWorkspaceManager (no Finder popups)
        let customPipeline = ConversionPipeline(
            id: "tiff-and-reveal",
            name: "TIFF & Reveal",
            supportedSources: [.image],
            steps: [
                .convert(target: .tiff, saveOutput: true),
                .action(.revealInFinder)
            ],
            isEnabled: true
        )
        prefs.addPipeline(customPipeline)

        let singleItem = ConversionHistoryItem(
            sourceURL: pngA,
            outputURL: outDir.appendingPathComponent("a.jpg"),
            conversionKind: .format(.jpeg)
        )
        let pipeResults = try await ConversionHistoryActionHelper.repeatHistoryItem(
            singleItem,
            action: .pipeline(customPipeline),
            engine: engine,
            preferences: prefs,
            historyManager: historyManager,
            clipboardManager: mockClipboard,
            workspaceManager: mockWorkspace
        )
        assert(pipeResults.count == 1, "Pipeline repeat should record 1 saved output item")
        assert(pipeResults[0].outputURL.pathExtension.lowercased() == "tiff", "Pipeline output should be TIFF")
        assert(FileManager.default.fileExists(atPath: pipeResults[0].outputURL.path), "Pipeline TIFF output must exist")
        assert(mockWorkspace.activateFileViewerCallCount == 1, "MockWorkspaceManager should record revealInFinder call")
        assert(mockWorkspace.revealedURLs == [[pipeResults[0].outputURL]], "Revealed URL mismatch")
        assert(historyManager.items[0].conversionKind == .pipeline(id: customPipeline.id, name: customPipeline.name),
               "History item must record executed pipeline kind")
    }

    static func testRepeatExecutionErrorPaths() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_repeat_err_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (prefs, _, cleanupPrefs) = makeIsolatedPreferences(tempDir: tempDir)
        defer { cleanupPrefs() }

        // 1. Ephemeral item throws sourceUnavailable
        let ephemeral = ConversionHistoryItem(
            sourceURLs: [],
            sourceName: "Text_2026-11-20.txt",
            outputURL: tempDir.appendingPathComponent("text.pdf"),
            conversionKind: .format(.pdf)
        )
        var threwUnavailable = false
        do {
            _ = try await ConversionHistoryActionHelper.repeatHistoryItem(
                ephemeral,
                action: .format(.pdf),
                preferences: prefs
            )
        } catch ConversionHistoryRepeatError.sourceUnavailable {
            threwUnavailable = true
        }
        assert(threwUnavailable, "Expected ConversionHistoryRepeatError.sourceUnavailable for ephemeral item")

        // 2. Deleted source file throws sourceNotFound
        let disappearingSource = tempDir.appendingPathComponent("temp_source.png")
        try createSyntheticPNG(at: disappearingSource)
        let item = ConversionHistoryItem(
            sourceURL: disappearingSource,
            outputURL: tempDir.appendingPathComponent("temp_source.jpg"),
            conversionKind: .format(.jpeg)
        )
        try FileManager.default.removeItem(at: disappearingSource)

        var threwNotFound = false
        do {
            _ = try await ConversionHistoryActionHelper.repeatHistoryItem(
                item,
                action: .format(.jpeg),
                preferences: prefs
            )
        } catch ConversionHistoryRepeatError.sourceNotFound(let missingURL) {
            threwNotFound = (missingURL == disappearingSource)
        }
        assert(threwNotFound, "Expected ConversionHistoryRepeatError.sourceNotFound when source file is deleted")

        // 3. noConvertibleSources when target matches source format
        let validSource = tempDir.appendingPathComponent("valid_source.png")
        try createSyntheticPNG(at: validSource)
        let validItem = ConversionHistoryItem(
            sourceURL: validSource,
            outputURL: tempDir.appendingPathComponent("valid_source.jpg"),
            conversionKind: .format(.jpeg)
        )
        var threwNoConvertible = false
        do {
            _ = try await ConversionHistoryActionHelper.repeatHistoryItem(
                validItem,
                action: .format(.png),
                preferences: prefs
            )
        } catch ConversionHistoryRepeatError.noConvertibleSources(let format) {
            threwNoConvertible = (format == .png)
        }
        assert(threwNoConvertible, "Expected ConversionHistoryRepeatError.noConvertibleSources(.png)")

        // 4. Disabled pipeline throws pipelineDisabled
        let disabledPipe = ConversionPipeline(
            id: "disabled-exec",
            name: "Disabled Pipe",
            supportedSources: [.image],
            steps: [.convert(target: .jpeg, saveOutput: true)],
            isEnabled: false
        )
        var threwDisabled = false
        do {
            _ = try await ConversionHistoryActionHelper.repeatHistoryItem(
                validItem,
                action: .pipeline(disabledPipe),
                preferences: prefs
            )
        } catch ConversionHistoryRepeatError.pipelineDisabled(let name) {
            threwDisabled = (name == "Disabled Pipe")
        }
        assert(threwDisabled, "Expected ConversionHistoryRepeatError.pipelineDisabled")

        // 5. Incompatible pipeline throws pipelineIncompatible
        let videoPipe = ConversionPipeline(
            id: "video-exec",
            name: "Video Only",
            supportedSources: [.video],
            steps: [.convert(target: .mp4, saveOutput: true)],
            isEnabled: true
        )
        var threwIncompatible = false
        do {
            _ = try await ConversionHistoryActionHelper.repeatHistoryItem(
                validItem,
                action: .pipeline(videoPipe),
                preferences: prefs
            )
        } catch ConversionHistoryRepeatError.pipelineIncompatible(let name) {
            threwIncompatible = (name == "Video Only")
        }
        assert(threwIncompatible, "Expected ConversionHistoryRepeatError.pipelineIncompatible")

        // 6. Cooperative cancellation throws CancellationError
        let cancelledTask = Task {
            try await Task.sleep(nanoseconds: 50_000_000)
            try await ConversionHistoryActionHelper.repeatHistoryItem(
                validItem,
                action: .format(.jpeg),
                preferences: prefs
            )
        }
        cancelledTask.cancel()
        var threwCancelled = false
        do {
            _ = try await cancelledTask.value
        } catch is CancellationError {
            threwCancelled = true
        }
        assert(threwCancelled, "Expected CancellationError when Task is cancelled")
    }
}
