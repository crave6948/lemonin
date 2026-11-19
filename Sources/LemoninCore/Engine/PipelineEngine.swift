import AppKit
import Foundation

/// Engine coordinating multi-step conversions and chained actions.
public struct PipelineEngine: Sendable {
    public let conversionEngine: ConversionEngine
    public let customClipboardManager: (any ClipboardManaging)?
    public let customWorkspaceManager: (any WorkspaceManaging)?

    @MainActor
    public var clipboardManager: any ClipboardManaging {
        customClipboardManager ?? SystemClipboardManager.shared
    }

    @MainActor
    public var workspaceManager: any WorkspaceManaging {
        customWorkspaceManager ?? SystemWorkspaceManager.shared
    }

    public init(
        conversionEngine: ConversionEngine = ConversionEngine(),
        clipboardManager: (any ClipboardManaging)? = nil,
        workspaceManager: (any WorkspaceManaging)? = nil
    ) {
        self.conversionEngine = conversionEngine
        self.customClipboardManager = clipboardManager
        self.customWorkspaceManager = workspaceManager
    }

    /// Executes the given pipeline sequentially on the source file.
    ///
    /// - Parameters:
    ///   - pipeline: The sequence of conversion and action steps to execute.
    ///   - sourceURL: The initial source file on disk.
    ///   - destinationFolder: Optional directory where persistent outputs should be saved (defaults to sourceURL's folder).
    /// - Returns: A `PipelineExecutionResult` summarizing the execution.
    public func execute(
        pipeline: ConversionPipeline,
        sourceURL: URL,
        destinationFolder: URL? = nil
    ) async throws -> PipelineExecutionResult {
        guard !pipeline.steps.isEmpty else {
            throw PipelineError.emptyPipeline
        }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw PipelineError.sourceFileNotFound(sourceURL)
        }

        // Resolve active clipboard manager cleanly across concurrency boundaries
        let activeClipboard: any ClipboardManaging
        if let custom = self.customClipboardManager {
            activeClipboard = custom
        } else {
            activeClipboard = await MainActor.run { SystemClipboardManager.shared }
        }

        // Resolve active workspace manager cleanly across concurrency boundaries
        let activeWorkspace: any WorkspaceManaging
        if let custom = self.customWorkspaceManager {
            activeWorkspace = custom
        } else {
            activeWorkspace = await MainActor.run { SystemWorkspaceManager.shared }
        }

        // Calculate explicit persistent destination folder to prevent data loss
        let persistentFolder = destinationFolder ?? sourceURL.deletingLastPathComponent()

        // Isolated temporary directory for this specific pipeline run
        let sessionID = UUID().uuidString
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_pipeline_\(sessionID)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var temporaryFiles: [URL] = []
        var savedOutputs: [URL] = []
        var currentURL = sourceURL
        var isCurrentPersistent = true // Source is persistent initially

        // Guaranteed cleanup of temp directory and all intermediate files
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        for (index, step) in pipeline.steps.enumerated() {
            // Check cancellation before each step
            if Task.isCancelled {
                throw PipelineError.executionCancelled
            }

            switch step.kind {
            case .convert(let targetFormat, let saveOutput):
                // Explicit target folder: persistentFolder when saving, tempDir when ephemeral
                let targetDestFolder: URL = saveOutput ? persistentFolder : tempDir

                do {
                    let outputURL = try await conversionEngine.convert(
                        from: currentURL,
                        to: targetFormat,
                        destinationFolder: targetDestFolder
                    )

                    if saveOutput {
                        savedOutputs.append(outputURL)
                        isCurrentPersistent = true
                    } else {
                        temporaryFiles.append(outputURL)
                        isCurrentPersistent = false
                    }
                    currentURL = outputURL
                } catch is CancellationError {
                    throw PipelineError.executionCancelled
                } catch {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: error.localizedDescription
                    )
                }

            case .action(let action):
                do {
                    try await performAction(
                        action,
                        on: currentURL,
                        isPersistent: isCurrentPersistent,
                        clipboardManager: activeClipboard,
                        workspaceManager: activeWorkspace
                    )
                } catch is CancellationError {
                    throw PipelineError.executionCancelled
                } catch let pError as PipelineError {
                    throw pError
                } catch {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: error.localizedDescription
                    )
                }

            case .runCommand(let config):
                let env = makeEnvironmentWithInjectedPath()
                let shell = pipeline.shellInterpreter.isEmpty ? "/bin/zsh" : pipeline.shellInterpreter

