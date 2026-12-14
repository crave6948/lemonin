import Foundation
import LemoninCore

final class MockInputPrompter: InputPrompting, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _lastConfig: AskInputStepConfig?
    private var _lastContext: AskInputPromptContext?
    var response: [String: String]?

    init(response: [String: String]? = nil) {
        self.response = response
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    var lastConfig: AskInputStepConfig? {
        lock.lock()
        defer { lock.unlock() }
        return _lastConfig
    }

    var lastContext: AskInputPromptContext? {
        lock.lock()
        defer { lock.unlock() }
        return _lastContext
    }

    func prompt(config: AskInputStepConfig, context: AskInputPromptContext) async throws -> [String: String]? {
        lock.withLock {
            _callCount += 1
            _lastConfig = config
            _lastContext = context
            return response
        }
    }
}

@MainActor
struct AskInputTests {
    static func runAll() async throws {
        print("  Running AskInputTests...")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ask_input_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        try testKeySanitization()
        try testCodableRoundTripAndSecretSafety()
        try testBuilderHelperIntegration()
        try await testAskInputInjectsVarsAndPreservesArtifact(tempDir: tempDir)
        try await testShellInjectionSafetyAndEnvStripping(tempDir: tempDir)
        try await testCancelThrowsExecutionCancelled(tempDir: tempDir)
        try await testBatchAskOnceCache(tempDir: tempDir)

        print("  ✔ AskInputTests passed (7/7 test cases).")
    }

    static func testKeySanitization() throws {
        assert(AskInputStepConfig.sanitizeVariableKey("Start Time") == "start_time")
        assert(AskInputStepConfig.sanitizeVariableKey("  CRF-Value!! ") == "crf_value")
        assert(AskInputStepConfig.sanitizeVariableKey("123width") == "v_123width")
        assert(AskInputStepConfig.sanitizeVariableKey("   ") == "value")
        assert(AskInputStepConfig.sanitizeVariableKey("already_good_2") == "already_good_2")
    }

    static func testCodableRoundTripAndSecretSafety() throws {
        let config = AskInputStepConfig(
            title: "Trim & Compress",
            subtitle: "FFmpeg params",
            icon: "🎬",
            submitLabel: "Trim Video",
            width: .lg,
            items: [
                .note(tone: .warning, text: "Careful!"),
                .field(AskInputFieldConfig(key: "start", label: "Start", fieldType: .text, placeholder: "00:00:05", defaultValue: "00:00:00", required: true, layout: .half)),
                .field(AskInputFieldConfig(key: "dur", label: "Duration", fieldType: .number, defaultValue: "15", required: true, layout: .half, minValue: 1, maxValue: 600)),
                .divider(label: "Quality"),
                .field(AskInputFieldConfig(key: "res", label: "Res", fieldType: .choice, defaultValue: "1280", choiceStyle: .segmented, options: [
                    AskInputChoiceOption(label: "720p", value: "1280"),
                    AskInputChoiceOption(label: "1080p", value: "1920")
                ])),
                .field(AskInputFieldConfig(key: "crf", label: "CRF", fieldType: .slider, defaultValue: "23", minValue: 14, maxValue: 34, unit: "CRF")),
                .field(AskInputFieldConfig(key: "mute", label: "Mute", fieldType: .toggle, defaultBool: true, trueValue: "-an", falseValue: "")),
                .field(AskInputFieldConfig(key: "password", label: "Pass", fieldType: .secret, defaultValue: "SHOULD_NOT_PERSIST", required: true)),
                .field(AskInputFieldConfig(key: "out_dir", label: "Folder", fieldType: .path, defaultValue: "~/Desktop", pickerMode: .folder))
            ]
        )

        let step = PipelineStep.askInput(config: config)
        let data = try JSONEncoder().encode(step)
        let decoded = try JSONDecoder().decode(PipelineStep.self, from: data)

        guard case .askInput(let decodedConfig) = decoded.kind else {
            fatalError("Expected .askInput step after decoding")
        }

        assert(decodedConfig.title == "Trim & Compress")
        assert(decodedConfig.subtitle == "FFmpeg params")
        assert(decodedConfig.icon == "🎬")
        assert(decodedConfig.submitLabel == "Trim Video")
        assert(decodedConfig.width == .lg)
        assert(decodedConfig.items.count == 9)
        assert(decodedConfig.fields.count == 7)

        // Secret defaultValue must never be persisted
        let secretField = decodedConfig.fields.first(where: { $0.fieldType == .secret })
        assert(secretField?.defaultValue == "", "Secret field defaultValue must remain empty")

        // Ensure raw JSON does not contain the secret default string
        let jsonString = String(data: data, encoding: .utf8) ?? ""
        assert(!jsonString.contains("SHOULD_NOT_PERSIST"), "Secret default value leaked into encoded JSON")
    }

