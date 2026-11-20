import Foundation
import Combine

/// Manages recent conversion history items, MRU deduplication, pruning, and UserDefaults persistence.
@MainActor
public final class ConversionHistoryManager: ObservableObject {
    public static let shared = ConversionHistoryManager()

    nonisolated public static let defaultMaxItems: Int = 10

    public let maxItems: Int
    public let storageKey: String
    private let defaults: UserDefaults

    @Published public private(set) var items: [ConversionHistoryItem] = []

    public init(
        defaults: UserDefaults = .standard,
        maxItems: Int = ConversionHistoryManager.defaultMaxItems,
        storageKey: String = AppPreferences.Key.recentConversions
    ) {
        self.defaults = defaults
        self.maxItems = max(1, maxItems)
        self.storageKey = storageKey
        self.items = Self.load(from: defaults, key: storageKey, maxItems: self.maxItems)
    }

    /// Records a conversion using source and output URLs.
    public func record(
        sourceURL: URL,
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil
    ) {
        let item = ConversionHistoryItem(
            sourceURL: sourceURL,
            outputURL: outputURL,
            conversionKind: conversionKind
        )
        record(item)
    }

    /// Records a conversion using multiple source URLs or an explicit source name (e.g. ephemeral sources).
    public func record(
        sourceURLs: [URL],
        sourceName: String? = nil,
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil
    ) {
        let item = ConversionHistoryItem(
            sourceURLs: sourceURLs,
            sourceName: sourceName,
            outputURL: outputURL,
            conversionKind: conversionKind
        )
        record(item)
    }

    /// Records a conversion item, moving it to top if duplicate output URL exists, and capping to `maxItems`.
    public func record(_ item: ConversionHistoryItem) {
        var updated = items

        // Deduplicate by standardized output file URL path (MRU behavior)
        updated.removeAll { existing in
            existing.outputURL.standardizedFileURL.path == item.outputURL.standardizedFileURL.path
        }

        // Insert newest at index 0
        updated.insert(item, at: 0)

        // Prune to maximum capacity
        if updated.count > maxItems {
            updated = Array(updated.prefix(maxItems))
        }

        items = updated
        persist()
    }

    /// Clears all history items in memory and removes persisted key from UserDefaults.
    public func clear() {
        items = []
        defaults.removeObject(forKey: storageKey)
    }

    /// Reloads items from persistent storage.
    public func reload() {
        items = Self.load(from: defaults, key: storageKey, maxItems: maxItems)
    }

    // MARK: - Persistence

    private func persist() {
        do {
            let data = try JSONEncoder().encode(items)
            defaults.set(data, forKey: storageKey)
        } catch {
            print("⚠️ [Lemonin] Failed to encode conversion history: \(error.localizedDescription)")
        }
    }

    private static func load(from defaults: UserDefaults, key: String, maxItems: Int) -> [ConversionHistoryItem] {
        guard let data = defaults.data(forKey: key) else { return [] }
        do {
            let decoded = try JSONDecoder().decode([ConversionHistoryItem].self, from: data)
            return Array(decoded.prefix(maxItems))
        } catch {
            print("⚠️ [Lemonin] Failed to decode conversion history: \(error.localizedDescription)")
            return []
        }
    }
}
