import Foundation
import CoreGraphics
import ImageIO
import AppKit
import UniformTypeIdentifiers
import LemoninCore

@MainActor
struct PipelineEngineTests {
    static func runAll() async throws {
        print("  Running PipelineEngineTests...")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pipeline_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let sourcePNG = tempDir.appendingPathComponent("test_source.png")
        try createSyntheticPNG(at: sourcePNG, width: 64, height: 64)

        try await testTC1_WebPToClipboard(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC2_DualConversionChaining(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC3_IntermediateFileCleanupOnFailure(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC4_EmptyPipelineValidation(sourceURL: sourcePNG)
        try await testTC5_MissingSourceFile()
        try testTC6_PipelineCodableAndPersistence()
        try await testTC7_MockClipboardErrorHandling(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC8_ActionRevealInFinderAndDefaultApp(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC9_DefaultDestinationFolderPreservation(sourceURL: sourcePNG)
        try await testTC10_CancellationHandling(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC11_EphemeralClipboardIsolation(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC12_MultipleSequentialConversionsChaining(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC13_PlaceholderParsingAndSubstitution(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC13b_SpacesInFileNameAndPathEscaping(tempDir: tempDir)
        try await testTC14_ShellInterpreterExecution(sourceURL: sourcePNG, tempDir: tempDir)
        try testTC15_EnvironmentPATHAutoInjection()
        try await testTC15b_PipeBufferDeadlockPrevention(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC16_NonZeroExitCodeErrorHandling(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC17_OnErrorCommandTriggeringOnFailure(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC18_DirectOutputMode(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC18b_DirectOutputMissingFileDetection(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC18c_DirectOutputMissingExpectedPathValidation(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC19_IndirectOutputMode(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC20_ProcessCancellationSafety(sourceURL: sourcePNG, tempDir: tempDir)
        testTC21_PresetVideoRebuildValidation()
        try testTC22_BackwardCompatibilityDeserialization()

        print("  ✔ PipelineEngineTests passed (26/26 test cases).")
    }

    // MARK: - TC1: WebP/Image to Clipboard without keeping disk file
    static func testTC1_WebPToClipboard(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        let pipeline = ConversionPipeline.webpToClipboard
        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)

        assert(result.executedStepsCount == 2, "TC1: Expected 2 executed steps, got \(result.executedStepsCount)")
        assert(result.savedOutputURLs.isEmpty, "TC1: Expected 0 saved output URLs, got \(result.savedOutputURLs.count)")
        assert(mockClipboard.copyImageCallCount == 1, "TC1: Expected 1 copyImage call, got \(mockClipboard.copyImageCallCount)")
        assert(mockClipboard.copiedImageRecords.first?.isPersistent == false, "TC1: Image record must be ephemeral (isPersistent == false)")

        // Verify intermediate file has been deleted by defer cleanup
        assert(!FileManager.default.fileExists(atPath: result.finalURL.path), "TC1: Ephemeral finalURL must be cleaned up from disk")
    }

    // MARK: - TC2: Dual Conversion Chaining (saves both PNG and PDF)
    static func testTC2_DualConversionChaining(sourceURL: URL, tempDir: URL) async throws {
        let outDir = tempDir.appendingPathComponent("tc2_out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let engine = PipelineEngine()
        let pipeline = ConversionPipeline.dualPngAndPdf
        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: outDir)

        assert(result.executedStepsCount == 2, "TC2: Expected 2 executed steps")
        assert(result.savedOutputURLs.count == 2, "TC2: Expected 2 saved output files")

        for url in result.savedOutputURLs {
            assert(FileManager.default.fileExists(atPath: url.path), "TC2: Output file must exist on disk: \(url.lastPathComponent)")
            assert(url.deletingLastPathComponent().path == outDir.path, "TC2: Output must be saved in outDir")
        }

        let extensions = Set(result.savedOutputURLs.map { $0.pathExtension.lowercased() })
        assert(extensions.contains("png") && extensions.contains("pdf"), "TC2: Must contain both .png and .pdf")
    }

    // MARK: - TC3: Intermediate File Cleanup on Failure
    static func testTC3_IntermediateFileCleanupOnFailure(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        mockClipboard.shouldThrow = true
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        // Step 1: Temp convert to TIFF, Step 2: Fails at clipboard
        let pipeline = ConversionPipeline(
            name: "Failing Pipeline",
            steps: [
                .convert(target: .tiff, saveOutput: false),
                .action(.copyToClipboard)
            ]
        )

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC3: Pipeline was expected to throw")
        } catch {
            // Expected failure: now verify intermediate files cleanup
        }

        // Check that no leftover lemonin_pipeline_* directories exist in NSTemporaryDirectory
        let tempRoot = FileManager.default.temporaryDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) ?? []
        let lingeringPipelineDirs = contents.filter { $0.hasPrefix("lemonin_pipeline_") }
        assert(lingeringPipelineDirs.isEmpty, "TC3: No lingering lemonin_pipeline_* dirs should exist in temp, found: \(lingeringPipelineDirs)")
    }

    // MARK: - TC4: Empty Pipeline Validation
    static func testTC4_EmptyPipelineValidation(sourceURL: URL) async throws {
        let engine = PipelineEngine()
        let emptyPipeline = ConversionPipeline(name: "Empty", steps: [])

        do {
            _ = try await engine.execute(pipeline: emptyPipeline, sourceURL: sourceURL)
            fatalError("TC4: Empty pipeline should throw")
        } catch PipelineError.emptyPipeline {
            // Expected
        } catch {
            fatalError("TC4: Expected PipelineError.emptyPipeline, got \(error)")
        }
    }

    // MARK: - TC5: Missing Source File
    static func testTC5_MissingSourceFile() async throws {
        let engine = PipelineEngine()
        let missingURL = URL(fileURLWithPath: "/tmp/non_existent_\(UUID().uuidString).png")
        let pipeline = ConversionPipeline.defaultPresets[0]

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: missingURL)
            fatalError("TC5: Missing source should throw")
        } catch PipelineError.sourceFileNotFound(let url) {
            assert(url == missingURL, "TC5: Reported URL must match missing URL")
        } catch {
            fatalError("TC5: Expected PipelineError.sourceFileNotFound, got \(error)")
        }
    }

    // MARK: - TC6: Pipeline Codable & Persistence
    static func testTC6_PipelineCodableAndPersistence() throws {
        let pipeline = ConversionPipeline(
            id: "custom-webp-to-pdf-chainer",
            name: "Custom WebP to PDF Chainer",
            icon: "doc.badge.plus",
            description: "Test description",
            supportedSources: [.image, .pdf],
            steps: [
                .convert(target: .png, saveOutput: false),
                .convert(target: .pdf, saveOutput: true),
                .action(.revealInFinder)
            ],
            isEnabled: true
        )

        // Test JSON encode/decode
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(pipeline)
        let jsonString = String(data: data, encoding: .utf8)!

        // Verify clean JSON: unescaped slashes & zero step UUIDs
        assert(jsonString.contains("/bin/zsh"), "TC6: JSON must contain unescaped slashes (/bin/zsh)")
        assert(!jsonString.contains("\\/bin\\/zsh"), "TC6: JSON must not escape slashes")
        assert(jsonString.contains("\"type\" : \"convert\""), "TC6: JSON step must use flat 'type': 'convert'")
        assert(jsonString.contains("\"type\" : \"action\""), "TC6: JSON step must use flat 'type': 'action'")

        let decoded = try JSONDecoder().decode(ConversionPipeline.self, from: data)

        assert(decoded.id == pipeline.id, "TC6: ID must match")
        assert(decoded.name == pipeline.name, "TC6: Name must match")
        assert(decoded.icon == pipeline.icon, "TC6: Icon must match")
        assert(decoded.supportedSources == pipeline.supportedSources, "TC6: Sources must match")
        assert(decoded.steps.count == 3, "TC6: Steps count must match")
        assert(decoded.steps[0].displayName == "Convert to PNG (Temp)", "TC6: Step 0 displayName")
        assert(decoded.steps[1].displayName == "Save PDF", "TC6: Step 1 displayName")
        assert(decoded.steps[2].displayName == "Reveal in Finder", "TC6: Step 2 displayName")

        // Test AppPreferences file-based persistence with isolated directories
        let suiteName = "com.arako.lemonin.test.pipeline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let testPipesDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_tc6_pipes_\(UUID().uuidString)")
        let testBackupsDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_tc6_backups_\(UUID().uuidString)")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: testPipesDir)
            try? FileManager.default.removeItem(at: testBackupsDir)
        }

        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: testPipesDir, backupsDirectoryURL: testBackupsDir)
        assert(prefs.pipelines == ConversionPipeline.defaultPresets, "TC6: Must default to defaultPresets")

        prefs.addPipeline(pipeline)
        assert(prefs.pipelines.count == ConversionPipeline.defaultPresets.count + 1, "TC6: Must have added pipeline")

        // Check file exists on disk
        let savedFile = testPipesDir.appendingPathComponent("\(pipeline.id).json")
        assert(FileManager.default.fileExists(atPath: savedFile.path), "TC6: Preset file must exist on disk: \(savedFile.path)")

        let enabledForImage = prefs.enabledPipelines(for: .image)
        assert(enabledForImage.contains(where: { $0.id == pipeline.id }), "TC6: Enabled for image")

        let enabledForVideo = prefs.enabledPipelines(for: .video)
        assert(!enabledForVideo.contains(where: { $0.id == pipeline.id }), "TC6: Not enabled for video")

        prefs.deletePipeline(id: pipeline.id)
        assert(prefs.pipelines.count == ConversionPipeline.defaultPresets.count, "TC6: Must have removed pipeline")
        assert(!FileManager.default.fileExists(atPath: savedFile.path), "TC6: File must be deleted from disk upon deletePipeline")
    }

    // MARK: - TC7: Mock Clipboard Error Handling
    static func testTC7_MockClipboardErrorHandling(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        mockClipboard.shouldThrow = true
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        let pipeline = ConversionPipeline(
            name: "Clipboard Error Test",
            steps: [
                .action(.copyToClipboard)
            ]
        )

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC7: Expected to throw clipboard error")
        } catch PipelineError.clipboardOperationFailed(let reason) {
            assert(reason.contains("Mock clipboard error"), "TC7: Error message contains reason: \(reason)")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("Mock clipboard error"), "TC7: Error message contains reason: \(reason)")
        } catch {
            fatalError("TC7: Unexpected error: \(error)")
        }
    }

    // MARK: - TC8: Action Reveal In Finder & Default App
    static func testTC8_ActionRevealInFinderAndDefaultApp(sourceURL: URL, tempDir: URL) async throws {
        let mockWorkspace = await MainActor.run { MockWorkspaceManager() }
        let engine = PipelineEngine(workspaceManager: mockWorkspace)

        // Persistent file action succeeds
        let persistentPipeline = ConversionPipeline(
            name: "Persistent Actions",
            steps: [
                .convert(target: .png, saveOutput: true),
                .action(.revealInFinder),
                .action(.openWithDefaultApp)
            ]
        )
        let result = try await engine.execute(pipeline: persistentPipeline, sourceURL: sourceURL, destinationFolder: tempDir)
        assert(result.executedStepsCount == 3, "TC8: All 3 steps executed on persistent file")

        await MainActor.run {
            assert(mockWorkspace.activateFileViewerCallCount == 1, "TC8: activateFileViewerCallCount must be 1")
            assert(mockWorkspace.openCallCount == 1, "TC8: openCallCount must be 1")
            assert(mockWorkspace.revealedURLs.first?.first == result.savedOutputURLs.first, "TC8: revealed URL must match saved output URL")
            assert(mockWorkspace.openedURLs.first == result.savedOutputURLs.first, "TC8: opened URL must match saved output URL")
        }

        // Ephemeral file action must fail with actionFailed
        let ephemeralPipeline = ConversionPipeline(
            name: "Ephemeral Action Fail",
            steps: [
                .convert(target: .png, saveOutput: false),
                .action(.revealInFinder)
            ]
        )
        do {
            _ = try await engine.execute(pipeline: ephemeralPipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC8: Ephemeral revealInFinder should fail")
        } catch PipelineError.actionFailed(let action, _) {
            assert(action == .revealInFinder, "TC8: Throws actionFailed for revealInFinder")
        } catch {
            fatalError("TC8: Unexpected error for ephemeral action: \(error)")
        }
    }

    // MARK: - TC9: Default Destination Folder Preservation (Data Loss Prevention)
    static func testTC9_DefaultDestinationFolderPreservation(sourceURL: URL) async throws {
        let engine = ConversionEngine()

        // Test running pipeline with destinationFolder == nil
        let pipeline = ConversionPipeline(
            name: "Default Folder Test",
            steps: [
                .convert(target: .png, saveOutput: true)
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: nil)

        assert(!result.savedOutputURLs.isEmpty, "TC9: Must have saved output file")
        let savedFile = result.savedOutputURLs[0]

        // Must be saved in sourceURL's parent directory
        let sourceDir = sourceURL.deletingLastPathComponent().standardizedFileURL
        let savedDir = savedFile.deletingLastPathComponent().standardizedFileURL
        assert(sourceDir.path == savedDir.path, "TC9: Saved file must reside in source directory. Source: \(sourceDir.path), Saved: \(savedDir.path)")

        // Must exist on disk and NOT be deleted by defer cleanup
        assert(FileManager.default.fileExists(atPath: savedFile.path), "TC9: File must remain on disk after pipeline completes")
    }

    // MARK: - TC10: Cancellation Handling
    static func testTC10_CancellationHandling(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()

        let pipeline = ConversionPipeline(
            name: "Long Pipeline",
            steps: [
                .convert(target: .png, saveOutput: false),
                .convert(target: .pdf, saveOutput: false),
                .convert(target: .tiff, saveOutput: false)
            ]
        )

        let task = Task {
            try await Task.sleep(nanoseconds: 5_000_000)
            return try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
        }
        task.cancel()

        var caughtCancelled = false
        do {
            _ = try await task.value
        } catch PipelineError.executionCancelled {
            caughtCancelled = true
        } catch is CancellationError {
            caughtCancelled = true
        } catch {
            print("  Note: TC10 received error: \(error)")
        }
        assert(caughtCancelled, "TC10: Expected cancellation to be caught")
    }

    // MARK: - TC11: Ephemeral Clipboard Isolation
    static func testTC11_EphemeralClipboardIsolation(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        let pipeline = ConversionPipeline(
            name: "Ephemeral Isolation",
            steps: [
                .convert(target: .png, saveOutput: false),
                .action(.copyToClipboard)
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
        assert(result.savedOutputURLs.isEmpty, "TC11: No saved outputs")
        assert(mockClipboard.copiedImageRecords.count == 1, "TC11: 1 copied image record")

        let record = mockClipboard.copiedImageRecords[0]
        assert(record.isPersistent == false, "TC11: Ephemeral copy record must have isPersistent == false")
        assert(mockClipboard.copiedFileURLs.isEmpty, "TC11: No file URLs should be written to clipboard for ephemeral copy")
    }

    // MARK: - TC12: Multiple Sequential Conversions Chaining
    static func testTC12_MultipleSequentialConversionsChaining(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        // Built-in Preset 4: WebP -> PNG -> JPEG -> Clipboard
        let pipeline = ConversionPipeline.webpToPngToJpegToClipboard
        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)

        assert(result.executedStepsCount == 3, "TC12: Expected 3 executed steps, got \(result.executedStepsCount)")
        assert(result.savedOutputURLs.isEmpty, "TC12: Expected 0 saved output URLs, got \(result.savedOutputURLs.count)")
        assert(mockClipboard.copyImageCallCount == 1, "TC12: Expected 1 copyImage call, got \(mockClipboard.copyImageCallCount)")
        assert(mockClipboard.copiedImageRecords.first?.isPersistent == false, "TC12: Image record must be ephemeral (isPersistent == false)")
        assert(mockClipboard.copiedFileURLs.isEmpty, "TC12: No file URLs should be written to clipboard for ephemeral copy")

        // Verify intermediate files (PNG and JPEG temp files) are cleaned up from disk
        assert(!FileManager.default.fileExists(atPath: result.finalURL.path), "TC12: Ephemeral finalURL must be cleaned up from disk: \(result.finalURL.path)")

        // Check that no lingering lemonin_pipeline_* directories exist in NSTemporaryDirectory
        let tempRoot = FileManager.default.temporaryDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) ?? []
        let lingeringPipelineDirs = contents.filter { $0.hasPrefix("lemonin_pipeline_") }
        assert(lingeringPipelineDirs.isEmpty, "TC12: Lingering temp directories found after execution: \(lingeringPipelineDirs)")
    }

    // MARK: - TC13: Placeholder Parsing & Substitution
    static func testTC13_PlaceholderParsingAndSubstitution(sourceURL: URL, tempDir: URL) async throws {
        let outputURL = tempDir.appendingPathComponent("custom_output.webp")
        let template = "echo {input} {output} {filename} {ext} {dir} {arguments}"
        let resolved = resolveCommandPlaceholders(
            in: template,
            currentURL: sourceURL,
            outputURL: outputURL,
            arguments: "--quality 80"
        )

        let expectedInput = shellEscape(sourceURL.path)
        let expectedOutput = shellEscape(outputURL.path)
        let expectedFilename = shellEscape(sourceURL.deletingPathExtension().lastPathComponent)
        let expectedExt = shellEscape(sourceURL.pathExtension)
        let expectedDir = shellEscape(sourceURL.deletingLastPathComponent().path)

        assert(resolved.contains(expectedInput), "TC13: Must contain escaped input")
        assert(resolved.contains(expectedOutput), "TC13: Must contain escaped output")
        assert(resolved.contains(expectedFilename), "TC13: Must contain escaped filename")
        assert(resolved.contains(expectedExt), "TC13: Must contain escaped ext")
        assert(resolved.contains(expectedDir), "TC13: Must contain escaped dir")
        assert(resolved.contains("--quality 80"), "TC13: Must contain raw arguments")

        // Also test path placeholders (raw, no quotes)
        let pathTemplate = "{dir}/{filename}_converted.{ext}"
        let resolvedPath = resolvePathPlaceholders(in: pathTemplate, currentURL: sourceURL, outputURL: outputURL)
        assert(!resolvedPath.contains("'"), "TC13: Raw path placeholder resolver must not contain quotes")
        assert(resolvedPath == "\(sourceURL.deletingLastPathComponent().path)/\(sourceURL.deletingPathExtension().lastPathComponent)_converted.\(sourceURL.pathExtension)", "TC13: Raw path match")
    }

    // MARK: - TC13b: Spaces in File Name & Path Escaping
    static func testTC13b_SpacesInFileNameAndPathEscaping(tempDir: URL) async throws {
        let subDirWithSpaces = tempDir.appendingPathComponent("Sub Folder With Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: subDirWithSpaces, withIntermediateDirectories: true)

        let sourceWithSpaces = subDirWithSpaces.appendingPathComponent("my sample clip with spaces.mp4")
        try "video dummy content".write(to: sourceWithSpaces, atomically: true, encoding: .utf8)

        let outDir = tempDir.appendingPathComponent("Output Folder With Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Spaces Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "cp {input} {output}",
                        customArguments: "",
                        isDirectOutput: false,
                        expectedOutputPath: "{filename}_copied.mp4"
                    )
                )
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceWithSpaces, destinationFolder: outDir)
        assert(result.savedOutputURLs.count == 1, "TC13b: 1 saved output")
        let savedURL = result.savedOutputURLs[0]
        assert(FileManager.default.fileExists(atPath: savedURL.path), "TC13b: File exists with spaces in path")
        let content = try String(contentsOf: savedURL, encoding: .utf8)
        assert(content == "video dummy content", "TC13b: File content preserved")
    }

    // MARK: - TC14: Shell Interpreter Execution
    static func testTC14_ShellInterpreterExecution(sourceURL: URL, tempDir: URL) async throws {
        let shells = ["/bin/zsh", "/bin/bash", "/bin/sh"]
        let engine = PipelineEngine()

        for sh in shells {
            let pipeline = ConversionPipeline(
                name: "Shell Test \(sh)",
                steps: [
                    .runCommand(
                        config: CommandStepConfig(
                            command: "echo 'hello from shell' > {output}",
                            isDirectOutput: false,
                            expectedOutputPath: "output_\((sh as NSString).lastPathComponent).txt"
                        )
                    )
                ],
                shellInterpreter: sh
            )

            let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            assert(result.savedOutputURLs.count == 1, "TC14: Result for \(sh)")
            let saved = result.savedOutputURLs[0]
            assert(FileManager.default.fileExists(atPath: saved.path), "TC14: Output file must exist for \(sh)")
            let text = try String(contentsOf: saved, encoding: .utf8)
            assert(text.contains("hello from shell"), "TC14: Text content matches for \(sh)")
        }
    }

    // MARK: - TC15: Environment PATH Auto-Injection
    static func testTC15_EnvironmentPATHAutoInjection() throws {
        let env = makeEnvironmentWithInjectedPath()
        guard let path = env["PATH"] else {
            fatalError("TC15: PATH environment variable missing")
        }

        assert(path.contains("/opt/homebrew/bin"), "TC15: PATH contains /opt/homebrew/bin")
        assert(path.contains("/usr/local/bin"), "TC15: PATH contains /usr/local/bin")
        assert(path.contains(".cargo/bin"), "TC15: PATH contains .cargo/bin")
        assert(path.contains("/bin"), "TC15: PATH contains /bin")

        // Verify deduplication
        let components = path.components(separatedBy: ":")
        let unique = Set(components)
        assert(components.count == unique.count, "TC15: PATH components must be unique (no duplicates)")
    }

    // MARK: - TC15b: Pipe Buffer Deadlock Prevention (> 64KB)
    static func testTC15b_PipeBufferDeadlockPrevention(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()

        // Shell script printing over 100KB to both stdout and stderr before completing
        let largeOutputScript = "for i in $(seq 1 3000); do echo \"Deadlock stdout test line $i\"; echo \"Deadlock stderr test line $i\" >&2; done; cp {input} {output}"

        let pipeline = ConversionPipeline(
            name: "Pipe Deadlock Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: largeOutputScript,
                        isDirectOutput: false,
                        expectedOutputPath: "deadlock_test_output.png"
                    )
                )
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
        assert(result.savedOutputURLs.count == 1, "TC15b: Execution completed without pipe deadlock")
        assert(FileManager.default.fileExists(atPath: result.savedOutputURLs[0].path), "TC15b: Output file exists")
    }

    // MARK: - TC16: Non-Zero Exit Code Error Handling
    static func testTC16_NonZeroExitCodeErrorHandling(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Failure Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "echo 'error occurred' >&2; exit 42"
                    )
                )
            ]
        )

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC16: Expected pipeline to throw on exit code 42")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("42"), "TC16: Reason contains exit code 42: \(reason)")
            assert(reason.contains("error occurred"), "TC16: Reason contains stderr text: \(reason)")
        } catch {
            fatalError("TC16: Unexpected error type: \(error)")
        }
    }

    // MARK: - TC17: OnErrorCommand Triggering on Failure
    static func testTC17_OnErrorCommandTriggeringOnFailure(sourceURL: URL, tempDir: URL) async throws {
        let recoveryFile = tempDir.appendingPathComponent("recovered_by_onerror_\(UUID().uuidString).txt")
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "OnError Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "exit 1",
                        onErrorCommand: "touch \(recoveryFile.path)"
                    )
                )
            ]
        )

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC17: Expected pipeline to fail")
        } catch PipelineError.stepFailed {
            // Expected main command failure
            assert(FileManager.default.fileExists(atPath: recoveryFile.path), "TC17: onErrorCommand must be executed and file created")
            try? FileManager.default.removeItem(at: recoveryFile)
        } catch {
            fatalError("TC17: Unexpected error: \(error)")
        }
    }

    // MARK: - TC18: Direct Output Mode (isDirectOutput = true)
    static func testTC18_DirectOutputMode(sourceURL: URL, tempDir: URL) async throws {
        let directFile = tempDir.appendingPathComponent("tc18_direct_output.png")
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Direct Output Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "cp {input} \(directFile.path)",
                        isDirectOutput: true,
                        expectedOutputPath: directFile.path
                    )
                )
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
        assert(result.savedOutputURLs.contains(directFile), "TC18: Saved outputs contains direct output file")
        assert(FileManager.default.fileExists(atPath: directFile.path), "TC18: Direct file exists on disk")
    }

    // MARK: - TC18b: Direct Output Missing File Detection
    static func testTC18b_DirectOutputMissingFileDetection(sourceURL: URL, tempDir: URL) async throws {
        let missingPath = tempDir.appendingPathComponent("never_created_\(UUID().uuidString).png").path
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Direct Missing File Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "echo 'exiting 0 without making file'",
                        isDirectOutput: true,
                        expectedOutputPath: missingPath
                    )
                )
            ]
        )

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC18b: Expected pipeline to fail due to missing output file")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("Expected output file not found on disk"), "TC18b: Proper error message: \(reason)")
        } catch {
            fatalError("TC18b: Unexpected error: \(error)")
        }
    }

    // MARK: - TC18c: Direct Output Missing Expected Path Validation
    static func testTC18c_DirectOutputMissingExpectedPathValidation(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Missing Expected Path Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "echo 'hello'",
                        isDirectOutput: true,
                        expectedOutputPath: "   " // Empty / whitespace
                    )
                )
            ]
        )

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
            fatalError("TC18c: Expected failure when expectedOutputPath is empty in direct mode")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("expectedOutputPath is required when isDirectOutput is true"), "TC18c: Expected validation error: \(reason)")
        } catch {
            fatalError("TC18c: Unexpected error: \(error)")
        }
    }

    // MARK: - TC19: Indirect Output Mode (isDirectOutput = false)
    static func testTC19_IndirectOutputMode(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()
        let outDir = tempDir.appendingPathComponent("tc19_out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let pipeline = ConversionPipeline(
            name: "Indirect Output Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "cp {input} {output}",
                        isDirectOutput: false,
                        expectedOutputPath: "{filename}_indirect.png"
                    )
                )
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: outDir)
        assert(result.savedOutputURLs.count == 1, "TC19: 1 output file saved")
        let saved = result.savedOutputURLs[0]
        assert(saved.deletingLastPathComponent().path == outDir.path, "TC19: Saved into outDir")
        assert(FileManager.default.fileExists(atPath: saved.path), "TC19: Output exists on disk")
        assert(saved.lastPathComponent.contains("_indirect.png"), "TC19: Filename preserves expected suffix")
    }

    // MARK: - TC20: Process Cancellation Safety
    static func testTC20_ProcessCancellationSafety(sourceURL: URL, tempDir: URL) async throws {
        let recoveryFile = tempDir.appendingPathComponent("should_not_exist_on_cancel_\(UUID().uuidString).txt")
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Cancel Command Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "sleep 10",
                        onErrorCommand: "touch \(recoveryFile.path)"
                    )
                )
            ]
        )

        let task = Task {
            try await Task.sleep(nanoseconds: 50_000_000)
            return try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)
        }
        task.cancel()

        var caughtCancelled = false
        do {
            _ = try await task.value
        } catch PipelineError.executionCancelled {
            caughtCancelled = true
        } catch is CancellationError {
            caughtCancelled = true
        } catch {
            print("  Note: TC20 received error: \(error)")
        }

        assert(caughtCancelled, "TC20: Expected cancellation to be caught")
        assert(!FileManager.default.fileExists(atPath: recoveryFile.path), "TC20: onErrorCommand must NOT be executed on cancellation!")
    }

    // MARK: - TC21: Preset Video Rebuild Validation
    static func testTC21_PresetVideoRebuildValidation() {
        let preset = ConversionPipeline.videoRebuild
        assert(preset.name == "video-rebuild", "TC21: Preset name")
        assert(preset.icon == "film.stack", "TC21: Preset icon")
        assert(preset.supportedSources == [.video], "TC21: Supported sources video")
        assert(preset.steps.count == 1, "TC21: 1 step")

        guard case .runCommand(let config) = preset.steps[0].kind else {
            fatalError("TC21: Step 0 must be .runCommand")
        }
        assert(config.command.contains("ffmpeg -i {input} -c copy"), "TC21: ffmpeg stream copy command")
        assert(config.isDirectOutput == true, "TC21: Direct output is true")
        assert(config.expectedOutputPath == "{dir}/{filename}_fixed.mp4", "TC21: Expected output path")
        assert(ConversionPipeline.defaultPresets.contains(where: { $0.id == preset.id }), "TC21: Contained in defaultPresets")
    }

    // MARK: - TC22: Backward Compatibility Deserialization
    static func testTC22_BackwardCompatibilityDeserialization() throws {
        // 1. JSON payload from Stage 8/9 lacking `shellInterpreter`
        let legacyJSON = """
        {
            "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            "name": "Legacy Pipeline",
            "icon": "photo.stack",
            "description": "Old pipeline without shell config",
            "supportedSources": ["image"],
            "steps": [],
            "isEnabled": true
        }
        """

        let data = legacyJSON.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConversionPipeline.self, from: data)

        assert(decoded.name == "Legacy Pipeline", "TC22: Decoded name")
        assert(decoded.id == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE", "TC22: Preserves string UUID if present")
        assert(decoded.shellInterpreter == "/bin/zsh", "TC22: Shell interpreter defaulted to /bin/zsh")

        // 2. Legacy Stage 8/9 payload with nested kind structure and UUID steps
        let legacyWithStepsJSON = """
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
        let stepsData = legacyWithStepsJSON.data(using: .utf8)!
        let decodedStepsPipeline = try JSONDecoder().decode(ConversionPipeline.self, from: stepsData)
        assert(decodedStepsPipeline.steps.count == 2, "TC22: Successfully decoded 2 legacy steps")
        assert(decodedStepsPipeline.steps[0].displayName == "Convert to PNG (Temp)", "TC22: Step 0 displayName")
        assert(decodedStepsPipeline.steps[1].displayName == "Copy to Clipboard", "TC22: Step 1 displayName")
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

        context.setFillColor(CGColor(red: 0.9, green: 0.8, blue: 0.2, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage() else {
            fatalError("Failed to make CGImage")
        }

        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fatalError("Failed to create destination for synthetic PNG")
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            fatalError("Failed to finalize synthetic PNG image destination")
        }
    }
}
