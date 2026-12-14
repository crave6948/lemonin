import Foundation

public enum AskInputDialogWidth: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case sm
    case md
    case lg

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sm: return "Small"
        case .md: return "Medium"
        case .lg: return "Large"
        }
    }

    public var pixelWidth: CGFloat {
        switch self {
        case .sm: return 360
        case .md: return 440
        case .lg: return 540
        }
    }
}

public enum AskInputFieldType: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case text
    case number
    case choice
    case slider
    case toggle
    case secret
    case path

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .text: return "Text"
        case .number: return "Number"
        case .choice: return "Choice"
        case .slider: return "Slider"
        case .toggle: return "Toggle"
        case .secret: return "Password"
        case .path: return "Folder/File"
        }
    }

    public var systemImageName: String {
        switch self {
        case .text: return "textformat"
        case .number: return "number"
        case .choice: return "list.bullet"
        case .slider: return "slider.horizontal.3"
        case .toggle: return "switch.2"
        case .secret: return "lock.fill"
        case .path: return "folder"
        }
    }
}

public enum AskInputChoiceStyle: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case segmented
    case dropdown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .segmented: return "Segmented Pills"
        case .dropdown: return "Dropdown Menu"
        }
    }
}

public enum AskInputPathPickerMode: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case folder
    case file

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .folder: return "Folder"
        case .file: return "File"
        }
    }
}

public enum AskInputFieldLayout: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case full
    case half

    public var id: String { rawValue }
}

public enum AskInputNoteTone: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case info
    case warning

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .info: return "Info"
        case .warning: return "Warning"
        }
    }
}

public struct AskInputChoiceOption: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var label: String
    public var value: String

    private enum CodingKeys: String, CodingKey {
        case id, label, value
    }

    public init(id: UUID = UUID(), label: String, value: String) {
        self.id = id
        self.label = label
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.label = try c.decode(String.self, forKey: .label)
        self.value = try c.decode(String.self, forKey: .value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .label)
        try c.encode(value, forKey: .value)
    }
}