                if config.isDirectOutput {
                    // Direct output mode: expectedOutputPath is mandatory
                    guard let expectedRaw = config.expectedOutputPath,
                          !expectedRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "expectedOutputPath is required when isDirectOutput is true"
                        )
                    }

                    // Working directory
                    let rawWorkDir = config.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedWorkDirPath: String
                    if let rawWorkDir = rawWorkDir, !rawWorkDir.isEmpty {
                        resolvedWorkDirPath = resolvePathPlaceholders(in: rawWorkDir, currentURL: currentURL, outputURL: currentURL)
                    } else {
                        resolvedWorkDirPath = currentURL.deletingLastPathComponent().path
                    }
                    let workDirURL = URL(fileURLWithPath: resolvedWorkDirPath, isDirectory: true)

                    // Resolve expected output path
                    let resolvedExpectedPath = resolvePathPlaceholders(in: expectedRaw, currentURL: currentURL, outputURL: currentURL)
                    let expectedFileURL: URL
                    if (resolvedExpectedPath as NSString).isAbsolutePath {
                        expectedFileURL = URL(fileURLWithPath: resolvedExpectedPath)
                    } else {
                        expectedFileURL = workDirURL.appendingPathComponent(resolvedExpectedPath)
                    }

                    // Resolve shell command
                    let resolvedCmd = resolveCommandPlaceholders(
                        in: config.command,
                        currentURL: currentURL,
                        outputURL: expectedFileURL,
                        arguments: config.customArguments
                    )

                    do {
                        let (exitCode, stderrMsg) = try await runShellProcess(
                            interpreter: shell,
                            command: resolvedCmd,
                            workingDirectory: workDirURL,
                            environment: env
                        )

                        if exitCode != 0 {
                            if let onErr = config.onErrorCommand, !onErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                let resolvedOnErr = resolveCommandPlaceholders(
                                    in: onErr,
                                    currentURL: currentURL,
                                    outputURL: expectedFileURL,
                                    arguments: config.customArguments
                                )
                                _ = try? await runShellProcess(
                                    interpreter: shell,
                                    command: resolvedOnErr,
                                    workingDirectory: workDirURL,
                                    environment: env
                                )
                            }
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Process failed with exit code \(exitCode): \(stderrMsg.trimmingCharacters(in: .whitespacesAndNewlines))"
                            )
                        }

                        // Verify output file exists on disk
                        guard FileManager.default.fileExists(atPath: expectedFileURL.path) else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Expected output file not found on disk at: \(expectedFileURL.path)"
                            )
                        }

                        currentURL = expectedFileURL
                        savedOutputs.append(expectedFileURL)
                        isCurrentPersistent = true
                    } catch is CancellationError {
                        throw PipelineError.executionCancelled
                    } catch let pErr as PipelineError {
                        throw pErr
                    } catch {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: error.localizedDescription
                        )
                    }
                } else {
                    // Indirect output mode (isDirectOutput == false)
                    let resolvedIndirectLastComponent: String
                    if let exp = config.expectedOutputPath, !exp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let resolvedExp = resolvePathPlaceholders(in: exp, currentURL: currentURL, outputURL: currentURL)
                        resolvedIndirectLastComponent = (resolvedExp as NSString).lastPathComponent
                    } else {
                        let baseName = currentURL.deletingPathExtension().lastPathComponent
                        let ext = currentURL.pathExtension
                        if ext.isEmpty {
                            resolvedIndirectLastComponent = "\(baseName)_output"
                        } else {
                            resolvedIndirectLastComponent = "\(baseName)_output.\(ext)"
                        }
                    }
                    let tempOutputURL = tempDir.appendingPathComponent(resolvedIndirectLastComponent)

                    // Working directory
                    let rawWorkDir = config.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedWorkDirPath: String
                    if let rawWorkDir = rawWorkDir, !rawWorkDir.isEmpty {
                        resolvedWorkDirPath = resolvePathPlaceholders(in: rawWorkDir, currentURL: currentURL, outputURL: tempOutputURL)
                    } else {
                        resolvedWorkDirPath = currentURL.deletingLastPathComponent().path
                    }
                    let workDirURL = URL(fileURLWithPath: resolvedWorkDirPath, isDirectory: true)

                    // Resolve shell command
                    let resolvedCmd = resolveCommandPlaceholders(
                        in: config.command,
                        currentURL: currentURL,
                        outputURL: tempOutputURL,
                        arguments: config.customArguments
                    )

                    do {
                        let (exitCode, stderrMsg) = try await runShellProcess(
                            interpreter: shell,
                            command: resolvedCmd,
                            workingDirectory: workDirURL,
                            environment: env
                        )

                        if exitCode != 0 {
                            if let onErr = config.onErrorCommand, !onErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                let resolvedOnErr = resolveCommandPlaceholders(
                                    in: onErr,
                                    currentURL: currentURL,
                                    outputURL: tempOutputURL,
                                    arguments: config.customArguments
                                )
                                _ = try? await runShellProcess(
                                    interpreter: shell,
                                    command: resolvedOnErr,
                                    workingDirectory: workDirURL,
                                    environment: env
                                )
                            }
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Process failed with exit code \(exitCode): \(stderrMsg.trimmingCharacters(in: .whitespacesAndNewlines))"
                            )
                        }

                        // Verify generated temp file exists
                        guard FileManager.default.fileExists(atPath: tempOutputURL.path) else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Generated output file not found in temp directory: \(tempOutputURL.path)"
                            )
                        }

                        // Copy to persistent folder using FileNaming.makeUniqueDestinationURL
                        let finalDestination = FileNaming.makeUniqueDestinationURL(
                            from: tempOutputURL,
                            targetExtension: tempOutputURL.pathExtension,
                            in: persistentFolder
                        )
                        try FileManager.default.copyItem(at: tempOutputURL, to: finalDestination)
                        currentURL = finalDestination
                        savedOutputs.append(finalDestination)
                        isCurrentPersistent = true
                    } catch is CancellationError {
                        throw PipelineError.executionCancelled
                    } catch let pErr as PipelineError {
                        throw pErr
                    } catch {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: error.localizedDescription
                        )
                    }
                }
            }
        }

        return PipelineExecutionResult(
            pipelineID: pipeline.id,
            sourceURL: sourceURL,
            finalURL: currentURL,
            savedOutputURLs: savedOutputs,
            executedStepsCount: pipeline.steps.count
        )
    }

    private func performAction(
        _ action: PipelineAction,
        on fileURL: URL,
        isPersistent: Bool,
        clipboardManager: any ClipboardManaging,
        workspaceManager: any WorkspaceManaging
    ) async throws {
        switch action {
        case .copyToClipboard:
            let category = SourceCategory.from(url: fileURL)
            if category == .image {
                try await clipboardManager.copy(imageAt: fileURL, isPersistent: isPersistent)
            } else {
                guard isPersistent else {
                    throw PipelineError.actionFailed(
                        action: .copyToClipboard,
                        reason: "Cannot copy non-image ephemeral file to clipboard without saving."
                    )
                }
                try await clipboardManager.copy(fileAt: fileURL)
            }

        case .revealInFinder:
            guard isPersistent else {
                throw PipelineError.actionFailed(
                    action: .revealInFinder,
                    reason: "Cannot reveal temporary intermediate file in Finder because it will be deleted after execution."
                )
            }
            await workspaceManager.activateFileViewerSelecting([fileURL])

        case .openWithDefaultApp:
            guard isPersistent else {
                throw PipelineError.actionFailed(
                    action: .openWithDefaultApp,
                    reason: "Cannot open temporary intermediate file with default app because it will be deleted after execution."
                )
            }
            _ = await workspaceManager.open(fileURL)
        }
    }
}

