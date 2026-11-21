import Foundation
import LemoninCore

struct AppPreferencesTests {
    static func runAll() throws {
        print("  Running AppPreferencesTests...")
        testDefaults()
        testCustomOutputFolder()
        testSoundEffectsToggle()
        testEnabledSlicesCustomization()
        testSliceDeduplicationAndCapping()
        testSliceMinimumConstraint()
        testResetToDefaults()

        // Output Destination UX Tests (v2)
        testSaveInSameFolderAsSourceDefaults()
        testIndependentStateAndPathPreservation()
        testConfiguredOutputFolderFallbacks()
        testResolveDestinationFolder()
        testResetToDefaultsWithDestinationMode()
        testBackwardCompatibilityLegacyDefaults()
        try testSnapshotEncodingDecodingBackwardCompatibility()

        // Stage 12 File-Based Pipeline & Backup Tests
        try testPipelineFileStorageAndSeeding()
        testPipelineSlugGenerationAndCollision()
        try testCleanJSONEncodingAndFlatSteps()
        try testBackwardCompatibilityLegacyJSON()
        try testCorruptedJSONFaultTolerance()
        try testFullBackupSystemAndCollisionResolution()
        testPathTraversalSecurity()

        // Configurable Allowed Source Apps Tests
        testAllowedSourceBundleIDsDefaultsAndNormalization()
        testAddAndRemoveAllowedSourceApplications()
        try testAllowedSourceBundleIDsBackupAndReset()
        try testAllowedSourceAppHelperBundleAndFallback()

        // Custom Trigger Keybind Persistence Tests
        try testTriggerKeybindPersistenceBackupAndReset()

        print("  ✔ AppPreferencesTests passed.")
    }