public struct AskInputFieldConfig: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var key: String
    public var label: String
    public var fieldType: AskInputFieldType
    public var placeholder: String
    public var defaultValue: String
    public var required: Bool
    public var layout: AskInputFieldLayout

    // Choice options
    public var choiceStyle: AskInputChoiceStyle
    public var options: [AskInputChoiceOption]

    // Number / Slider bounds
    public var minValue: Double?
    public var maxValue: Double?
    public var stepValue: Double?
    public var unit: String?
    public var hintLeft: String?
    public var hintRight: String?

    // Toggle values
    public var defaultBool: Bool
    public var trueValue: String
    public var falseValue: String

    // Path picker
    public var pickerMode: AskInputPathPickerMode

    public var sanitizedKey: String {
        AskInputStepConfig.sanitizeVariableKey(key)
    }

    public var envVarName: String {
        "LEMONIN_VAR_\(sanitizedKey.uppercased())"
    }

    public var placeholderToken: String {
        "{var:\(sanitizedKey)}"
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, label, fieldType, placeholder, defaultValue, required, layout
        case choiceStyle, options
        case minValue, maxValue, stepValue, unit, hintLeft, hintRight
        case defaultBool, trueValue, falseValue
        case pickerMode
    }

    public init(
        id: UUID = UUID(),
        key: String,
        label: String,
        fieldType: AskInputFieldType = .text,
        placeholder: String = "",
        defaultValue: String = "",
        required: Bool = false,
        layout: AskInputFieldLayout = .full,
        choiceStyle: AskInputChoiceStyle = .segmented,
        options: [AskInputChoiceOption] = [],
        minValue: Double? = nil,
        maxValue: Double? = nil,
        stepValue: Double? = nil,
        unit: String? = nil,
        hintLeft: String? = nil,
        hintRight: String? = nil,
        defaultBool: Bool = false,
        trueValue: String = "1",
        falseValue: String = "0",
        pickerMode: AskInputPathPickerMode = .folder
    ) {
        self.id = id
        self.key = AskInputStepConfig.sanitizeVariableKey(key)
        self.label = label
        self.fieldType = fieldType
        self.placeholder = placeholder
        // Never persist a default value for secret fields
        self.defaultValue = (fieldType == .secret) ? "" : defaultValue
        self.required = required
        self.layout = (fieldType == .toggle || fieldType == .slider) ? .full : layout
        self.choiceStyle = choiceStyle
        self.options = options
        self.minValue = minValue
        self.maxValue = maxValue
        self.stepValue = stepValue
        self.unit = unit
        self.hintLeft = hintLeft
        self.hintRight = hintRight
        self.defaultBool = defaultBool
        self.trueValue = trueValue
        self.falseValue = falseValue
        self.pickerMode = pickerMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        let rawKey = try c.decode(String.self, forKey: .key)
        self.key = AskInputStepConfig.sanitizeVariableKey(rawKey)
        self.label = try c.decode(String.self, forKey: .label)
        let decodedType = (try? c.decode(AskInputFieldType.self, forKey: .fieldType)) ?? .text
        self.fieldType = decodedType
        self.placeholder = (try? c.decodeIfPresent(String.self, forKey: .placeholder)) ?? ""
        let rawDefault = (try? c.decodeIfPresent(String.self, forKey: .defaultValue)) ?? ""
        self.defaultValue = (decodedType == .secret) ? "" : rawDefault
        self.required = (try? c.decodeIfPresent(Bool.self, forKey: .required)) ?? false
        let decodedLayout = (try? c.decodeIfPresent(AskInputFieldLayout.self, forKey: .layout)) ?? .full
        self.layout = (decodedType == .toggle || decodedType == .slider) ? .full : decodedLayout
        self.choiceStyle = (try? c.decodeIfPresent(AskInputChoiceStyle.self, forKey: .choiceStyle)) ?? .segmented
        self.options = (try? c.decodeIfPresent([AskInputChoiceOption].self, forKey: .options)) ?? []
        self.minValue = try? c.decodeIfPresent(Double.self, forKey: .minValue)
        self.maxValue = try? c.decodeIfPresent(Double.self, forKey: .maxValue)
        self.stepValue = try? c.decodeIfPresent(Double.self, forKey: .stepValue)
        self.unit = try? c.decodeIfPresent(String.self, forKey: .unit)
        self.hintLeft = try? c.decodeIfPresent(String.self, forKey: .hintLeft)
        self.hintRight = try? c.decodeIfPresent(String.self, forKey: .hintRight)
        self.defaultBool = (try? c.decodeIfPresent(Bool.self, forKey: .defaultBool)) ?? false
        self.trueValue = (try? c.decodeIfPresent(String.self, forKey: .trueValue)) ?? "1"
        self.falseValue = (try? c.decodeIfPresent(String.self, forKey: .falseValue)) ?? "0"
        self.pickerMode = (try? c.decodeIfPresent(AskInputPathPickerMode.self, forKey: .pickerMode)) ?? .folder
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sanitizedKey, forKey: .key)
        try c.encode(label, forKey: .label)
        try c.encode(fieldType, forKey: .fieldType)
        if !placeholder.isEmpty { try c.encode(placeholder, forKey: .placeholder) }
        if fieldType != .secret && !defaultValue.isEmpty { try c.encode(defaultValue, forKey: .defaultValue) }
        if required { try c.encode(required, forKey: .required) }
        if layout != .full { try c.encode(layout, forKey: .layout) }
        if fieldType == .choice {
            try c.encode(choiceStyle, forKey: .choiceStyle)
            try c.encode(options, forKey: .options)
        }
        if fieldType == .number || fieldType == .slider {
            if let minValue { try c.encode(minValue, forKey: .minValue) }
            if let maxValue { try c.encode(maxValue, forKey: .maxValue) }
            if let stepValue { try c.encode(stepValue, forKey: .stepValue) }
            if let unit, !unit.isEmpty { try c.encode(unit, forKey: .unit) }
            if let hintLeft, !hintLeft.isEmpty { try c.encode(hintLeft, forKey: .hintLeft) }
            if let hintRight, !hintRight.isEmpty { try c.encode(hintRight, forKey: .hintRight) }
        }
        if fieldType == .toggle {
            try c.encode(defaultBool, forKey: .defaultBool)
            try c.encode(trueValue, forKey: .trueValue)
            try c.encode(falseValue, forKey: .falseValue)
        }
        if fieldType == .path {
            try c.encode(pickerMode, forKey: .pickerMode)
        }
    }
}

public struct AskInputItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var kind: ItemKind

    public enum ItemKind: Sendable, Equatable, Hashable {
        case field(AskInputFieldConfig)
        case note(tone: AskInputNoteTone, text: String)
        case divider(label: String)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, field, tone, text, label
    }

    public init(id: UUID = UUID(), kind: ItemKind) {
        self.id = id
        self.kind = kind
    }

    public static func field(_ config: AskInputFieldConfig, id: UUID = UUID()) -> AskInputItem {
        AskInputItem(id: id, kind: .field(config))
    }

    public static func note(tone: AskInputNoteTone = .info, text: String, id: UUID = UUID()) -> AskInputItem {
        AskInputItem(id: id, kind: .note(tone: tone, text: text))
    }

    public static func divider(label: String = "", id: UUID = UUID()) -> AskInputItem {
        AskInputItem(id: id, kind: .divider(label: label))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        let kindStr = try c.decode(String.self, forKey: .kind)
        switch kindStr {
        case "field":
            let config = try c.decode(AskInputFieldConfig.self, forKey: .field)
            self.kind = .field(config)
        case "note":
            let tone = (try? c.decodeIfPresent(AskInputNoteTone.self, forKey: .tone)) ?? .info
            let text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
            self.kind = .note(tone: tone, text: text)
        case "divider":
            let label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
            self.kind = .divider(label: label)
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown AskInputItem kind '\(kindStr)'")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch kind {
        case .field(let config):
            try c.encode("field", forKey: .kind)
            try c.encode(config, forKey: .field)
        case .note(let tone, let text):
            try c.encode("note", forKey: .kind)
            try c.encode(tone, forKey: .tone)
            try c.encode(text, forKey: .text)
        case .divider(let label):
            try c.encode("divider", forKey: .kind)
            try c.encode(label, forKey: .label)
        }
    }
}

