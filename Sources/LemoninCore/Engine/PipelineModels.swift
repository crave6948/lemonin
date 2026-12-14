import Foundation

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

public enum CommandOutputMode: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case file = "file"
    case stdoutText = "stdout"
    case none = "none"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .file: return "File ({output})"
        case .stdoutText: return "Printed Output (stdout)"
        case .none: return "Run Only"
        }
    }

    public var subtitle: String {
        switch self {
        case .file: return "Command creates a file at {output} (e.g. ffmpeg, magick)."
        case .stdoutText: return "Use what the command prints (text, file path, or saved file)."
        case .none: return "Side-effect only (e.g. upload, webhook); keeps previous input."
        }
    }

    public var systemImageName: String {
        switch self {
        case .file: return "doc.text"
        case .stdoutText: return "text.bubble"
        case .none: return "bell.slash"
        }
    }
}

public enum StdoutOutputBehavior: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case passAsText = "text"
    case readAsFilePath = "filePath"
    case saveToFile = "saveFile"
    case copyAndKeepOriginal = "copyKeep"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .passAsText: return "Pass as Text ({text})"
        case .readAsFilePath: return "Read as File Path"
        case .saveToFile: return "Save stdout to File"
        case .copyAndKeepOriginal: return "Copy & Keep Original"
        }
    }

    public var subtitle: String {
        switch self {
        case .passAsText: return "Send printed text to the next step (e.g. Copy to Clipboard)."
        case .readAsFilePath: return "Treat printed output as a file path and pass that file forward."
        case .saveToFile: return "Write printed output into a new file for the next step."
        case .copyAndKeepOriginal: return "Copy printed text to clipboard; keep original file for next step."
        }
    }

    public var systemImageName: String {
        switch self {
        case .passAsText: return "doc.plaintext"
        case .readAsFilePath: return "mappin.and.ellipse"
        case .saveToFile: return "square.and.arrow.down"
        case .copyAndKeepOriginal: return "doc.on.clipboard"
        }
    }

    public func shortBadge(fileExtension: String?) -> String {
        switch self {
        case .passAsText:
            return "stdout → text"
        case .readAsFilePath:
            return "stdout → file path"
        case .saveToFile:
            let ext = Self.sanitizedExtension(fileExtension)
            return "stdout → .\(ext)"
        case .copyAndKeepOriginal:
            return "stdout → copy+keep"
        }
    }

    public static func sanitizedExtension(_ raw: String?) -> String {
        guard let raw else { return "txt" }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        if cleaned.isEmpty || cleaned.contains("/") || cleaned.contains("\\") || cleaned.contains("..") {
            return "txt"
        }
        return cleaned
    }
}

