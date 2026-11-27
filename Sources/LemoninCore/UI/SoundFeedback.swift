import AppKit
import Foundation

@MainActor
public final class SoundFeedback: Sendable {
    public static let shared = SoundFeedback()

    public let preferences: AppPreferences

    public init(preferences: AppPreferences = .shared) {
        self.preferences = preferences
    }

    public var isSoundEnabled: Bool {
        get {
            preferences.isSoundEffectsEnabled
        }
        set {
            preferences.isSoundEffectsEnabled = newValue
        }
    }

    public func playHoverSound() {
        guard isSoundEnabled else { return }
        NSSound(named: NSSound.Name("Pop"))?.play()
    }

    public func playSuccessSound() {
        guard isSoundEnabled else { return }
        NSSound(named: NSSound.Name("Glass"))?.play()
    }
}