    static func testBuilderHelperIntegration() throws {
        let askStep = PipelineStep.askInput(config: AskInputStepConfig(title: "Rename", items: [
            .field(AskInputFieldConfig(key: "suffix", label: "Suffix", fieldType: .text))
        ]))
        let pipeline = ConversionPipeline(name: "Test", steps: [askStep])

        assert(PipelineBuilderHelper.isAdvancedPipeline(pipeline) == true)

        let next = PipelineBuilderHelper.compatibleNextSteps(for: [askStep], sourceCategories: [.image])
        assert(next.canAddCommand == true)
        assert(!next.allowedFormats.isEmpty)

        let summary = PipelineBuilderHelper.generateResultSummary(for: [askStep])
        assert(summary.contains("Asks user for input (Rename)"))
    }

    static func testAskInputInjectsVarsAndPreservesArtifact(tempDir: URL) async throws {
        let sourceFile = tempDir.appendingPathComponent("hello.txt")
        try "original content".write(to: sourceFile, atomically: true, encoding: .utf8)

        let prompter = MockInputPrompter(response: [
            "suffix": "tagged",
            "note": "hello world"
        ])
        let engine = PipelineEngine(inputPrompter: prompter)

        let askStep = PipelineStep.askInput(config: AskInputStepConfig(
            title: "Tag File",
            items: [
                .field(AskInputFieldConfig(key: "suffix", label: "Suffix", fieldType: .text)),
                .field(AskInputFieldConfig(key: "note", label: "Note", fieldType: .text))
            ]
        ))

        let cmdStep = PipelineStep.runCommand(config: CommandStepConfig(
            command: "CONTENT=$(cat \"$LEMONIN_INPUT\"); printf '%s|%s|%s' \"$CONTENT\" {var:note} \"$LEMONIN_VAR_SUFFIX\" > {dir}/{filename}_{var:suffix}.txt",
            isDirectOutput: true,
            expectedOutputPath: "{dir}/{filename}_{var:suffix}.txt",
            outputMode: .file
        ))

        let pipeline = ConversionPipeline(name: "AskAndTag", steps: [askStep, cmdStep])
        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceFile, destinationFolder: tempDir)

