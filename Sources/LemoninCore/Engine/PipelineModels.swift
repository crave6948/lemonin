import Foundation

/// Actions that can be performed on the current file in the pipeline.
public enum PipelineAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case copyToClipboard = "copyToClipboard"
    case revealInFinder = "revealInFinder"
    case openWithDefaultApp = "openWithDefaultApp"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .copyToClipboard: return "Copy to Clipboard"
        case .revealInFinder: return "Reveal in Finder"
        case .openWithDefaultApp: return "Open with Default App"
        }
    }

    public var systemImageName: String {
        switch self {
        case .copyToClipboard: return "doc.on.clipboard"
        case .revealInFinder: return "folder"
        case .openWithDefaultApp: return "arrow.up.forward.app"
        }
    }
}

/// Controls what output a custom shell command step produces.
public enum CommandOutputMode: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case file = "file"
    case stdoutText = "stdout"
    case none = "none"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .file: return "File"
        case .stdoutText: return "Text (stdout)"
        case .none: return "No Output"
        }
    }
}

/// Configuration for a custom terminal/shell command step.
public struct CommandStepConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The shell command template containing dynamic placeholders (e.g. "ffmpeg -i {input} -c copy {filename}_fixed.mp4").
    public var command: String

    /// Optional additional flags or arguments.
    public var customArguments: String

    /// Indicates whether the command produces the final file directly on disk (true)
    /// or produces a temp file that Lemonin should manage and persist (false).
    /// Always forced to false when `outputMode != .file`.
    public var isDirectOutput: Bool

    /// Path or pattern where the output file is created (e.g. "{dir}/{filename}_fixed.mp4" or "{filename}_optimized.webp").
    /// Required when `outputMode == .file && isDirectOutput`.
    public var expectedOutputPath: String?

    /// Working directory for command execution. If nil or empty, defaults to current persistent directory ({dir}).
    public var workingDirectory: String?

    /// Optional shell command to run if the main command fails (exitCode != 0).
    /// Note: Will NOT be triggered if execution was cancelled.
    public var onErrorCommand: String?

    /// Output handling mode for this command step.
    public var outputMode: CommandOutputMode

    private enum CodingKeys: String, CodingKey {
        case id, command, customArguments, isDirectOutput, expectedOutputPath, workingDirectory, onErrorCommand, outputMode
    }

    public init(
        id: UUID = UUID(),
        command: String,
        customArguments: String = "",
        isDirectOutput: Bool = false,
        expectedOutputPath: String? = nil,
        workingDirectory: String? = nil,
        onErrorCommand: String? = nil,
        outputMode: CommandOutputMode = .file
    ) {
        self.id = id
        self.command = command
        self.customArguments = customArguments
        self.outputMode = outputMode
        self.isDirectOutput = (outputMode == .file) ? isDirectOutput : false
        self.expectedOutputPath = expectedOutputPath
        self.workingDirectory = workingDirectory
        self.onErrorCommand = onErrorCommand
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        self.command = try container.decode(String.self, forKey: .command)
        self.customArguments = (try? container.decodeIfPresent(String.self, forKey: .customArguments)) ?? ""
        let decodedMode = (try? container.decodeIfPresent(CommandOutputMode.self, forKey: .outputMode)) ?? .file
        self.outputMode = decodedMode
        let decodedDirect = (try? container.decodeIfPresent(Bool.self, forKey: .isDirectOutput)) ?? false
        self.isDirectOutput = (decodedMode == .file) ? decodedDirect : false
        self.expectedOutputPath = try? container.decodeIfPresent(String.self, forKey: .expectedOutputPath)
        self.workingDirectory = try? container.decodeIfPresent(String.self, forKey: .workingDirectory)
        self.onErrorCommand = try? container.decodeIfPresent(String.self, forKey: .onErrorCommand)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Zero UUIDs in JSON: omit id
        try container.encode(command, forKey: .command)
        if !customArguments.isEmpty {
            try container.encode(customArguments, forKey: .customArguments)
        }
        try container.encode(isDirectOutput, forKey: .isDirectOutput)
        if outputMode != .file {
            try container.encode(outputMode, forKey: .outputMode)
        }
        if let expected = expectedOutputPath, !expected.isEmpty {
            try container.encode(expected, forKey: .expectedOutputPath)
        }
        if let workDir = workingDirectory, !workDir.isEmpty {
            try container.encode(workDir, forKey: .workingDirectory)
        }
        if let onErr = onErrorCommand, !onErr.isEmpty {
            try container.encode(onErr, forKey: .onErrorCommand)
        }
    }
}

