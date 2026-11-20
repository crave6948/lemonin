import AppKit
import Foundation

/// Engine coordinating multi-step conversions and chained actions.
public struct PipelineEngine: Sendable {
    public static let maxCommandTextBytes = 128 * 1024
    public static let defaultMaxStdoutBytes = 10 * 1024 * 1024
    public static let defaultMaxStderrBytes = 2 * 1024 * 1024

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

    /// Strips at most one trailing `\r\n` or `\n` using Unicode scalars so `\r\n\r\n` loses only one line ending.
    public static func stripSingleTrailingNewline(_ text: String) -> String {
        var scalars = text.unicodeScalars
        if scalars.last == "\n" {
            scalars.removeLast()
            if scalars.last == "\r" {
                scalars.removeLast()
            }
        }
        return String(scalars)
    }

    /// Executes the given pipeline sequentially on the source file.
    ///
    /// - Parameters:
    ///   - pipeline: The sequence of conversion and action steps to execute.
    ///   - sourceURL: The initial source file on disk.
    ///   - destinationFolder: Optional directory where persistent outputs should be saved (defaults to sourceURL's folder).
    ///   - isSourcePersistent: Whether `sourceURL` is a persistent file on disk (`false` for ephemeral staged text).
    /// - Returns: A `PipelineExecutionResult` summarizing the execution.
    public func execute(
        pipeline: ConversionPipeline,
        sourceURL: URL,
        destinationFolder: URL? = nil,
        isSourcePersistent: Bool = true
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
        let persistentFolder: URL
        if let destinationFolder {
            persistentFolder = destinationFolder
        } else if isSourcePersistent {
            persistentFolder = sourceURL.deletingLastPathComponent()
        } else {
            persistentFolder = await MainActor.run { AppPreferences.shared.configuredOutputFolderURL }
        }

        // Isolated temporary directory for this specific pipeline run
        let sessionID = UUID().uuidString
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lemonin_pipeline_\(sessionID)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: tempDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)

        var temporaryFiles: [URL] = []
        var savedOutputs: [URL] = []
        var currentURL = sourceURL
        var isCurrentPersistent = isSourcePersistent
        var hasActiveArtifact = true
        var producedText: String? = nil

        // Guaranteed cleanup of temp directory and all intermediate files
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        for (index, step) in pipeline.steps.enumerated() {
            if Task.isCancelled {
                throw PipelineError.executionCancelled
            }

            switch step.kind {
            case .convert(let targetFormat, let saveOutput):
                guard hasActiveArtifact else {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: "Previous step produced no output artifact to convert."
                    )
                }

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
                    hasActiveArtifact = true
                    producedText = nil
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
                guard hasActiveArtifact else {
                    throw PipelineError.actionFailed(
                        action: action,
                        reason: "Previous step produced no output artifact."
                    )
                }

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
                let artifactTokens = ["{input}", "{text}", "{filename}", "{ext}", "$LEMONIN_TEXT", "${LEMONIN_TEXT}"]
                let templatesToInspect = [
                    config.command,
                    config.customArguments,
                    config.expectedOutputPath ?? "",
                    config.workingDirectory ?? "",
                    config.onErrorCommand ?? ""
                ]
                if !hasActiveArtifact,
                   templatesToInspect.contains(where: { tmpl in artifactTokens.contains(where: { tmpl.contains($0) }) }) {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: "Previous step produced no output artifact for placeholder substitution."
                    )
                }