        assert(prompter.callCount == 1)
        let expectedFile = tempDir.appendingPathComponent("hello_tagged.txt")
        assert(FileManager.default.fileExists(atPath: expectedFile.path), "Expected output file with {var:suffix} in name")
        let content = try String(contentsOf: expectedFile, encoding: .utf8)
        assert(content == "original content|hello world|tagged", "Unexpected output content: '\(content)'")
        assert(result.savedOutputURLs.contains(expectedFile))
    }

    static func testShellInjectionSafetyAndEnvStripping(tempDir: URL) async throws {
        // 1. Stale LEMONIN_VAR_* stripped from inherited environment
        let cleanEnv = makeEnvironmentWithInjectedPath(baseEnvironment: [
            "PATH": "/usr/bin",
            "LEMONIN_VAR_STALE": "should_be_removed",
            "KEEP_ME": "ok"
        ])
        assert(cleanEnv["LEMONIN_VAR_STALE"] == nil, "Inherited LEMONIN_VAR_* must be stripped")
        assert(cleanEnv["KEEP_ME"] == "ok")

        // 2. Quote-embedded {var:...} must be rejected by template scanner
        let embeddedSingle = findQuoteEmbeddedPlaceholder(in: "echo 'prefix {var:name}'")
        assert(embeddedSingle == "{var:name}", "Quote-embedded {var:name} in single quotes must be detected")
        let embeddedDouble = findQuoteEmbeddedPlaceholder(in: "echo \"prefix {var:name}\"")
        assert(embeddedDouble == "{var:name}", "Quote-embedded {var:name} in double quotes must be detected")

        // 3. Malicious payload in variable value must NOT execute as shell command
        let sourceFile = tempDir.appendingPathComponent("safe.txt")
        try "ok".write(to: sourceFile, atomically: true, encoding: .utf8)

        let pwnMarker = tempDir.appendingPathComponent("pwned_marker")
        let maliciousValue = "$(touch \(pwnMarker.path)); echo pwned"

        let prompter = MockInputPrompter(response: ["label": maliciousValue])
        let engine = PipelineEngine(inputPrompter: prompter)

        let pipeline = ConversionPipeline(name: "SafeShell", steps: [
            .askInput(config: AskInputStepConfig(title: "Label", items: [
                .field(AskInputFieldConfig(key: "label", label: "Label", fieldType: .text))
            ])),
            .runCommand(config: CommandStepConfig(
                command: "printf '%s' {var:label} > {output}",
                isDirectOutput: false,
                expectedOutputPath: "safe_out.txt",
                outputMode: .file
            ))
        ])

        let result = try await engine.execute(pipeline: pipeline, sourceURL: sourceFile, destinationFolder: tempDir)
        assert(!FileManager.default.fileExists(atPath: pwnMarker.path), "Shell injection occurred!")
        let outputText = try String(contentsOf: result.finalURL, encoding: .utf8)
        assert(outputText == maliciousValue, "Variable text should be passed literally, got: \(outputText)")
    }

    static func testCancelThrowsExecutionCancelled(tempDir: URL) async throws {
        let sourceFile = tempDir.appendingPathComponent("cancel.txt")
        try "hello".write(to: sourceFile, atomically: true, encoding: .utf8)

        let prompter = MockInputPrompter(response: nil)
        let engine = PipelineEngine(inputPrompter: prompter)
        let pipeline = ConversionPipeline(name: "CancelTest", steps: [
            .askInput(config: AskInputStepConfig(title: "Ask", items: [
                .field(AskInputFieldConfig(key: "x", label: "X", fieldType: .text))
            ]))
        ])

        do {
            _ = try await engine.execute(pipeline: pipeline, sourceURL: sourceFile, destinationFolder: tempDir)
            fatalError("Expected PipelineError.executionCancelled")
        } catch PipelineError.executionCancelled {
            // Expected
        }
    }

    static func testBatchAskOnceCache(tempDir: URL) async throws {
        let f1 = tempDir.appendingPathComponent("batch1.txt")
        let f2 = tempDir.appendingPathComponent("batch2.txt")
        let f3 = tempDir.appendingPathComponent("batch3.txt")
        try "1".write(to: f1, atomically: true, encoding: .utf8)
        try "2".write(to: f2, atomically: true, encoding: .utf8)
        try "3".write(to: f3, atomically: true, encoding: .utf8)

        let prompter = MockInputPrompter(response: ["tag": "v2"])
        let engine = PipelineEngine(inputPrompter: prompter)
        let batchCache = BatchInputCache()

        let pipeline = ConversionPipeline(name: "BatchTag", steps: [
            .askInput(config: AskInputStepConfig(title: "Tag All", items: [
                .field(AskInputFieldConfig(key: "tag", label: "Tag", fieldType: .text))
            ])),
            .runCommand(config: CommandStepConfig(
                command: "CONTENT=$(cat \"$LEMONIN_INPUT\"); printf '%s-%s' \"$CONTENT\" {var:tag} > {dir}/{filename}_{var:tag}.txt",
                isDirectOutput: true,
                expectedOutputPath: "{dir}/{filename}_{var:tag}.txt",
                outputMode: .file
            ))
        ])

        let urls = [f1, f2, f3]
        for url in urls {
            _ = try await engine.execute(
                pipeline: pipeline,
                sourceURL: url,
                destinationFolder: tempDir,
                batchInputCache: batchCache,
                batchFileCount: urls.count
            )
        }

        assert(prompter.callCount == 1, "Expected ask-once prompt for 3-file batch, got \(prompter.callCount)")
        assert(prompter.lastContext?.fileCount == 3, "Expected batch fileCount == 3")
        let out1 = try String(contentsOf: tempDir.appendingPathComponent("batch1_v2.txt"), encoding: .utf8)
        let out2 = try String(contentsOf: tempDir.appendingPathComponent("batch2_v2.txt"), encoding: .utf8)
        let out3 = try String(contentsOf: tempDir.appendingPathComponent("batch3_v2.txt"), encoding: .utf8)
        assert(out1 == "1-v2", "Expected 1-v2, got \(out1)")
        assert(out2 == "2-v2", "Expected 2-v2, got \(out2)")
        assert(out3 == "3-v2", "Expected 3-v2, got \(out3)")
    }
}
