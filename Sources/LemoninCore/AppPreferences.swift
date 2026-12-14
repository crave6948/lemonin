import Foundation
import Combine
import ServiceManagement

public final class AppPreferences: ObservableObject, @unchecked Sendable {
    public static let shared = AppPreferences()

    public let defaults: UserDefaults
    public let pipelinesDirectoryURL: URL
    public let backupsDirectoryURL: URL

    @Published public private(set) var pipelines: [ConversionPipeline] = []

    public enum Key {
        public static let soundEffectsEnabled = "lemonin.preferences.soundEffectsEnabled"
        public static let customOutputFolderPath = "lemonin.preferences.customOutputFolderPath"
        public static let saveInSameFolderAsSource = "lemonin.preferences.saveInSameFolderAsSource"
        public static let enabledSlicesPrefix = "lemonin.preferences.enabledSlices."
        public static let radialMenuStyle = "lemonin.preferences.radialMenuStyle"
        public static let recentConversions = "lemonin.preferences.recentConversions"
        public static let allowedSourceBundleIDs = "lemonin.preferences.allowedSourceBundleIDs"
        public static let triggerKeybindConfig = "lemonin.preferences.triggerKeybindConfig"
        public static let urlMarkdownFormat = "lemonin.preferences.urlMarkdownFormat"
        public static let seededPresetIDs = "lemonin.preferences.seededPresetIDs"
    }

    public init(
        defaults: UserDefaults = .standard,
        pipelinesDirectoryURL: URL? = nil,
        backupsDirectoryURL: URL? = nil
    ) {
        self.defaults = defaults

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folderName = AppIdentity.applicationSupportFolderName
        self.pipelinesDirectoryURL = pipelinesDirectoryURL ?? appSupport.appendingPathComponent("\(folderName)/Pipelines", isDirectory: true)
        self.backupsDirectoryURL = backupsDirectoryURL ?? appSupport.appendingPathComponent("\(folderName)/Backups", isDirectory: true)

        self.loadPipelinesFromDisk()
    }