                let expandedCommand = expandCommandArguments(in: config.command, arguments: config.customArguments)
                let expandedOnError: String
                if let onErr = config.onErrorCommand,
                   !onErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    expandedOnError = expandCommandArguments(in: onErr, arguments: config.customArguments)
                } else {
                    expandedOnError = ""
                }

                for templateToCheck in [expandedCommand, config.customArguments, expandedOnError] {
                    if let embedded = findQuoteEmbeddedPlaceholder(in: templateToCheck) {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Placeholder \(embedded) cannot be embedded inside a quoted string; use standalone \(embedded) or \"$LEMONIN_TEXT\"."
                        )
                    }
                }

                var env = makeEnvironmentWithInjectedPath()
                let shell = pipeline.shellInterpreter.isEmpty ? "/bin/zsh" : pipeline.shellInterpreter

                // Never point {dir} or default workingDirectory at ephemeral temp directories
                let effectiveDirURL = isCurrentPersistent ? currentURL.deletingLastPathComponent() : persistentFolder

                // Load text for {text} and/or LEMONIN_TEXT safely
                let usesTextPlaceholder = config.command.contains("{text}")
                    || config.customArguments.contains("{text}")
                    || (config.onErrorCommand?.contains("{text}") ?? false)
                let usesLemoninTextEnv = [config.command, config.customArguments, config.onErrorCommand ?? ""].contains { tmpl in
                    tmpl.contains("$LEMONIN_TEXT") || tmpl.contains("${LEMONIN_TEXT}")
                }

                var resolvedText: String? = nil
                if usesTextPlaceholder || usesLemoninTextEnv {
                    guard hasActiveArtifact else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Cannot resolve {text}: no active artifact exists."
                        )
                    }
                    let loadedText = try loadCommandText(
                        from: currentURL,
                        stepIndex: index,
                        stepDescription: step.displayName
                    )
                    if usesTextPlaceholder {
                        resolvedText = loadedText
                    }
                    env["LEMONIN_TEXT"] = loadedText
                } else if hasActiveArtifact && SourceCategory.from(url: currentURL) == .text {
                    if let optionalText = try? loadOptionalEnvText(from: currentURL) {
                        env["LEMONIN_TEXT"] = optionalText
                    }
                }

                switch config.outputMode {
                case .file:
                    if config.isDirectOutput {
                        guard let expectedRaw = config.expectedOutputPath,
                              !expectedRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "expectedOutputPath is required when isDirectOutput is true"
                            )
                        }

                        let workDirURL = resolveWorkingDirectory(
                            config.workingDirectory,
                            currentURL: currentURL,
                            outputURL: currentURL,
                            effectiveDirURL: effectiveDirURL
                        )

                        let resolvedExpectedPath = resolvePathPlaceholders(
                            in: expectedRaw,
                            currentURL: currentURL,
                            outputURL: currentURL,
                            directoryURL: effectiveDirURL
                        )
                        let expectedFileURL: URL
                        if (resolvedExpectedPath as NSString).isAbsolutePath {
                            expectedFileURL = URL(fileURLWithPath: resolvedExpectedPath)
                        } else {
                            expectedFileURL = workDirURL.appendingPathComponent(resolvedExpectedPath)
                        }

                        let resolvedCmd = resolveCommandPlaceholders(
                            in: config.command,
                            currentURL: currentURL,
                            outputURL: expectedFileURL,
                            arguments: config.customArguments,
                            directoryURL: effectiveDirURL,
                            resolvedText: resolvedText
                        )

                        let procResult = try await executeShellCommandStep(
                            interpreter: shell,
                            command: resolvedCmd,
                            workingDirectory: workDirURL,
                            environment: env,
                            captureStdout: false,
                            onErrorCommand: config.onErrorCommand,
                            currentURL: currentURL,
                            outputURL: expectedFileURL,
                            customArguments: config.customArguments,
                            effectiveDirURL: effectiveDirURL,
                            resolvedText: resolvedText,
                            stepIndex: index,
                            stepDescription: step.displayName
                        )
                        _ = procResult

                        var isDirectDir: ObjCBool = false
                        guard FileManager.default.fileExists(atPath: expectedFileURL.path, isDirectory: &isDirectDir),
                              !isDirectDir.boolValue else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: isDirectDir.boolValue
                                    ? "Expected output path is a directory, not a file: \(expectedFileURL.path)"
                                    : "Expected output file not found on disk at: \(expectedFileURL.path)"
                            )
                        }

                        currentURL = expectedFileURL
                        savedOutputs.append(expectedFileURL)
                        isCurrentPersistent = true
                        hasActiveArtifact = true
                        producedText = nil
                    } else {
                        let resolvedIndirectLastComponent: String
                        if let exp = config.expectedOutputPath, !exp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let resolvedExp = resolvePathPlaceholders(
                                in: exp,
                                currentURL: currentURL,
                                outputURL: currentURL,
                                directoryURL: effectiveDirURL
                            ).trimmingCharacters(in: .whitespacesAndNewlines)
                            let candidateComponent = (resolvedExp as NSString).lastPathComponent
                            let invalidNames: Set<String> = ["", ".", "..", "/"]
                            guard !invalidNames.contains(resolvedExp),
                                  !invalidNames.contains(candidateComponent) else {
                                throw PipelineError.stepFailed(
                                    stepIndex: index,
                                    stepDescription: step.displayName,
                                    underlyingReason: "Invalid expectedOutputPath for indirect output: '\(exp)'"
                                )
                            }
                            resolvedIndirectLastComponent = candidateComponent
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
                        guard tempOutputURL.standardizedFileURL.deletingLastPathComponent() == tempDir.standardizedFileURL else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Invalid indirect output path escapes temporary directory."
                            )
                        }

                        let workDirURL = resolveWorkingDirectory(
                            config.workingDirectory,
                            currentURL: currentURL,
                            outputURL: tempOutputURL,
                            effectiveDirURL: effectiveDirURL
                        )

                        let resolvedCmd = resolveCommandPlaceholders(
                            in: config.command,
                            currentURL: currentURL,
                            outputURL: tempOutputURL,
                            arguments: config.customArguments,
                            directoryURL: effectiveDirURL,
                            resolvedText: resolvedText
                        )

                        _ = try await executeShellCommandStep(
                            interpreter: shell,
                            command: resolvedCmd,
                            workingDirectory: workDirURL,
                            environment: env,
                            captureStdout: false,
                            onErrorCommand: config.onErrorCommand,
                            currentURL: currentURL,
                            outputURL: tempOutputURL,
                            customArguments: config.customArguments,
                            effectiveDirURL: effectiveDirURL,
                            resolvedText: resolvedText,
                            stepIndex: index,
                            stepDescription: step.displayName
                        )

                        var isIndirectDir: ObjCBool = false
                        guard FileManager.default.fileExists(atPath: tempOutputURL.path, isDirectory: &isIndirectDir),
                              !isIndirectDir.boolValue else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: isIndirectDir.boolValue
                                    ? "Generated output path is a directory, not a file: \(tempOutputURL.path)"
                                    : "Generated output file not found in temp directory: \(tempOutputURL.path)"
                            )
                        }

                        let finalDestination = FileNaming.makeUniqueDestinationURL(
                            from: tempOutputURL,
                            targetExtension: tempOutputURL.pathExtension,
                            in: persistentFolder
                        )
                        do {
                            try FileManager.default.copyItem(at: tempOutputURL, to: finalDestination)
                        } catch {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: error.localizedDescription
                            )
                        }
                        currentURL = finalDestination
                        savedOutputs.append(finalDestination)
                        isCurrentPersistent = true
                        hasActiveArtifact = true
                        producedText = nil
                    }

                case .stdoutText:
                    let workDirURL = resolveWorkingDirectory(
                        config.workingDirectory,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        effectiveDirURL: effectiveDirURL
                    )

                    let resolvedCmd = resolveCommandPlaceholders(
                        in: config.command,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        arguments: config.customArguments,
                        directoryURL: effectiveDirURL,
                        resolvedText: resolvedText
                    )

                    let procResult = try await executeShellCommandStep(
                        interpreter: shell,
                        command: resolvedCmd,
                        workingDirectory: workDirURL,
                        environment: env,
                        captureStdout: true,
                        onErrorCommand: config.onErrorCommand,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        customArguments: config.customArguments,
                        effectiveDirURL: effectiveDirURL,
                        resolvedText: resolvedText,
                        stepIndex: index,
                        stepDescription: step.displayName
                    )

                    if procResult.stdoutExceededLimit {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Command stdout exceeded the 10 MB size limit."
                        )
                    }

                    let rawStdout = procResult.standardOutputData
                    guard !rawStdout.isEmpty else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Command produced empty stdout."
                        )
                    }

                    guard !rawStdout.contains(0x00) else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Command stdout contains binary NUL bytes and cannot be captured as text."
                        )
                    }

                    guard let decodedStdout = String(data: rawStdout, encoding: .utf8) else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Command stdout is not valid UTF-8 text."
                        )
                    }

                    let normalized = Self.stripSingleTrailingNewline(decodedStdout)
                    guard !normalized.isEmpty else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Command produced empty stdout."
                        )
                    }

                    let stdoutFileURL = tempDir.appendingPathComponent("stdout_\(index).txt")
                    let created = FileManager.default.createFile(
                        atPath: stdoutFileURL.path,
                        contents: Data(decodedStdout.utf8),
                        attributes: [.posixPermissions: 0o600]
                    )
                    guard created else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Failed to write stdout artifact to temp directory."
                        )
                    }
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stdoutFileURL.path)

                    currentURL = stdoutFileURL
                    temporaryFiles.append(stdoutFileURL)
                    isCurrentPersistent = false
                    hasActiveArtifact = true
                    producedText = decodedStdout

                    // Terminal convenience: auto-copy stdout when this is the final step
                    if index == pipeline.steps.count - 1 {
                        do {
                            try await activeClipboard.copy(text: normalized)
                        } catch let pError as PipelineError {
                            throw pError
                        } catch {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: error.localizedDescription
                            )
                        }
                    }

                case .none:
                    let workDirURL = resolveWorkingDirectory(
                        config.workingDirectory,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        effectiveDirURL: effectiveDirURL
                    )

                    let resolvedCmd = resolveCommandPlaceholders(
                        in: config.command,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        arguments: config.customArguments,
                        directoryURL: effectiveDirURL,
                        resolvedText: resolvedText
                    )

                    _ = try await executeShellCommandStep(
                        interpreter: shell,
                        command: resolvedCmd,
                        workingDirectory: workDirURL,
                        environment: env,
                        captureStdout: false,
                        onErrorCommand: config.onErrorCommand,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        customArguments: config.customArguments,
                        effectiveDirURL: effectiveDirURL,
                        resolvedText: resolvedText,
                        stepIndex: index,
                        stepDescription: step.displayName
                    )

                    isCurrentPersistent = false
                    hasActiveArtifact = false
                    producedText = nil
                }
            }
        }

        return PipelineExecutionResult(
            pipelineID: pipeline.id,
            sourceURL: sourceURL,
            finalURL: currentURL,
            savedOutputURLs: savedOutputs,
            executedStepsCount: pipeline.steps.count,
            hasOutputFile: hasActiveArtifact && isCurrentPersistent,
            producedText: producedText
        )
    }

    private func resolveWorkingDirectory(
        _ workingDirectory: String?,
        currentURL: URL,
        outputURL: URL,
        effectiveDirURL: URL
    ) -> URL {
        let trimmed = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed = trimmed, !trimmed.isEmpty {
            let resolvedPath = resolvePathPlaceholders(
                in: trimmed,
                currentURL: currentURL,
                outputURL: outputURL,
                directoryURL: effectiveDirURL
            )
            return URL(fileURLWithPath: resolvedPath, isDirectory: true)
        }
        return effectiveDirURL
    }

    private func loadCommandText(
        from url: URL,
        stepIndex: Int,
        stepDescription: String
    ) throws -> String {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > Self.maxCommandTextBytes {
            throw PipelineError.stepFailed(
                stepIndex: stepIndex,
                stepDescription: stepDescription,
                underlyingReason: "Input exceeds 128 KB limit for {text}; use {input} to read larger files."
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PipelineError.stepFailed(
                stepIndex: stepIndex,
                stepDescription: stepDescription,
                underlyingReason: "Failed to read input text: \(error.localizedDescription)"
            )
        }

        guard data.count <= Self.maxCommandTextBytes else {
            throw PipelineError.stepFailed(
                stepIndex: stepIndex,
                stepDescription: stepDescription,
                underlyingReason: "Input exceeds 128 KB limit for {text}; use {input} to read larger files."
            )
        }

        if data.isEmpty {
            return ""
        }

        let isUTF16BOM = data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE])
        if !isUTF16BOM && data.contains(0x00) {
            throw PipelineError.stepFailed(
                stepIndex: stepIndex,
                stepDescription: stepDescription,
                underlyingReason: "Input contains binary NUL bytes and cannot be substituted into {text}."
            )
        }

        guard let text = TextConverter.decodeStrictText(from: data) else {
            throw PipelineError.stepFailed(
                stepIndex: stepIndex,
                stepDescription: stepDescription,
                underlyingReason: "Input is not valid UTF-8/UTF-16 text (or contains NUL bytes) for {text}."
            )
        }
        return text
    }

    private func loadOptionalEnvText(from url: URL) throws -> String? {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > Self.maxCommandTextBytes {
            return nil
        }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maxCommandTextBytes else {
            return nil
        }
        return TextConverter.decodeStrictText(from: data)
    }

    private func executeShellCommandStep(
        interpreter: String,
        command: String,
        workingDirectory: URL,
        environment: [String: String],
        captureStdout: Bool,
        onErrorCommand: String?,
        currentURL: URL,
        outputURL: URL,
        customArguments: String,
        effectiveDirURL: URL,
        resolvedText: String?,
        stepIndex: Int,
        stepDescription: String
    ) async throws -> ShellProcessResult {
        do {
            let procResult = try await runShellProcessDetailed(
                interpreter: interpreter,
                command: command,
                workingDirectory: workingDirectory,
                environment: environment,
                captureStdout: captureStdout
            )

            if procResult.exitCode != 0 {
                if let onErr = onErrorCommand,
                   !onErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let resolvedOnErr = resolveCommandPlaceholders(
                        in: onErr,
                        currentURL: currentURL,
                        outputURL: outputURL,
                        arguments: customArguments,
                        directoryURL: effectiveDirURL,
                        resolvedText: resolvedText
                    )
                    _ = try? await runShellProcessDetailed(
                        interpreter: interpreter,
                        command: resolvedOnErr,
                        workingDirectory: workingDirectory,
                        environment: environment,
                        captureStdout: false
                    )
                }
                throw PipelineError.stepFailed(
                    stepIndex: stepIndex,
                    stepDescription: stepDescription,
                    underlyingReason: "Process failed with exit code \(procResult.exitCode): \(procResult.standardError.trimmingCharacters(in: .whitespacesAndNewlines))"
                )
            }

            return procResult
        } catch is CancellationError {
            throw PipelineError.executionCancelled
        } catch let pErr as PipelineError {
            throw pErr
        } catch {
            throw PipelineError.stepFailed(
                stepIndex: stepIndex,
                stepDescription: stepDescription,
                underlyingReason: error.localizedDescription
            )
        }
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
            } else if category == .text {
                let data: Data
                do {
                    data = try Data(contentsOf: fileURL)
                } catch {
                    throw PipelineError.actionFailed(
                        action: .copyToClipboard,
                        reason: "Cannot read text file \(fileURL.lastPathComponent): \(error.localizedDescription)"
                    )
                }
                guard let text = TextConverter.decodeStrictText(from: data) else {
                    throw PipelineError.actionFailed(
                        action: .copyToClipboard,
                        reason: "Cannot decode UTF-8/UTF-16 text from \(fileURL.lastPathComponent)."
                    )
                }
                let normalized = Self.stripSingleTrailingNewline(text)
                try await clipboardManager.copy(text: normalized)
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
        isSourcePersistent: Bool = true,
        clipboardManager: (any ClipboardManaging)? = nil,
        workspaceManager: (any WorkspaceManaging)? = nil
    ) async throws -> PipelineExecutionResult {
        let engine = PipelineEngine(
            conversionEngine: self,
            clipboardManager: clipboardManager,
            workspaceManager: workspaceManager
        )
        return try await engine.execute(
            pipeline: pipeline,
            sourceURL: sourceURL,
            destinationFolder: destinationFolder,
            isSourcePersistent: isSourcePersistent
        )
    }
}

