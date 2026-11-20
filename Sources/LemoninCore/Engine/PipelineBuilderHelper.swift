import Foundation

/// Pure domain helper for pipeline creation, validation, step compatibility, and summary generation.
public struct PipelineBuilderHelper: Sendable {

    // MARK: - Advanced Pipeline Detection

    /// Detects whether a pipeline requires Advanced Mode (power features) or fits within Simple Mode.
    public static func isAdvancedPipeline(_ pipeline: ConversionPipeline?) -> Bool {
        guard let pipeline = pipeline else { return false }
        return isAdvancedPipeline(pipeline)
    }

    /// Detects whether a pipeline requires Advanced Mode.
    public static func isAdvancedPipeline(_ pipeline: ConversionPipeline) -> Bool {
        // 1. Non-standard shell interpreter
        if pipeline.shellInterpreter != "/bin/zsh" {
            return true
        }

        // 2. Advanced command step configurations
        for step in pipeline.steps {
            if case .runCommand(let config) = step.kind {
                if config.isDirectOutput {
                    return true
                }
                if !config.customArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                if let workDir = config.workingDirectory, !workDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                if let onErr = config.onErrorCommand, !onErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
            }
        }

        // 3. Multi-save chaining: intermediate convert step has saveOutput == true followed by another convert step
        let steps = pipeline.steps
        for i in 0..<steps.count {
            if case .convert(_, let saveOutput) = steps[i].kind, saveOutput {
                for j in (i + 1)..<steps.count {
                    if case .convert = steps[j].kind {
                        return true
                    }
                }
            }
        }

        return false
    }

    // MARK: - Simple Mode Normalization

    /// Normalizes steps built in Simple Mode:
    /// Intermediate convert steps are forced to `saveOutput = false`.
    /// The final convert step is set to `saveOutput = true` unless the pipeline ends with
    /// clipboard-only action (no reveal in Finder or open with default app).
    public static func normalizeSimpleModeSteps(_ steps: [PipelineStep]) -> [PipelineStep] {
        var convertIndices: [Int] = []
        for (idx, step) in steps.enumerated() {
            if case .convert = step.kind {
                convertIndices.append(idx)
            }
        }

        guard let lastConvertIdx = convertIndices.last else {
            return steps
        }

        // Check if pipeline contains copyToClipboard without revealInFinder or openWithDefaultApp
        let hasClipboard = steps.contains { step in
            if case .action(let action) = step.kind {
                return action == .copyToClipboard
            }
            return false
        }

        let hasDiskAction = steps.contains { step in
            if case .action(let action) = step.kind {
                return action == .revealInFinder || action == .openWithDefaultApp
            }
            return false
        }

        let isClipboardOnlyEnding = hasClipboard && !hasDiskAction

        var normalized: [PipelineStep] = []
        for (idx, step) in steps.enumerated() {
            if case .convert(let target, _) = step.kind {
                if idx == lastConvertIdx {
                    let supportsEphemeralClipboard = (target.correspondingSourceCategory == .image || target.correspondingSourceCategory == .text)
                    let shouldSave = !(isClipboardOnlyEnding && supportsEphemeralClipboard)
                    normalized.append(PipelineStep.convert(target: target, saveOutput: shouldSave, id: step.id))
                } else {
                    normalized.append(PipelineStep.convert(target: target, saveOutput: false, id: step.id))
                }
            } else {
                normalized.append(step)
            }
        }

        return normalized
    }

    // MARK: - Step Compatibility

    public struct CompatibleNextOptions: Equatable, Sendable {
        public let allowedFormats: [TargetFormat]
        public let allowedActions: [PipelineAction]
        public let canAddCommand: Bool
        public let isTerminalActionOnly: Bool

        public init(
            allowedFormats: [TargetFormat],
            allowedActions: [PipelineAction],
            canAddCommand: Bool,
            isTerminalActionOnly: Bool
        ) {
            self.allowedFormats = allowedFormats
            self.allowedActions = allowedActions
            self.canAddCommand = canAddCommand
            self.isTerminalActionOnly = isTerminalActionOnly
        }
    }