    public var isSoundEffectsEnabled: Bool {
        get {
            if defaults.object(forKey: Key.soundEffectsEnabled) == nil {
                return true
            }
            return defaults.bool(forKey: Key.soundEffectsEnabled)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.soundEffectsEnabled)
        }
    }

    public var saveInSameFolderAsSource: Bool {
        get {
            if defaults.object(forKey: Key.saveInSameFolderAsSource) == nil {
                return customOutputFolderPath == nil
            }
            return defaults.bool(forKey: Key.saveInSameFolderAsSource)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.saveInSameFolderAsSource)
        }
    }

    public static var defaultDownloadsURL: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory().appending("/Downloads"))
    }

    public var customOutputFolderPath: String? {
        get {
            defaults.string(forKey: Key.customOutputFolderPath)
        }
        set {
            objectWillChange.send()
            if defaults.object(forKey: Key.saveInSameFolderAsSource) == nil {
                let currentSaveInSame = self.saveInSameFolderAsSource
                defaults.set(currentSaveInSame, forKey: Key.saveInSameFolderAsSource)
            }
            if let newValue = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !newValue.isEmpty {
                defaults.set(newValue, forKey: Key.customOutputFolderPath)
            } else {
                defaults.removeObject(forKey: Key.customOutputFolderPath)
            }
        }
    }

    public var configuredOutputFolderURL: URL {
        if let path = customOutputFolderPath, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return Self.defaultDownloadsURL
    }

    public var customOutputFolderURL: URL? {
        get {
            guard !saveInSameFolderAsSource else { return nil }
            return configuredOutputFolderURL
        }
        set {
            objectWillChange.send()
            customOutputFolderPath = newValue?.path
        }
    }

    public func resolveDestinationFolder(for sourceURL: URL? = nil) -> URL {
        if saveInSameFolderAsSource, let sourceURL = sourceURL, sourceURL.isFileURL {
            let parentDir = sourceURL.deletingLastPathComponent()
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &isDir), isDir.boolValue {
                return parentDir
            }
        }
        return configuredOutputFolderURL
    }

    public var radialMenuStyle: RadialMenuStyle {
        get {
            guard let raw = defaults.string(forKey: Key.radialMenuStyle),
                  let style = RadialMenuStyle(rawValue: raw) else {
                return .concentric
            }
            return style
        }
        set {
            objectWillChange.send()
            defaults.set(newValue.rawValue, forKey: Key.radialMenuStyle)
        }
    }

    public var urlMarkdownFormat: URLMarkdownFormat {
        get {
            guard let raw = defaults.string(forKey: Key.urlMarkdownFormat),
                  let format = URLMarkdownFormat(rawValue: raw) else {
                return .domainLabel
            }
            return format
        }
        set {
            objectWillChange.send()
            defaults.set(newValue.rawValue, forKey: Key.urlMarkdownFormat)
        }
    }

    public var triggerKeybindConfig: TriggerKeybindConfig {
        get {
            guard let data = defaults.data(forKey: Key.triggerKeybindConfig),
                  let decoded = try? JSONDecoder().decode(TriggerKeybindConfig.self, from: data) else {
                return .defaultShift
            }
            return decoded
        }
        set {
            let normalized = TriggerKeybindConfig(
                mode: newValue.mode,
                customCombo: newValue.customCombo,
                distinguishLeftRightModifiers: newValue.distinguishLeftRightModifiers
            )
            objectWillChange.send()
            if let data = try? JSONEncoder().encode(normalized) {
                defaults.set(data, forKey: Key.triggerKeybindConfig)
            }
        }
    }

    public var launchAtLogin: Bool {
        get {
            if #available(macOS 13.0, *) {
                return SMAppService.mainApp.status == .enabled
            }
            return false
        }
        set {
            objectWillChange.send()
            if #available(macOS 13.0, *) {
                do {
                    if newValue {
                        if SMAppService.mainApp.status != .enabled {
                            try SMAppService.mainApp.register()
                        }
                    } else {
                        if SMAppService.mainApp.status == .enabled {
                            try SMAppService.mainApp.unregister()
                        }
                    }
                } catch {
                    print("⚠️ SMAppService error: \(error)")
                }
            }
        }
    }

    public static func normalizeAllowedSourceBundleIDs(_ bundleIDs: [String]) -> [String] {
        var result: [String] = [DragSessionStateMachine.finderBundleIdentifier]
        var seenLowercased: Set<String> = [DragSessionStateMachine.finderBundleIdentifier.lowercased()]

        for raw in bundleIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !seenLowercased.contains(key) else { continue }
            seenLowercased.insert(key)
            result.append(trimmed)
        }
        return result
    }

    public var allowedSourceBundleIDs: [String] {
        get {
            guard let stored = defaults.stringArray(forKey: Key.allowedSourceBundleIDs) else {
                return [DragSessionStateMachine.finderBundleIdentifier]
            }
            return Self.normalizeAllowedSourceBundleIDs(stored)
        }
        set {
            let normalized = Self.normalizeAllowedSourceBundleIDs(newValue)
            objectWillChange.send()
            defaults.set(normalized, forKey: Key.allowedSourceBundleIDs)
        }
    }

    public var allowedSourceBundleIdentifierSet: Set<String> {
        Set(allowedSourceBundleIDs)
    }

    @discardableResult
    public func addAllowedSourceApplication(bundleIdentifier: String) -> Bool {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let current = allowedSourceBundleIDs
        let key = trimmed.lowercased()
        guard !current.contains(where: { $0.lowercased() == key }) else {
            return false
        }

        allowedSourceBundleIDs = current + [trimmed]
        return true
    }

    @discardableResult
    public func removeAllowedSourceApplication(bundleIdentifier: String) -> Bool {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let key = trimmed.lowercased()
        guard key != DragSessionStateMachine.finderBundleIdentifier.lowercased() else {
            return false
        }

        let current = allowedSourceBundleIDs
        let filtered = current.filter { $0.lowercased() != key }
        guard filtered.count != current.count else {
            return false
        }

        allowedSourceBundleIDs = filtered
        return true
    }

    public func enabledSlices(for category: SourceCategory) -> [TargetFormat] {
        let key = sliceKey(for: category)
        guard let rawValues = defaults.stringArray(forKey: key) else {
            return category.defaultTargetFormats
        }
        let allowed = Set(category.allPossibleTargetFormats)
        let formats = rawValues
            .compactMap { TargetFormat(rawValue: $0) }
            .filter { allowed.contains($0) }
        return formats.isEmpty ? category.defaultTargetFormats : formats
    }

    public func setEnabledSlices(_ formats: [TargetFormat], for category: SourceCategory) {
        var unique: [TargetFormat] = []
        for fmt in formats {
            if !unique.contains(fmt) {
                unique.append(fmt)
            }
        }

        guard !unique.isEmpty else { return }
        let rawValues = unique.map { $0.rawValue }

        objectWillChange.send()
        defaults.set(rawValues, forKey: sliceKey(for: category))
    }

    private var cleanJSONEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public func fileURL(for pipelineID: String) -> URL? {
        let sanitized = pipelineID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !sanitized.isEmpty else { return nil }

        let baseDir = pipelinesDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let candidateURL = pipelinesDirectoryURL.appendingPathComponent("\(sanitized).json").resolvingSymlinksInPath().standardizedFileURL

        let basePathWithSlash = baseDir.hasSuffix("/") ? baseDir : baseDir + "/"
        guard candidateURL.path.hasPrefix(basePathWithSlash) else {
            print("⚠️ Security violation: Path traversal detected for pipeline id '\(pipelineID)'")
            return nil
        }
        return candidateURL
    }

    public func reloadPipelinesFromDisk() {
        loadPipelinesFromDisk()
    }

    private func loadPipelinesFromDisk() {
        if !FileManager.default.fileExists(atPath: pipelinesDirectoryURL.path) {
            seedDefaultPresets()
            return
        }

        guard let items = try? FileManager.default.contentsOfDirectory(at: pipelinesDirectoryURL, includingPropertiesForKeys: nil) else {
            seedDefaultPresets()
            return
        }

        let jsonFiles = items.filter { $0.pathExtension.lowercased() == "json" }
        if jsonFiles.isEmpty {
            seedDefaultPresets()
            return
        }

        var loaded: [ConversionPipeline] = []
        let decoder = JSONDecoder()

        for fileURL in jsonFiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                let data = try Data(contentsOf: fileURL)
                var pipeline = try decoder.decode(ConversionPipeline.self, from: data)
                if pipeline.id.isEmpty {
                    pipeline.id = fileURL.deletingPathExtension().lastPathComponent
                }
                loaded.append(pipeline)
            } catch {
                print("⚠️ [Lemonin] Skipping corrupted pipeline file '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
            }
        }

        if loaded.isEmpty {
            seedDefaultPresets()
        } else {
            let existingIDs = Set(loaded.map(\.id))
            var seededIDs = Set(defaults.stringArray(forKey: Key.seededPresetIDs) ?? [])
            var addedPresets: [ConversionPipeline] = []
            let encoder = cleanJSONEncoder
            for preset in ConversionPipeline.defaultPresets {
                if existingIDs.contains(preset.id) {
                    seededIDs.insert(preset.id)
                } else if !seededIDs.contains(preset.id) {
                    if let destURL = fileURL(for: preset.id) {
                        do {
                            let data = try encoder.encode(preset)
                            try data.write(to: destURL, options: .atomic)
                            addedPresets.append(preset)
                            seededIDs.insert(preset.id)
                        } catch {
                            print("⚠️ Failed to seed new preset '\(preset.id)': \(error)")
                        }
                    }
                }
            }
            defaults.set(Array(seededIDs).sorted(), forKey: Key.seededPresetIDs)
            objectWillChange.send()
            self.pipelines = loaded + addedPresets
        }
    }

    private func seedDefaultPresets() {
        try? FileManager.default.createDirectory(at: pipelinesDirectoryURL, withIntermediateDirectories: true)
        let encoder = cleanJSONEncoder
        for preset in ConversionPipeline.defaultPresets {
            if let destURL = fileURL(for: preset.id) {
                do {
                    let data = try encoder.encode(preset)
                    try data.write(to: destURL, options: .atomic)
                } catch {
                    print("⚠️ Failed to seed preset '\(preset.id)': \(error)")
                }
            }
        }
        defaults.set(ConversionPipeline.defaultPresets.map(\.id).sorted(), forKey: Key.seededPresetIDs)
        objectWillChange.send()
        self.pipelines = ConversionPipeline.defaultPresets
    }

    public func addPipeline(_ pipeline: ConversionPipeline) {
        guard let destURL = fileURL(for: pipeline.id) else { return }
        do {
            try FileManager.default.createDirectory(at: pipelinesDirectoryURL, withIntermediateDirectories: true)
            let data = try cleanJSONEncoder.encode(pipeline)
            try data.write(to: destURL, options: .atomic)
            objectWillChange.send()
            if let idx = pipelines.firstIndex(where: { $0.id == pipeline.id }) {
                pipelines[idx] = pipeline
            } else {
                pipelines.append(pipeline)
            }
        } catch {
            print("⚠️ Failed to add pipeline '\(pipeline.id)': \(error)")
        }
    }

    public func updatePipeline(_ pipeline: ConversionPipeline) {
        guard let destURL = fileURL(for: pipeline.id) else { return }
        do {
            try FileManager.default.createDirectory(at: pipelinesDirectoryURL, withIntermediateDirectories: true)
            let data = try cleanJSONEncoder.encode(pipeline)
            try data.write(to: destURL, options: .atomic)
            objectWillChange.send()
            if let idx = pipelines.firstIndex(where: { $0.id == pipeline.id }) {
                pipelines[idx] = pipeline
            } else {
                pipelines.append(pipeline)
            }
        } catch {
            print("⚠️ Failed to update pipeline '\(pipeline.id)': \(error)")
        }
    }

    public func deletePipeline(id: String) {
        if let file = fileURL(for: id), FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.removeItem(at: file)
        }
        objectWillChange.send()
        pipelines.removeAll { $0.id == id }
    }

    public func resetPipelines() {
        _ = try? createBackup(reason: "pre-reset-pipelines")
        if FileManager.default.fileExists(atPath: pipelinesDirectoryURL.path) {
            if let items = try? FileManager.default.contentsOfDirectory(at: pipelinesDirectoryURL, includingPropertiesForKeys: nil) {
                for item in items where item.pathExtension.lowercased() == "json" {
                    try? FileManager.default.removeItem(at: item)
                }
            }
        }
        seedDefaultPresets()
    }

    public func enabledPipelines(for category: SourceCategory) -> [ConversionPipeline] {
        return pipelines.filter { $0.isEnabled && $0.supportedSources.contains(category) }
    }

    @discardableResult
    public func createBackup(reason: String = "manual") throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let timestamp = formatter.string(from: Date())

        try FileManager.default.createDirectory(at: backupsDirectoryURL, withIntermediateDirectories: true)

        var backupFolder = backupsDirectoryURL.appendingPathComponent(timestamp, isDirectory: true)
        var counter = 2
        while FileManager.default.fileExists(atPath: backupFolder.path) {
            backupFolder = backupsDirectoryURL.appendingPathComponent("\(timestamp)_\(counter)", isDirectory: true)
            counter += 1
        }

        let pipelinesFolder = backupFolder.appendingPathComponent("pipelines", isDirectory: true)
        try FileManager.default.createDirectory(at: pipelinesFolder, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: pipelinesDirectoryURL.path) {
            let items = try FileManager.default.contentsOfDirectory(at: pipelinesDirectoryURL, includingPropertiesForKeys: nil)
            for item in items where item.pathExtension.lowercased() == "json" {
                let dest = pipelinesFolder.appendingPathComponent(item.lastPathComponent)
                try FileManager.default.copyItem(at: item, to: dest)
            }
        }

        var slicesMap: [String: [TargetFormat]] = [:]
        for cat in SourceCategory.allCases {
            slicesMap[cat.rawValue] = enabledSlices(for: cat)
        }
        let snapshot = AppSettingsSnapshot(
            isSoundEffectsEnabled: isSoundEffectsEnabled,
            customOutputFolderPath: customOutputFolderPath,
            saveInSameFolderAsSource: saveInSameFolderAsSource,
            radialMenuStyle: radialMenuStyle,
            enabledSlices: slicesMap,
            allowedSourceBundleIDs: allowedSourceBundleIDs,
            triggerKeybindConfig: triggerKeybindConfig,
            urlMarkdownFormat: urlMarkdownFormat,
            backupTimestamp: Date(),
            backupReason: reason
        )
        let settingsData = try cleanJSONEncoder.encode(snapshot)
        try settingsData.write(to: backupFolder.appendingPathComponent("settings.json"), options: .atomic)

        return backupFolder
    }

    public func resetToDefaults(historyManager: ConversionHistoryManager? = nil) {
        _ = try? createBackup(reason: "pre-reset-defaults")
        objectWillChange.send()
        defaults.removeObject(forKey: Key.soundEffectsEnabled)
        defaults.removeObject(forKey: Key.customOutputFolderPath)
        defaults.removeObject(forKey: Key.saveInSameFolderAsSource)
        defaults.removeObject(forKey: "lemonin.preferences.outputDestinationMode")
        defaults.removeObject(forKey: Key.radialMenuStyle)
        defaults.removeObject(forKey: Key.recentConversions)
        defaults.removeObject(forKey: Key.allowedSourceBundleIDs)
        defaults.removeObject(forKey: Key.triggerKeybindConfig)
        defaults.removeObject(forKey: Key.urlMarkdownFormat)
        defaults.removeObject(forKey: Key.seededPresetIDs)
        for cat in SourceCategory.allCases {
            defaults.removeObject(forKey: sliceKey(for: cat))
        }

        // Keep in-memory ConversionHistoryManager synchronized so cleared items are not resurrected on next record()
        let shouldClearShared = (defaults === UserDefaults.standard || self === AppPreferences.shared)
        if historyManager != nil || shouldClearShared {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    if let historyManager {
                        historyManager.clear()
                    } else {
                        ConversionHistoryManager.shared.clear()
                    }
                }
            } else {
                Task { @MainActor in
                    if let historyManager {
                        historyManager.clear()
                    } else {
                        ConversionHistoryManager.shared.clear()
                    }
                }
            }
        }

        if FileManager.default.fileExists(atPath: pipelinesDirectoryURL.path) {
            if let items = try? FileManager.default.contentsOfDirectory(at: pipelinesDirectoryURL, includingPropertiesForKeys: nil) {
                for item in items where item.pathExtension.lowercased() == "json" {
                    try? FileManager.default.removeItem(at: item)
                }
            }
        }
        seedDefaultPresets()
    }

    private func sliceKey(for category: SourceCategory) -> String {
        return "\(Key.enabledSlicesPrefix)\(category.rawValue)"
    }
}