// MARK: - Shell Process & Placeholder Utilities

/// Expands `{arguments}` in a command template (or appends non-empty arguments if `{arguments}` is omitted).
public func expandCommandArguments(in template: String, arguments: String) -> String {
    if template.contains("{arguments}") {
        return template.replacingOccurrences(of: "{arguments}", with: arguments)
    }
    let trimmedArgs = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedArgs.isEmpty {
        return template + " " + trimmedArgs
    }
    return template
}

private func scanCommandTemplate(
    _ template: String,
    replacements: [String: String]
) -> (resolved: String, quoteEmbeddedPlaceholder: String?) {
    let placeholders = ["{input}", "{output}", "{filename}", "{ext}", "{dir}", "{text}"]
    enum QuoteState {
        case unquoted
        case singleQuoted
        case ansiCSingleQuoted
        case doubleQuoted
    }

    var result = ""
    result.reserveCapacity(template.count)

    var state: QuoteState = .unquoted
    var inBackticks = false
    var index = template.startIndex

    while index < template.endIndex {
        let ch = template[index]
        switch state {
        case .unquoted:
            if ch == "`" {
                inBackticks.toggle()
                result.append(ch)
                index = template.index(after: index)
                continue
            }
            if ch == "\\" {
                let next = template.index(after: index)
                if next < template.endIndex {
                    for p in placeholders {
                        if template[next...].hasPrefix(p)
                            || template[next...].hasPrefix("'\(p)")
                            || template[next...].hasPrefix("\"\(p)") {
                            return (template, p)
                        }
                    }
                    result.append(ch)
                    result.append(template[next])
                    index = template.index(after: next)
                } else {
                    result.append(ch)
                    index = next
                }
                continue
            }
            if ch == "$" {
                let next = template.index(after: index)
                if next < template.endIndex {
                    if template[next] == "'" {
                        result.append("$'")
                        state = .ansiCSingleQuoted
                        index = template.index(after: next)
                        continue
                    }
                    if template[next] == "\"" {
                        result.append("$\"")
                        state = .doubleQuoted
                        index = template.index(after: next)
                        continue
                    }
                    for p in placeholders where template[next...].hasPrefix(p) {
                        return (template, p)
                    }
                }
                result.append(ch)
                index = next
                continue
            }
            if ch == "'" {
                if !inBackticks {
                    var matchedExact = false
                    for p in placeholders where template[index...].hasPrefix("'\(p)'") {
                        result.append(replacements[p] ?? "'\(p)'")
                        index = template.index(index, offsetBy: p.count + 2)
                        matchedExact = true
                        break
                    }
                    if matchedExact { continue }
                }
                result.append(ch)
                state = .singleQuoted
                index = template.index(after: index)
                continue
            }
            if ch == "\"" {
                if !inBackticks {
                    var matchedExact = false
                    for p in placeholders where template[index...].hasPrefix("\"\(p)\"") {
                        result.append(replacements[p] ?? "\"\(p)\"")
                        index = template.index(index, offsetBy: p.count + 2)
                        matchedExact = true
                        break
                    }
                    if matchedExact { continue }
                }
                result.append(ch)
                state = .doubleQuoted
                index = template.index(after: index)
                continue
            }
            if ch == "{" {
                var matched = false
                for p in placeholders where template[index...].hasPrefix(p) {
                    if inBackticks {
                        return (template, p)
                    }
                    result.append(replacements[p] ?? p)
                    index = template.index(index, offsetBy: p.count)
                    matched = true
                    break
                }
                if matched { continue }
            }
            result.append(ch)
            index = template.index(after: index)

        case .singleQuoted:
            if ch == "'" {
                result.append(ch)
                state = .unquoted
                index = template.index(after: index)
                continue
            }
            if ch == "{" {
                for p in placeholders where template[index...].hasPrefix(p) {
                    return (template, p)
                }
            }
            result.append(ch)
            index = template.index(after: index)

        case .ansiCSingleQuoted:
            if ch == "\\" {
                let next = template.index(after: index)
                if next < template.endIndex {
                    for p in placeholders where template[next...].hasPrefix(p) {
                        return (template, p)
                    }
                    result.append(ch)
                    result.append(template[next])
                    index = template.index(after: next)
                } else {
                    result.append(ch)
                    index = next
                }
                continue
            }
            if ch == "'" {
                result.append(ch)
                state = .unquoted
                index = template.index(after: index)
                continue
            }
            if ch == "{" {
                for p in placeholders where template[index...].hasPrefix(p) {
                    return (template, p)
                }
            }
            result.append(ch)
            index = template.index(after: index)

        case .doubleQuoted:
            if ch == "`" {
                inBackticks.toggle()
                result.append(ch)
                index = template.index(after: index)
                continue
            }
            if ch == "\\" {
                let next = template.index(after: index)
                if next < template.endIndex {
                    for p in placeholders where template[next...].hasPrefix(p) {
                        return (template, p)
                    }
                    result.append(ch)
                    result.append(template[next])
                    index = template.index(after: next)
                } else {
                    result.append(ch)
                    index = next
                }
                continue
            }
            if ch == "\"" {
                result.append(ch)
                state = .unquoted
                index = template.index(after: index)
                continue
            }
            if ch == "{" {
                for p in placeholders where template[index...].hasPrefix(p) {
                    return (template, p)
                }
            }
            result.append(ch)
            index = template.index(after: index)
        }
    }

    return (result, nil)
}