/// An individual step in a conversion pipeline.
public struct PipelineStep: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var kind: StepKind

    public enum StepKind: Sendable, Equatable {
        case convert(target: TargetFormat, saveOutput: Bool)
        case action(PipelineAction)
        case runCommand(config: CommandStepConfig)
    }

    private enum LegacyStepKind: Codable {
        case convert(target: TargetFormat, saveOutput: Bool)
        case action(PipelineAction)
        case runCommand(config: CommandStepConfig)

        private enum CodingKeys: String, CodingKey {
            case convert, action, runCommand
        }

        private struct LegacyConvertPayload: Codable {
            let target: TargetFormat
            let saveOutput: Bool
        }

        private struct LegacyRunCommandPayload: Codable {
            let config: CommandStepConfig
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let convertPayload = try? container.decode(LegacyConvertPayload.self, forKey: .convert) {
                self = .convert(target: convertPayload.target, saveOutput: convertPayload.saveOutput)
            } else if let directAction = try? container.decode(PipelineAction.self, forKey: .action) {
                self = .action(directAction)
            } else if let single = try? container.nestedContainer(keyedBy: SingleValueKey.self, forKey: .action),
                      let action = try? single.decode(PipelineAction.self, forKey: SingleValueKey(stringValue: "_0")!) {
                self = .action(action)
            } else if let runPayload = try? container.decode(LegacyRunCommandPayload.self, forKey: .runCommand) {
                self = .runCommand(config: runPayload.config)
            } else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid legacy StepKind payload")
                )
            }
        }

        private struct SingleValueKey: CodingKey {
            var stringValue: String
            init?(stringValue: String) { self.stringValue = stringValue }
            var intValue: Int? { nil }
            init?(intValue: Int) { nil }
        }
    }

    private enum FlatCodingKeys: String, CodingKey {
        case id
        case type
        // For convert
        case target
        case saveOutput
        // For action
        case action
        // For runCommand
        case command
        case customArguments
        case isDirectOutput
        case expectedOutputPath
        case workingDirectory
        case onErrorCommand
        case outputMode
        // For legacy nested
        case kind
    }

    public init(id: UUID = UUID(), kind: StepKind) {
        self.id = id
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: FlatCodingKeys.self)
        self.id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()

        if let type = try? container.decode(String.self, forKey: .type) {
            switch type {
            case "convert":
                let target = try container.decode(TargetFormat.self, forKey: .target)
                let saveOutput = (try? container.decodeIfPresent(Bool.self, forKey: .saveOutput)) ?? true
                self.kind = .convert(target: target, saveOutput: saveOutput)

            case "action":
                let action = try container.decode(PipelineAction.self, forKey: .action)
                self.kind = .action(action)

            case "runCommand":
                let command = try container.decode(String.self, forKey: .command)
                let customArgs = (try? container.decodeIfPresent(String.self, forKey: .customArguments)) ?? ""
                let isDirect = (try? container.decodeIfPresent(Bool.self, forKey: .isDirectOutput)) ?? false
                let expectedPath = try? container.decodeIfPresent(String.self, forKey: .expectedOutputPath)
                let workDir = try? container.decodeIfPresent(String.self, forKey: .workingDirectory)
                let onErr = try? container.decodeIfPresent(String.self, forKey: .onErrorCommand)
                let outputMode = (try? container.decodeIfPresent(CommandOutputMode.self, forKey: .outputMode)) ?? .file
                let config = CommandStepConfig(
                    id: UUID(),
                    command: command,
                    customArguments: customArgs,
                    isDirectOutput: isDirect,
                    expectedOutputPath: expectedPath,
                    workingDirectory: workDir,
                    onErrorCommand: onErr,
                    outputMode: outputMode
                )
                self.kind = .runCommand(config: config)

            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown step type '\(type)'")
                )
            }
        } else if let legacyKind = try? container.decode(LegacyStepKind.self, forKey: .kind) {
            switch legacyKind {
            case .convert(let target, let saveOutput):
                self.kind = .convert(target: target, saveOutput: saveOutput)
            case .action(let action):
                self.kind = .action(action)
            case .runCommand(let config):
                self.kind = .runCommand(config: config)
            }
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "PipelineStep missing 'type' or legacy 'kind'")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: FlatCodingKeys.self)
        // Zero UUIDs in JSON: omit id
        switch kind {
        case .convert(let target, let saveOutput):
            try container.encode("convert", forKey: .type)
            try container.encode(target.rawValue, forKey: .target)
            try container.encode(saveOutput, forKey: .saveOutput)

        case .action(let action):
            try container.encode("action", forKey: .type)
            try container.encode(action.rawValue, forKey: .action)

        case .runCommand(let config):
            try container.encode("runCommand", forKey: .type)
            try container.encode(config.command, forKey: .command)
            try container.encode(config.isDirectOutput, forKey: .isDirectOutput)
            if config.outputMode != .file {
                try container.encode(config.outputMode, forKey: .outputMode)
            }
            if !config.customArguments.isEmpty {
                try container.encode(config.customArguments, forKey: .customArguments)
            }
            if let expected = config.expectedOutputPath, !expected.isEmpty {
                try container.encode(expected, forKey: .expectedOutputPath)
            }
            if let workDir = config.workingDirectory, !workDir.isEmpty {
                try container.encode(workDir, forKey: .workingDirectory)
            }
            if let onErr = config.onErrorCommand, !onErr.isEmpty {
                try container.encode(onErr, forKey: .onErrorCommand)
            }
        }
    }

    // Convenience Initializers
    public static func convert(target: TargetFormat, saveOutput: Bool, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .convert(target: target, saveOutput: saveOutput))
    }

    public static func action(_ action: PipelineAction, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .action(action))
    }

    public static func runCommand(config: CommandStepConfig, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .runCommand(config: config))
    }

    public var displayName: String {
        switch kind {
        case .convert(let target, let saveOutput):
            return saveOutput ? "Save \(target.displayName)" : "Convert to \(target.displayName) (Temp)"
        case .action(let action):
            return action.displayName
        case .runCommand(let config):
            let trimmed = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
            let firstWord = trimmed.components(separatedBy: .whitespaces).first ?? "Command"
            return "Run: \(firstWord)"
        }
    }

    public var systemImageName: String {
        switch kind {
        case .convert(let target, _):
            return target.systemImageName
        case .action(let action):
            return action.systemImageName
        case .runCommand:
            return "terminal"
        }
    }
}