public struct AskInputStepConfig: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var title: String
    public var subtitle: String
    public var icon: String
    public var submitLabel: String
    public var width: AskInputDialogWidth
    public var items: [AskInputItem]

    public var fields: [AskInputFieldConfig] {
        items.compactMap {
            if case .field(let f) = $0.kind { return f }
            return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, icon, submitLabel, width, items
    }

    public init(
        id: UUID = UUID(),
        title: String = "Enter Input",
        subtitle: String = "",
        icon: String = "🍋",
        submitLabel: String = "Continue",
        width: AskInputDialogWidth = .md,
        items: [AskInputItem] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon.isEmpty ? "🍋" : icon
        self.submitLabel = submitLabel.isEmpty ? "Continue" : submitLabel
        self.width = width
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Enter Input"
        self.subtitle = (try? c.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
        let decodedIcon = (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? "🍋"
        self.icon = decodedIcon.isEmpty ? "🍋" : decodedIcon
        let decodedSubmit = (try? c.decodeIfPresent(String.self, forKey: .submitLabel)) ?? "Continue"
        self.submitLabel = decodedSubmit.isEmpty ? "Continue" : decodedSubmit
        self.width = (try? c.decodeIfPresent(AskInputDialogWidth.self, forKey: .width)) ?? .md
        self.items = (try? c.decodeIfPresent([AskInputItem].self, forKey: .items)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        if !subtitle.isEmpty { try c.encode(subtitle, forKey: .subtitle) }
        try c.encode(icon, forKey: .icon)
        try c.encode(submitLabel, forKey: .submitLabel)
        try c.encode(width, forKey: .width)
        try c.encode(items, forKey: .items)
    }

    public static func sanitizeVariableKey(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var lastWasUnderscore = false
        for scalar in lowered.unicodeScalars {
            let isAsciiAlphaNum = (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
            if isAsciiAlphaNum {
                out.append(Character(scalar))
                lastWasUnderscore = false
            } else if !lastWasUnderscore && !out.isEmpty {
                out.append("_")
                lastWasUnderscore = true
            }
        }
        while out.hasSuffix("_") {
            out.removeLast()
        }
        if out.isEmpty {
            return "value"
        }
        if let first = out.unicodeScalars.first, first >= "0" && first <= "9" {
            out = "v_" + out
        }
        return out
    }
}

public struct AskInputPromptContext: Sendable, Equatable {
    public let primaryFileURL: URL
    public let fileCount: Int
    public let fileSizeBytes: Int64?

    public init(primaryFileURL: URL, fileCount: Int = 1, fileSizeBytes: Int64? = nil) {
        self.primaryFileURL = primaryFileURL
        self.fileCount = max(1, fileCount)
        if let fileSizeBytes {
            self.fileSizeBytes = fileSizeBytes
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: primaryFileURL.path),
                  let size = attrs[.size] as? NSNumber {
            self.fileSizeBytes = size.int64Value
        } else {
            self.fileSizeBytes = nil
        }
    }

    public var displayFileName: String {
        let base = primaryFileURL.lastPathComponent
        if fileCount > 1 {
            return "\(base) (+\(fileCount - 1) files)"
        }
        return base
    }

    public var displayMetaLabel: String {
        if fileCount > 1 {
            return "\(fileCount) files"
        }
        if let bytes = fileSizeBytes {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return formatter.string(fromByteCount: bytes)
        }
        return primaryFileURL.pathExtension.uppercased()
    }
}

public protocol InputPrompting: Sendable {
    func prompt(config: AskInputStepConfig, context: AskInputPromptContext) async throws -> [String: String]?
}

@MainActor
public final class InputPromptRegistry {
    public static let shared = InputPromptRegistry()
    public var defaultPrompter: (any InputPrompting)?
    private init() {}
}

public final class BatchInputCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: [String: String]] = [:]

    public init() {}

    public func values(for stepID: UUID) -> [String: String]? {
        lock.lock()
        defer { lock.unlock() }
        return storage[stepID]
    }

    public func store(_ values: [String: String], for stepID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        storage[stepID] = values
    }
}