/// Returns the first shell-escaped placeholder embedded inside an unsafe quote, escape, or backtick context, if any.
public func findQuoteEmbeddedPlaceholder(in template: String) -> String? {
    scanCommandTemplate(template, replacements: [:]).quoteEmbeddedPlaceholder
}

/// Safely escapes a string for use as a single POSIX shell argument.
public func shellEscape(_ string: String) -> String {
    guard !string.isEmpty else { return "''" }
    // Enclose in single quotes and escape any internal single quotes as '\''
    return "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func replacePlaceholdersSinglePass(
    in input: String,
    replacements: [(placeholder: String, value: String)]
) -> String {
    var result = ""
    result.reserveCapacity(input.count)

    var index = input.startIndex
    while index < input.endIndex {
        if input[index] == "{" {
            var matched = false
            for (placeholder, value) in replacements {
                if input[index...].hasPrefix(placeholder) {
                    result.append(value)
                    index = input.index(index, offsetBy: placeholder.count)
                    matched = true
                    break
                }
            }
            if matched { continue }
        }
        result.append(input[index])
        index = input.index(after: index)
    }
    return result
}

/// Resolves placeholders for a shell command in a single quote-aware pass, applying POSIX escaping to file paths and text.
public func resolveCommandPlaceholders(
    in template: String,
    currentURL: URL,
    outputURL: URL,
    arguments: String,
    directoryURL: URL? = nil,
    resolvedText: String? = nil
) -> String {
    let filename = currentURL.deletingPathExtension().lastPathComponent
    let ext = currentURL.pathExtension
    let dir = (directoryURL ?? currentURL.deletingLastPathComponent()).path

    let escapedInput = shellEscape(currentURL.path)
    let escapedOutput = shellEscape(outputURL.path)
    let escapedFilename = shellEscape(filename)
    let escapedExt = shellEscape(ext)
    let escapedDir = shellEscape(dir)

    // 1. Resolve {arguments} on the raw template first (never re-scan substituted values)
    let working = expandCommandArguments(in: template, arguments: arguments)

    // 2. Quote-aware single-pass validation, exact-quote unwrapping, and placeholder substitution
    var tokenMap: [String: String] = [
        "{input}": escapedInput,
        "{output}": escapedOutput,
        "{filename}": escapedFilename,
        "{ext}": escapedExt,
        "{dir}": escapedDir
    ]
    if let resolvedText {
        tokenMap["{text}"] = shellEscape(resolvedText)
    }

    let scan = scanCommandTemplate(working, replacements: tokenMap)
    if scan.quoteEmbeddedPlaceholder != nil {
        return working
    }
    return scan.resolved
}