/// Represents a multi-step conversion and action sequence.
public struct ConversionPipeline: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var icon: String
    public var description: String
    public var supportedSources: [SourceCategory]
    public var steps: [PipelineStep]
    public var isEnabled: Bool
    public var shellInterpreter: String

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, description, supportedSources, steps, isEnabled, shellInterpreter
    }

    public init(
        id: String = "",
        name: String,
        icon: String = "arrow.triangle.branch",
        description: String = "",
        supportedSources: [SourceCategory] = SourceCategory.allCases,
        steps: [PipelineStep],
        isEnabled: Bool = true,
        shellInterpreter: String = "/bin/zsh"
    ) {
        self.id = id.isEmpty ? ConversionPipeline.makeSlug(from: name) : id
        self.name = name
        self.icon = icon
        self.description = description
        self.supportedSources = supportedSources
        self.steps = steps
        self.isEnabled = isEnabled
        self.shellInterpreter = shellInterpreter.isEmpty ? "/bin/zsh" : shellInterpreter
    }

    // Custom Decodable guaranteeing backward compatibility with Stage 8/9/10 data in UserDefaults
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)

        if let decodedID = try? container.decode(String.self, forKey: .id), !decodedID.isEmpty {
            self.id = decodedID
        } else {
            self.id = ConversionPipeline.makeSlug(from: name)
        }

        icon = (try? container.decodeIfPresent(String.self, forKey: .icon)) ?? "arrow.triangle.branch"
        description = (try? container.decodeIfPresent(String.self, forKey: .description)) ?? ""
        supportedSources = (try? container.decodeIfPresent([SourceCategory].self, forKey: .supportedSources)) ?? SourceCategory.allCases
        steps = (try? container.decodeIfPresent([PipelineStep].self, forKey: .steps)) ?? []
        isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        shellInterpreter = (try? container.decodeIfPresent(String.self, forKey: .shellInterpreter)) ?? "/bin/zsh"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(icon, forKey: .icon)
        try container.encode(description, forKey: .description)
        try container.encode(supportedSources, forKey: .supportedSources)
        try container.encode(steps, forKey: .steps)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(shellInterpreter, forKey: .shellInterpreter)
    }
}

extension ConversionPipeline {
    /// Generates a clean lowercase alphanumeric hyphenated slug from a human name.
    /// Handles collision by appending -2, -3, etc. if existingIDs contains the candidate.
    public static func makeSlug(from name: String, existingIDs: Set<String> = []) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var slug = ""
        var lastWasHyphen = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.append(Character(scalar))
                lastWasHyphen = false
            } else if !lastWasHyphen && !slug.isEmpty {
                slug.append("-")
                lastWasHyphen = true
            }
        }

        if slug.hasSuffix("-") {
            slug.removeLast()
        }

        if slug.isEmpty {
            let shortHash = String(format: "%04x", abs(name.hashValue) % 0xFFFF)
            slug = "pipeline-\(shortHash)"
        }

        if !existingIDs.contains(slug) {
            return slug
        }

        var counter = 2
        while existingIDs.contains("\(slug)-\(counter)") {
            counter += 1
        }
        return "\(slug)-\(counter)"
    }
}

