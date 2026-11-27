import Foundation
import Combine
import ServiceManagement

/// Central preferences manager for lemonin, persisting settings in UserDefaults and file-based pipelines in Application Support.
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
    }

    /// Initializes with custom UserDefaults suite and optional storage directories, ideal for unit tests and sandboxing.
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

    // MARK: - General Preferences

    /// Controls audio feedback during radial hover and drop conversions. Defaults to `true`.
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

    /// Controls whether converted files are saved in the same directory as the source file.
    /// Defaults to `true` for new users.
    /// For legacy users with an existing `customOutputFolderPath`, defaults to `false`.
    public var saveInSameFolderAsSource: Bool {
        get {
            if defaults.object(forKey: Key.saveInSameFolderAsSource) == nil {
                // Backward compatibility: If a legacy customOutputFolderPath was explicitly set, default to false.
                return customOutputFolderPath == nil
            }
            return defaults.bool(forKey: Key.saveInSameFolderAsSource)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.saveInSameFolderAsSource)
        }
    }

    /// User's default Downloads directory URL, guaranteed to return a valid directory URL.
    public static var defaultDownloadsURL: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory().appending("/Downloads"))
    }

    /// Custom output directory path string.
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

    /// The resolved URL of the custom output directory if configured and existing on disk,
    /// otherwise falls back to `defaultDownloadsURL`.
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

    /// The active destination directory for file drop conversions.
    /// - Returns `nil` when `saveInSameFolderAsSource == true` to instruct engines to save next to source.
    /// - Returns `configuredOutputFolderURL` when `saveInSameFolderAsSource == false`.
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

    /// Resolves the effective destination directory for an output file or for opening in Finder.
    /// - If `saveInSameFolderAsSource == true` and `sourceURL` is valid with an existing parent directory, returns the source parent directory.
    /// - Otherwise (when unchecked, or `sourceURL` is nil/nonexistent), returns `configuredOutputFolderURL`.
    public func resolveDestinationFolder(for sourceURL: URL? = nil) -> URL {
        if saveInSameFolderAsSource, let sourceURL = sourceURL {
            let parentDir = sourceURL.deletingLastPathComponent()
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &isDir), isDir.boolValue {
                return parentDir
            }
        }
        return configuredOutputFolderURL
    }

    /// Interaction style for multi-layer slices (concentric vs drillDown). Defaults to `.concentric`.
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

    /// Active trigger keybind configuration (either default Shift or a custom 1–4 key combo).
    /// Defaults to `.defaultShift` and falls back cleanly if persisted data is corrupted.
    public var triggerKeybindConfig: TriggerKeybindConfig {
        get {
            guard let data = defaults.data(forKey: Key.triggerKeybindConfig),
                  let decoded = try? JSONDecoder().decode(TriggerKeybindConfig.self, from: data) else {
                return .defaultShift
            }
            return decoded
        }
        set {
            // Re-initialize to enforce invariants (custom mode requires a valid customCombo).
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

    /// Controls whether lemonin launches automatically at system login.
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

    // MARK: - Allowed Source Applications

    /// Normalizes and deduplicates source application bundle identifiers:
    /// - Trims whitespace/newlines and discards empty entries
    /// - Always pins `com.apple.finder` at index 0
    /// - Deduplicates case-insensitively while preserving insertion order and original trimmed casing of user-added IDs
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

    /// Ordered list of allowed source application bundle identifiers.
    /// Always guarantees `com.apple.finder` is pinned first.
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

    /// Set representation of `allowedSourceBundleIDs` for `DragSessionStateMachine` checks.
    public var allowedSourceBundleIdentifierSet: Set<String> {
        Set(allowedSourceBundleIDs)
    }

    /// Adds a bundle identifier to the allowlist if non-empty and not already present (case-insensitive).
    /// - Returns: `true` if newly added, `false` if empty or already present (including Finder).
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

    /// Removes a bundle identifier from the allowlist.
    /// Attempting to remove `com.apple.finder` (any casing) is a guaranteed no-op returning `false`.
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

    // MARK: - Slice Preferences

    /// Returns the configured lemon slice target formats for a given source category.
    public func enabledSlices(for category: SourceCategory) -> [TargetFormat] {
        let key = sliceKey(for: category)
        guard let rawValues = defaults.stringArray(forKey: key) else {
            return category.defaultTargetFormats
        }
        let formats = rawValues.compactMap { TargetFormat(rawValue: $0) }
        return formats.isEmpty ? category.defaultTargetFormats : formats
    }

    /// Updates the configured lemon slices for a given source category.
    /// Enforces deduplication, a minimum of 1 slice, and a maximum of 8 slices.
    public func setEnabledSlices(_ formats: [TargetFormat], for category: SourceCategory) {
        var unique: [TargetFormat] = []
        for fmt in formats {
            if !unique.contains(fmt) {
                unique.append(fmt)
            }
        }

        // Must have at least 1 slice and at most 8 slices
        guard !unique.isEmpty else { return }
        let capped = Array(unique.prefix(8))
        let rawValues = capped.map { $0.rawValue }

        objectWillChange.send()
        defaults.set(rawValues, forKey: sliceKey(for: category))
    }

    // MARK: - Pipeline Preferences & Storage Engine

    private var cleanJSONEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Resolves and sanitizes a pipeline file URL, strictly preventing directory traversal.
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

    /// Rescans and reloads all pipeline JSON files from pipelinesDirectoryURL into memory.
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
            objectWillChange.send()
            self.pipelines = loaded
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
        objectWillChange.send()
        self.pipelines = ConversionPipeline.defaultPresets
    }

    /// Adds a new custom pipeline and writes it to disk.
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

    /// Updates an existing custom pipeline with matching ID and updates its file on disk.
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

    /// Deletes a custom pipeline by ID, removing its file from disk.
    public func deletePipeline(id: String) {
        if let file = fileURL(for: id), FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.removeItem(at: file)
        }
        objectWillChange.send()
        pipelines.removeAll { $0.id == id }
    }

    /// Resets pipelines to default presets on disk after creating an automatic backup.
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

    /// Returns all enabled pipelines that support the specified source category.
    public func enabledPipelines(for category: SourceCategory) -> [ConversionPipeline] {
        return pipelines.filter { $0.isEnabled && $0.supportedSources.contains(category) }
    }

    // MARK: - Backup Engine

    /// Creates a full timestamped backup of all pipeline presets and app settings.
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

        // 1. Copy all current pipeline JSON files
        if FileManager.default.fileExists(atPath: pipelinesDirectoryURL.path) {
            let items = try FileManager.default.contentsOfDirectory(at: pipelinesDirectoryURL, includingPropertiesForKeys: nil)
            for item in items where item.pathExtension.lowercased() == "json" {
                let dest = pipelinesFolder.appendingPathComponent(item.lastPathComponent)
                try FileManager.default.copyItem(at: item, to: dest)
            }
        }

        // 2. Snapshot general app preferences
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
            backupTimestamp: Date(),
            backupReason: reason
        )
        let settingsData = try cleanJSONEncoder.encode(snapshot)
        try settingsData.write(to: backupFolder.appendingPathComponent("settings.json"), options: .atomic)

        return backupFolder
    }

    /// Resets all preferences back to default values after taking a full backup.
    public func resetToDefaults(historyManager: ConversionHistoryManager? = nil) {
        _ = try? createBackup(reason: "pre-reset-defaults")
        objectWillChange.send()
        defaults.removeObject(forKey: Key.soundEffectsEnabled)
        defaults.removeObject(forKey: Key.customOutputFolderPath)
        defaults.removeObject(forKey: Key.saveInSameFolderAsSource)
        defaults.removeObject(forKey: "lemonin.preferences.outputDestinationMode") // Clean up legacy key
        defaults.removeObject(forKey: Key.radialMenuStyle)
        defaults.removeObject(forKey: Key.recentConversions)
        defaults.removeObject(forKey: Key.allowedSourceBundleIDs)
        defaults.removeObject(forKey: Key.triggerKeybindConfig)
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

        // Reset file-based pipelines to defaults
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

/// Snapshot of user preferences for backup and restore.
public struct AppSettingsSnapshot: Codable, Sendable, Equatable {
    public var isSoundEffectsEnabled: Bool
    public var customOutputFolderPath: String?
    public var saveInSameFolderAsSource: Bool
    public var radialMenuStyle: RadialMenuStyle
    public var enabledSlices: [String: [TargetFormat]]
    public var allowedSourceBundleIDs: [String]
    public var triggerKeybindConfig: TriggerKeybindConfig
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
        self.backupTimestamp = backupTimestamp
        self.backupReason = backupReason
    }

    // Custom Decodable to support older backups containing outputDestinationMode
    private enum CodingKeys: String, CodingKey {
        case isSoundEffectsEnabled
        case customOutputFolderPath
        case saveInSameFolderAsSource
        case outputDestinationMode
        case radialMenuStyle
        case enabledSlices
        case allowedSourceBundleIDs
        case triggerKeybindConfig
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
        try container.encode(backupTimestamp, forKey: .backupTimestamp)
        try container.encode(backupReason, forKey: .backupReason)
    }
}
