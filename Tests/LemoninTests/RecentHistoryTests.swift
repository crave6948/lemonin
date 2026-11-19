import Foundation
import LemoninCore

@MainActor
struct RecentHistoryTests {
    static func runAll() throws {
        print("  Running RecentHistoryTests...")
        testConversionHistoryItemInitialization()
        try testHistoryItemCodableAndEquality()
        testMiddleTruncationAndCompactTitles()
        testRecordSingleItem()
        testRecordMultipleItemsNewestFirst()
        testMaxCapacityPruning()
        testMRUDeduplication()
        testClearHistory()
        testUserDefaultsPersistence()
        try testHistoryActionHelperAndWorkspaceInteractions()
        testEmptyHistoryState()
        print("  ✔ RecentHistoryTests passed.")
    }

    private static func makeIsolatedSuite() -> (UserDefaults, String) {
        let suiteName = "com.lemonin.test.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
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
}
