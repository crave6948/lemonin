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
        try await testTC7_MockClipboardErrorHandling(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC8_ActionRevealInFinderAndDefaultApp(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC9_DefaultDestinationFolderPreservation(sourceURL: sourcePNG)
        try await testTC10_CancellationHandling(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC12_MultipleSequentialConversionsChaining(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC13_PlaceholderParsingAndSubstitution(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC13b_SpacesInFileNameAndPathEscaping(tempDir: tempDir)
        try await testTC14_ShellInterpreterExecution(sourceURL: sourcePNG, tempDir: tempDir)
        try testTC15_EnvironmentPATHAutoInjection()
        try testTC15a_EnvironmentUTF8LocaleDefaults()
        try await testTC15b_PipeBufferDeadlockPrevention(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC16_NonZeroExitCodeErrorHandling(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC17_OnErrorCommandTriggeringOnFailure(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC18_DirectOutputMode(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC18b_DirectOutputMissingFileDetection(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC18c_DirectOutputMissingExpectedPathValidation(sourceURL: sourcePNG, tempDir: tempDir)
        try await testTC20_ProcessCancellationSafety(sourceURL: sourcePNG, tempDir: tempDir)

        print("  ✔ PipelineEngineTests passed (22/22 test cases).")
    }

    static func testTC1_WebPToClipboard(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        let pipeline = ConversionPipeline.webpToClipboard
        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)

        assert(result.executedStepsCount == 2, "TC1: Expected 2 executed steps, got \(result.executedStepsCount)")
        assert(result.savedOutputURLs.isEmpty, "TC1: Expected 0 saved output URLs, got \(result.savedOutputURLs.count)")
        assert(mockClipboard.copyImageCallCount == 1, "TC1: Expected 1 copyImage call, got \(mockClipboard.copyImageCallCount)")
        assert(mockClipboard.copiedImageRecords.first?.isPersistent == false, "TC1: Image record must be ephemeral (isPersistent == false)")

        assert(!FileManager.default.fileExists(atPath: result.finalURL.path), "TC1: Ephemeral finalURL must be cleaned up from disk")
    }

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

    static func testTC3_IntermediateFileCleanupOnFailure(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        mockClipboard.shouldThrow = true
        let engine = PipelineEngine(clipboardManager: mockClipboard)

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
        }

        let tempRoot = FileManager.default.temporaryDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) ?? []
        let lingeringPipelineDirs = contents.filter { $0.hasPrefix("lemonin_pipeline_") }
        assert(lingeringPipelineDirs.isEmpty, "TC3: No lingering lemonin_pipeline_* dirs should exist in temp, found: \(lingeringPipelineDirs)")
    }

    static func testTC4_EmptyPipelineValidation(sourceURL: URL) async throws {
        let engine = PipelineEngine()
        let emptyPipeline = ConversionPipeline(name: "Empty", steps: [])

        do {
            _ = try await engine.execute(pipeline: emptyPipeline, sourceURL: sourceURL)
            fatalError("TC4: Empty pipeline should throw")
        } catch PipelineError.emptyPipeline {
        } catch {
            fatalError("TC4: Expected PipelineError.emptyPipeline, got \(error)")
        }
    }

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

    static func testTC8_ActionRevealInFinderAndDefaultApp(sourceURL: URL, tempDir: URL) async throws {
        let mockWorkspace = await MainActor.run { MockWorkspaceManager() }
        let engine = PipelineEngine(workspaceManager: mockWorkspace)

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

    static func testTC9_DefaultDestinationFolderPreservation(sourceURL: URL) async throws {
        let engine = ConversionEngine()

        let pipeline = ConversionPipeline(
            name: "Default Folder Test",
            steps: [
                .convert(target: .png, saveOutput: true)
            ]
        )

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: nil)

        assert(!result.savedOutputURLs.isEmpty, "TC9: Must have saved output file")
        let savedFile = result.savedOutputURLs[0]

        let sourceDir = sourceURL.deletingLastPathComponent().standardizedFileURL
        let savedDir = savedFile.deletingLastPathComponent().standardizedFileURL
        assert(sourceDir.path == savedDir.path, "TC9: Saved file must reside in source directory. Source: \(sourceDir.path), Saved: \(savedDir.path)")

        assert(FileManager.default.fileExists(atPath: savedFile.path), "TC9: File must remain on disk after pipeline completes")
    }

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

    static func testTC12_MultipleSequentialConversionsChaining(sourceURL: URL, tempDir: URL) async throws {
        let mockClipboard = MockClipboardManager()
        let engine = PipelineEngine(clipboardManager: mockClipboard)

        let pipeline = ConversionPipeline.webpToPngToJpegToClipboard
        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: tempDir)

        assert(result.executedStepsCount == 3, "TC12: Expected 3 executed steps, got \(result.executedStepsCount)")
        assert(result.savedOutputURLs.isEmpty, "TC12: Expected 0 saved output URLs, got \(result.savedOutputURLs.count)")
        assert(mockClipboard.copyImageCallCount == 1, "TC12: Expected 1 copyImage call, got \(mockClipboard.copyImageCallCount)")
        assert(mockClipboard.copiedImageRecords.first?.isPersistent == false, "TC12: Image record must be ephemeral (isPersistent == false)")
        assert(mockClipboard.copiedFileURLs.isEmpty, "TC12: No file URLs should be written to clipboard for ephemeral copy")

        assert(!FileManager.default.fileExists(atPath: result.finalURL.path), "TC12: Ephemeral finalURL must be cleaned up from disk: \(result.finalURL.path)")

        let tempRoot = FileManager.default.temporaryDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) ?? []
        let lingeringPipelineDirs = contents.filter { $0.hasPrefix("lemonin_pipeline_") }
        assert(lingeringPipelineDirs.isEmpty, "TC12: Lingering temp directories found after execution: \(lingeringPipelineDirs)")
    }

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

        let pathTemplate = "{dir}/{filename}_converted.{ext}"
        let resolvedPath = resolvePathPlaceholders(in: pathTemplate, currentURL: sourceURL, outputURL: outputURL)
        assert(!resolvedPath.contains("'"), "TC13: Raw path placeholder resolver must not contain quotes")
        assert(resolvedPath == "\(sourceURL.deletingLastPathComponent().path)/\(sourceURL.deletingPathExtension().lastPathComponent)_converted.\(sourceURL.pathExtension)", "TC13: Raw path match")
    }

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
        assert(savedURL.deletingLastPathComponent().path == outDir.path, "TC13b: Saved into outDir")
        assert(savedURL.lastPathComponent.contains("_copied.mp4"), "TC13b: Filename preserves expected suffix")
        assert(FileManager.default.fileExists(atPath: savedURL.path), "TC13b: File exists with spaces in path")
        let content = try String(contentsOf: savedURL, encoding: .utf8)
        assert(content == "video dummy content", "TC13b: File content preserved")
    }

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

    static func testTC15_EnvironmentPATHAutoInjection() throws {
        let env = makeEnvironmentWithInjectedPath()
        guard let path = env["PATH"] else {
            fatalError("TC15: PATH environment variable missing")
        }

        assert(path.contains("/opt/homebrew/bin"), "TC15: PATH contains /opt/homebrew/bin")
        assert(path.contains("/usr/local/bin"), "TC15: PATH contains /usr/local/bin")
        assert(path.contains(".cargo/bin"), "TC15: PATH contains .cargo/bin")
        assert(path.contains("/bin"), "TC15: PATH contains /bin")

        let components = path.components(separatedBy: ":")
        let unique = Set(components)
        assert(components.count == unique.count, "TC15: PATH components must be unique (no duplicates)")
    }

    static func testTC15a_EnvironmentUTF8LocaleDefaults() throws {
        let emptyEnv = makeEnvironmentWithInjectedPath(baseEnvironment: [:])
        assert(emptyEnv["LANG"] == "en_US.UTF-8", "TC15a: Expected default LANG en_US.UTF-8 when missing, got \(String(describing: emptyEnv["LANG"]))")
        assert(emptyEnv["LC_CTYPE"] == "UTF-8", "TC15a: Expected default LC_CTYPE UTF-8 when missing, got \(String(describing: emptyEnv["LC_CTYPE"]))")

        let cLocaleEnv = makeEnvironmentWithInjectedPath(baseEnvironment: ["LANG": "C", "LC_CTYPE": "POSIX"])
        assert(cLocaleEnv["LANG"] == "en_US.UTF-8", "TC15a: Expected C LANG to be overridden to en_US.UTF-8, got \(String(describing: cLocaleEnv["LANG"]))")
        assert(cLocaleEnv["LC_CTYPE"] == "UTF-8", "TC15a: Expected POSIX LC_CTYPE to be overridden to UTF-8, got \(String(describing: cLocaleEnv["LC_CTYPE"]))")

        let customUTF8Env = makeEnvironmentWithInjectedPath(baseEnvironment: ["LANG": "th_TH.UTF-8", "LC_CTYPE": "th_TH.UTF-8"])
        assert(customUTF8Env["LANG"] == "th_TH.UTF-8", "TC15a: Expected existing UTF-8 LANG to be preserved, got \(String(describing: customUTF8Env["LANG"]))")
        assert(customUTF8Env["LC_CTYPE"] == "th_TH.UTF-8", "TC15a: Expected existing UTF-8 LC_CTYPE to be preserved, got \(String(describing: customUTF8Env["LC_CTYPE"]))")
    }

    static func testTC15b_PipeBufferDeadlockPrevention(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()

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
            assert(FileManager.default.fileExists(atPath: recoveryFile.path), "TC17: onErrorCommand must be executed and file created")
            try? FileManager.default.removeItem(at: recoveryFile)
        } catch {
            fatalError("TC17: Unexpected error: \(error)")
        }
    }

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

    static func testTC18c_DirectOutputMissingExpectedPathValidation(sourceURL: URL, tempDir: URL) async throws {
        let engine = PipelineEngine()
        let pipeline = ConversionPipeline(
            name: "Missing Expected Path Test",
            steps: [
                .runCommand(
                    config: CommandStepConfig(
                        command: "echo 'hello'",
                        isDirectOutput: true,
                        expectedOutputPath: "   "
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
