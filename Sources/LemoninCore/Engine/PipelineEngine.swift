import AppKit
import Foundation

public struct PipelineEngine: Sendable {
    public static let maxCommandTextBytes = 128 * 1024
    public static let defaultMaxStdoutBytes = 10 * 1024 * 1024
    public static let defaultMaxStderrBytes = 2 * 1024 * 1024

    public let conversionEngine: ConversionEngine
    public let customClipboardManager: (any ClipboardManaging)?
    public let customWorkspaceManager: (any WorkspaceManaging)?
    public let customInputPrompter: (any InputPrompting)?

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
        workspaceManager: (any WorkspaceManaging)? = nil,
        inputPrompter: (any InputPrompting)? = nil
    ) {
        self.conversionEngine = conversionEngine
        self.customClipboardManager = clipboardManager
        self.customWorkspaceManager = workspaceManager
        self.customInputPrompter = inputPrompter
    }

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

    public func execute(
        pipeline: ConversionPipeline,
        sourceURL: URL,
        destinationFolder: URL? = nil,
        isSourcePersistent: Bool = true,
        batchInputCache: BatchInputCache? = nil,
        batchFileCount: Int = 1
    ) async throws -> PipelineExecutionResult {
        guard !pipeline.steps.isEmpty else {
            throw PipelineError.emptyPipeline
        }
        let isWebURLSource = WebURLClassifier.isValidWebURL(sourceURL)
        if !isWebURLSource {
            guard sourceURL.isFileURL, FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw PipelineError.sourceFileNotFound(sourceURL)
            }
        }

        let activeClipboard: any ClipboardManaging
        if let custom = self.customClipboardManager {
            activeClipboard = custom
        } else {
            activeClipboard = await MainActor.run { SystemClipboardManager.shared }
        }

        let activeWorkspace: any WorkspaceManaging
        if let custom = self.customWorkspaceManager {
            activeWorkspace = custom
        } else {
            activeWorkspace = await MainActor.run { SystemWorkspaceManager.shared }
        }

        let persistentFolder: URL
        if let destinationFolder {
            persistentFolder = destinationFolder
        } else if isSourcePersistent && !isWebURLSource {
            persistentFolder = sourceURL.deletingLastPathComponent()
        } else {
            persistentFolder = await MainActor.run { AppPreferences.shared.configuredOutputFolderURL }
        }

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
        var isCurrentPersistent = isSourcePersistent && !isWebURLSource
        var hasActiveArtifact = true
        var producedText: String? = nil
        let sourceWebURL: URL? = isWebURLSource ? sourceURL : nil
        var isCurrentWebURLArtifact = isWebURLSource
        var variables: [String: String] = [:]

        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        if isWebURLSource {
            let stagedURLFile = tempDir.appendingPathComponent("\(URLConverter.safeBaseName(for: sourceURL)).txt")
            try Data(sourceURL.absoluteString.utf8).write(to: stagedURLFile, options: .atomic)
            temporaryFiles.append(stagedURLFile)
            currentURL = stagedURLFile
            producedText = sourceURL.absoluteString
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
                    let convertInputURL = isCurrentWebURLArtifact ? (sourceWebURL ?? currentURL) : currentURL
                    let outputURL = try await conversionEngine.convert(
                        from: convertInputURL,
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
                    isCurrentWebURLArtifact = false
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
                let trimmedCommand = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedArgs = config.customArguments.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedOnError = config.onErrorCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                let expandedCommand = expandCommandArguments(in: trimmedCommand, arguments: trimmedArgs)
                let expandedOnError = trimmedOnError.isEmpty ? "" : expandCommandArguments(in: trimmedOnError, arguments: trimmedArgs)

                let artifactTokens = [
                    "{input}", "{text}", "{filename}", "{ext}",
                    "LEMONIN_INPUT", "LEMONIN_FILENAME", "LEMONIN_EXT", "LEMONIN_TEXT"
                ]
                let templatesToInspect = [
                    trimmedCommand,
                    trimmedArgs,
                    expandedCommand,
                    config.expectedOutputPath ?? "",
                    config.workingDirectory ?? "",
                    trimmedOnError,
                    expandedOnError
                ]
                if !hasActiveArtifact,
                   templatesToInspect.contains(where: { tmpl in artifactTokens.contains(where: { tmpl.contains($0) }) }) {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: "Previous step produced no output artifact for placeholder substitution."
                    )
                }

                for templateToCheck in [expandedCommand, trimmedArgs, expandedOnError] {
                    if let embedded = findQuoteEmbeddedPlaceholder(in: templateToCheck) {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Placeholder \(embedded) cannot be embedded inside a quoted string; use standalone \(embedded) or \"$LEMONIN_TEXT\" / \"$LEMONIN_URL\"."
                        )
                    }
                }

                let baseEnv = makeEnvironmentWithInjectedPath()
                let shell = pipeline.shellInterpreter.isEmpty ? "/bin/zsh" : pipeline.shellInterpreter

                // Never point {dir} or default workingDirectory at ephemeral temp directories
                let effectiveDirURL = isCurrentPersistent ? currentURL.deletingLastPathComponent() : persistentFolder

                let textCheckTemplates = [trimmedCommand, trimmedArgs, expandedCommand, trimmedOnError, expandedOnError]
                let usesURLPlaceholder = textCheckTemplates.contains {
                    $0.contains("{url}") || $0.contains("{domain}")
                        || $0.contains("LEMONIN_URL") || $0.contains("LEMONIN_DOMAIN")
                }
                if usesURLPlaceholder && sourceWebURL == nil {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: "Cannot resolve {url}/{domain}: pipeline input is not a web URL."
                    )
                }

                let usesTextPlaceholder = textCheckTemplates.contains { $0.contains("{text}") }
                let usesLemoninTextEnv = textCheckTemplates.contains { $0.contains("LEMONIN_TEXT") }

                var resolvedText: String? = nil
                if usesTextPlaceholder || usesLemoninTextEnv {
                    guard hasActiveArtifact else {
                        throw PipelineError.stepFailed(
                            stepIndex: index,
                            stepDescription: step.displayName,
                            underlyingReason: "Cannot resolve {text}: no active artifact exists."
                        )
                    }
                    resolvedText = try loadCommandText(
                        from: currentURL,
                        stepIndex: index,
                        stepDescription: step.displayName
                    )
                } else if hasActiveArtifact && SourceCategory.from(url: currentURL) == .text {
                    if let optionalText = try? loadOptionalEnvText(from: currentURL) {
                        resolvedText = optionalText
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
                            effectiveDirURL: effectiveDirURL,
                            variables: variables
                        )

                        let resolvedExpectedPath = resolvePathPlaceholders(
                            in: expectedRaw,
                            currentURL: currentURL,
                            outputURL: currentURL,
                            directoryURL: effectiveDirURL,
                            variables: variables
                        )
                        let expectedFileURL: URL
                        if (resolvedExpectedPath as NSString).isAbsolutePath {
                            expectedFileURL = URL(fileURLWithPath: resolvedExpectedPath)
                        } else {
                            expectedFileURL = workDirURL.appendingPathComponent(resolvedExpectedPath)
                        }

                        let stepEnv = makeStepExecutionEnvironment(
                            base: baseEnv,
                            hasActiveArtifact: hasActiveArtifact,
                            currentURL: currentURL,
                            outputURL: expectedFileURL,
                            effectiveDirURL: effectiveDirURL,
                            resolvedText: resolvedText,
                            sourceWebURL: sourceWebURL,
                            variables: variables
                        )

                        let resolvedCmd = resolveCommandPlaceholdersForExecution(
                            in: trimmedCommand,
                            arguments: trimmedArgs,
                            hasResolvedText: resolvedText != nil,
                            hasSourceWebURL: sourceWebURL != nil,
                            variables: variables
                        )

                        let procResult = try await executeShellCommandStep(
                            interpreter: shell,
                            command: resolvedCmd,
                            workingDirectory: workDirURL,
                            environment: stepEnv,
                            captureStdout: false,
                            onErrorCommand: trimmedOnError.isEmpty ? nil : trimmedOnError,
                            customArguments: trimmedArgs,
                            hasResolvedText: resolvedText != nil,
                            hasSourceWebURL: sourceWebURL != nil,
                            variables: variables,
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
                        isCurrentWebURLArtifact = false
                        hasActiveArtifact = true
                        producedText = nil
                    } else {
                        let resolvedIndirectLastComponent: String
                        if let exp = config.expectedOutputPath, !exp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let resolvedExp = resolvePathPlaceholders(
                                in: exp,
                                currentURL: currentURL,
                                outputURL: currentURL,
                                directoryURL: effectiveDirURL,
                                variables: variables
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
                            effectiveDirURL: effectiveDirURL,
                            variables: variables
                        )

                        let stepEnv = makeStepExecutionEnvironment(
                            base: baseEnv,
                            hasActiveArtifact: hasActiveArtifact,
                            currentURL: currentURL,
                            outputURL: tempOutputURL,
                            effectiveDirURL: effectiveDirURL,
                            resolvedText: resolvedText,
                            sourceWebURL: sourceWebURL,
                            variables: variables
                        )

                        let resolvedCmd = resolveCommandPlaceholdersForExecution(
                            in: trimmedCommand,
                            arguments: trimmedArgs,
                            hasResolvedText: resolvedText != nil,
                            hasSourceWebURL: sourceWebURL != nil,
                            variables: variables
                        )

                        _ = try await executeShellCommandStep(
                            interpreter: shell,
                            command: resolvedCmd,
                            workingDirectory: workDirURL,
                            environment: stepEnv,
                            captureStdout: false,
                            onErrorCommand: trimmedOnError.isEmpty ? nil : trimmedOnError,
                            customArguments: trimmedArgs,
                            hasResolvedText: resolvedText != nil,
                            hasSourceWebURL: sourceWebURL != nil,
                            variables: variables,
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
                        isCurrentWebURLArtifact = false
                        hasActiveArtifact = true
                        producedText = nil
                    }

                case .stdoutText:
                    let workDirURL = resolveWorkingDirectory(
                        config.workingDirectory,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        effectiveDirURL: effectiveDirURL,
                        variables: variables
                    )

                    let stepEnv = makeStepExecutionEnvironment(
                        base: baseEnv,
                        hasActiveArtifact: hasActiveArtifact,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        effectiveDirURL: effectiveDirURL,
                        resolvedText: resolvedText,
                        sourceWebURL: sourceWebURL,
                        variables: variables
                    )

                    let resolvedCmd = resolveCommandPlaceholdersForExecution(
                        in: trimmedCommand,
                        arguments: trimmedArgs,
                        hasResolvedText: resolvedText != nil,
                        hasSourceWebURL: sourceWebURL != nil,
                        variables: variables
                    )

                    let procResult = try await executeShellCommandStep(
                        interpreter: shell,
                        command: resolvedCmd,
                        workingDirectory: workDirURL,
                        environment: stepEnv,
                        captureStdout: true,
                        onErrorCommand: trimmedOnError.isEmpty ? nil : trimmedOnError,
                        customArguments: trimmedArgs,
                        hasResolvedText: resolvedText != nil,
                        hasSourceWebURL: sourceWebURL != nil,
                        variables: variables,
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

                    switch config.stdoutBehavior {
                    case .passAsText:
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
                        isCurrentWebURLArtifact = false
                        hasActiveArtifact = true
                        producedText = decodedStdout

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

                    case .readAsFilePath:
                        guard !rawStdout.contains(0x00),
                              let decodedStdout = String(data: rawStdout, encoding: .utf8) else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Command stdout is not valid UTF-8 file path text."
                            )
                        }

                        let firstLine = decodedStdout
                            .components(separatedBy: .newlines)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .first(where: { !$0.isEmpty })

                        guard let pathString = firstLine, !pathString.isEmpty else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "Command produced empty file path on stdout."
                            )
                        }

                        let resolvedURL: URL
                        if (pathString as NSString).isAbsolutePath {
                            resolvedURL = URL(fileURLWithPath: pathString)
                        } else {
                            resolvedURL = workDirURL.appendingPathComponent(pathString)
                        }

                        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
                            throw PipelineError.stepFailed(
                                stepIndex: index,
                                stepDescription: step.displayName,
                                underlyingReason: "File path reported on stdout does not exist: \(resolvedURL.path)"
                            )
                        }

                        currentURL = resolvedURL
                        isCurrentPersistent = true
                        isCurrentWebURLArtifact = false
                        hasActiveArtifact = true
                        producedText = nil

                    case .saveToFile:
                        let sanitizedExt = StdoutOutputBehavior.sanitizedExtension(config.stdoutFileExtension)
                        let baseSourceURL = hasActiveArtifact ? currentURL : effectiveDirURL.appendingPathComponent("output.txt")
                        let finalDestination = FileNaming.makeUniqueDestinationURL(
                            from: baseSourceURL,
                            targetExtension: sanitizedExt,
                            in: effectiveDirURL
                        )
                        do {
                            try rawStdout.write(to: finalDestination, options: .atomic)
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
                        isCurrentWebURLArtifact = false
                        hasActiveArtifact = true
                        producedText = nil

                    case .copyAndKeepOriginal:
                        guard !rawStdout.contains(0x00),
                              let decodedStdout = String(data: rawStdout, encoding: .utf8) else {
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
                        effectiveDirURL: effectiveDirURL,
                        variables: variables
                    )

                    let stepEnv = makeStepExecutionEnvironment(
                        base: baseEnv,
                        hasActiveArtifact: hasActiveArtifact,
                        currentURL: currentURL,
                        outputURL: currentURL,
                        effectiveDirURL: effectiveDirURL,
                        resolvedText: resolvedText,
                        sourceWebURL: sourceWebURL,
                        variables: variables
                    )

                    let resolvedCmd = resolveCommandPlaceholdersForExecution(
                        in: trimmedCommand,
                        arguments: trimmedArgs,
                        hasResolvedText: resolvedText != nil,
                        hasSourceWebURL: sourceWebURL != nil,
                        variables: variables
                    )

                    _ = try await executeShellCommandStep(
                        interpreter: shell,
                        command: resolvedCmd,
                        workingDirectory: workDirURL,
                        environment: stepEnv,
                        captureStdout: false,
                        onErrorCommand: trimmedOnError.isEmpty ? nil : trimmedOnError,
                        customArguments: trimmedArgs,
                        hasResolvedText: resolvedText != nil,
                        hasSourceWebURL: sourceWebURL != nil,
                        variables: variables,
                        stepIndex: index,
                        stepDescription: step.displayName
                    )

                    isCurrentPersistent = false
                    isCurrentWebURLArtifact = false
                    hasActiveArtifact = false
                    producedText = nil
                }

            case .askInput(let config):
                if let cached = batchInputCache?.values(for: step.id) {
                    for (k, v) in cached {
                        variables[k] = v
                    }
                    continue
                }

                let activePrompter: (any InputPrompting)?
                if let custom = self.customInputPrompter {
                    activePrompter = custom
                } else {
                    activePrompter = await MainActor.run { InputPromptRegistry.shared.defaultPrompter }
                }

                guard let prompter = activePrompter else {
                    throw PipelineError.stepFailed(
                        stepIndex: index,
                        stepDescription: step.displayName,
                        underlyingReason: "No input dialog presenter is configured."
                    )
                }

                let context = AskInputPromptContext(
                    primaryFileURL: sourceURL,
                    fileCount: batchFileCount
                )

                let responses: [String: String]?
                do {
                    responses = try await prompter.prompt(config: config, context: context)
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

                guard let responses else {
                    throw PipelineError.executionCancelled
                }

                var sanitized: [String: String] = [:]
                for (rawKey, val) in responses {
                    let key = AskInputStepConfig.sanitizeVariableKey(rawKey)
                    sanitized[key] = val
                    variables[key] = val
                }
                batchInputCache?.store(sanitized, for: step.id)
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
        effectiveDirURL: URL,
        variables: [String: String] = [:]
    ) -> URL {
        let trimmed = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed = trimmed, !trimmed.isEmpty {
            let resolvedPath = resolvePathPlaceholders(
                in: trimmed,
                currentURL: currentURL,
                outputURL: outputURL,
                directoryURL: effectiveDirURL,
                variables: variables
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

    private func makeStepExecutionEnvironment(
        base: [String: String],
        hasActiveArtifact: Bool,
        currentURL: URL,
        outputURL: URL,
        effectiveDirURL: URL,
        resolvedText: String?,
        sourceWebURL: URL? = nil,
        variables: [String: String] = [:]
    ) -> [String: String] {
        var env = base
        if hasActiveArtifact {
            env["LEMONIN_INPUT"] = currentURL.path
            env["LEMONIN_FILENAME"] = currentURL.deletingPathExtension().lastPathComponent
            env["LEMONIN_EXT"] = currentURL.pathExtension
        } else {
            env.removeValue(forKey: "LEMONIN_INPUT")
            env.removeValue(forKey: "LEMONIN_FILENAME")
            env.removeValue(forKey: "LEMONIN_EXT")
        }
        env["LEMONIN_OUTPUT"] = outputURL.path
        env["LEMONIN_DIR"] = effectiveDirURL.path
        if let resolvedText {
            env["LEMONIN_TEXT"] = resolvedText
        } else {
            env.removeValue(forKey: "LEMONIN_TEXT")
        }
        if let sourceWebURL {
            env["LEMONIN_URL"] = sourceWebURL.absoluteString
            env["LEMONIN_DOMAIN"] = sourceWebURL.host ?? ""
        } else {
            env.removeValue(forKey: "LEMONIN_URL")
            env.removeValue(forKey: "LEMONIN_DOMAIN")
        }
        for (rawKey, val) in variables {
            let key = AskInputStepConfig.sanitizeVariableKey(rawKey)
            env["LEMONIN_VAR_\(key.uppercased())"] = val
        }
        return env
    }

    private func executeShellCommandStep(
        interpreter: String,
        command: String,
        workingDirectory: URL,
        environment: [String: String],
        captureStdout: Bool,
        onErrorCommand: String?,
        customArguments: String,
        hasResolvedText: Bool,
        hasSourceWebURL: Bool = false,
        variables: [String: String] = [:],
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
                    let resolvedOnErr = resolveCommandPlaceholdersForExecution(
                        in: onErr,
                        arguments: customArguments,
                        hasResolvedText: hasResolvedText,
                        hasSourceWebURL: hasSourceWebURL,
                        variables: variables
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

extension ConversionEngine {
    public func execute(
        pipeline: ConversionPipeline,
        sourceURL: URL,
        destinationFolder: URL? = nil,
        isSourcePersistent: Bool = true,
        clipboardManager: (any ClipboardManaging)? = nil,
        workspaceManager: (any WorkspaceManaging)? = nil,
        inputPrompter: (any InputPrompting)? = nil,
        batchInputCache: BatchInputCache? = nil,
        batchFileCount: Int = 1
    ) async throws -> PipelineExecutionResult {
        let engine = PipelineEngine(
            conversionEngine: self,
            clipboardManager: clipboardManager,
            workspaceManager: workspaceManager,
            inputPrompter: inputPrompter
        )
        return try await engine.execute(
            pipeline: pipeline,
            sourceURL: sourceURL,
            destinationFolder: destinationFolder,
            isSourcePersistent: isSourcePersistent,
            batchInputCache: batchInputCache,
            batchFileCount: batchFileCount
        )
    }
}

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

private enum ScanContext {
    case singleQuoted
    case ansiCSingleQuoted
    case doubleQuoted
    case backtick
    case commandSub
    case paramExpansion(inDoubleQuotes: Bool)
}

private let commandPlaceholderTokens: [(token: String, scalars: [UnicodeScalar])] = [
    "{input}", "{output}", "{filename}", "{ext}", "{dir}", "{text}", "{url}", "{domain}"
].map { ($0, Array($0.unicodeScalars)) }

private func startsWithScalars(_ scalars: [UnicodeScalar], at index: Int, prefix: [UnicodeScalar]) -> Bool {
    guard index >= 0, index + prefix.count <= scalars.count else { return false }
    for offset in 0..<prefix.count where scalars[index + offset] != prefix[offset] {
        return false
    }
    return true
}

private let varPlaceholderPrefixScalars: [UnicodeScalar] = Array("{var:".unicodeScalars)

private func matchCommandPlaceholder(in scalars: [UnicodeScalar], at index: Int) -> (token: String, count: Int)? {
    guard index < scalars.count, scalars[index] == "{" else { return nil }
    for (token, tokenScalars) in commandPlaceholderTokens where startsWithScalars(scalars, at: index, prefix: tokenScalars) {
        return (token, tokenScalars.count)
    }
    if startsWithScalars(scalars, at: index, prefix: varPlaceholderPrefixScalars) {
        let keyStart = index + varPlaceholderPrefixScalars.count
        var j = keyStart
        while j < scalars.count {
            let s = scalars[j]
            let isKeyChar = (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || (s >= "0" && s <= "9") || s == "_"
            if isKeyChar {
                j += 1
            } else {
                break
            }
        }
        if j > keyStart && j < scalars.count && scalars[j] == "}" {
            let token = String(String.UnicodeScalarView(scalars[index...j]))
            return (token, j - index + 1)
        }
    }
    return nil
}

private func matchQuotedCommandPlaceholder(in scalars: [UnicodeScalar], at index: Int, quote: UnicodeScalar) -> (token: String, count: Int)? {
    guard index + 2 < scalars.count, scalars[index] == quote else { return nil }
    guard let match = matchCommandPlaceholder(in: scalars, at: index + 1) else { return nil }
    let closeIndex = index + 1 + match.count
    guard closeIndex < scalars.count, scalars[closeIndex] == quote else { return nil }
    return (match.token, match.count + 2)
}

private func skipLineContinuations(in scalars: [UnicodeScalar], from start: Int) -> Int {
    var j = start
    while j + 1 < scalars.count, scalars[j] == "\\" {
        let next = scalars[j + 1]
        if next == "\r" {
            j += (j + 2 < scalars.count && scalars[j + 2] == "\n") ? 3 : 2
        } else if next == "\n" {
            j += 2
        } else {
            break
        }
    }
    return j
}

private func isCommentWordBoundary(_ scalar: UnicodeScalar) -> Bool {
    switch scalar {
    case " ", "\t", "\n", "\r", ";", "&", "|", "(", ")", "<", ">":
        return true
    default:
        return false
    }
}

private func isPrecededByCommentBoundary(in scalars: [UnicodeScalar], at index: Int) -> Bool {
    var k = index - 1
    while k >= 1 {
        if (scalars[k] == "\n" || scalars[k] == "\r") && scalars[k - 1] == "\\" {
            k -= 2
        } else if k >= 2 && scalars[k] == "\n" && scalars[k - 1] == "\r" && scalars[k - 2] == "\\" {
            k -= 3
        } else {
            break
        }
    }
    return k < 0 || isCommentWordBoundary(scalars[k])
}

private func scanCommandTemplate(
    _ template: String,
    replacements: [String: String]
) -> (resolved: String, quoteEmbeddedPlaceholder: String?) {
    let scalars = Array(template.unicodeScalars)
    let count = scalars.count

    var result = String.UnicodeScalarView()
    result.reserveCapacity(count)

    var stack: [ScanContext] = []
    var inHeredoc = false
    var i = 0

    func handleBackslash(at index: Int, allowLineContinuationSkip: Bool) -> (nextIndex: Int, embedded: String?) {
        let afterCont = allowLineContinuationSkip ? skipLineContinuations(in: scalars, from: index) : index
        var candidates = [index + 1]
        if allowLineContinuationSkip && afterCont != index + 1 {
            candidates.append(afterCont)
        }
        for idx in candidates {
            if let match = matchCommandPlaceholder(in: scalars, at: idx)
                ?? matchQuotedCommandPlaceholder(in: scalars, at: idx, quote: "'")
                ?? matchQuotedCommandPlaceholder(in: scalars, at: idx, quote: "\"") {
                return (index, match.token)
            }
        }
        if allowLineContinuationSkip && afterCont > index {
            result.append(contentsOf: scalars[index..<afterCont])
            return (afterCont, nil)
        }
        if index + 1 < count {
            result.append(scalars[index])
            result.append(scalars[index + 1])
            return (index + 2, nil)
        }
        result.append(scalars[index])
        return (index + 1, nil)
    }

    func handleDollar(at index: Int, allowDollarQuotes: Bool) -> (nextIndex: Int, embedded: String?) {
        let afterDollar = skipLineContinuations(in: scalars, from: index + 1)
        if let match = matchCommandPlaceholder(in: scalars, at: afterDollar)
            ?? matchQuotedCommandPlaceholder(in: scalars, at: afterDollar, quote: "'")
            ?? matchQuotedCommandPlaceholder(in: scalars, at: afterDollar, quote: "\"") {
            return (index, match.token)
        }
        if afterDollar < count {
            let target = scalars[afterDollar]
            if allowDollarQuotes && target == "'" {
                result.append(contentsOf: scalars[index...afterDollar])
                stack.append(.ansiCSingleQuoted)
                return (afterDollar + 1, nil)
            }
            if allowDollarQuotes && target == "\"" {
                result.append(contentsOf: scalars[index...afterDollar])
                stack.append(.doubleQuoted)
                return (afterDollar + 1, nil)
            }
            if target == "(" {
                result.append(contentsOf: scalars[index...afterDollar])
                stack.append(.commandSub)
                return (afterDollar + 1, nil)
            }
            if target == "{" {
                result.append(contentsOf: scalars[index...afterDollar])
                stack.append(.paramExpansion(inDoubleQuotes: !allowDollarQuotes))
                return (afterDollar + 1, nil)
            }
        }
        result.append(scalars[index])
        return (index + 1, nil)
    }

    while i < count {
        let ch = scalars[i]
        switch stack.last {
        case nil, .commandSub:
            let isTopLevelUnquoted = stack.isEmpty

            if ch == "#" && isPrecededByCommentBoundary(in: scalars, at: i) {
                var j = i
                while j < count && scalars[j] != "\n" && scalars[j] != "\r" {
                    if let match = matchCommandPlaceholder(in: scalars, at: j) {
                        return (template, match.token)
                    }
                    result.append(scalars[j])
                    j += 1
                }
                i = j
                continue
            }

            if ch == "<" && i + 1 < count && scalars[i + 1] == "<" {
                inHeredoc = true
                result.append(scalars[i])
                result.append(scalars[i + 1])
                i += 2
                continue
            }

            if ch == "`" {
                result.append(ch)
                stack.append(.backtick)
                i += 1
                continue
            }

            if ch == "\\" {
                let outcome = handleBackslash(at: i, allowLineContinuationSkip: true)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }

            if ch == "$" {
                let outcome = handleDollar(at: i, allowDollarQuotes: true)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }

            if !isTopLevelUnquoted {
                if ch == "(" {
                    result.append(ch)
                    stack.append(.commandSub)
                    i += 1
                    continue
                }
                if ch == ")" {
                    result.append(ch)
                    stack.removeLast()
                    i += 1
                    continue
                }
            }

            if ch == "'" {
                if isTopLevelUnquoted && !inHeredoc,
                   let match = matchQuotedCommandPlaceholder(in: scalars, at: i, quote: "'") {
                    let replacement = replacements[match.token] ?? "'\(match.token)'"
                    result.append(contentsOf: replacement.unicodeScalars)
                    i += match.count
                    continue
                }
                result.append(ch)
                stack.append(.singleQuoted)
                i += 1
                continue
            }

            if ch == "\"" {
                if isTopLevelUnquoted && !inHeredoc,
                   let match = matchQuotedCommandPlaceholder(in: scalars, at: i, quote: "\"") {
                    let replacement = replacements[match.token] ?? "\"\(match.token)\""
                    result.append(contentsOf: replacement.unicodeScalars)
                    i += match.count
                    continue
                }
                result.append(ch)
                stack.append(.doubleQuoted)
                i += 1
                continue
            }

            if ch == "{", let match = matchCommandPlaceholder(in: scalars, at: i) {
                guard isTopLevelUnquoted && !inHeredoc else {
                    return (template, match.token)
                }
                let replacement = replacements[match.token] ?? match.token
                result.append(contentsOf: replacement.unicodeScalars)
                i += match.count
                continue
            }

            result.append(ch)
            i += 1

        case .singleQuoted:
            if ch == "'" {
                result.append(ch)
                stack.removeLast()
                i += 1
                continue
            }
            if ch == "{", let match = matchCommandPlaceholder(in: scalars, at: i) {
                return (template, match.token)
            }
            result.append(ch)
            i += 1

        case .ansiCSingleQuoted:
            if ch == "\\" {
                let outcome = handleBackslash(at: i, allowLineContinuationSkip: false)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }
            if ch == "'" {
                result.append(ch)
                stack.removeLast()
                i += 1
                continue
            }
            if ch == "{", let match = matchCommandPlaceholder(in: scalars, at: i) {
                return (template, match.token)
            }
            result.append(ch)
            i += 1

        case .doubleQuoted:
            if ch == "`" {
                result.append(ch)
                stack.append(.backtick)
                i += 1
                continue
            }
            if ch == "\\" {
                let outcome = handleBackslash(at: i, allowLineContinuationSkip: true)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }
            if ch == "$" {
                let outcome = handleDollar(at: i, allowDollarQuotes: false)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }
            if ch == "\"" {
                result.append(ch)
                stack.removeLast()
                i += 1
                continue
            }
            if ch == "{", let match = matchCommandPlaceholder(in: scalars, at: i) {
                return (template, match.token)
            }
            result.append(ch)
            i += 1

        case .backtick:
            if ch == "`" {
                result.append(ch)
                stack.removeLast()
                i += 1
                continue
            }
            if ch == "\\" {
                let outcome = handleBackslash(at: i, allowLineContinuationSkip: true)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }
            if ch == "{", let match = matchCommandPlaceholder(in: scalars, at: i) {
                return (template, match.token)
            }
            result.append(ch)
            i += 1

        case .paramExpansion(let inDoubleQuotes):
            if ch == "\\" {
                let outcome = handleBackslash(at: i, allowLineContinuationSkip: true)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }
            if ch == "$" {
                let outcome = handleDollar(at: i, allowDollarQuotes: !inDoubleQuotes)
                if let embedded = outcome.embedded {
                    return (template, embedded)
                }
                i = outcome.nextIndex
                continue
            }
            if !inDoubleQuotes && ch == "'" {
                result.append(ch)
                stack.append(.singleQuoted)
                i += 1
                continue
            }
            if ch == "\"" {
                result.append(ch)
                stack.append(.doubleQuoted)
                i += 1
                continue
            }
            if ch == "`" {
                result.append(ch)
                stack.append(.backtick)
                i += 1
                continue
            }
            if ch == "{" {
                if let match = matchCommandPlaceholder(in: scalars, at: i) {
                    return (template, match.token)
                }
                result.append(ch)
                stack.append(.paramExpansion(inDoubleQuotes: inDoubleQuotes))
                i += 1
                continue
            }
            if ch == "}" {
                result.append(ch)
                stack.removeLast()
                i += 1
                continue
            }
            result.append(ch)
            i += 1
        }
    }

    return (String(result), nil)
}

public func findQuoteEmbeddedPlaceholder(in template: String) -> String? {
    scanCommandTemplate(template, replacements: [:]).quoteEmbeddedPlaceholder
}

public func shellEscape(_ string: String) -> String {
    guard !string.isEmpty else { return "''" }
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

public func resolveCommandPlaceholdersForExecution(
    in template: String,
    arguments: String,
    hasResolvedText: Bool = true,
    hasSourceWebURL: Bool = false,
    variables: [String: String] = [:]
) -> String {
    let working = expandCommandArguments(in: template, arguments: arguments)

    var tokenMap: [String: String] = [
        "{input}": "\"$LEMONIN_INPUT\"",
        "{output}": "\"$LEMONIN_OUTPUT\"",
        "{filename}": "\"$LEMONIN_FILENAME\"",
        "{ext}": "\"$LEMONIN_EXT\"",
        "{dir}": "\"$LEMONIN_DIR\""
    ]
    if hasResolvedText {
        tokenMap["{text}"] = "\"$LEMONIN_TEXT\""
    }
    if hasSourceWebURL {
        tokenMap["{url}"] = "\"$LEMONIN_URL\""
        tokenMap["{domain}"] = "\"$LEMONIN_DOMAIN\""
    }
    for rawKey in variables.keys {
        let key = AskInputStepConfig.sanitizeVariableKey(rawKey)
        tokenMap["{var:\(key)}"] = "\"$LEMONIN_VAR_\(key.uppercased())\""
    }

    let scan = scanCommandTemplate(working, replacements: tokenMap)
    if scan.quoteEmbeddedPlaceholder != nil {
        return working
    }
    return scan.resolved
}

public func resolveCommandPlaceholders(
    in template: String,
    currentURL: URL,
    outputURL: URL,
    arguments: String,
    directoryURL: URL? = nil,
    resolvedText: String? = nil,
    sourceWebURL: URL? = nil,
    variables: [String: String] = [:]
) -> String {
    let filename = currentURL.deletingPathExtension().lastPathComponent
    let ext = currentURL.pathExtension
    let dir = (directoryURL ?? currentURL.deletingLastPathComponent()).path

    let escapedInput = shellEscape(currentURL.path)
    let escapedOutput = shellEscape(outputURL.path)
    let escapedFilename = shellEscape(filename)
    let escapedExt = shellEscape(ext)
    let escapedDir = shellEscape(dir)

    let working = expandCommandArguments(in: template, arguments: arguments)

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
    if let sourceWebURL {
        tokenMap["{url}"] = shellEscape(sourceWebURL.absoluteString)
        tokenMap["{domain}"] = shellEscape(sourceWebURL.host ?? "")
    }
    for (rawKey, val) in variables {
        let key = AskInputStepConfig.sanitizeVariableKey(rawKey)
        tokenMap["{var:\(key)}"] = shellEscape(val)
    }

    let scan = scanCommandTemplate(working, replacements: tokenMap)
    if scan.quoteEmbeddedPlaceholder != nil {
        return working
    }
    return scan.resolved
}

public func resolvePathPlaceholders(
    in template: String,
    currentURL: URL,
    outputURL: URL,
    directoryURL: URL? = nil,
    variables: [String: String] = [:]
) -> String {
    let filename = currentURL.deletingPathExtension().lastPathComponent
    let ext = currentURL.pathExtension
    let dir = (directoryURL ?? currentURL.deletingLastPathComponent()).path

    var replacements: [(placeholder: String, value: String)] = [
        ("{input}", currentURL.path),
        ("{output}", outputURL.path),
        ("{filename}", filename),
        ("{ext}", ext),
        ("{dir}", dir)
    ]
    for (rawKey, val) in variables {
        let key = AskInputStepConfig.sanitizeVariableKey(rawKey)
        replacements.append(("{var:\(key)}", val))
    }
    return replacePlaceholdersSinglePass(in: template, replacements: replacements)
}

public func makeEnvironmentWithInjectedPath(
    baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
) -> [String: String] {
    var env = baseEnvironment
    for key in ["LEMONIN_INPUT", "LEMONIN_OUTPUT", "LEMONIN_FILENAME", "LEMONIN_EXT", "LEMONIN_DIR", "LEMONIN_TEXT", "LEMONIN_URL", "LEMONIN_DOMAIN"] {
        env.removeValue(forKey: key)
    }
    for key in env.keys where key.hasPrefix("LEMONIN_VAR_") {
        env.removeValue(forKey: key)
    }

    let isMissingOrCLocale: (String?) -> Bool = { value in
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return true
        }
        let upper = trimmed.uppercased()
        return upper == "C" || upper == "POSIX"
    }

    if isMissingOrCLocale(env["LANG"]) {
        env["LANG"] = "en_US.UTF-8"
    }
    if isMissingOrCLocale(env["LC_CTYPE"]) {
        env["LC_CTYPE"] = "UTF-8"
    }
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

            group.enter()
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

            group.enter()
            group.enter()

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