public struct AppSettingsSnapshot: Codable, Sendable, Equatable {
    public var isSoundEffectsEnabled: Bool
    public var customOutputFolderPath: String?
    public var saveInSameFolderAsSource: Bool
    public var radialMenuStyle: RadialMenuStyle
    public var enabledSlices: [String: [TargetFormat]]
    public var allowedSourceBundleIDs: [String]
    public var triggerKeybindConfig: TriggerKeybindConfig
    public var urlMarkdownFormat: URLMarkdownFormat
    public var backupTimestamp: Date
    public var backupReason: String?

    public init(
        isSoundEffectsEnabled: Bool,
        customOutputFolderPath: String?,
        saveInSameFolderAsSource: Bool = true,
        radialMenuStyle: RadialMenuStyle,
        enabledSlices: [String: [TargetFormat]],
        allowedSourceBundleIDs: [String] = [DragSessionStateMachine.finderBundleIdentifier],
        triggerKeybindConfig: TriggerKeybindConfig = .defaultShift,
        urlMarkdownFormat: URLMarkdownFormat = .domainLabel,
        backupTimestamp: Date = Date(),
        backupReason: String? = nil
    ) {
        self.isSoundEffectsEnabled = isSoundEffectsEnabled
        self.customOutputFolderPath = customOutputFolderPath
        self.saveInSameFolderAsSource = saveInSameFolderAsSource
        self.radialMenuStyle = radialMenuStyle
        self.enabledSlices = enabledSlices
        self.allowedSourceBundleIDs = AppPreferences.normalizeAllowedSourceBundleIDs(allowedSourceBundleIDs)
        self.triggerKeybindConfig = triggerKeybindConfig
        self.urlMarkdownFormat = urlMarkdownFormat
        self.backupTimestamp = backupTimestamp
        self.backupReason = backupReason
    }