/// Resolves placeholders as raw filesystem paths for Swift FileManager (NO QUOTES).
public func resolvePathPlaceholders(
    in template: String,
    currentURL: URL,
    outputURL: URL,
    directoryURL: URL? = nil
) -> String {
    let filename = currentURL.deletingPathExtension().lastPathComponent
    let ext = currentURL.pathExtension
    let dir = (directoryURL ?? currentURL.deletingLastPathComponent()).path

    let replacements: [(placeholder: String, value: String)] = [
        ("{input}", currentURL.path),
        ("{output}", outputURL.path),
        ("{filename}", filename),
        ("{ext}", ext),
        ("{dir}", dir)
    ]
    return replacePlaceholdersSinglePass(in: template, replacements: replacements)
}

/// Generates an environment dictionary with common PATH directories auto-injected.
public func makeEnvironmentWithInjectedPath() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env.removeValue(forKey: "LEMONIN_TEXT")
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

/// Detailed result from executing a shell subprocess.
public struct ShellProcessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let standardOutput: String
    public let standardOutputData: Data
    public let standardError: String
    public let stdoutExceededLimit: Bool

    public init(
        exitCode: Int32,
        standardOutput: String,
        standardError: String,
        stdoutExceededLimit: Bool = false
    ) {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardOutputData = Data(standardOutput.utf8)
        self.standardError = standardError
        self.stdoutExceededLimit = stdoutExceededLimit
    }

    public init(
        exitCode: Int32,
        standardOutputData: Data,
        standardError: String,
        stdoutExceededLimit: Bool = false
    ) {
        self.exitCode = exitCode
        self.standardOutputData = standardOutputData
        self.standardOutput = String(decoding: standardOutputData, as: UTF8.self)
        self.standardError = standardError
        self.stdoutExceededLimit = stdoutExceededLimit
    }
}