public struct CommandStepConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var command: String

    public var customArguments: String

    public var isDirectOutput: Bool

    public var expectedOutputPath: String?

    public var workingDirectory: String?

    public var onErrorCommand: String?

    public var outputMode: CommandOutputMode

    public var stdoutBehavior: StdoutOutputBehavior

    public var stdoutFileExtension: String?

    private enum CodingKeys: String, CodingKey {
        case id, command, customArguments, isDirectOutput, expectedOutputPath, workingDirectory, onErrorCommand, outputMode, stdoutBehavior, stdoutFileExtension
    }

    public init(
        id: UUID = UUID(),
        command: String,
        customArguments: String = "",
        isDirectOutput: Bool = false,
        expectedOutputPath: String? = nil,
        workingDirectory: String? = nil,
        onErrorCommand: String? = nil,
        outputMode: CommandOutputMode = .file,
        stdoutBehavior: StdoutOutputBehavior = .passAsText,
        stdoutFileExtension: String? = nil
    ) {
        self.id = id
        self.command = command
        self.customArguments = customArguments
        self.outputMode = outputMode
        self.isDirectOutput = (outputMode == .file) ? isDirectOutput : false
        self.expectedOutputPath = expectedOutputPath
        self.workingDirectory = workingDirectory
        self.onErrorCommand = onErrorCommand
        self.stdoutBehavior = (outputMode == .stdoutText) ? stdoutBehavior : .passAsText
        self.stdoutFileExtension = (outputMode == .stdoutText && stdoutBehavior == .saveToFile) ? stdoutFileExtension : nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        self.command = try container.decode(String.self, forKey: .command)
        self.customArguments = (try? container.decodeIfPresent(String.self, forKey: .customArguments)) ?? ""
        let decodedMode = try container.decodeIfPresent(CommandOutputMode.self, forKey: .outputMode) ?? .file
        self.outputMode = decodedMode
        let decodedDirect = (try? container.decodeIfPresent(Bool.self, forKey: .isDirectOutput)) ?? false
        self.isDirectOutput = (decodedMode == .file) ? decodedDirect : false
        self.expectedOutputPath = try? container.decodeIfPresent(String.self, forKey: .expectedOutputPath)
        self.workingDirectory = try? container.decodeIfPresent(String.self, forKey: .workingDirectory)
        self.onErrorCommand = try? container.decodeIfPresent(String.self, forKey: .onErrorCommand)
        let decodedStdoutBehavior = (try? container.decodeIfPresent(StdoutOutputBehavior.self, forKey: .stdoutBehavior)) ?? .passAsText
        self.stdoutBehavior = (decodedMode == .stdoutText) ? decodedStdoutBehavior : .passAsText
        let decodedExt = try? container.decodeIfPresent(String.self, forKey: .stdoutFileExtension)
        self.stdoutFileExtension = (decodedMode == .stdoutText && decodedStdoutBehavior == .saveToFile) ? decodedExt : nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(command, forKey: .command)
        if !customArguments.isEmpty {
            try container.encode(customArguments, forKey: .customArguments)
        }
        try container.encode(isDirectOutput, forKey: .isDirectOutput)
        if outputMode != .file {
            try container.encode(outputMode, forKey: .outputMode)
        }
        if outputMode == .stdoutText && stdoutBehavior != .passAsText {
            try container.encode(stdoutBehavior, forKey: .stdoutBehavior)
        }
        if outputMode == .stdoutText && stdoutBehavior == .saveToFile,
           let ext = stdoutFileExtension, !ext.isEmpty {
            try container.encode(ext, forKey: .stdoutFileExtension)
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

public struct PipelineStep: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var kind: StepKind

    public enum StepKind: Sendable, Equatable {
        case convert(target: TargetFormat, saveOutput: Bool)
        case action(PipelineAction)
        case runCommand(config: CommandStepConfig)
        case askInput(config: AskInputStepConfig)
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
        case target
        case saveOutput
        case action
        case command
        case customArguments
        case isDirectOutput
        case expectedOutputPath
        case workingDirectory
        case onErrorCommand
        case outputMode
        case stdoutBehavior
        case stdoutFileExtension
        case title
        case subtitle
        case icon
        case submitLabel
        case width
        case items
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
                let outputMode = try container.decodeIfPresent(CommandOutputMode.self, forKey: .outputMode) ?? .file
                let stdoutBehavior = (try? container.decodeIfPresent(StdoutOutputBehavior.self, forKey: .stdoutBehavior)) ?? .passAsText
                let stdoutFileExt = try? container.decodeIfPresent(String.self, forKey: .stdoutFileExtension)
                let config = CommandStepConfig(
                    id: UUID(),
                    command: command,
                    customArguments: customArgs,
                    isDirectOutput: isDirect,
                    expectedOutputPath: expectedPath,
                    workingDirectory: workDir,
                    onErrorCommand: onErr,
                    outputMode: outputMode,
                    stdoutBehavior: stdoutBehavior,
                    stdoutFileExtension: stdoutFileExt
                )
                self.kind = .runCommand(config: config)

            case "askInput":
                let title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? "Enter Input"
                let subtitle = (try? container.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
                let icon = (try? container.decodeIfPresent(String.self, forKey: .icon)) ?? "🍋"
                let submitLabel = (try? container.decodeIfPresent(String.self, forKey: .submitLabel)) ?? "Continue"
                let width = (try? container.decodeIfPresent(AskInputDialogWidth.self, forKey: .width)) ?? .md
                let items = (try? container.decodeIfPresent([AskInputItem].self, forKey: .items)) ?? []
                let config = AskInputStepConfig(
                    id: self.id,
                    title: title,
                    subtitle: subtitle,
                    icon: icon,
                    submitLabel: submitLabel,
                    width: width,
                    items: items
                )
                self.kind = .askInput(config: config)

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
            if config.outputMode == .stdoutText && config.stdoutBehavior != .passAsText {
                try container.encode(config.stdoutBehavior, forKey: .stdoutBehavior)
            }
            if config.outputMode == .stdoutText && config.stdoutBehavior == .saveToFile,
               let ext = config.stdoutFileExtension, !ext.isEmpty {
                try container.encode(ext, forKey: .stdoutFileExtension)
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

        case .askInput(let config):
            try container.encode("askInput", forKey: .type)
            try container.encode(config.title, forKey: .title)
            if !config.subtitle.isEmpty {
                try container.encode(config.subtitle, forKey: .subtitle)
            }
            try container.encode(config.icon, forKey: .icon)
            try container.encode(config.submitLabel, forKey: .submitLabel)
            try container.encode(config.width, forKey: .width)
            try container.encode(config.items, forKey: .items)
        }
    }

    public static func convert(target: TargetFormat, saveOutput: Bool, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .convert(target: target, saveOutput: saveOutput))
    }

    public static func action(_ action: PipelineAction, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .action(action))
    }

    public static func runCommand(config: CommandStepConfig, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .runCommand(config: config))
    }

    public static func askInput(config: AskInputStepConfig, id: UUID = UUID()) -> PipelineStep {
        PipelineStep(id: id, kind: .askInput(config: config))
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
        case .askInput(let config):
            let title = config.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Ask: \(title.isEmpty ? "Input" : title)"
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
        case .askInput:
            return "text.bubble"
        }
    }
}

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
        steps = try container.decodeIfPresent([PipelineStep].self, forKey: .steps) ?? []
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