    /// Evaluates currently added steps and returns compatible next steps.
    public static func compatibleNextSteps(
        for currentSteps: [PipelineStep],
        sourceCategories: [SourceCategory]
    ) -> CompatibleNextOptions {
        let existingActions = Set(currentSteps.compactMap { step -> PipelineAction? in
            if case .action(let a) = step.kind { return a }
            return nil
        })
        let remainingActions = PipelineAction.allCases.filter { !existingActions.contains($0) }

        // Case 1: Empty steps
        if currentSteps.isEmpty {
            let categories = sourceCategories.isEmpty ? [SourceCategory.image, .pdf, .video, .text] : sourceCategories
            var seen = Set<TargetFormat>()
            var formats: [TargetFormat] = []
            for cat in categories {
                for fmt in cat.defaultTargetFormats {
                    if seen.insert(fmt).inserted {
                        formats.append(fmt)
                    }
                }
            }
            return CompatibleNextOptions(
                allowedFormats: formats,
                allowedActions: [],
                canAddCommand: true,
                isTerminalActionOnly: false
            )
        }

        guard let lastStep = currentSteps.last else {
            return CompatibleNextOptions(allowedFormats: [], allowedActions: [], canAddCommand: true, isTerminalActionOnly: false)
        }

        switch lastStep.kind {
        case .action:
            // After an action step, only further remaining actions compatible with the artifact state can be chained
            let lastNonActionStep = currentSteps.last {
                if case .action = $0.kind { return false }
                return true
            }
            let filteredActions: [PipelineAction]
            if case .runCommand(let config) = lastNonActionStep?.kind {
                switch config.outputMode {
                case .stdoutText:
                    filteredActions = remainingActions.filter { $0 == .copyToClipboard }
                case .none:
                    filteredActions = []
                case .file:
                    filteredActions = remainingActions
                }
            } else {
                filteredActions = remainingActions
            }
            return CompatibleNextOptions(
                allowedFormats: [],
                allowedActions: filteredActions,
                canAddCommand: false,
                isTerminalActionOnly: true
            )

        case .convert(let target, _):
            let category = target.correspondingSourceCategory
            let formats = category.defaultTargetFormats.filter { $0 != target }
            return CompatibleNextOptions(
                allowedFormats: formats,
                allowedActions: remainingActions,
                canAddCommand: true,
                isTerminalActionOnly: false
            )

        case .runCommand(let config):
            switch config.outputMode {
            case .file:
                return CompatibleNextOptions(
                    allowedFormats: TargetFormat.allCases,
                    allowedActions: remainingActions,
                    canAddCommand: true,
                    isTerminalActionOnly: false
                )
            case .stdoutText:
                return CompatibleNextOptions(
                    allowedFormats: [.txt, .md, .pdf],
                    allowedActions: remainingActions.filter { $0 == .copyToClipboard },
                    canAddCommand: true,
                    isTerminalActionOnly: false
                )
            case .none:
                return CompatibleNextOptions(
                    allowedFormats: [],
                    allowedActions: [],
                    canAddCommand: false,
                    isTerminalActionOnly: true
                )
            }
        }
    }

    // MARK: - Result Summary