/// Built-in Presets for ConversionPipeline
extension ConversionPipeline {
    /// Preset 1: WebP/Image to Clipboard without keeping disk file
    public static let webpToClipboard = ConversionPipeline(
        id: "webp-to-clipboard",
        name: "WebP to Clipboard",
        icon: "doc.on.clipboard",
        description: "Converts WebP to PNG in temp storage and copies to clipboard without saving file.",
        supportedSources: [.image],
        steps: [
            .convert(target: .png, saveOutput: false),
            .action(.copyToClipboard)
        ]
    )

    /// Preset 2: Convert to PDF and immediately reveal in Finder
    public static let imageToPdfAndReveal = ConversionPipeline(
        id: "image-to-pdf-and-reveal",
        name: "Image to PDF & Reveal",
        icon: "arrow.up.doc",
        description: "Converts image to PDF and highlights the output in Finder.",
        supportedSources: [.image],
        steps: [
            .convert(target: .pdf, saveOutput: true),
            .action(.revealInFinder)
        ]
    )

    /// Preset 3: Dual conversion chaining (creates both PNG and PDF)
    public static let dualPngAndPdf = ConversionPipeline(
        id: "dual-png-and-pdf",
        name: "Dual PNG & PDF",
        icon: "square.on.square",
        description: "Generates both PNG and PDF files in one drop.",
        supportedSources: [.image],
        steps: [
            .convert(target: .png, saveOutput: true),
            .convert(target: .pdf, saveOutput: true)
        ]
    )

    /// Preset 4: Multiple Sequential Conversions Chaining (WebP -> PNG -> JPEG -> Clipboard)
    public static let webpToPngToJpegToClipboard = ConversionPipeline(
        id: "webp-to-png-to-jpeg-to-clipboard",
        name: "WebP -> PNG -> JPEG -> Clipboard",
        icon: "photo.stack",
        description: "Converts WebP to PNG, then to JPEG in memory, and copies JPEG to clipboard without leaving intermediate files on disk.",
        supportedSources: [.image],
        steps: [
            .convert(target: .png, saveOutput: false),
            .convert(target: .jpeg, saveOutput: false),
            .action(.copyToClipboard)
        ]
    )

    /// Preset 5: Rebuild Video Container using ffmpeg stream copy (Safe Escaping Compliant)
    public static let videoRebuild = ConversionPipeline(
        id: "video-rebuild",
        name: "video-rebuild",
        icon: "film.stack",
        description: "Rebuilds video container with ffmpeg stream copy to fix indexing or corruption.",
        supportedSources: [.video],
        steps: [
            .runCommand(
                config: CommandStepConfig(
                    command: "ffmpeg -i {input} -c copy {dir}/{filename}_fixed.mp4",
                    customArguments: "",
                    isDirectOutput: true,
                    expectedOutputPath: "{dir}/{filename}_fixed.mp4",
                    workingDirectory: "{dir}",
                    onErrorCommand: nil
                )
            )
        ],
        isEnabled: true,
        shellInterpreter: "/bin/zsh"
    )

    public static let defaultPresets: [ConversionPipeline] = [
        .videoRebuild
    ]
}

/// Execution Result model
public struct PipelineExecutionResult: Sendable, Equatable {
    public let pipelineID: String
    public let sourceURL: URL
    public let finalURL: URL
    public let savedOutputURLs: [URL]
    public let executedStepsCount: Int
    public let hasOutputFile: Bool
    public let producedText: String?

    public init(
        pipelineID: String,
        sourceURL: URL,
        finalURL: URL,
        savedOutputURLs: [URL],
        executedStepsCount: Int,
        hasOutputFile: Bool = true,
        producedText: String? = nil
    ) {
        self.pipelineID = pipelineID
        self.sourceURL = sourceURL
        self.finalURL = finalURL
        self.savedOutputURLs = savedOutputURLs
        self.executedStepsCount = executedStepsCount
        self.hasOutputFile = hasOutputFile
        self.producedText = producedText
    }
}

/// Errors occurring during pipeline execution
public enum PipelineError: Error, LocalizedError, Sendable, Equatable {
    case emptyPipeline
    case sourceFileNotFound(URL)
    case stepFailed(stepIndex: Int, stepDescription: String, underlyingReason: String)
    case clipboardOperationFailed(reason: String)
    case actionFailed(action: PipelineAction, reason: String)
    case executionCancelled

    public var errorDescription: String? {
        switch self {
        case .emptyPipeline:
            return "Conversion pipeline contains no steps."
        case .sourceFileNotFound(let url):
            return "Source file not found at: \(url.path)"
        case .stepFailed(let index, let desc, let reason):
            return "Pipeline step \(index + 1) (\(desc)) failed: \(reason)"
        case .clipboardOperationFailed(let reason):
            return "Failed to copy to clipboard: \(reason)"
        case .actionFailed(let action, let reason):
            return "Pipeline action '\(action.displayName)' failed: \(reason)"
        case .executionCancelled:
            return "Pipeline execution was cancelled."
        }
    }
}