// MARK: - ConversionEngine Extension

extension ConversionEngine {
    /// Executes a custom conversion and action pipeline.
    public func execute(
        pipeline: ConversionPipeline,
        sourceURL: URL,
        destinationFolder: URL? = nil,
        clipboardManager: (any ClipboardManaging)? = nil,
        workspaceManager: (any WorkspaceManaging)? = nil
    ) async throws -> PipelineExecutionResult {
        let engine = PipelineEngine(
            conversionEngine: self,
            clipboardManager: clipboardManager,
            workspaceManager: workspaceManager
        )
        return try await engine.execute(pipeline: pipeline, sourceURL: sourceURL, destinationFolder: destinationFolder)
    }
}

// MARK: - Shell Process & Placeholder Utilities

/// Safely escapes a string for use as a single POSIX shell argument.
public func shellEscape(_ string: String) -> String {
    guard !string.isEmpty else { return "''" }
    // Enclose in single quotes and escape any internal single quotes as '\''
    return "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Resolves placeholders for a shell command, applying POSIX escaping to file paths and components.
public func resolveCommandPlaceholders(
    in template: String,
    currentURL: URL,
    outputURL: URL,
    arguments: String
) -> String {
    let filename = currentURL.deletingPathExtension().lastPathComponent
    let ext = currentURL.pathExtension
    let dir = currentURL.deletingLastPathComponent().path

    let escapedInput = shellEscape(currentURL.path)
    let escapedOutput = shellEscape(outputURL.path)
    let escapedFilename = shellEscape(filename)
    let escapedExt = shellEscape(ext)
    let escapedDir = shellEscape(dir)

    var result = template

    // Normalize any pre-existing user quotes around placeholders:
    // e.g., "\"{input}\"" or "'{input}'" -> "{input}"
    result = result.replacingOccurrences(of: "\"{input}\"", with: "{input}")
                   .replacingOccurrences(of: "'{input}'", with: "{input}")
                   .replacingOccurrences(of: "\"{output}\"", with: "{output}")
                   .replacingOccurrences(of: "'{output}'", with: "{output}")
                   .replacingOccurrences(of: "\"{dir}\"", with: "{dir}")
                   .replacingOccurrences(of: "'{dir}'", with: "{dir}")
                   .replacingOccurrences(of: "\"{filename}\"", with: "{filename}")
                   .replacingOccurrences(of: "'{filename}'", with: "{filename}")
                   .replacingOccurrences(of: "\"{ext}\"", with: "{ext}")
                   .replacingOccurrences(of: "'{ext}'", with: "{ext}")

    // Replace placeholders with safely escaped arguments
    result = result.replacingOccurrences(of: "{input}", with: escapedInput)
                   .replacingOccurrences(of: "{output}", with: escapedOutput)
                   .replacingOccurrences(of: "{filename}", with: escapedFilename)
                   .replacingOccurrences(of: "{ext}", with: escapedExt)
                   .replacingOccurrences(of: "{dir}", with: escapedDir)

    // Handle {arguments}: user flags are NOT shell escaped as a single quote string
    if result.contains("{arguments}") {
        result = result.replacingOccurrences(of: "{arguments}", with: arguments)
    } else {
        let trimmedArgs = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedArgs.isEmpty {
            result += " " + trimmedArgs
        }
    }

    return result
}

/// Resolves placeholders as raw filesystem paths for Swift FileManager (NO QUOTES).
public func resolvePathPlaceholders(
    in template: String,
    currentURL: URL,
    outputURL: URL
) -> String {
    let filename = currentURL.deletingPathExtension().lastPathComponent
    let ext = currentURL.pathExtension
    let dir = currentURL.deletingLastPathComponent().path

    return template
        .replacingOccurrences(of: "{input}", with: currentURL.path)
        .replacingOccurrences(of: "{output}", with: outputURL.path)
        .replacingOccurrences(of: "{filename}", with: filename)
        .replacingOccurrences(of: "{ext}", with: ext)
        .replacingOccurrences(of: "{dir}", with: dir)
}

/// Generates an environment dictionary with common PATH directories auto-injected.
public func makeEnvironmentWithInjectedPath() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
    let cargoBin = "\(homeDir)/.cargo/bin"

    let standardPaths = [
        "/opt/homebrew/bin",
        "/opt/homebrew/sbin",
        "/usr/local/bin",
        "/usr/local/sbin",
        cargoBin,
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin"
    ]

    let existingPath = env["PATH"] ?? ""
    let combined = (standardPaths + existingPath.components(separatedBy: ":"))
        .filter { !$0.isEmpty }

    // Deduplicate while preserving order
    var seen = Set<String>()
    var uniquePaths: [String] = []
    for path in combined {
        if seen.insert(path).inserted {
            uniquePaths.append(path)
        }
    }

    env["PATH"] = uniquePaths.joined(separator: ":")
    return env
}