extension ConversionPipeline {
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

    public static let urlQrToClipboard = ConversionPipeline(
        id: "url-qr-to-clipboard",
        name: "URL -> QR Code to Clipboard",
        icon: "qrcode",
        description: "Generates a QR Code PNG from the URL in temp storage and copies it to clipboard.",
        supportedSources: [.url],
        steps: [
            .convert(target: .qrCode, saveOutput: false),
            .action(.copyToClipboard)
        ],
        isEnabled: false
    )

    public static let urlCleanToClipboard = ConversionPipeline(
        id: "url-clean-to-clipboard",
        name: "Clean URL to Clipboard",
        icon: "sparkles",
        description: "Strips tracking parameters (utm_*, fbclid, gclid, si, etc.) and copies the clean URL to clipboard.",
        supportedSources: [.url],
        steps: [
            .convert(target: .cleanURL, saveOutput: false),
            .action(.copyToClipboard)
        ],
        isEnabled: false
    )

    public static let urlYtDlpMp4 = ConversionPipeline(
        id: "url-yt-dlp-mp4",
        name: "URL -> MP4 (yt-dlp)",
        icon: "film",
        description: "Downloads video from URL as MP4 using yt-dlp (requires yt-dlp installed).",
        supportedSources: [.url],
        steps: [
            .runCommand(
                config: CommandStepConfig(
                    command: "yt-dlp --no-playlist -f 'bv*+ba/b' --merge-output-format mp4 --remux-video mp4 -o {output} -- {url}",
                    customArguments: "",
                    isDirectOutput: false,
                    expectedOutputPath: "{filename}.mp4",
                    workingDirectory: nil,
                    onErrorCommand: nil,
                    outputMode: .file
                )
            )
        ],
        isEnabled: false,
        shellInterpreter: "/bin/zsh"
    )

    public static let defaultPresets: [ConversionPipeline] = [
        .videoRebuild,
        .urlQrToClipboard,
        .urlCleanToClipboard,
        .urlYtDlpMp4
    ]
}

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
