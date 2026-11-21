import AppKit
import Foundation
import PDFKit
import LemoninCore

@MainActor
struct TextConversionTests {
    static func runAll() async throws {
        print("  Running TextConversionTests...")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_text_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        testFileTypeAndPreferencesTextCategory()
        testDragPasteboardClassificationAndPrecedence(tempDir: tempDir)
        testDragTargetViewTextDropsAndOperationMask(tempDir: tempDir)
        testSubSliceMultiFileTextPDFGuard()
        try await testTextStagingPermissionsAndCleanup()
        try await testTextConverterFormatsAndEdgeCases(tempDir: tempDir)
        try await testPipelineEngineTextSecurityAndModes(tempDir: tempDir)
        try await testClipboardConverterTextAndPipelines(tempDir: tempDir)
        testPipelineBuilderHelperTextAndModes()

        print("  ✔ TextConversionTests passed.")
    }

    // MARK: - 1. FileType & AppPreferences

    private static func testFileTypeAndPreferencesTextCategory() {
        assert(SourceCategory.from(url: URL(fileURLWithPath: "/tmp/note.txt")) == .text)
        assert(SourceCategory.from(url: URL(fileURLWithPath: "/tmp/NOTE.TXT")) == .text)
        assert(SourceCategory.from(url: URL(fileURLWithPath: "/tmp/readme.md")) == .text)
        assert(SourceCategory.from(url: URL(fileURLWithPath: "/tmp/doc.markdown")) == .text)
        assert(SourceCategory.text.displayName == "Text")
        assert(SourceCategory.text.defaultTargetFormats == [.txt, .md, .pdf])
        assert(SourceCategory.text.allPossibleTargetFormats == [.txt, .md, .pdf])

        assert(TargetFormat.txt.displayName == "TXT")
        assert(TargetFormat.txt.systemImageName == "doc.plaintext")
        assert(TargetFormat.txt.matches(fileExtension: "txt"))
        assert(TargetFormat.txt.matches(fileExtension: "TXT"))
        assert(!TargetFormat.txt.matches(fileExtension: "md"))

        assert(TargetFormat.md.displayName == "Markdown")
        assert(TargetFormat.md.systemImageName == "doc.text")
        assert(TargetFormat.md.matches(fileExtension: "md"))
        assert(TargetFormat.md.matches(fileExtension: "markdown"))
        assert(TargetFormat.md.matches(fileExtension: "MARKDOWN"))
        assert(!TargetFormat.md.matches(fileExtension: "txt"))

        assert(TargetFormat.txt.correspondingSourceCategory == .text)
        assert(TargetFormat.md.correspondingSourceCategory == .text)

        let suiteName = "com.arako.lemonin.test.textprefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pipesDir = FileManager.default.temporaryDirectory.appendingPathComponent("text_prefs_pipes_\(UUID().uuidString)")
        let backupsDir = FileManager.default.temporaryDirectory.appendingPathComponent("text_prefs_backups_\(UUID().uuidString)")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: pipesDir, backupsDirectoryURL: backupsDir)
        assert(prefs.enabledSlices(for: .text) == [.txt, .md, .pdf])
        prefs.setEnabledSlices([.pdf, .md], for: .text)
        assert(prefs.enabledSlices(for: .text) == [.pdf, .md])
    }

    // MARK: - 2. Drag Pasteboard Classification, Precedence & State Machine

    private static func testDragPasteboardClassificationAndPrecedence(tempDir: URL) {
        let localPNG = tempDir.appendingPathComponent("photo.png")
        let localZIP = tempDir.appendingPathComponent("archive.zip")
        let localFolder = tempDir.appendingPathComponent("folder", isDirectory: true)

        // 1. Convertible file + string -> .files
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [localPNG],
                hasRawImageData: false,
                plainText: "photo.png"
            ) == .files([localPNG]),
            "Convertible local file must beat plain string"
        )

        // 2. Unsupported Finder file / folder + string -> nil (NEVER fall through to .text)
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [localZIP],
                hasRawImageData: false,
                plainText: "archive.zip"
            ) == nil,
            "Unsupported local file must never fall through to .text"
        )
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [localFolder],
                hasRawImageData: false,
                plainText: "folder"
            ) == nil,
            "Local folder must never fall through to .text"
        )

        // 3. Raw image data + alt/URL string -> nil (NEVER misclassify dragged image as text)
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [],
                hasRawImageData: true,
                plainText: "https://example.com/image.png"
            ) == nil,
            "Dragged raw image with string metadata must return nil"
        )

        // 4. Remote web link / highlighted text -> .text preserving original whitespace
        let spacedText = "  Hello Lemonin \n Line 2  "
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [],
                hasRawImageData: false,
                plainText: spacedText
            ) == .text(spacedText),
            "Highlighted text must preserve original whitespace/newlines"
        )
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [],
                hasRawImageData: false,
                plainText: "https://example.com/article"
            ) == .text("https://example.com/article"),
            "Remote link dragged from allowlisted browser must classify as .text"
        )

        // 5. Whitespace-only or nil text -> nil
        assert(
            DragSessionStateMachine.classifyDragPasteboard(
                localFileURLs: [],
                hasRawImageData: false,
                plainText: "   \n\t  "
            ) == nil,
            "Whitespace-only string must return nil"
        )

        // 6. Allowlist & freshness gate for text
        let allowlist: Set<String> = ["com.apple.Notes"]
        assert(
            DragSessionStateMachine.evaluateDragPayloadCandidate(
                localFileURLs: [],
                hasRawImageData: false,
                plainText: "Draft note",
                frontmostBundleIdentifier: "com.apple.Notes",
                currentChangeCount: 5,
                baselineChangeCount: 4,
                allowedBundleIdentifiers: allowlist
            ) == .text("Draft note")
        )
        assert(
            DragSessionStateMachine.evaluateDragPayloadCandidate(
                localFileURLs: [],
                hasRawImageData: false,
                plainText: "Blocked note",
                frontmostBundleIdentifier: "com.google.Chrome",
                currentChangeCount: 5,
                baselineChangeCount: 4,
                allowedBundleIdentifiers: allowlist
            ) == nil,
            "Unlisted app text drag must be rejected"
        )
        assert(
            DragSessionStateMachine.evaluateDragPayloadCandidate(
                localFileURLs: [],
                hasRawImageData: false,
                plainText: "Stale note",
                frontmostBundleIdentifier: "com.apple.Notes",
                currentChangeCount: 4,
                baselineChangeCount: 4,
                allowedBundleIdentifiers: allowlist
            ) == nil,
            "Stale pasteboard changeCount must be rejected"
        )

        // 7. State machine transitions for .text payload
        var sm = DragSessionStateMachine()
        let center = CGPoint(x: 200, y: 200)
        sm.handleDragStarted(payload: .text("Hello world"), isTriggerActive: false, mouseLocation: center)
        assert(sm.state == .draggingTextWithoutTrigger(text: "Hello world"))
        assert(!sm.isOverlayActive)
        assert(sm.currentPayload == .text("Hello world"))

        sm.handleTriggerActivated(mouseLocation: center, payload: nil)
        assert(sm.state == .activeTextOverlay(text: "Hello world", centerPoint: center, hoveredSlice: nil))
        assert(sm.isOverlayActive)
        assert(sm.centerPoint == center)

        let geom = RadialMenuGeometry(outerRadius: 120, innerRadius: 42)
        let slice0Pos = geom.labelPosition(index: 0, totalCount: 3, center: center)
        sm.handleMouseMoved(to: slice0Pos, geometry: geom, sliceCount: 3)
        assert(sm.hoveredSliceIndex == 0)

        sm.handleTriggerDeactivated()
        assert(sm.state == .draggingTextWithoutTrigger(text: "Hello world"))
        assert(!sm.isOverlayActive)

        sm.handleTriggerActivated(mouseLocation: center, payload: .text("Hello world"))
        sm.handleMouseUp(at: slice0Pos, availableSlices: [.txt, .md, .pdf], geometry: geom)
        assert(sm.state == .convertingText(text: "Hello world", target: .txt))
        sm.finishConverting()
        assert(sm.state == .idle)

        // 8. Center hub preview snippet formatting
        assert(LemonRadialView.previewSnippet(for: "\n\n   Hello   World\tFrom Lemonin   \nSecond line") == "Hello World From L…")
        assert(LemonRadialView.previewSnippet(for: "Short text") == "Short text")
        assert(LemonRadialView.previewSnippet(for: "   \n  ") == "Text")

        let longLeadingWhitespaceText = String(repeating: " ", count: 1050) + "Hello"
        let longWhitespaceRadial = LemonRadialView(items: [.format(.txt)], sourceText: longLeadingWhitespaceText)
        assert(longWhitespaceRadial.centerHubPreviewText == "Text", "Non-empty text with >1024 leading whitespace scalars must fall back to 'Text', not nil")
        let emptyWhitespaceRadial = LemonRadialView(items: [.format(.txt)], sourceText: "   \n  ")
        assert(emptyWhitespaceRadial.centerHubPreviewText == nil)
    }

    // MARK: - 3. DragTargetView Text Drops, Pasteboard Reading & Operation Mask

    private static func testDragTargetViewTextDropsAndOperationMask(tempDir: URL) {
        assert(DragTargetView.preferredDragOperation(for: [.copy, .move]) == .copy)
        assert(DragTargetView.preferredDragOperation(for: [.generic, .move]) == .generic)
        assert(DragTargetView.preferredDragOperation(for: [.move]) == [], "Must never return .move to avoid deleting highlighted text")

        let pbName = NSPasteboard.Name("com.arako.lemonin.test.drag.\(UUID().uuidString)")
        let pboard = NSPasteboard(name: pbName)
        defer { pboard.releaseGlobally() }

        // Test readDragPayload precedence with real NSPasteboard
        let zipURL = tempDir.appendingPathComponent("bundle.zip")
        try? Data("zip".utf8).write(to: zipURL)
        pboard.clearContents()
        pboard.writeObjects([zipURL as NSURL])
        pboard.setString("bundle.zip", forType: .string)
        let zipRead = DragSessionStateMachine.readDragPayload(from: pboard)
        assert(zipRead.payload == nil && zipRead.hasRejectedContent == true, "Unsupported local file + string must return (nil, true)")

        pboard.clearContents()
        pboard.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        pboard.setString("https://example.com/img.png", forType: .string)
        let imgRead = DragSessionStateMachine.readDragPayload(from: pboard)
        assert(imgRead.payload == nil && imgRead.hasRejectedContent == true, "Raw PNG + string must return (nil, true)")

        pboard.clearContents()
        pboard.setData(Data([0xFF, 0xD8, 0xFF, 0xE0]), forType: NSPasteboard.PasteboardType("public.jpeg"))
        pboard.setString("https://example.com/photo.jpg", forType: .string)
        let jpegRead = DragSessionStateMachine.readDragPayload(from: pboard)
        assert(jpegRead.payload == nil && jpegRead.hasRejectedContent == true, "Raw JPEG + string must return (nil, true)")

        pboard.clearContents()
        pboard.setString("Selected paragraph", forType: .string)
        let textRead = DragSessionStateMachine.readDragPayload(from: pboard)
        assert(textRead.payload == .text("Selected paragraph") && textRead.hasRejectedContent == false)

        // Test DragTargetView Layer 1 & Layer 2 drops with .text payload
        let view = DragTargetView(frame: NSRect(x: 0, y: 0, width: 380, height: 380))
        let textPipeline = ConversionPipeline(
            id: "polish-text",
            name: "Polish Text",
            supportedSources: [.text],
            steps: [.runCommand(config: CommandStepConfig(command: "cat {input}", outputMode: .stdoutText))]
        )
        view.hostView.viewModel.subOptionsProvider = DefaultSliceSubOptionsProvider(pipelines: [textPipeline])

        var droppedPayloads: [DragPayload] = []
        var droppedItems: [LemonSliceItem] = []
        var droppedSubOptions: [SubSliceOption] = []

        view.configure(
            items: [.format(.txt), .format(.md), .format(.pdf), .pipelinesHub(count: 1)],
            payload: .text("Selected paragraph"),
            onDropItem: { payload, item in
                droppedPayloads.append(payload)
                droppedItems.append(item)
            },
            onDropSubOption: { payload, subOption in
                droppedPayloads.append(payload)
                droppedSubOptions.append(subOption)
            }
        )

        let center = CGPoint(x: 190, y: 190)
        let slice0Pos = view.geometry.labelPosition(index: 0, totalCount: 4, center: center)
        let dragInfo = TestDraggingInfo(
            pasteboard: pboard,
            location: view.convert(slice0Pos, to: nil),
            operationMask: [.copy, .move]
        )

        let hoverOp = view.draggingEntered(dragInfo)
        assert(hoverOp == .copy, "Hovering valid slice with text must return .copy (not .move)")
        assert(view.prepareForDragOperation(dragInfo))
        let didPerformLayer1 = view.performDragOperation(dragInfo)
        assert(didPerformLayer1)
        assert(droppedPayloads == [.text("Selected paragraph")])
        assert(droppedItems == [.format(.txt)])

        // Layer 2 Pipelines Hub drop with .text payload
        let hubSubOptions = view.hostView.viewModel.subOptionsProvider.subOptions(
            for: .pipelinesHub(count: 1),
            sourceURLs: []
        )
        view.hostView.viewModel.activateSubLayer(
            parentIndex: 3,
            parentItem: .pipelinesHub(count: 1),
            options: hubSubOptions
        )
        let sub0Pos = view.geometry.concentricSubLabelPosition(
            parentIndex: 3,
            parentTotalCount: 4,
            subIndex: 0,
            subTotalCount: hubSubOptions.count,
            center: center
        )
        let subDragInfo = TestDraggingInfo(
            pasteboard: pboard,
            location: view.convert(sub0Pos, to: nil),
            operationMask: [.generic]
        )
        let subHoverOp = view.draggingUpdated(subDragInfo)
        assert(subHoverOp == .generic)
        let didPerformLayer2 = view.performDragOperation(subDragInfo)
        assert(didPerformLayer2)
        assert(droppedPayloads.count == 2 && droppedPayloads[1] == .text("Selected paragraph"))
        assert(droppedSubOptions.first?.action == .customPipeline("polish-text"))

        // Rejected Finder zip on pasteboard must NOT fall back to activePayload
        pboard.clearContents()
        pboard.writeObjects([zipURL as NSURL])
        pboard.setString("bundle.zip", forType: .string)
        let rejectedHover = view.draggingEntered(dragInfo)
        assert(rejectedHover == [], "Unsupported Finder file on pasteboard must suppress active text fallback")
    }

    // MARK: - 4. SubSlice Multi-File Text PDF Guard

    private static func testSubSliceMultiFileTextPDFGuard() {
        let provider = DefaultSliceSubOptionsProvider()
        let txt1 = URL(fileURLWithPath: "/tmp/a.txt")
        let txt2 = URL(fileURLWithPath: "/tmp/b.md")
        let png1 = URL(fileURLWithPath: "/tmp/a.png")
        let png2 = URL(fileURLWithPath: "/tmp/b.png")

        assert(provider.subOptions(for: .format(.pdf), sourceURLs: [txt1, txt2]).isEmpty, "Multi-file .txt/.md must NOT offer All/pdf merge")
        assert(provider.subOptions(for: .format(.pdf), sourceURLs: [png1, txt1]).isEmpty, "Mixed image + text must NOT offer All/pdf merge")
        assert(provider.subOptions(for: .format(.pdf), sourceURLs: [png1, png2]) == [.pdfSingle, .pdfMerge], "Multi-file images must keep 1/pdf and All/pdf")
    }

    // MARK: - 5. TextStaging Permissions & Cleanup

    private static func testTextStagingPermissionsAndCleanup() async throws {
        let staged = try TextStaging.stage("Hello POSIX staging!", prefix: "Text")
        assert(staged.directoryURL.lastPathComponent.hasPrefix("lemonin_text_"))
        assert(staged.fileURL.lastPathComponent.hasPrefix("Text_"))
        assert(staged.fileURL.pathExtension == "txt")
        assert(FileManager.default.fileExists(atPath: staged.fileURL.path))

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: staged.directoryURL.path)
        let dirPerm = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        assert(dirPerm == 0o700, "Staging directory must have 0o700 permissions, got \(String(describing: dirPerm))")

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: staged.fileURL.path)
        let filePerm = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
        assert(filePerm == 0o600, "Staged file must have 0o600 permissions, got \(String(describing: filePerm))")

        let readBack = try String(contentsOf: staged.fileURL, encoding: .utf8)
        assert(readBack == "Hello POSIX staging!")

        staged.cleanup()
        assert(!FileManager.default.fileExists(atPath: staged.directoryURL.path), "cleanup() must remove staging directory")

        // Prefix traversal sanitization
        let traversalStaged = try TextStaging.stage("Safe content", prefix: "../../evil")
        defer { traversalStaged.cleanup() }
        assert(traversalStaged.fileURL.standardizedFileURL.deletingLastPathComponent() == traversalStaged.directoryURL.standardizedFileURL,
               "Sanitized staged file must remain inside isolated staging directory")
        assert(traversalStaged.fileURL.lastPathComponent.hasPrefix("evil_"))

        let dotOnlyStaged = try TextStaging.stage("Fallback content", prefix: "../..")
        defer { dotOnlyStaged.cleanup() }
        assert(dotOnlyStaged.fileURL.standardizedFileURL.deletingLastPathComponent() == dotOnlyStaged.directoryURL.standardizedFileURL)
        assert(dotOnlyStaged.fileURL.lastPathComponent.hasPrefix("Text_"))

        // Verify withStagedTextFile cleans up even when closure throws
        var capturedDir: URL?
        enum DummyError: Error { case boom }
        do {
            _ = try await TextStaging.withStagedTextFile("Temporary") { url in
                capturedDir = url.deletingLastPathComponent()
                assert(FileManager.default.fileExists(atPath: url.path))
                throw DummyError.boom
            }
            fatalError("Expected DummyError.boom")
        } catch DummyError.boom {
            if let capturedDir {
                assert(!FileManager.default.fileExists(atPath: capturedDir.path), "Staging dir must be cleaned up on throw")
            }
        }
    }

    // MARK: - 6. TextConverter Formats, Multi-page PDF, UTF-16 & Error Cases

    private static func testTextConverterFormatsAndEdgeCases(tempDir: URL) async throws {
        let engine = ConversionEngine()
        let outDir = tempDir.appendingPathComponent("text_conv_out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let sourceTXT = tempDir.appendingPathComponent("sample.txt")
        try "# Heading\n\nBody line 1.\nBody line 2.".write(to: sourceTXT, atomically: true, encoding: .utf8)

        // 1. .txt -> .md and .md -> .txt
        let mdOut = try await engine.convert(from: sourceTXT, to: .md, destinationFolder: outDir)
        assert(mdOut.pathExtension == "md")
        let mdContent = try String(contentsOf: mdOut, encoding: .utf8)
        assert(mdContent.contains("# Heading"))

        let txtOut = try await engine.convert(from: mdOut, to: .txt, destinationFolder: outDir)
        assert(txtOut.pathExtension == "txt")
        let txtContent = try String(contentsOf: txtOut, encoding: .utf8)
        assert(txtContent.contains("Body line 2."))

        // 2. Multi-page PDF with Thai, CJK, and emoji surrogate pairs (verifies UTF-16 CFAttributedStringGetLength pagination)
        let longTextURL = tempDir.appendingPathComponent("multipage_unicode.txt")
        let unicodeParagraph = "สวัสดีครับ lemonin 🍋 ทดสอบการแบ่งหน้าภาษาไทย 日本語テスト & surrogate pairs 🚀✨ — "
        let longContent = (1...240).map { "[\($0)] \(unicodeParagraph)" }.joined(separator: "\n")
        try longContent.write(to: longTextURL, atomically: true, encoding: .utf8)

        let pdfOut = try await engine.convert(from: longTextURL, to: .pdf, destinationFolder: outDir)
        assert(pdfOut.pathExtension == "pdf")
        assert(FileManager.default.fileExists(atPath: pdfOut.path))
        guard let pdfDoc = PDFDocument(url: pdfOut) else {
            fatalError("Failed to open generated PDF")
        }
        assert(pdfDoc.pageCount > 1, "Long Unicode text must paginate across multiple PDF pages, got \(pdfDoc.pageCount)")

        // 3. UTF-16 LE BOM input support & non-zero Data slice decoding
        let utf16URL = tempDir.appendingPathComponent("utf16le.txt")
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append("UTF-16 LE Greeting 🍋".data(using: .utf16LittleEndian)!)
        try utf16Data.write(to: utf16URL)
        let utf16Converted = try await engine.convert(from: utf16URL, to: .md, destinationFolder: outDir)
        let utf16Content = try String(contentsOf: utf16Converted, encoding: .utf8)
        assert(utf16Content == "UTF-16 LE Greeting 🍋")

        let utf8Slice = Data([0x00]) + Data("Sliced UTF-8".utf8)
        assert(TextConverter.decodeStrictText(from: utf8Slice.dropFirst(1)) == "Sliced UTF-8")
        let utf8BomSlice = Data([0x00, 0x00]) + Data([0xEF, 0xBB, 0xBF]) + Data("BomSlice".utf8)
        assert(TextConverter.decodeStrictText(from: utf8BomSlice.dropFirst(2)) == "BomSlice")
        let utf16LeSlice = Data([0x00]) + utf16Data
        assert(TextConverter.decodeStrictText(from: utf16LeSlice.dropFirst(1)) == "UTF-16 LE Greeting 🍋")

        // 3a. Tiny PDF page frame where visibleLength == 0 must throw encodingFailed instead of looping/blank pages
        let tinyOutDir = tempDir.appendingPathComponent("tiny_pdf_out")
        try FileManager.default.createDirectory(at: tinyOutDir, withIntermediateDirectories: true)
        let tinyConverter = TextConverter(
            fontSize: 24.0,
            lineSpacing: 4.0,
            margin: 54.0,
            pageSize: CGSize(width: 112.0, height: 112.0)
        )
        do {
            _ = try await tinyConverter.convert(from: sourceTXT, to: .pdf, destinationFolder: tinyOutDir)
            fatalError("Tiny page area with visibleLength == 0 must throw ConversionError.encodingFailed")
        } catch ConversionError.encodingFailed(.pdf, _) {
            let remaining = (try? FileManager.default.contentsOfDirectory(atPath: tinyOutDir.path)) ?? []
            assert(remaining.isEmpty, "Failed PDF render must clean up output file: \(remaining)")
        }

        // 3b. Task cancellation cleans up partial PDF output
        let cancelOutDir = tempDir.appendingPathComponent("cancel_pdf_out")
        try FileManager.default.createDirectory(at: cancelOutDir, withIntermediateDirectories: true)
        let cancelTask = Task {
            try await engine.convert(from: longTextURL, to: .pdf, destinationFolder: cancelOutDir)
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            fatalError("Cancelled TextConverter task must throw CancellationError")
        } catch is CancellationError {
            let remaining = (try? FileManager.default.contentsOfDirectory(atPath: cancelOutDir.path)) ?? []
            assert(remaining.isEmpty, "Cancelled PDF conversion must not leave partial files: \(remaining)")
        }

        // 4. Error handling: 0-byte, binary NUL, invalid UTF-8, directory, missing file, unwritable destination
        let emptyURL = tempDir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        do {
            _ = try await engine.convert(from: emptyURL, to: .pdf, destinationFolder: outDir)
            fatalError("0-byte .txt must throw corruptedInputFile")
        } catch let err as ConversionError {
            assert(err == .corruptedInputFile(emptyURL))
        }

        let nulBinaryURL = tempDir.appendingPathComponent("binary.txt")
        try Data([0x41, 0x42, 0x00, 0x43]).write(to: nulBinaryURL)
        do {
            _ = try await engine.convert(from: nulBinaryURL, to: .pdf, destinationFolder: outDir)
            fatalError("Binary NUL .txt must throw corruptedInputFile")
        } catch let err as ConversionError {
            assert(err == .corruptedInputFile(nulBinaryURL))
        }

        let invalidUTF8URL = tempDir.appendingPathComponent("latin1_garbage.txt")
        try Data([0xFF, 0xFE, 0xFD, 0x80, 0x81]).write(to: invalidUTF8URL)
        do {
            _ = try await engine.convert(from: invalidUTF8URL, to: .txt, destinationFolder: outDir)
            fatalError("Invalid UTF-8 without valid UTF-16 BOM must throw corruptedInputFile (no ISO-Latin-1 fallback)")
        } catch let err as ConversionError {
            assert(err == .corruptedInputFile(invalidUTF8URL))
        }

        let dirAsTxtURL = tempDir.appendingPathComponent("fake_dir.txt", isDirectory: true)
        try FileManager.default.createDirectory(at: dirAsTxtURL, withIntermediateDirectories: true)
        do {
            _ = try await engine.convert(from: dirAsTxtURL, to: .pdf, destinationFolder: outDir)
            fatalError("Directory named .txt must throw corruptedInputFile")
        } catch let err as ConversionError {
            assert(err == .corruptedInputFile(dirAsTxtURL))
        }

        let readOnlyDir = tempDir.appendingPathComponent("readonly_text_out")
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }
        if !FileManager.default.isWritableFile(atPath: readOnlyDir.path) {
            do {
                _ = try await engine.convert(from: sourceTXT, to: .pdf, destinationFolder: readOnlyDir)
                fatalError("Unwritable destination must throw destinationNotWritable")
            } catch ConversionError.destinationNotWritable(let folder) {
                assert(
                    folder.standardizedFileURL.path == readOnlyDir.standardizedFileURL.path,
                    "Expected unwritable dir \(readOnlyDir.path), got \(folder.path)"
                )
            }
        }
    }

    // MARK: - 7. PipelineEngine Security, Placeholder Substitution & Output Modes

    private static func testPipelineEngineTextSecurityAndModes(tempDir: URL) async throws {
        // 1. Single-pass placeholder substitution (untrusted text containing placeholders & shell metacharacters)
        let sampleInput = tempDir.appendingPathComponent("note_{output}_{dir}.txt")
        let outFile = tempDir.appendingPathComponent("target.txt")
        let maliciousText = "hi {arguments} {input} {output} {dir} $(whoami) `id` 'single' \"double\"\nline2"
        let resolvedCmd = resolveCommandPlaceholders(
            in: "printf '%s' \"{text}\" {arguments}",
            currentURL: sampleInput,
            outputURL: outFile,
            arguments: "--flag {filename}",
            directoryURL: tempDir,
            resolvedText: maliciousText
        )
        assert(resolvedCmd == "printf '%s' \(shellEscape(maliciousText)) --flag \(shellEscape("note_{output}_{dir}"))",
               "Single-pass placeholder substitution failed: \(resolvedCmd)")

        // 2. Real execution with malicious text via {text} and $LEMONIN_TEXT
        let mockClipboard = MockClipboardManager()
        let engine = PipelineEngine(clipboardManager: mockClipboard)
        let persistentOut = tempDir.appendingPathComponent("persistent_out")
        try FileManager.default.createDirectory(at: persistentOut, withIntermediateDirectories: true)

        let stagedMalicious = try TextStaging.stage(maliciousText)
        defer { stagedMalicious.cleanup() }

        let injectionPipeline = ConversionPipeline(
            name: "Safe Echo",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(
                    command: "printf '%s' {text}",
                    outputMode: .stdoutText
                ))
            ]
        )
        let injResult = try await engine.execute(
            pipeline: injectionPipeline,
            sourceURL: stagedMalicious.fileURL,
            destinationFolder: persistentOut,
            isSourcePersistent: false
        )
        assert(injResult.producedText == maliciousText, "Untrusted text must round-trip literally without shell evaluation or re-scanning")
        assert(injResult.hasOutputFile == false)
        assert(injResult.savedOutputURLs.isEmpty)
        assert(mockClipboard.copyTextCallCount == 1)
        assert(mockClipboard.copiedTexts.first == maliciousText)

        // 3. LEMONIN_TEXT env var + ephemeral {dir} safety (must resolve to persistentOut, NOT temp staging dir!)
        mockClipboard.reset()
        let envDirPipeline = ConversionPipeline(
            name: "Env And Dir Test",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(
                    command: "printf '%s|%s|%s' \"$LEMONIN_TEXT\" {dir} \"$(pwd)\"",
                    outputMode: .stdoutText
                ))
            ]
        )
        let envResult = try await engine.execute(
            pipeline: envDirPipeline,
            sourceURL: stagedMalicious.fileURL,
            destinationFolder: persistentOut,
            isSourcePersistent: false
        )
        let expectedPersistentPath = persistentOut.standardizedFileURL.path
        let components = (envResult.producedText ?? "").components(separatedBy: "|")
        assert(components.count == 3)
        assert(components[0] == maliciousText, "LEMONIN_TEXT must preserve exact text")
        assert(URL(fileURLWithPath: components[1]).resolvingSymlinksInPath().path == URL(fileURLWithPath: expectedPersistentPath).resolvingSymlinksInPath().path,
               "{dir} must resolve to persistentOut, not temp staging dir")
        assert(URL(fileURLWithPath: components[2]).resolvingSymlinksInPath().path == URL(fileURLWithPath: expectedPersistentPath).resolvingSymlinksInPath().path,
               "Default workingDirectory must be persistentOut when source is ephemeral")

        // 4. NUL byte rejection and 128 KB cap for {text}, while {input} accepts > 128 KB
        let nulFile = tempDir.appendingPathComponent("nul.txt")
        try Data("hello\0world".utf8).write(to: nulFile)
        do {
            _ = try await engine.execute(pipeline: injectionPipeline, sourceURL: nulFile, destinationFolder: persistentOut)
            fatalError("NUL byte in {text} must fail")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("NUL"), "Expected NUL reason, got: \(reason)")
        }

        let bigFile = tempDir.appendingPathComponent("large.txt")
        let bigText = String(repeating: "A", count: PipelineEngine.maxCommandTextBytes + 1024)
        try bigText.write(to: bigFile, atomically: true, encoding: .utf8)
        do {
            _ = try await engine.execute(pipeline: injectionPipeline, sourceURL: bigFile, destinationFolder: persistentOut)
            fatalError("> 128 KB text in {text} must fail")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("128 KB"), "Expected 128 KB limit reason, got: \(reason)")
        }

        let bigInputPipeline = ConversionPipeline(
            name: "Large Input via {input}",
            supportedSources: [.text],
            steps: [.runCommand(config: CommandStepConfig(command: "wc -c < {input} | tr -d ' '", outputMode: .stdoutText))]
        )
        let bigInputResult = try await engine.execute(pipeline: bigInputPipeline, sourceURL: bigFile, destinationFolder: persistentOut)
        assert(PipelineEngine.stripSingleTrailingNewline(bigInputResult.producedText ?? "") == "\(PipelineEngine.maxCommandTextBytes + 1024)")

        // 5. Trailing newline normalization (\r\n, \n, \n\n)
        assert(PipelineEngine.stripSingleTrailingNewline("abc\r\n") == "abc")
        assert(PipelineEngine.stripSingleTrailingNewline("abc\n") == "abc")
        assert(PipelineEngine.stripSingleTrailingNewline("abc\n\n") == "abc\n")
        assert(PipelineEngine.stripSingleTrailingNewline("abc\r\n\r\n") == "abc\r\n")

        // 6. Empty stdout rejection
        let emptyStdoutPipeline = ConversionPipeline(
            name: "Empty Stdout",
            steps: [.runCommand(config: CommandStepConfig(command: "true", outputMode: .stdoutText))]
        )
        do {
            _ = try await engine.execute(pipeline: emptyStdoutPipeline, sourceURL: stagedMalicious.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Empty stdout must throw stepFailed")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("empty stdout"))
        }

        // 7. Chained .stdoutText -> .convert(to: .md, saveOutput: true) & .stdoutText -> .action(.copyToClipboard)
        mockClipboard.reset()
        let chainSavePipeline = ConversionPipeline(
            name: "Stdout to Markdown File",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(command: "printf '# %s' {text}", outputMode: .stdoutText)),
                .convert(target: .md, saveOutput: true)
            ]
        )
        let stagedShort = try TextStaging.stage("Title")
        defer { stagedShort.cleanup() }
        let chainResult = try await engine.execute(
            pipeline: chainSavePipeline,
            sourceURL: stagedShort.fileURL,
            destinationFolder: persistentOut,
            isSourcePersistent: false
        )
        assert(chainResult.savedOutputURLs.count == 1)
        assert(chainResult.hasOutputFile == true)
        assert(chainResult.savedOutputURLs[0].deletingLastPathComponent().path == persistentOut.path)
        let chainedContent = try String(contentsOf: chainResult.savedOutputURLs[0], encoding: .utf8)
        assert(chainedContent == "# Title")
        assert(mockClipboard.copyTextCallCount == 0, "Intermediate .stdoutText must not auto-copy when followed by convert")

        let chainClipPipeline = ConversionPipeline(
            name: "Stdout to Copy Action",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(command: "printf 'Polished\\n'", outputMode: .stdoutText)),
                .action(.copyToClipboard)
            ]
        )
        let clipResult = try await engine.execute(
            pipeline: chainClipPipeline,
            sourceURL: stagedShort.fileURL,
            destinationFolder: persistentOut,
            isSourcePersistent: false
        )
        assert(clipResult.savedOutputURLs.isEmpty)
        assert(mockClipboard.copyTextCallCount == 1)
        assert(mockClipboard.copiedTexts == ["Polished"])

        // 8. 10 MB stdout cap enforcement
        let hugeStdoutPipeline = ConversionPipeline(
            name: "Huge Stdout",
            steps: [.runCommand(config: CommandStepConfig(command: "dd if=/dev/zero bs=1048576 count=11 2>/dev/null | tr '\\0' 'A'", outputMode: .stdoutText))]
        )
        do {
            _ = try await engine.execute(pipeline: hugeStdoutPipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Stdout > 10 MB must fail")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("10 MB"))
        }

        // 9. .none (fire-and-forget) mode + artifact-missing failure on subsequent step
        let sideEffectMarker = tempDir.appendingPathComponent("side_effect_done.txt")
        let nonePipeline = ConversionPipeline(
            name: "Fire and Forget",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(
                    command: "printf '%s' {text} > \(shellEscape(sideEffectMarker.path))",
                    outputMode: .none
                ))
            ]
        )
        let noneResult = try await engine.execute(
            pipeline: nonePipeline,
            sourceURL: stagedShort.fileURL,
            destinationFolder: persistentOut,
            isSourcePersistent: false
        )
        assert(noneResult.hasOutputFile == false)
        assert(noneResult.savedOutputURLs.isEmpty)
        assert(noneResult.producedText == nil)
        let sideEffectContent = try String(contentsOf: sideEffectMarker, encoding: .utf8)
        assert(sideEffectContent == "Title")

        let brokenAfterNone = ConversionPipeline(
            name: "Broken After None",
            steps: [
                .runCommand(config: CommandStepConfig(command: "true", outputMode: .none)),
                .convert(target: .pdf, saveOutput: true)
            ]
        )
        do {
            _ = try await engine.execute(pipeline: brokenAfterNone, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Convert after .none must fail")
        } catch PipelineError.stepFailed {
            // Expected
        }

        let brokenActionAfterNone = ConversionPipeline(
            name: "Broken Action After None",
            steps: [
                .runCommand(config: CommandStepConfig(command: "true", outputMode: .none)),
                .action(.copyToClipboard)
            ]
        )
        do {
            _ = try await engine.execute(pipeline: brokenActionAfterNone, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Action after .none must fail")
        } catch PipelineError.actionFailed {
            // Expected
        }

        // 10. Codable backward compatibility & clean JSON omission of .file
        let legacyRunJSON = """
        {
            "id": "legacy-cmd",
            "name": "Legacy Cmd",
            "supportedSources": ["image"],
            "steps": [
                {
                    "type": "runCommand",
                    "command": "cp {input} {output}",
                    "isDirectOutput": false
                }
            ]
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(ConversionPipeline.self, from: legacyRunJSON)
        if case .runCommand(let cfg) = decodedLegacy.steps.first?.kind {
            assert(cfg.outputMode == .file, "Missing outputMode must default to .file")
        } else {
            fatalError("Expected .runCommand step")
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let fileEncoded = String(data: try encoder.encode(decodedLegacy), encoding: .utf8)!
        assert(!fileEncoded.contains("outputMode"), "Encoding .file outputMode must omit 'outputMode' key for clean JSON")

        let stdoutEncoded = String(data: try encoder.encode(injectionPipeline), encoding: .utf8)!
        assert(stdoutEncoded.contains("\"outputMode\" : \"stdout\""), "Encoding .stdoutText must serialize outputMode 'stdout'")

        // 11. Pipe draining > 100 KB in .stdoutText without deadlock
        let largeStdoutPipe = ConversionPipeline(
            name: "Large Stdout Drain",
            steps: [.runCommand(config: CommandStepConfig(command: "for i in $(seq 1 3000); do echo \"line $i\"; done", outputMode: .stdoutText))]
        )
        let largeStdoutRes = try await engine.execute(pipeline: largeStdoutPipe, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
        assert((largeStdoutRes.producedText?.utf8.count ?? 0) > 20_000)

        // 12. process.run() failure with invalid shellInterpreter cleans up DispatchGroup without crashing
        let badShellPipeline = ConversionPipeline(
            name: "Bad Shell",
            steps: [.runCommand(config: CommandStepConfig(command: "echo {text}", outputMode: .stdoutText))],
            shellInterpreter: "/nonexistent/lemonin_missing_shell"
        )
        do {
            _ = try await engine.execute(pipeline: badShellPipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Invalid shellInterpreter must throw stepFailed")
        } catch PipelineError.stepFailed {
            // Expected
        }

        // 13. Exit code 15 without cancellation must fail and trigger onErrorCommand
        let exit15Marker = tempDir.appendingPathComponent("exit15_onerror.txt")
        let exit15Pipeline = ConversionPipeline(
            name: "Exit 15 Non-Cancel",
            steps: [.runCommand(config: CommandStepConfig(
                command: "exit 15",
                onErrorCommand: "touch \(shellEscape(exit15Marker.path))",
                outputMode: .none
            ))]
        )
        do {
            _ = try await engine.execute(pipeline: exit15Pipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Exit code 15 without cancellation must throw stepFailed, not executionCancelled")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("15"), "Expected exit code 15, got: \(reason)")
            assert(FileManager.default.fileExists(atPath: exit15Marker.path), "onErrorCommand must trigger on exit 15")
        }

        // 14. Quote-embedded placeholder detection & runtime rejection (Round 2 & Round 3 bypasses + env indirection)
        let execSubstituted = resolveCommandPlaceholdersForExecution(
            in: "cp {input} {output} --name '{filename}' --ext \"{ext}\" --dir {dir} --text \"{text}\" '{text}' {text}",
            arguments: "--flag {input}",
            hasResolvedText: true
        )
        assert(
            execSubstituted == "cp \"$LEMONIN_INPUT\" \"$LEMONIN_OUTPUT\" --name \"$LEMONIN_FILENAME\" --ext \"$LEMONIN_EXT\" --dir \"$LEMONIN_DIR\" --text \"$LEMONIN_TEXT\" \"$LEMONIN_TEXT\" \"$LEMONIN_TEXT\" --flag \"$LEMONIN_INPUT\"",
            "Execution placeholder substitution must use runtime env indirection: \(execSubstituted)"
        )

        assert(findQuoteEmbeddedPlaceholder(in: "echo \"Summary: {text}\"") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "printf '{\"text\":\"{text}\"}'") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo 'Failed {input}' >> error.log") == "{input}")
        assert(findQuoteEmbeddedPlaceholder(in: #"printf '%s' $'it\'s {text}'"#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo $'{text}'") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo $\"{text}\"") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo ${text}") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo a\"{text}""#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo a\'{text}'"#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo \{text}"#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "cat <<EOF\n{text}\nEOF") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "# Don't fail on empty input\necho 'Summary: {text}'") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "# {text}\necho hi") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo "$(echo '"' \' ) {text}""#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo \"\u{0301} {text}\"") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo $'\u{0301} {text}'") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo "${undef:-"{text}"}""#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo $\\\n{text}") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo $\\\n'{text}'") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "echo $\\\n\"{text}\"") == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo "${undef:-'} {text}""#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: #"echo "`echo '` {text}""#) == "{text}")
        assert(findQuoteEmbeddedPlaceholder(in: "printf '%s' \"{text}\" {arguments}") == nil)
        assert(findQuoteEmbeddedPlaceholder(in: "# Don't fail on empty input\nprintf '%s' {text}") == nil)
        assert(findQuoteEmbeddedPlaceholder(in: #"printf '%s|%s' "$(echo '"' \' )" {text}"#) == nil)
        assert(findQuoteEmbeddedPlaceholder(in: #"printf '%s' "${undef:-"ok"}" {text}"#) == nil)
        assert(findQuoteEmbeddedPlaceholder(in: "printf '%s' \"e\u{0301}\" {text}") == nil)

        // Ensure resolveCommandPlaceholders never strips escaped quotes like \"{text}"
        let safeResolve = resolveCommandPlaceholders(
            in: #"echo a\"{text}""#,
            currentURL: sampleInput,
            outputURL: outFile,
            arguments: "",
            resolvedText: "x; id"
        )
        assert(safeResolve == #"echo a\"{text}""#, "Unsafe backslash-quote template must never unwrap quotes: \(safeResolve)")

        let unsafeCases: [(command: String, arguments: String)] = [
            ("echo \"Summary: {text}\"", ""),
            ("printf '{\"text\":\"{text}\"}'", ""),
            ("echo 'Failed {input}'", ""),
            (#"printf '%s' "Summary: {arguments}""#, "{text}"),
            (#"echo "prefix"#, #"{text}""#),
            (#"printf '%s' $'it\'s {text}'"#, ""),
            ("echo $'{text}'", ""),
            ("echo $\"{text}\"", ""),
            ("echo ${text}", ""),
            (#"echo a\"{text}""#, ""),
            (#"echo a\'{text}'"#, ""),
            (#"echo \{text}"#, ""),
            ("cat <<EOF\n{text}\nEOF", ""),
            ("# Don't fail on empty input\necho 'Summary: {text}'", ""),
            (#"echo "$(echo '"' \' ) {text}""#, ""),
            ("echo \"\u{0301} {text}\"", ""),
            ("echo $'\u{0301} {text}'", ""),
            (#"echo "${undef:-"{text}"}""#, ""),
            ("echo $\\\n{text}", "")
        ]
        for (unsafeCmd, unsafeArgs) in unsafeCases {
            let unsafePipeline = ConversionPipeline(
                name: "Unsafe Quoted",
                steps: [.runCommand(config: CommandStepConfig(
                    command: unsafeCmd,
                    customArguments: unsafeArgs,
                    outputMode: .stdoutText
                ))]
            )
            do {
                _ = try await engine.execute(pipeline: unsafePipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
                fatalError("Quote-embedded placeholder must be rejected: \(unsafeCmd) / \(unsafeArgs)")
            } catch PipelineError.stepFailed(_, _, let reason) {
                assert(reason.contains("cannot be embedded inside a quoted string"), "Unexpected reason: \(reason)")
            }
        }

        // Verify safe templates with comments/nested expansions execute end-to-end with malicious text via env indirection
        let safeComplexPipeline = ConversionPipeline(
            name: "Safe Complex With Comment And Nested Expansion",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(
                    command: "# Don't evaluate untrusted text\nprintf '%s|%s' \"${undef:-\"ok\"}\" {text}",
                    outputMode: .stdoutText
                ))
            ]
        )
        let safeComplexRes = try await engine.execute(
            pipeline: safeComplexPipeline,
            sourceURL: stagedMalicious.fileURL,
            destinationFolder: persistentOut,
            isSourcePersistent: false
        )
        assert(safeComplexRes.producedText == "ok|\(maliciousText)")

        // Verify onErrorCommand uses runtime env indirection safely with malicious text
        let onErrorTextMarker = tempDir.appendingPathComponent("onerror_text_marker.txt")
        let onErrorIndirectionPipeline = ConversionPipeline(
            name: "OnError Env Indirection",
            steps: [.runCommand(config: CommandStepConfig(
                command: "exit 7",
                onErrorCommand: "printf '%s' {text} > \(shellEscape(onErrorTextMarker.path))",
                outputMode: .none
            ))]
        )
        do {
            _ = try await engine.execute(pipeline: onErrorIndirectionPipeline, sourceURL: stagedMalicious.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Expected failure from exit 7")
        } catch PipelineError.stepFailed {
            let recorded = try String(contentsOf: onErrorTextMarker, encoding: .utf8)
            assert(recorded == maliciousText, "onErrorCommand must preserve untrusted text safely via env indirection")
        }

        // 15. Strict .stdoutText validation (reject invalid UTF-8, NUL bytes, and newline-only stdout)
        for badStdoutCmd in ["printf '\\377\\376'", "printf 'a\\0b'", "printf '\\n'"] {
            let badStdoutPipeline = ConversionPipeline(
                name: "Bad Stdout",
                steps: [.runCommand(config: CommandStepConfig(command: badStdoutCmd, outputMode: .stdoutText))]
            )
            do {
                _ = try await engine.execute(pipeline: badStdoutPipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
                fatalError("Invalid/empty stdout must fail for \(badStdoutCmd)")
            } catch PipelineError.stepFailed {
                // Expected
            }
        }

        // 16. Direct & indirect .file directory checks
        let existingDirOut = tempDir.appendingPathComponent("dir_output_target", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDirOut, withIntermediateDirectories: true)
        let directDirPipeline = ConversionPipeline(
            name: "Direct Dir Reject",
            steps: [.runCommand(config: CommandStepConfig(
                command: "true",
                isDirectOutput: true,
                expectedOutputPath: existingDirOut.path,
                outputMode: .file
            ))]
        )
        do {
            _ = try await engine.execute(pipeline: directDirPipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Direct output pointing to a directory must fail")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("directory"))
        }

        for invalidIndirect in [".", "/"] {
            let invalidIndirectPipeline = ConversionPipeline(
                name: "Indirect Invalid Name",
                steps: [.runCommand(config: CommandStepConfig(
                    command: "true",
                    isDirectOutput: false,
                    expectedOutputPath: invalidIndirect,
                    outputMode: .file
                ))]
            )
            do {
                _ = try await engine.execute(pipeline: invalidIndirectPipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
                fatalError("Indirect expectedOutputPath '\(invalidIndirect)' must fail")
            } catch PipelineError.stepFailed {
                // Expected
            }
        }

        let mkdirIndirectPipeline = ConversionPipeline(
            name: "Indirect Dir Reject",
            steps: [.runCommand(config: CommandStepConfig(
                command: "mkdir -p {output}",
                isDirectOutput: false,
                expectedOutputPath: "subdir_out",
                outputMode: .file
            ))]
        )
        do {
            _ = try await engine.execute(pipeline: mkdirIndirectPipeline, sourceURL: stagedShort.fileURL, destinationFolder: persistentOut, isSourcePersistent: false)
            fatalError("Indirect output that creates a directory instead of a file must fail")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("directory"))
        }

        // 17. LEMONIN_* env hygiene, explicit >128 KB rejection, UTF-16 BOM decoding & ephemeral {dir} fallback
        let lemoninEnvKeys = ["LEMONIN_INPUT", "LEMONIN_OUTPUT", "LEMONIN_FILENAME", "LEMONIN_EXT", "LEMONIN_DIR", "LEMONIN_TEXT"]
        for key in lemoninEnvKeys {
            setenv(key, "stale_parent_secret", 1)
        }
        let scrubbedEnv = makeEnvironmentWithInjectedPath()
        for key in lemoninEnvKeys {
            assert(scrubbedEnv[key] == nil, "makeEnvironmentWithInjectedPath must scrub inherited \(key)")
            unsetenv(key)
        }

        let envOnlyPipeline = ConversionPipeline(
            name: "Explicit Env Only",
            steps: [.runCommand(config: CommandStepConfig(command: "printf '%s' \"$LEMONIN_TEXT\"", outputMode: .stdoutText))]
        )
        do {
            _ = try await engine.execute(pipeline: envOnlyPipeline, sourceURL: bigFile, destinationFolder: persistentOut)
            fatalError("Explicit $LEMONIN_TEXT on > 128 KB file must fail")
        } catch PipelineError.stepFailed(_, _, let reason) {
            assert(reason.contains("128 KB"))
        }

        let utf16BOMFile = tempDir.appendingPathComponent("env_utf16.txt")
        var utf16BOMData = Data([0xFF, 0xFE])
        utf16BOMData.append("EnvUTF16".data(using: .utf16LittleEndian)!)
        try utf16BOMData.write(to: utf16BOMFile)
        let utf16EnvRes = try await engine.execute(pipeline: envOnlyPipeline, sourceURL: utf16BOMFile, destinationFolder: persistentOut)
        assert(utf16EnvRes.producedText == "EnvUTF16", "LEMONIN_TEXT must decode BOM-tagged UTF-16 consistently")

        let ephemeralFallbackPipe = ConversionPipeline(
            name: "Ephemeral Dir Fallback",
            steps: [.runCommand(config: CommandStepConfig(command: "printf '%s' {dir}", outputMode: .stdoutText))]
        )
        let fallbackRes = try await engine.execute(
            pipeline: ephemeralFallbackPipe,
            sourceURL: stagedShort.fileURL,
            destinationFolder: nil,
            isSourcePersistent: false
        )
        assert(fallbackRes.producedText == AppPreferences.shared.configuredOutputFolderURL.path,
               "Ephemeral source with nil destinationFolder must not fall back to staging directory")

        // 18. Strict Codable decoding rejects invalid outputMode enum values
        let invalidOutputModeJSON = """
        {
            "id": "bad-mode",
            "name": "Bad Mode",
            "supportedSources": ["text"],
            "steps": [
                {
                    "type": "runCommand",
                    "command": "cat {input}",
                    "outputMode": "invalid_mode"
                }
            ]
        }
        """.data(using: .utf8)!
        do {
            _ = try JSONDecoder().decode(ConversionPipeline.self, from: invalidOutputModeJSON)
            fatalError("Invalid CommandOutputMode value must throw DecodingError")
        } catch is DecodingError {
            // Expected
        }
    }

    // MARK: - 8. ClipboardConverter Text & Pipelines

    private static func testClipboardConverterTextAndPipelines(tempDir: URL) async throws {
        let suiteName = "com.arako.lemonin.test.cliptext.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pipesDir = tempDir.appendingPathComponent("clip_pipes")
        let backupsDir = tempDir.appendingPathComponent("clip_backups")
        let customOut = tempDir.appendingPathComponent("clip_custom_out")
        try FileManager.default.createDirectory(at: customOut, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let prefs = AppPreferences(defaults: defaults, pipelinesDirectoryURL: pipesDir, backupsDirectoryURL: backupsDir)
        prefs.saveInSameFolderAsSource = true // Must STILL save raw text into configuredOutputFolderURL!
        prefs.customOutputFolderPath = customOut.path

        let textPipeline = ConversionPipeline(
            id: "upper-clip",
            name: "Uppercase Clipboard",
            supportedSources: [.text],
            steps: [
                .runCommand(config: CommandStepConfig(
                    command: "printf '%s' {text} | tr '[:lower:]' '[:upper:]'",
                    outputMode: .stdoutText
                ))
            ]
        )
        prefs.addPipeline(textPipeline)

        let mockClipboard = MockClipboardManager()
        mockClipboard.stagedContent = .plainText("hello clipboard")

        let converter = ClipboardConverter(clipboardManager: mockClipboard, preferences: prefs)
        assert(converter.availableTargets() == [.txt, .md, .pdf])
        prefs.setEnabledSlices([.pdf, .txt], for: .text)
        assert(converter.availableTargets() == [.pdf, .txt], "Plain text targets must respect enabled and ordered .text slices")
        prefs.setEnabledSlices([.txt, .md, .pdf], for: .text)
        assert(converter.availablePipelines().map(\.id) == ["upper-clip"])

        // Convert to .md and verify output folder is customOut (NOT temp staging dir) + temp cleaned up
        let mdResult = try await converter.convert(to: .md)
        assert(mdResult.outputURL.deletingLastPathComponent().standardizedFileURL.path == customOut.standardizedFileURL.path)
        let mdClipContent = try String(contentsOf: mdResult.outputURL, encoding: .utf8)
        assert(mdClipContent == "hello clipboard")
        assert(!FileManager.default.fileExists(atPath: mdResult.sourceURL.deletingLastPathComponent().path), "Staged directory must be cleaned up")

        // Execute pipeline via ClipboardConverter using injected MockClipboardManager
        let pipeResult = try await converter.execute(pipeline: textPipeline)
        assert(pipeResult.producedText == "HELLO CLIPBOARD")
        assert(mockClipboard.copyTextCallCount == 1)
        assert(mockClipboard.copiedTexts == ["HELLO CLIPBOARD"])
    }

    // MARK: - 9. PipelineBuilderHelper Text Support & Modes

    private static func testPipelineBuilderHelperTextAndModes() {
        let stdoutStep = PipelineStep.runCommand(config: CommandStepConfig(command: "cat {text}", outputMode: .stdoutText))
        let noneStep = PipelineStep.runCommand(config: CommandStepConfig(command: "echo {text}", outputMode: .none))

        let simpleStdoutPipe = ConversionPipeline(name: "Simple Stdout", supportedSources: [.text], steps: [stdoutStep])
        let simpleNonePipe = ConversionPipeline(name: "Simple None", supportedSources: [.text], steps: [noneStep])
        assert(PipelineBuilderHelper.isAdvancedPipeline(simpleStdoutPipe) == false)
        assert(PipelineBuilderHelper.isAdvancedPipeline(simpleNonePipe) == false)

        let stdoutNext = PipelineBuilderHelper.compatibleNextSteps(for: [stdoutStep], sourceCategories: [.text])
        assert(stdoutNext.allowedFormats == [.txt, .md, .pdf])
        assert(stdoutNext.allowedActions == [.copyToClipboard])
        assert(stdoutNext.canAddCommand == true)
        assert(stdoutNext.isTerminalActionOnly == false)

        let noneNext = PipelineBuilderHelper.compatibleNextSteps(for: [noneStep], sourceCategories: [.text])
        assert(noneNext.allowedFormats.isEmpty)
        assert(noneNext.allowedActions.isEmpty)
        assert(noneNext.canAddCommand == false)
        assert(noneNext.isTerminalActionOnly == true)

        assert(PipelineBuilderHelper.validateCommandTemplate("cat {text}").isValid)
        assert(PipelineBuilderHelper.validateCommandTemplate("echo \"$LEMONIN_TEXT\"").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo hello").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo \"Summary: {text}\"").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("printf '{\"text\":\"{text}\"}'").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo 'Failed {input}'").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate(#"printf '%s' $'it\'s {text}'"#).isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo $'{text}'").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo $\"{text}\"").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo ${text}").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate(#"echo a\"{text}""#).isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate(#"echo a\'{text}'"#).isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate(#"echo \{text}"#).isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo ${arguments}{text}").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("cat <<EOF\n{text}\nEOF").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("# Don't fail on empty input\necho 'Summary: {text}'").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate(#"echo "$(echo '"' \' ) {text}""#).isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo \"\u{0301} {text}\"").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo $'\u{0301} {text}'").isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate(#"echo "${undef:-"{text}"}""#).isValid)
        assert(!PipelineBuilderHelper.validateCommandTemplate("echo $\\\n{text}").isValid)
        assert(PipelineBuilderHelper.validateCommandTemplate("# Don't fail on empty input\nprintf '%s' {text}").isValid)

        let pdfClipboardSteps = PipelineBuilderHelper.normalizeSimpleModeSteps([
            .convert(target: .pdf, saveOutput: true),
            .action(.copyToClipboard)
        ])
        if case .convert(_, let pdfSaved) = pdfClipboardSteps[0].kind {
            assert(pdfSaved == true, "PDF target does not support ephemeral clipboard copy and must remain saved")
        } else {
            fatalError("Expected .convert step")
        }

        let txtClipboardSteps = PipelineBuilderHelper.normalizeSimpleModeSteps([
            .convert(target: .txt, saveOutput: true),
            .action(.copyToClipboard)
        ])
        if case .convert(_, let txtSaved) = txtClipboardSteps[0].kind {
            assert(txtSaved == false, "Text target supports ephemeral clipboard copy and normalizes to saveOutput == false")
        } else {
            fatalError("Expected .convert step")
        }

        let afterStdoutCopy = PipelineBuilderHelper.compatibleNextSteps(
            for: [stdoutStep, .action(.copyToClipboard)],
            sourceCategories: [.text]
        )
        assert(afterStdoutCopy.allowedFormats.isEmpty)
        assert(afterStdoutCopy.allowedActions.isEmpty, "Disk actions must not be offered after [.stdoutText, .copyToClipboard]")
        assert(afterStdoutCopy.canAddCommand == false)

        assert(PipelineBuilderHelper.generateResultSummary(for: [stdoutStep]) == "Runs command and copies stdout text to clipboard.")
        assert(PipelineBuilderHelper.generateResultSummary(for: [noneStep]) == "Runs command with no output.")
        assert(PipelineBuilderHelper.generateResultSummary(for: [stdoutStep, .convert(target: .md, saveOutput: true)]) == "Runs command (stdout text), saves Markdown next to original file.")

        let simpleCfg = PipelineBuilderHelper.makeSimpleCommandConfig(command: "cat {text}", targetExtension: "txt", outputMode: .stdoutText)
        assert(simpleCfg.outputMode == .stdoutText)
        assert(simpleCfg.expectedOutputPath == nil)
        assert(simpleCfg.isDirectOutput == false)
    }
}

// MARK: - Test DraggingInfo Helper

private final class TestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation

    init(pasteboard: NSPasteboard, location: NSPoint, operationMask: NSDragOperation) {
        self.draggingPasteboard = pasteboard
        self.draggingLocation = location
        self.draggingSourceOperationMask = operationMask
        super.init()
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
}