/// Thread-safe bounded buffer for capturing subprocess output data under Swift 6.
final class ProcessBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let maxBytes: Int
    private var didExceedLimit = false

    init(maxBytes: Int = Int.max) {
        self.maxBytes = maxBytes
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if data.count >= maxBytes {
            didExceedLimit = true
            return
        }
        let remaining = maxBytes - data.count
        if chunk.count > remaining {
            data.append(chunk.prefix(remaining))
            didExceedLimit = true
        } else {
            data.append(chunk)
        }
    }

    func snapshot() -> (text: String, exceeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (String(decoding: data, as: UTF8.self), didExceedLimit)
    }

    func rawSnapshot() -> (data: Data, text: String, exceeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (data, String(decoding: data, as: UTF8.self), didExceedLimit)
    }
}

private final class TerminationState: @unchecked Sendable {
    private let lock = NSLock()
    var status: Int32 = 0
    var reason: Process.TerminationReason = .exit

    func update(status: Int32, reason: Process.TerminationReason) {
        lock.lock()
        defer { lock.unlock() }
        self.status = status
        self.reason = reason
    }

    func read() -> (status: Int32, reason: Process.TerminationReason) {
        lock.lock()
        defer { lock.unlock() }
        return (status, reason)
    }
}

private final class ProcessCancellationState: @unchecked Sendable {
    private enum LifecycleState {
        case attached
        case launching
        case launched
        case cancelled
    }