/// Thread-safe wrapper for Process instance to satisfy Swift 6 Sendable constraints in task cancellation handlers.
public final class ProcessBox: @unchecked Sendable {
    public let process: Process
    public init(_ process: Process) {
        self.process = process
    }
    public func terminate() {
        if process.isRunning {
            process.terminate()
        }
    }
}

/// Thread-safe buffer for capturing subprocess output data without Swift 6 capture warnings.
final class ProcessBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func stringValue() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// Runs a shell command asynchronously with robust non-blocking pipe draining and cancellation support.
public func runShellProcess(
    interpreter: String,
    command: String,
    workingDirectory: URL,
    environment: [String: String]
) async throws -> (exitCode: Int32, standardError: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: interpreter)
    process.arguments = ["-c", command]
    process.currentDirectoryURL = workingDirectory
    process.environment = environment

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    let box = ProcessBox(process)

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            let stderrBuffer = ProcessBuffer()
            let continuationBox = ResumeBox(continuation)

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                stderrBuffer.append(chunk)
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                _ = handle.availableData
            }

            process.terminationHandler = { proc in
                // Close handlers to prevent further callbacks
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                // Drain trailing data from buffer before closing
                let remainingStderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                _ = stdoutPipe.fileHandleForReading.readDataToEndOfFile()

                stderrBuffer.append(remainingStderr)
                let errStr = stderrBuffer.stringValue()

                // Check cancellation or signal termination
                if Task.isCancelled || proc.terminationReason == .uncaughtSignal || proc.terminationStatus == 15 {
                    continuationBox.resume(with: .failure(CancellationError()))
                } else {
                    continuationBox.resume(with: .success((proc.terminationStatus, errStr)))
                }
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuationBox.resume(with: .failure(error))
            }
        }
    } onCancel: {
        box.terminate()
    }
}

private final class ResumeBox<T: Sendable>: @unchecked Sendable {
    private let continuation: CheckedContinuation<T, any Error>
    private let lock = NSLock()
    private var hasResumed = false

    init(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<T, any Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return }
        hasResumed = true
        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}