    private static func makeIsolatedPreferences() -> (AppPreferences, UserDefaults, String, URL, URL) {
        let suiteName = "com.arako.lemonin.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pipesDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_test_pipes_\(UUID().uuidString)")
        let backupsDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_test_backups_\(UUID().uuidString)")
        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: pipesDir, backupsDirectoryURL: backupsDir)
        return (prefs, defaults, suiteName, pipesDir, backupsDir)
    }

    static func testDefaults() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        assert(prefs.isSoundEffectsEnabled == true, "Sound effects must default to true")
        assert(prefs.customOutputFolderPath == nil, "Custom output folder must default to nil")
        assert(prefs.customOutputFolderURL == nil, "Custom output folder URL must default to nil")

        // Slices default to category defaultTargetFormats
        for category in SourceCategory.allCases {
            let slices = prefs.enabledSlices(for: category)
            assert(slices == category.defaultTargetFormats, "Category \(category) must return defaultTargetFormats")
        }
    }

    static func testCustomOutputFolder() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        let customDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_custom_pref_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
            try? FileManager.default.removeItem(at: customDir)
        }

        prefs.saveInSameFolderAsSource = false
        prefs.customOutputFolderPath = customDir.path
        assert(prefs.customOutputFolderPath == customDir.path, "Should retain custom output path")
        assert(prefs.customOutputFolderURL?.path == customDir.path, "Should match custom output folder URL path")

        // Setting to empty or whitespace should clear it
        prefs.customOutputFolderPath = "   "
        assert(prefs.customOutputFolderPath == nil, "Empty/whitespace path should clear customOutputFolderPath")
        assert(prefs.customOutputFolderURL == AppPreferences.defaultDownloadsURL, "Custom folder URL should fall back to Downloads when unchecked and path cleared")

        prefs.customOutputFolderURL = customDir
        assert(prefs.customOutputFolderPath == customDir.path, "Setting customOutputFolderURL should set path")
    }

    static func testSoundEffectsToggle() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        prefs.isSoundEffectsEnabled = false
        assert(prefs.isSoundEffectsEnabled == false, "Sound effects should be disabled")

        prefs.isSoundEffectsEnabled = true
        assert(prefs.isSoundEffectsEnabled == true, "Sound effects should be re-enabled")
    }

    static func testEnabledSlicesCustomization() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        let customSlices: [TargetFormat] = [.webp, .png, .pdf]
        prefs.setEnabledSlices(customSlices, for: .image)

        let loaded = prefs.enabledSlices(for: .image)
        assert(loaded == customSlices, "Should preserve custom slice ordering")
    }

    static func testSliceDeduplicationAndCapping() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Test deduplication
        let duplicated: [TargetFormat] = [.png, .webp, .png, .jpeg, .webp, .pdf]
        prefs.setEnabledSlices(duplicated, for: .image)
        let deduplicated = prefs.enabledSlices(for: .image)
        assert(deduplicated == [.png, .webp, .jpeg, .pdf], "Should remove duplicates while preserving first occurrence")

        // Test capping at 8 slices
        let nineSlices: [TargetFormat] = [.pdf, .webp, .jpeg, .png, .heic, .tiff, .m4a, .mp4, .gif]
        prefs.setEnabledSlices(nineSlices, for: .image)
        let capped = prefs.enabledSlices(for: .image)
        assert(capped.count == 8, "Must cap at 8 slices max")
        assert(capped == Array(nineSlices.prefix(8)), "Must preserve the first 8 slices")
    }

    static func testSliceMinimumConstraint() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Setting empty slice list should be rejected (must retain current or default)
        prefs.setEnabledSlices([], for: .image)
        let fallback = prefs.enabledSlices(for: .image)
        assert(!fallback.isEmpty, "Enabled slices must never be empty")
        assert(fallback == SourceCategory.image.defaultTargetFormats, "Should fall back to defaultTargetFormats")
    }

    static func testResetToDefaults() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        prefs.isSoundEffectsEnabled = false
        prefs.customOutputFolderPath = "/tmp/custom"
        prefs.setEnabledSlices([.tiff], for: .image)
        prefs.setEnabledSlices([.gif], for: .video)

        let historyManager = MainActor.assumeIsolated {
            let manager = ConversionHistoryManager(defaults: defaults)
            manager.record(
                sourceURL: URL(fileURLWithPath: "/tmp/old.png"),
                outputURL: URL(fileURLWithPath: "/tmp/old.pdf")
            )
            return manager
        }
        assert(MainActor.assumeIsolated { historyManager.items.count == 1 }, "History manager should hold 1 item before reset")

        prefs.resetToDefaults(historyManager: historyManager)

        assert(prefs.isSoundEffectsEnabled == true, "Reset should restore sound effects default")
        assert(prefs.customOutputFolderPath == nil, "Reset should clear custom output folder")
        assert(prefs.enabledSlices(for: .image) == SourceCategory.image.defaultTargetFormats, "Reset should restore image default slices")
        assert(prefs.enabledSlices(for: .video) == SourceCategory.video.defaultTargetFormats, "Reset should restore video default slices")
        assert(defaults.object(forKey: AppPreferences.Key.recentConversions) == nil, "Reset should clear recentConversions key")
        assert(MainActor.assumeIsolated { historyManager.items.isEmpty }, "Reset should clear synchronized history manager items")

        // Verify a subsequent record does not resurrect old items
        MainActor.assumeIsolated {
            historyManager.record(
                sourceURL: URL(fileURLWithPath: "/tmp/new.png"),
                outputURL: URL(fileURLWithPath: "/tmp/new.webp")
            )
            assert(historyManager.items.count == 1, "Only newly recorded item should exist after reset")
            assert(historyManager.items[0].sourceName == "new.png", "Old items must not be resurrected after reset")
        }
    }

    // MARK: - Stage 12: File-Based Pipeline Tests

    static func testPipelineFileStorageAndSeeding() throws {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // 1. Directory must exist after initialization
        assert(FileManager.default.fileExists(atPath: pipesDir.path), "Pipelines directory should be created on seed")

        // 2. Default presets must be saved as individual .json files
        for preset in ConversionPipeline.defaultPresets {
            let file = pipesDir.appendingPathComponent("\(preset.id).json")
            assert(FileManager.default.fileExists(atPath: file.path), "Default preset file must exist: \(file.lastPathComponent)")
        }
        assert(prefs.pipelines.count == ConversionPipeline.defaultPresets.count, "Must load all default presets")

        // 3. Add custom pipeline
        let custom = ConversionPipeline(
            id: "my-custom-pipeline",
            name: "My Custom Pipeline",
            icon: "star",
            description: "Custom test pipeline",
            supportedSources: [.image],
            steps: [.action(.copyToClipboard)]
        )
        prefs.addPipeline(custom)
        let customFile = pipesDir.appendingPathComponent("my-custom-pipeline.json")
        assert(FileManager.default.fileExists(atPath: customFile.path), "Added pipeline must create .json file")
        assert(prefs.pipelines.contains(where: { $0.id == "my-custom-pipeline" }), "Must contain added pipeline in memory")

        // 4. Update custom pipeline
        var updated = custom
        updated.description = "Updated description"
        prefs.updatePipeline(updated)
        let readData = try Data(contentsOf: customFile)
        let decodedUpdated = try JSONDecoder().decode(ConversionPipeline.self, from: readData)
        assert(decodedUpdated.description == "Updated description", "Updated description must be persisted to disk")

        // 5. Delete custom pipeline
        prefs.deletePipeline(id: "my-custom-pipeline")
        assert(!FileManager.default.fileExists(atPath: customFile.path), "Deleted pipeline file must be removed from disk")
        assert(!prefs.pipelines.contains(where: { $0.id == "my-custom-pipeline" }), "Deleted pipeline must not be in memory")
    }

    static func testPipelineSlugGenerationAndCollision() {
        let slug1 = ConversionPipeline.makeSlug(from: "WebP to Clipboard")
        assert(slug1 == "webp-to-clipboard", "Slug 1 expected 'webp-to-clipboard', got '\(slug1)'")

        let slug2 = ConversionPipeline.makeSlug(from: "  Dual PNG & PDF!!  ")
        assert(slug2 == "dual-png-pdf", "Slug 2 expected 'dual-png-pdf', got '\(slug2)'")

        // Collision handling
        let existing: Set<String> = ["my-preset", "my-preset-2"]
        let slugCollided = ConversionPipeline.makeSlug(from: "My Preset", existingIDs: existing)
        assert(slugCollided == "my-preset-3", "Collision expected 'my-preset-3', got '\(slugCollided)'")

        // Empty string fallback
        let slugEmpty = ConversionPipeline.makeSlug(from: "   ")
        assert(slugEmpty.hasPrefix("pipeline-"), "Empty name slug should start with pipeline-")
    }

    static func testCleanJSONEncodingAndFlatSteps() throws {
        let pipeline = ConversionPipeline(
            id: "clean-test",
            name: "Clean Test",
            icon: "gear",
            description: "Testing clean output",
            supportedSources: [.image],
            steps: [
                .convert(target: .png, saveOutput: false),
                .action(.copyToClipboard),
                .runCommand(config: CommandStepConfig(
                    command: "ffmpeg -i {input} -c copy {dir}/{filename}.mp4",
                    isDirectOutput: true,
                    expectedOutputPath: "{dir}/{filename}.mp4",
                    workingDirectory: "{dir}"
                ))
            ],
            shellInterpreter: "/bin/zsh"
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(pipeline)
        let jsonString = String(data: data, encoding: .utf8)!

        // Unescaped slashes
        assert(jsonString.contains("/bin/zsh"), "JSON must have unescaped /bin/zsh")
        assert(!jsonString.contains("\\/bin\\/zsh"), "JSON must not have escaped \\/bin\\/zsh")
        assert(jsonString.contains("{dir}/{filename}.mp4"), "JSON must have unescaped placeholders")

        // Zero step UUIDs in JSON
        // Top-level pipeline has "id" : "clean-test", but steps and command config must NOT have "id"
        let matches = jsonString.components(separatedBy: "\"id\" :")
        assert(matches.count == 2, "Only top-level pipeline should have 'id' in JSON (expected 2 components, got \(matches.count))")

        // Flat step format
        assert(jsonString.contains("\"type\" : \"convert\""), "Must contain flat convert step")
        assert(jsonString.contains("\"type\" : \"action\""), "Must contain flat action step")
        assert(jsonString.contains("\"type\" : \"runCommand\""), "Must contain flat runCommand step")
        assert(!jsonString.contains("\"kind\""), "Must not contain nested 'kind'")
    }

    static func testBackwardCompatibilityLegacyJSON() throws {
        let legacyJSON = """
        {
            "id": "11111111-2222-3333-4444-555555555555",
            "name": "Legacy Nested Kind Pipeline",
            "icon": "arrow.triangle.branch",
            "description": "Legacy format with nested kind",
            "supportedSources": ["image"],
            "steps": [
                {
                    "id": "99999999-9999-9999-9999-999999999999",
                    "kind": {
                        "convert": {
                            "target": "png",
                            "saveOutput": false
                        }
                    }
                },
                {
                    "id": "88888888-8888-8888-8888-888888888888",
                    "kind": {
                        "action": "copyToClipboard"
                    }
                }
            ],
            "isEnabled": true
        }
        """

        let data = legacyJSON.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConversionPipeline.self, from: data)

        assert(decoded.id == "11111111-2222-3333-4444-555555555555", "Decoded legacy ID")
        assert(decoded.steps.count == 2, "Decoded legacy steps count")
        assert(decoded.steps[0].displayName == "Convert to PNG (Temp)", "Legacy convert step displayName")
        assert(decoded.steps[1].displayName == "Copy to Clipboard", "Legacy action step displayName")
    }

    static func testCorruptedJSONFaultTolerance() throws {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Inject corrupted JSON file
        let corruptFile = pipesDir.appendingPathComponent("corrupted-preset.json")
        try "{ invalid json syntax !! ".write(to: corruptFile, atomically: true, encoding: .utf8)

        // Reload
        prefs.reloadPipelinesFromDisk()

        // Valid default presets should still be loaded
        assert(prefs.pipelines.count == ConversionPipeline.defaultPresets.count, "Corrupted file must be skipped, remaining valid presets loaded")
        assert(prefs.pipelines.contains(where: { $0.id == "video-rebuild" }), "video-rebuild preset present")
    }

    static func testFullBackupSystemAndCollisionResolution() throws {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // 1. Create first backup
        let backup1 = try prefs.createBackup(reason: "unit-test-1")
        assert(FileManager.default.fileExists(atPath: backup1.path), "Backup directory 1 must exist")

        let settingsFile1 = backup1.appendingPathComponent("settings.json")
        assert(FileManager.default.fileExists(atPath: settingsFile1.path), "settings.json must exist in backup 1")

        let pipelinesFolder1 = backup1.appendingPathComponent("pipelines")
        assert(FileManager.default.fileExists(atPath: pipelinesFolder1.path), "pipelines folder must exist in backup 1")
        assert(FileManager.default.fileExists(atPath: pipelinesFolder1.appendingPathComponent("video-rebuild.json").path), "Preset json in backup 1")

        // Verify settings snapshot content
        let settingsData = try Data(contentsOf: settingsFile1)
        let snapshot = try JSONDecoder().decode(AppSettingsSnapshot.self, from: settingsData)
        assert(snapshot.backupReason == "unit-test-1", "Snapshot backupReason")
        assert(snapshot.isSoundEffectsEnabled == prefs.isSoundEffectsEnabled, "Snapshot sound effects")

        // 2. Immediate second backup in same second -> Collision resolution
        let backup2 = try prefs.createBackup(reason: "unit-test-2")
        assert(backup1.path != backup2.path, "Backup 2 must have a distinct path from backup 1")
        assert(backup2.lastPathComponent.hasSuffix("_2"), "Backup 2 must append collision suffix '_2', got '\(backup2.lastPathComponent)'")
        assert(FileManager.default.fileExists(atPath: backup2.appendingPathComponent("settings.json").path), "settings.json must exist in backup 2")
    }

    static func testPathTraversalSecurity() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Malicious IDs containing path traversal characters
        let url1 = prefs.fileURL(for: "../../etc/passwd")
        // Sanitizer strips dots and slashes; if non-empty, checks prefix inside pipesDir
        if let url = url1 {
            let baseDir = pipesDir.resolvingSymlinksInPath().standardizedFileURL.path
            let basePathWithSlash = baseDir.hasSuffix("/") ? baseDir : baseDir + "/"
            assert(url.path.hasPrefix(basePathWithSlash), "Sanitized URL must remain strictly inside pipesDir")
        }

        let url2 = prefs.fileURL(for: "/System/Library/CoreServices/Finder.app")
        if let url = url2 {
            let baseDir = pipesDir.resolvingSymlinksInPath().standardizedFileURL.path
            let basePathWithSlash = baseDir.hasSuffix("/") ? baseDir : baseDir + "/"
            assert(url.path.hasPrefix(basePathWithSlash), "Sanitized URL must remain strictly inside pipesDir")
        }

        let urlEmpty = prefs.fileURL(for: "../..")
        assert(urlEmpty == nil, "Path traversal with only dots and slashes should sanitize to empty and return nil")
    }

    // MARK: - Output Destination UX Tests (v2)

    static func testSaveInSameFolderAsSourceDefaults() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        assert(prefs.saveInSameFolderAsSource == true, "Fresh instance must default saveInSameFolderAsSource to true")
        assert(prefs.customOutputFolderPath == nil, "Fresh instance customOutputFolderPath must be nil")
        assert(prefs.customOutputFolderURL == nil, "Fresh instance customOutputFolderURL must be nil")
        assert(prefs.configuredOutputFolderURL == AppPreferences.defaultDownloadsURL, "Fresh instance configuredOutputFolderURL must be defaultDownloadsURL")
    }

    static func testIndependentStateAndPathPreservation() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        let customDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_preserve_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: customDir)
        }

        // Setting customOutputFolderPath updates configuredOutputFolderURL without touching saveInSameFolderAsSource
        prefs.customOutputFolderPath = customDir.path
        assert(prefs.saveInSameFolderAsSource == true, "Setting custom path must not change saveInSameFolderAsSource")
        assert(prefs.configuredOutputFolderURL.standardizedFileURL.path == customDir.standardizedFileURL.path, "configuredOutputFolderURL must match configured path")
        assert(prefs.customOutputFolderURL == nil, "customOutputFolderURL must be nil while saveInSameFolderAsSource is true")

        // Unchecking saveInSameFolderAsSource exposes customOutputFolderURL
        prefs.saveInSameFolderAsSource = false
        assert(prefs.customOutputFolderURL?.standardizedFileURL.path == customDir.standardizedFileURL.path, "customOutputFolderURL should return configuredOutputFolderURL when false")

        // Toggling back to true hides customOutputFolderURL but preserves customOutputFolderPath
        prefs.saveInSameFolderAsSource = true
        assert(prefs.customOutputFolderURL == nil, "customOutputFolderURL must be nil when toggled back to true")
        assert(prefs.customOutputFolderPath == customDir.path, "customOutputFolderPath must be preserved")
    }

    static func testConfiguredOutputFolderFallbacks() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // When nil -> defaultDownloadsURL
        prefs.customOutputFolderPath = nil
        assert(prefs.configuredOutputFolderURL == AppPreferences.defaultDownloadsURL, "Nil path must fall back to defaultDownloadsURL")

        // When whitespace -> defaultDownloadsURL
        prefs.customOutputFolderPath = "   "
        assert(prefs.configuredOutputFolderURL == AppPreferences.defaultDownloadsURL, "Whitespace path must fall back to defaultDownloadsURL")

        // When nonexistent on disk -> defaultDownloadsURL
        prefs.customOutputFolderPath = "/nonexistent_folder_abc123"
        assert(prefs.configuredOutputFolderURL == AppPreferences.defaultDownloadsURL, "Nonexistent folder must fall back to defaultDownloadsURL")

        // When existing temporary directory -> returns that directory
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_fallback_valid_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        prefs.customOutputFolderPath = tempDir.path
        assert(prefs.configuredOutputFolderURL.standardizedFileURL.path == tempDir.standardizedFileURL.path, "Existing folder must be returned")
    }

    static func testResolveDestinationFolder() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        let tempDir = FileManager.default.temporaryDirectory
        let sampleSourceFile = tempDir.appendingPathComponent("sample_image_\(UUID().uuidString).png")
        try? "test".write(to: sampleSourceFile, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: sampleSourceFile)
        }

        let customDir = tempDir.appendingPathComponent("lemonin_dest_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: customDir)
        }
        prefs.customOutputFolderPath = customDir.path

        // 1. saveInSameFolderAsSource == true + existing source file -> source parent directory
        prefs.saveInSameFolderAsSource = true
        let resolvedSame = prefs.resolveDestinationFolder(for: sampleSourceFile)
        assert(resolvedSame.standardizedFileURL.path == tempDir.standardizedFileURL.path, "Should resolve to source file parent directory")

        // 2. saveInSameFolderAsSource == true + sourceURL == nil -> configuredOutputFolderURL
        let resolvedNil = prefs.resolveDestinationFolder(for: nil)
        assert(resolvedNil.standardizedFileURL.path == customDir.standardizedFileURL.path, "nil sourceURL should resolve to configuredOutputFolderURL")

        // 3. saveInSameFolderAsSource == true + nonexistent source parent -> configuredOutputFolderURL
        let nonexistentSource = URL(fileURLWithPath: "/nonexistent_parent_xyz/file.png")
        let resolvedNonexistent = prefs.resolveDestinationFolder(for: nonexistentSource)
        assert(resolvedNonexistent.standardizedFileURL.path == customDir.standardizedFileURL.path, "Nonexistent parent dir should fall back to configuredOutputFolderURL")

        // 4. saveInSameFolderAsSource == false + valid source file -> configuredOutputFolderURL
        prefs.saveInSameFolderAsSource = false
        let resolvedCustom = prefs.resolveDestinationFolder(for: sampleSourceFile)
        assert(resolvedCustom.standardizedFileURL.path == customDir.standardizedFileURL.path, "Should resolve to configuredOutputFolderURL when false")

        // 5. saveInSameFolderAsSource == false + sourceURL == nil -> configuredOutputFolderURL
        let resolvedCustomNil = prefs.resolveDestinationFolder(for: nil)
        assert(resolvedCustomNil.standardizedFileURL.path == customDir.standardizedFileURL.path, "Should resolve to configuredOutputFolderURL when nil")
    }

    static func testResetToDefaultsWithDestinationMode() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        prefs.saveInSameFolderAsSource = false
        prefs.customOutputFolderPath = "/tmp/lemonin_to_reset"

        prefs.resetToDefaults()

        assert(prefs.saveInSameFolderAsSource == true, "resetToDefaults must restore saveInSameFolderAsSource to true")
        assert(prefs.customOutputFolderPath == nil, "resetToDefaults must clear customOutputFolderPath")
        assert(prefs.customOutputFolderURL == nil, "customOutputFolderURL must be nil after reset")
    }

    static func testBackwardCompatibilityLegacyDefaults() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Domain with existing customOutputFolderPath but no saveInSameFolderAsSource key
        defaults.set("/tmp/legacy_folder", forKey: AppPreferences.Key.customOutputFolderPath)
        defaults.removeObject(forKey: AppPreferences.Key.saveInSameFolderAsSource)
        assert(prefs.saveInSameFolderAsSource == false, "Legacy domain with customOutputFolderPath set must resolve saveInSameFolderAsSource to false")

        // Domain with neither key set
        defaults.removeObject(forKey: AppPreferences.Key.customOutputFolderPath)
        defaults.removeObject(forKey: AppPreferences.Key.saveInSameFolderAsSource)
        assert(prefs.saveInSameFolderAsSource == true, "Legacy domain with neither key must default saveInSameFolderAsSource to true")
        assert(prefs.customOutputFolderURL == nil, "customOutputFolderURL must be nil")
    }

    static func testSnapshotEncodingDecodingBackwardCompatibility() throws {
        // 1. Encode and decode current snapshot format
        let original = AppSettingsSnapshot(
            isSoundEffectsEnabled: false,
            customOutputFolderPath: "/tmp/test",
            saveInSameFolderAsSource: false,
            radialMenuStyle: .concentric,
            enabledSlices: ["image": [.png, .jpeg]]
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(original)
        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: data)
        assert(decoded == original, "Decoded snapshot must equal original snapshot")
        assert(decoded.saveInSameFolderAsSource == false, "saveInSameFolderAsSource must decode to false")

        // 2. Decode legacy snapshot with outputDestinationMode == "customFolder"
        let legacyCustomJSON = """
        {
            "isSoundEffectsEnabled": true,
            "customOutputFolderPath": "/tmp/custom",
            "outputDestinationMode": "customFolder",
            "radialMenuStyle": "concentric",
            "enabledSlices": {},
            "backupTimestamp": 0
        }
        """.data(using: .utf8)!
        let decodedLegacyCustom = try JSONDecoder().decode(AppSettingsSnapshot.self, from: legacyCustomJSON)
        assert(decodedLegacyCustom.saveInSameFolderAsSource == false, "outputDestinationMode == customFolder must decode to saveInSameFolderAsSource == false")

        // 3. Decode legacy snapshot with outputDestinationMode == "sameAsSource"
        let legacySameJSON = """
        {
            "isSoundEffectsEnabled": true,
            "customOutputFolderPath": "/tmp/custom",
            "outputDestinationMode": "sameAsSource",
            "radialMenuStyle": "concentric",
            "enabledSlices": {},
            "backupTimestamp": 0
        }
        """.data(using: .utf8)!
        let decodedLegacySame = try JSONDecoder().decode(AppSettingsSnapshot.self, from: legacySameJSON)
        assert(decodedLegacySame.saveInSameFolderAsSource == true, "outputDestinationMode == sameAsSource must decode to saveInSameFolderAsSource == true")
        assert(decodedLegacySame.allowedSourceBundleIDs == [DragSessionStateMachine.finderBundleIdentifier], "Legacy snapshot without allowedSourceBundleIDs must default to Finder")
    }

    // MARK: - Configurable Allowed Source Apps Tests

    static func testAllowedSourceBundleIDsDefaultsAndNormalization() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Default must be Finder only
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder"], "Default allowedSourceBundleIDs must be Finder only")
        assert(prefs.allowedSourceBundleIdentifierSet == ["com.apple.finder"], "Default allowedSourceBundleIdentifierSet must contain Finder")

        // Normalization: trims whitespace, removes empties, deduplicates case-insensitively, pins Finder at index 0
        prefs.allowedSourceBundleIDs = [
            "  ",
            "com.apple.Safari",
            "COM.APPLE.FINDER",
            "com.apple.safari",
            " com.google.Chrome ",
            "",
            "COM.GOOGLE.CHROME"
        ]
        assert(
            prefs.allowedSourceBundleIDs == ["com.apple.finder", "com.apple.Safari", "com.google.Chrome"],
            "Normalization must pin Finder at index 0, trim whitespace, remove empties, and deduplicate case-insensitively preserving first casing"
        )

        // Direct UserDefaults corruption with empty array or missing Finder still returns Finder pinned at index 0
        defaults.set([], forKey: AppPreferences.Key.allowedSourceBundleIDs)
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder"], "Corrupted empty array in UserDefaults must still yield Finder")

        defaults.set(["com.apple.Safari"], forKey: AppPreferences.Key.allowedSourceBundleIDs)
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder", "com.apple.Safari"], "Corrupted list omitting Finder must still pin Finder at index 0")
    }

    static func testAddAndRemoveAllowedSourceApplications() {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        assert(prefs.addAllowedSourceApplication(bundleIdentifier: "com.apple.Safari") == true, "Adding Safari must return true")
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder", "com.apple.Safari"], "Safari must be appended after Finder")
        assert(prefs.allowedSourceBundleIdentifierSet == ["com.apple.finder", "com.apple.Safari"], "Set must include Safari")

        // Duplicate / case-variant / Finder / empty additions return false
        assert(prefs.addAllowedSourceApplication(bundleIdentifier: "com.apple.safari") == false, "Case-variant duplicate Safari must return false")
        assert(prefs.addAllowedSourceApplication(bundleIdentifier: "com.apple.finder") == false, "Adding Finder must return false")
        assert(prefs.addAllowedSourceApplication(bundleIdentifier: "   ") == false, "Adding empty/whitespace bundle ID must return false")
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder", "com.apple.Safari"], "List must remain unchanged after rejected additions")

        // Removing Finder (any casing) is a no-op returning false
        assert(prefs.removeAllowedSourceApplication(bundleIdentifier: "com.apple.finder") == false, "Removing Finder must return false")
        assert(prefs.removeAllowedSourceApplication(bundleIdentifier: "COM.APPLE.FINDER") == false, "Removing uppercase Finder must return false")
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder", "com.apple.Safari"], "Finder must never be removed")

        // Removing Safari (case-insensitive) succeeds
        assert(prefs.removeAllowedSourceApplication(bundleIdentifier: "com.apple.safari") == true, "Removing Safari must return true")
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder"], "Only Finder should remain after removing Safari")

        // Removing nonexistent ID returns false
        assert(prefs.removeAllowedSourceApplication(bundleIdentifier: "com.example.Missing") == false, "Removing nonexistent ID must return false")
    }

    static func testAllowedSourceBundleIDsBackupAndReset() throws {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        prefs.addAllowedSourceApplication(bundleIdentifier: "com.apple.Safari")
        prefs.addAllowedSourceApplication(bundleIdentifier: "com.apple.Preview")

        let backupDir = try prefs.createBackup(reason: "allowed-apps-backup")
        let settingsData = try Data(contentsOf: backupDir.appendingPathComponent("settings.json"))
        let snapshot = try JSONDecoder().decode(AppSettingsSnapshot.self, from: settingsData)
        assert(snapshot.allowedSourceBundleIDs == ["com.apple.finder", "com.apple.Safari", "com.apple.Preview"], "Snapshot must persist allowedSourceBundleIDs")

        // Legacy snapshot JSON without allowedSourceBundleIDs
        let legacyJSON = """
        {
            "isSoundEffectsEnabled": true,
            "customOutputFolderPath": null,
            "saveInSameFolderAsSource": true,
            "radialMenuStyle": "concentric",
            "enabledSlices": {},
            "backupTimestamp": 0
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppSettingsSnapshot.self, from: legacyJSON)
        assert(decodedLegacy.allowedSourceBundleIDs == ["com.apple.finder"], "Legacy snapshot without allowedSourceBundleIDs must default to Finder")

        // Reset to defaults clears custom allowed apps
        prefs.resetToDefaults()
        assert(defaults.object(forKey: AppPreferences.Key.allowedSourceBundleIDs) == nil, "resetToDefaults must clear allowedSourceBundleIDs UserDefaults key")
        assert(prefs.allowedSourceBundleIDs == ["com.apple.finder"], "resetToDefaults must restore Finder-only default")
    }

    static func testAllowedSourceAppHelperBundleAndFallback() throws {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_allowed_apps_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        // Helper to build minimal synthetic .app bundle
        func makeAppBundle(name: String, infoPlist: [String: Any]?) throws -> URL {
            let appURL = tempRoot.appendingPathComponent("\(name).app", isDirectory: true)
            let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
            if let plist = infoPlist {
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
            }
            return appURL
        }

        let validAppURL = try makeAppBundle(name: "ValidApp", infoPlist: [
            "CFBundleIdentifier": "com.example.ValidApp",
            "CFBundleDisplayName": "Valid Sample App"
        ])
        let symlinkAppURL = tempRoot.appendingPathComponent("ValidAppLink.app")
        try FileManager.default.createSymbolicLink(at: symlinkAppURL, withDestinationURL: validAppURL)

        let noIDAppURL = try makeAppBundle(name: "NoID", infoPlist: [
            "CFBundleName": "Missing Identifier App"
        ])
        let selfAppURL = try makeAppBundle(name: "Lemonin", infoPlist: [
            "CFBundleIdentifier": "com.arako.lemonin",
            "CFBundleName": "Lemonin"
        ])
        let finderAppURL = try makeAppBundle(name: "Finder", infoPlist: [
            "CFBundleIdentifier": "com.apple.finder",
            "CFBundleName": "Finder"
        ])
        let nonAppFileURL = tempRoot.appendingPathComponent("notanapp.txt")
        try "hello".write(to: nonAppFileURL, atomically: true, encoding: .utf8)

        // Bundle ID & display name extraction
        assert(AllowedSourceAppHelper.bundleIdentifier(forApplicationURL: validAppURL) == "com.example.ValidApp", "Must extract CFBundleIdentifier from valid .app")
        assert(AllowedSourceAppHelper.bundleIdentifier(forApplicationURL: symlinkAppURL) == "com.example.ValidApp", "Must resolve symlinked .app bundle")
        assert(AllowedSourceAppHelper.bundleIdentifier(forApplicationURL: noIDAppURL) == nil, "Must return nil for .app missing CFBundleIdentifier")
        assert(AllowedSourceAppHelper.bundleIdentifier(forApplicationURL: nonAppFileURL) == nil, "Must return nil for non-.app file")

        // addApplication results
        let addValid = AllowedSourceAppHelper.addApplication(at: validAppURL, to: prefs, selfBundleIdentifier: "com.arako.lemonin")
        assert(addValid == .added(bundleIdentifier: "com.example.ValidApp", displayName: "Valid Sample App"), "Valid app must be added")

        let addDuplicateViaSymlink = AllowedSourceAppHelper.addApplication(at: symlinkAppURL, to: prefs, selfBundleIdentifier: "com.arako.lemonin")
        assert(addDuplicateViaSymlink == .alreadyExists(bundleIdentifier: "com.example.ValidApp", displayName: "Valid Sample App"), "Symlink pointing to already-added app must report alreadyExists")

        let addFinder = AllowedSourceAppHelper.addApplication(at: finderAppURL, to: prefs, selfBundleIdentifier: "com.arako.lemonin")
        assert(addFinder == .alreadyExists(bundleIdentifier: "com.apple.finder", displayName: "Finder"), "Finder must report alreadyExists")

        let addInvalid = AllowedSourceAppHelper.addApplication(at: noIDAppURL, to: prefs, selfBundleIdentifier: "com.arako.lemonin")
        assert(addInvalid == .invalidBundle, "Bundle without CFBundleIdentifier must return invalidBundle")

        let addNonApp = AllowedSourceAppHelper.addApplication(at: nonAppFileURL, to: prefs, selfBundleIdentifier: "com.arako.lemonin")
        assert(addNonApp == .invalidBundle, "Non-.app file must return invalidBundle")

        let addSelf = AllowedSourceAppHelper.addApplication(at: selfAppURL, to: prefs, selfBundleIdentifier: "com.arako.lemonin")
        assert(addSelf == .selfApplicationRejected, "Lemonin itself must return selfApplicationRejected")

        // resolveDescriptor: installed vs uninstalled fallback
        let installedDesc = AllowedSourceAppHelper.resolveDescriptor(
            bundleIdentifier: "com.example.ValidApp",
            appURLResolver: { id in id == "com.example.ValidApp" ? validAppURL : nil }
        )
        assert(installedDesc.isInstalled == true, "Installed app descriptor must set isInstalled = true")
        assert(installedDesc.displayName == "Valid Sample App", "Installed app descriptor must use localized/bundle display name")
        assert(installedDesc.isPinnedDefault == false, "Non-Finder app must not be pinned default")

        let missingPathDesc = AllowedSourceAppHelper.resolveDescriptor(
            bundleIdentifier: "com.example.Deleted",
            appURLResolver: { _ in tempRoot.appendingPathComponent("Deleted.app") }
        )
        assert(missingPathDesc.isInstalled == false, "App path not existing on disk must fall back to isInstalled = false")
        assert(missingPathDesc.displayName == "com.example.Deleted", "Uninstalled app must fall back to bundle ID as displayName")
        assert(missingPathDesc.applicationURL == nil, "Uninstalled app must have nil applicationURL")

        let nilResolverDesc = AllowedSourceAppHelper.resolveDescriptor(
            bundleIdentifier: "com.apple.finder",
            appURLResolver: { _ in nil }
        )
        assert(nilResolverDesc.isPinnedDefault == true, "Finder descriptor must have isPinnedDefault = true")
        assert(nilResolverDesc.isInstalled == false, "Descriptor with nil resolver URL must have isInstalled = false")

        // Compile-time Sendable verification
        func requireSendable<T: Sendable>(_ value: T) -> T { value }
        _ = requireSendable(installedDesc)
        _ = requireSendable(addValid)
    }

    static func testTriggerKeybindPersistenceBackupAndReset() throws {
        let (prefs, defaults, suiteName, pipesDir, backupsDir) = makeIsolatedPreferences()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        // Default must be .defaultShift
        assert(prefs.triggerKeybindConfig == .defaultShift, "Default triggerKeybindConfig must be .defaultShift")

        // Persist custom combo + distinguishLeftRightModifiers
        let custom = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.leftControl, TriggerKey.rightOption, TriggerKey.keyA]),
            distinguishLeftRightModifiers: true
        )
        prefs.triggerKeybindConfig = custom
        assert(prefs.triggerKeybindConfig == custom, "Persisted custom trigger config must round-trip")
        assert(prefs.triggerKeybindConfig.isCustomActive, "Custom trigger must be active")

        // Switching back to defaultShift preserves the saved customCombo while disabling custom mode
        var switchedBack = prefs.triggerKeybindConfig
        switchedBack.mode = .defaultShift
        prefs.triggerKeybindConfig = switchedBack
        assert(prefs.triggerKeybindConfig.mode == .defaultShift, "Switching to defaultShift must turn custom mode off")
        assert(prefs.triggerKeybindConfig.customCombo == custom.customCombo, "Saved customCombo should be retained for quick re-enable")

        // Re-enable custom mode and verify backup snapshot includes triggerKeybindConfig
        prefs.triggerKeybindConfig = custom
        let backupDir = try prefs.createBackup(reason: "trigger-keybind-backup")
        let settingsData = try Data(contentsOf: backupDir.appendingPathComponent("settings.json"))
        let snapshot = try JSONDecoder().decode(AppSettingsSnapshot.self, from: settingsData)
        assert(snapshot.triggerKeybindConfig == custom, "Backup snapshot must persist triggerKeybindConfig")

        // Legacy snapshot JSON without triggerKeybindConfig must default to .defaultShift
        let legacyJSON = """
        {
            "isSoundEffectsEnabled": true,
            "customOutputFolderPath": null,
            "saveInSameFolderAsSource": true,
            "radialMenuStyle": "concentric",
            "enabledSlices": {},
            "backupTimestamp": 0
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppSettingsSnapshot.self, from: legacyJSON)
        assert(decodedLegacy.triggerKeybindConfig == .defaultShift, "Legacy snapshot without triggerKeybindConfig must default to .defaultShift")

        // Snapshot JSON with unknown/corrupt triggerKeybindConfig mode must fall back to .defaultShift instead of failing decode
        let corruptTriggerSnapshotJSON = """
        {
            "isSoundEffectsEnabled": true,
            "customOutputFolderPath": null,
            "saveInSameFolderAsSource": true,
            "radialMenuStyle": "concentric",
            "enabledSlices": {},
            "triggerKeybindConfig": { "mode": "futureUnknownMode", "distinguishLeftRightModifiers": false },
            "backupTimestamp": 0
        }
        """.data(using: .utf8)!
        let decodedCorruptTrigger = try JSONDecoder().decode(AppSettingsSnapshot.self, from: corruptTriggerSnapshotJSON)
        assert(decodedCorruptTrigger.triggerKeybindConfig == .defaultShift, "Snapshot with unknown triggerKeybindConfig mode must fall back to .defaultShift")

        // Corrupted UserDefaults payload must fall back safely to .defaultShift
        defaults.set(Data("not-json".utf8), forKey: AppPreferences.Key.triggerKeybindConfig)
        assert(prefs.triggerKeybindConfig == .defaultShift, "Corrupted triggerKeybindConfig data must fall back to .defaultShift")

        // Reset to defaults clears triggerKeybindConfig
        prefs.triggerKeybindConfig = custom
        prefs.resetToDefaults()
        assert(defaults.object(forKey: AppPreferences.Key.triggerKeybindConfig) == nil, "resetToDefaults must clear triggerKeybindConfig key")
        assert(prefs.triggerKeybindConfig == .defaultShift, "resetToDefaults must restore .defaultShift")
    }
}