    private let lock = NSLock()
    private var lifecycle: LifecycleState = .attached
    private var process: Process?
    private var continuationBox: ResumeBox<ShellProcessResult>?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lifecycle == .cancelled
    }

    func attach(process: Process, continuation: ResumeBox<ShellProcessResult>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if lifecycle == .cancelled {
            return false
        }
        self.process = process
        self.continuationBox = continuation
        return true
    }

    func beginLaunch() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard lifecycle == .attached else { return false }
        lifecycle = .launching
        return true
    }

    func abortLaunch() {
        lock.lock()
        if lifecycle == .launching {
            lifecycle = .attached
        }
        lock.unlock()
    }

    func markLaunched() {
        lock.lock()
        let wasCancelled = (lifecycle == .cancelled)
        if !wasCancelled {
            lifecycle = .launched
        }
        let proc = process
        lock.unlock()

        if wasCancelled, let proc, proc.isRunning {
            proc.terminate()
        }
    }

    func cancel() {
        lock.lock()
        let shouldTerminate = (lifecycle == .launched)
        lifecycle = .cancelled
        let proc = shouldTerminate ? process : nil
        let box = continuationBox
        lock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
        }
        box?.resume(with: .failure(CancellationError()))
    }
}

private func drainPipeToEOF(
    handle: FileHandle,
    buffer: ProcessBuffer?
) {
    while true {
        var shouldContinue = false
        autoreleasepool {
            if let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
                buffer?.append(chunk)
                shouldContinue = true
            }
        }
        if !shouldContinue {
            break
        }
    }
}