    /// Generates a plain-English explanation of the pipeline's outcome.
    public static func generateResultSummary(
        for steps: [PipelineStep],
        sourceCategories: [SourceCategory] = []
    ) -> String {
        guard !steps.isEmpty else {
            return "Add a step above to see the pipeline result summary."
        }

        var parts: [String] = []

        for (index, step) in steps.enumerated() {
            switch step.kind {
            case .convert(let target, let saveOutput):
                if saveOutput {
                    parts.append("Saves \(target.displayName) next to original file")
                } else {
                    parts.append("Converts to \(target.displayName) (temporary)")
                }
            case .action(let action):
                switch action {
                case .copyToClipboard:
                    parts.append("copies to clipboard")
                case .revealInFinder:
                    parts.append("reveals in Finder")
                case .openWithDefaultApp:
                    parts.append("opens with default app")
                }
            case .runCommand(let config):
                switch config.outputMode {
                case .file:
                    parts.append("Runs custom command")
                case .stdoutText:
                    if index == steps.count - 1 {
                        parts.append("Runs command and copies stdout text to clipboard")
                    } else {
                        parts.append("Runs command (stdout text)")
                    }
                case .none:
                    parts.append("Runs command with no output")
                }
            }
        }

        guard !parts.isEmpty else {
            return "No operation configured."
        }

        // Capitalize the first phrase if needed
        let first = parts[0]
        let capitalizedFirst = first.prefix(1).uppercased() + first.dropFirst()
        parts[0] = String(capitalizedFirst)

        // Make subsequent parts lowercase if appropriate (e.g. "Runs custom command" -> "runs custom command" if not first)
        for i in 1..<parts.count {
            let part = parts[i]
            if part.hasPrefix("Runs ") || part.hasPrefix("Saves ") || part.hasPrefix("Converts ") {
                parts[i] = part.prefix(1).lowercased() + part.dropFirst()
            }
        }

        return parts.joined(separator: ", ") + "."
    }

    // MARK: - Command Validation

    public struct CommandValidationResult: Equatable, Sendable {
        public let isValid: Bool
        public let isMissingInput: Bool
        public let warningMessage: String?

        public init(isValid: Bool, isMissingInput: Bool, warningMessage: String?) {
            self.isValid = isValid
            self.isMissingInput = isMissingInput
            self.warningMessage = warningMessage
        }
    }

    /// Validates a command template for simple mode usage.
    public static func validateCommandTemplate(_ command: String) -> CommandValidationResult {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return CommandValidationResult(
                isValid: false,
                isMissingInput: false,
                warningMessage: "Command cannot be empty."
            )
        }
        let hasInputPlaceholder = trimmed.contains("{input}")
            || trimmed.contains("{text}")
            || trimmed.contains("$LEMONIN_TEXT")
            || trimmed.contains("${LEMONIN_TEXT}")
        if !hasInputPlaceholder {
            return CommandValidationResult(
                isValid: false,
                isMissingInput: true,
                warningMessage: "Missing {input}: add {input}, {text}, or $LEMONIN_TEXT so Lemonin knows where to pass the dragged file or text."
            )
        }
        let expanded = expandCommandArguments(in: trimmed, arguments: "")
        if let embedded = findQuoteEmbeddedPlaceholder(in: expanded) {
            return CommandValidationResult(
                isValid: false,
                isMissingInput: false,
                warningMessage: "Unsafe quoted \(embedded): use \(embedded) as a standalone unquoted token, or use \"$LEMONIN_TEXT\" inside quoted strings."
            )
        }
        return CommandValidationResult(
            isValid: true,
            isMissingInput: false,
            warningMessage: nil
        )
    }

    /// Creates a CommandStepConfig from simple mode inputs.
    public static func makeSimpleCommandConfig(
        command: String,
        targetExtension: String?,
        outputMode: CommandOutputMode = .file
    ) -> CommandStepConfig {
        let expectedPath: String?
        if outputMode == .file {
            let ext = targetExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
            if let ext = ext, !ext.isEmpty {
                expectedPath = "{filename}_output.\(ext)"
            } else {
                expectedPath = nil
            }
        } else {
            expectedPath = nil
        }

        return CommandStepConfig(
            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
            customArguments: "",
            isDirectOutput: false,
            expectedOutputPath: expectedPath,
            workingDirectory: nil,
            onErrorCommand: nil,
            outputMode: outputMode
        )
    }
}

// MARK: - TargetFormat Extension

extension TargetFormat {
    /// Maps a TargetFormat to its primary SourceCategory.
    public var correspondingSourceCategory: SourceCategory {
        switch self {
        case .pdf:
            return .pdf
        case .m4a, .mp4, .gif:
            return .video
        case .webp, .jpeg, .png, .heic, .tiff:
            return .image
        case .txt, .md:
            return .text
        }
    }
}
