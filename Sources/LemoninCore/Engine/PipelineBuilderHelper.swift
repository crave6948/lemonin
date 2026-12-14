import Foundation

public struct PipelineBuilderHelper: Sendable {

    public static func isAdvancedPipeline(_ pipeline: ConversionPipeline?) -> Bool {
        guard let pipeline = pipeline else { return false }
        return isAdvancedPipeline(pipeline)
    }

    public static func isAdvancedPipeline(_ pipeline: ConversionPipeline) -> Bool {
        if pipeline.shellInterpreter != "/bin/zsh" {
            return true
        }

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
            } else if case .askInput = step.kind {
                return true
            }
        }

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

    public static func compatibleNextSteps(
        for currentSteps: [PipelineStep],
        sourceCategories: [SourceCategory]
    ) -> CompatibleNextOptions {
        let existingActions = Set(currentSteps.compactMap { step -> PipelineAction? in
            if case .action(let a) = step.kind { return a }
            return nil
        })
        let remainingActions = PipelineAction.allCases.filter { !existingActions.contains($0) }

        if currentSteps.isEmpty {
            let categories = sourceCategories.isEmpty ? [SourceCategory.image, .pdf, .video, .text, .url] : sourceCategories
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
            let formats = category == .unknown ? [] : category.defaultTargetFormats.filter { $0 != target }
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

        case .askInput:
            let priorSteps = Array(currentSteps.dropLast())
            return compatibleNextSteps(for: priorSteps, sourceCategories: sourceCategories)
        }
    }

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
                    if sourceCategories == [.url] {
                        parts.append("Saves \(target.displayName) to output folder")
                    } else {
                        parts.append("Saves \(target.displayName) next to original file")
                    }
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
            case .askInput(let config):
                let title = config.title.trimmingCharacters(in: .whitespacesAndNewlines)
                parts.append("Asks user for input (\(title.isEmpty ? "Dialog" : title))")
            }
        }

        guard !parts.isEmpty else {
            return "No operation configured."
        }

        let first = parts[0]
        let capitalizedFirst = first.prefix(1).uppercased() + first.dropFirst()
        parts[0] = String(capitalizedFirst)

        for i in 1..<parts.count {
            let part = parts[i]
            if part.hasPrefix("Runs ") || part.hasPrefix("Saves ") || part.hasPrefix("Converts ") || part.hasPrefix("Asks ") {
                parts[i] = part.prefix(1).lowercased() + part.dropFirst()
            }
        }

        return parts.joined(separator: ", ") + "."
    }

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
            || trimmed.contains("{url}")
            || trimmed.contains("{domain}")
            || trimmed.contains("$LEMONIN_URL")
            || trimmed.contains("${LEMONIN_URL}")
            || trimmed.contains("$LEMONIN_DOMAIN")
            || trimmed.contains("${LEMONIN_DOMAIN}")
        if !hasInputPlaceholder {
            return CommandValidationResult(
                isValid: false,
                isMissingInput: true,
                warningMessage: "Missing {input}: add {input}, {text}, {url}, or $LEMONIN_TEXT / $LEMONIN_URL so Lemonin knows where to pass the dragged file, text, or URL."
            )
        }
        let expanded = expandCommandArguments(in: trimmed, arguments: "")
        if let embedded = findQuoteEmbeddedPlaceholder(in: expanded) {
            return CommandValidationResult(
                isValid: false,
                isMissingInput: false,
                warningMessage: "Unsafe quoted \(embedded): use \(embedded) as a standalone unquoted token, or use \"$LEMONIN_TEXT\" / \"$LEMONIN_URL\" inside quoted strings."
            )
        }
        return CommandValidationResult(
            isValid: true,
            isMissingInput: false,
            warningMessage: nil
        )
    }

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

extension TargetFormat {
    public var correspondingSourceCategory: SourceCategory {
        switch self {
        case .pdf:
            return .pdf
        case .m4a, .mp4, .gif:
            return .video
        case .webp, .jpeg, .png, .heic, .tiff, .qrCode:
            return .image
        case .txt, .md, .cleanURL:
            return .text
        case .webloc, .download:
            return .unknown
        }
    }
}