/// Runs a shell command asynchronously with race-free EOF pipe draining, bounded memory capture, and cancellation.
public func runShellProcessDetailed(
    interpreter: String,
    command: String,
    workingDirectory: URL,
    environment: [String: String],
    captureStdout: Bool = false,
    maxStdoutBytes: Int = PipelineEngine.defaultMaxStdoutBytes,
    maxStderrBytes: Int = PipelineEngine.defaultMaxStderrBytes
) async throws -> ShellProcessResult {
    let cancelState = ProcessCancellationState()

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            let continuationBox = ResumeBox(continuation)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: interpreter)
            process.arguments = ["-c", command]
            process.currentDirectoryURL = workingDirectory
            process.environment = environment

            guard cancelState.attach(process: process, continuation: continuationBox),
                  !Task.isCancelled else {
                continuationBox.resume(with: .failure(CancellationError()))
                return
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBuffer = captureStdout ? ProcessBuffer(maxBytes: maxStdoutBytes) : nil
            let stderrBuffer = ProcessBuffer(maxBytes: maxStderrBytes)
            let terminationState = TerminationState()
            let group = DispatchGroup()

            guard cancelState.beginLaunch(), !Task.isCancelled else {
                cancelState.abortLaunch()
                continuationBox.resume(with: .failure(CancellationError()))
                return
            }

            group.enter() // 1: termination
            process.terminationHandler = { proc in
                terminationState.update(status: proc.terminationStatus, reason: proc.terminationReason)
                group.leave()
            }

            do {
                try process.run()
            } catch {
                cancelState.abortLaunch()
                process.terminationHandler = nil
                group.leave()
                continuationBox.resume(with: .failure(error))
                return
            }

            cancelState.markLaunched()

            let stdoutHandle = stdoutPipe.fileHandleForReading
            let stderrHandle = stderrPipe.fileHandleForReading

            group.enter() // 2: stdout EOF drain
            group.enter() // 3: stderr EOF drain

            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                drainPipeToEOF(handle: stdoutHandle, buffer: stdoutBuffer)
            }

            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                drainPipeToEOF(handle: stderrHandle, buffer: stderrBuffer)
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                if cancelState.isCancelled || Task.isCancelled {
                    continuationBox.resume(with: .failure(CancellationError()))
                    return
                }

                let (status, reason) = terminationState.read()
                let effectiveExitCode: Int32 = (reason == .uncaughtSignal && status == 0) ? -1 : status
                let stdoutSnapshot = stdoutBuffer?.rawSnapshot() ?? (data: Data(), text: "", exceeded: false)
                let stderrSnapshot = stderrBuffer.rawSnapshot()
                continuationBox.resume(
                    with: .success(
                        ShellProcessResult(
                            exitCode: effectiveExitCode,
                            standardOutputData: stdoutSnapshot.data,
                            standardError: stderrSnapshot.text,
                            stdoutExceededLimit: stdoutSnapshot.exceeded
                        )
                    )
                )
            }
        }
    } onCancel: {
        cancelState.cancel()
    }
}

/// Runs a shell command asynchronously with robust non-blocking pipe draining and cancellation support.
public func runShellProcess(
    interpreter: String,
    command: String,
    workingDirectory: URL,
    environment: [String: String]
) async throws -> (exitCode: Int32, standardError: String) {
    let detailed = try await runShellProcessDetailed(
        interpreter: interpreter,
        command: command,
        workingDirectory: workingDirectory,
        environment: environment,
        captureStdout: false
    )
    return (detailed.exitCode, detailed.standardError)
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
