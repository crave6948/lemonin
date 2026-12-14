import Foundation
import Combine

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

    public func record(_ item: ConversionHistoryItem) {
        var updated = items

        let newKey = item.outputURL.isFileURL
            ? item.outputURL.standardizedFileURL.path
            : item.outputURL.absoluteString
        updated.removeAll { existing in
            let existingKey = existing.outputURL.isFileURL
                ? existing.outputURL.standardizedFileURL.path
                : existing.outputURL.absoluteString
            return existingKey == newKey
        }

        updated.insert(item, at: 0)

        if updated.count > maxItems {
            updated = Array(updated.prefix(maxItems))
        }

        items = updated
        persist()
    }

    public func clear() {
        items = []
        defaults.removeObject(forKey: storageKey)
    }

    public func reload() {
        items = Self.load(from: defaults, key: storageKey, maxItems: maxItems)
    }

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