    private enum CodingKeys: String, CodingKey {
        case isSoundEffectsEnabled
        case customOutputFolderPath
        case saveInSameFolderAsSource
        case outputDestinationMode
        case radialMenuStyle
        case enabledSlices
        case allowedSourceBundleIDs
        case triggerKeybindConfig
        case urlMarkdownFormat
        case backupTimestamp
        case backupReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isSoundEffectsEnabled = try container.decode(Bool.self, forKey: .isSoundEffectsEnabled)
        self.customOutputFolderPath = try container.decodeIfPresent(String.self, forKey: .customOutputFolderPath)
        
        if let saveInSame = try container.decodeIfPresent(Bool.self, forKey: .saveInSameFolderAsSource) {
            self.saveInSameFolderAsSource = saveInSame
        } else if let legacyMode = try container.decodeIfPresent(String.self, forKey: .outputDestinationMode) {
            self.saveInSameFolderAsSource = (legacyMode == "sameAsSource")
        } else {
            self.saveInSameFolderAsSource = (self.customOutputFolderPath == nil)
        }

        self.radialMenuStyle = try container.decode(RadialMenuStyle.self, forKey: .radialMenuStyle)
        self.enabledSlices = try container.decode([String: [TargetFormat]].self, forKey: .enabledSlices)
        let decodedAllowed = try container.decodeIfPresent([String].self, forKey: .allowedSourceBundleIDs) ?? []
        self.allowedSourceBundleIDs = AppPreferences.normalizeAllowedSourceBundleIDs(decodedAllowed)
        self.triggerKeybindConfig = (try? container.decodeIfPresent(TriggerKeybindConfig.self, forKey: .triggerKeybindConfig)) ?? .defaultShift
        self.urlMarkdownFormat = (try? container.decodeIfPresent(URLMarkdownFormat.self, forKey: .urlMarkdownFormat)) ?? .domainLabel
        self.backupTimestamp = try container.decode(Date.self, forKey: .backupTimestamp)
        self.backupReason = try container.decodeIfPresent(String.self, forKey: .backupReason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isSoundEffectsEnabled, forKey: .isSoundEffectsEnabled)
        try container.encode(customOutputFolderPath, forKey: .customOutputFolderPath)
        try container.encode(saveInSameFolderAsSource, forKey: .saveInSameFolderAsSource)
        try container.encode(radialMenuStyle, forKey: .radialMenuStyle)
        try container.encode(enabledSlices, forKey: .enabledSlices)
        try container.encode(allowedSourceBundleIDs, forKey: .allowedSourceBundleIDs)
        try container.encode(triggerKeybindConfig, forKey: .triggerKeybindConfig)
        try container.encode(urlMarkdownFormat, forKey: .urlMarkdownFormat)
        try container.encode(backupTimestamp, forKey: .backupTimestamp)
        try container.encode(backupReason, forKey: .backupReason)
    }
}
