import AppKit
import Foundation

/// Audio feedback manager for radial menu hover and conversion actions.
@MainActor
public final class SoundFeedback: Sendable {
    public static let shared = SoundFeedback()

    public let preferences: AppPreferences

    public init(preferences: AppPreferences = .shared) {
        self.preferences = preferences
    }

    /// Setting to toggle sound effects on or off.
    public var isSoundEnabled: Bool {
        get {
            preferences.isSoundEffectsEnabled
        }
        set {
            preferences.isSoundEffectsEnabled = newValue
        }
    }

    /// Plays a subtle click sound when the cursor hovers onto a new slice.
    public func playHoverSound() {
        guard isSoundEnabled else { return }
        NSSound(named: NSSound.Name("Pop"))?.play()
    }

    /// Plays a glass chime sound when an action/conversion completes successfully.
    public func playSuccessSound() {
        guard isSoundEnabled else { return }
        NSSound(named: NSSound.Name("Glass"))?.play()
    }
}
