import Foundation

/// Bitmask constants matching both `CGEventFlags` and `NSEvent.ModifierFlags` raw values,
/// including Darwin `IOLLEvent.h` device-dependent left/right modifier bits.
public enum ModifierFlagsMask {
    // Device-independent modifier masks
    public static let capsLock: UInt64 = 1 << 16
    public static let shift: UInt64 = 1 << 17
    public static let control: UInt64 = 1 << 18
    public static let option: UInt64 = 1 << 19
    public static let command: UInt64 = 1 << 20
    public static let function: UInt64 = 1 << 23

    // Device-dependent left/right modifier masks (from IOKit/hidsystem/IOLLEvent.h)
    public static let deviceLeftControl: UInt64 = 0x0000_0001
    public static let deviceLeftShift: UInt64 = 0x0000_0002
    public static let deviceRightShift: UInt64 = 0x0000_0004
    public static let deviceLeftCommand: UInt64 = 0x0000_0008
    public static let deviceRightCommand: UInt64 = 0x0000_0010
    public static let deviceLeftOption: UInt64 = 0x0000_0020
    public static let deviceRightOption: UInt64 = 0x0000_0040
    public static let deviceRightControl: UInt64 = 0x0000_2000
}

/// Identifies a single physical macOS keyboard key by its hardware virtual keycode (`CGKeyCode`).
public struct TriggerKey: Hashable, Codable, Sendable, Comparable {
    public let keyCode: UInt16

    public init(keyCode: UInt16) {
        self.keyCode = keyCode
    }

    // MARK: - Well-Known Hardware Virtual KeyCodes (Carbon HIToolbox Events.h)

    public static let leftShift = TriggerKey(keyCode: 0x38)       // 56
    public static let rightShift = TriggerKey(keyCode: 0x3C)      // 60
    public static let leftControl = TriggerKey(keyCode: 0x3B)     // 59
    public static let rightControl = TriggerKey(keyCode: 0x3E)    // 62
    public static let leftOption = TriggerKey(keyCode: 0x3A)      // 58
    public static let rightOption = TriggerKey(keyCode: 0x3D)     // 61
    public static let leftCommand = TriggerKey(keyCode: 0x37)     // 55
    public static let rightCommand = TriggerKey(keyCode: 0x36)    // 54
    public static let function = TriggerKey(keyCode: 0x3F)        // 63
    public static let capsLock = TriggerKey(keyCode: 0x39)        // 57

    public static let escape = TriggerKey(keyCode: 0x35)          // 53
    public static let tab = TriggerKey(keyCode: 0x30)             // 48
    public static let space = TriggerKey(keyCode: 0x31)           // 49
    public static let returnKey = TriggerKey(keyCode: 0x24)       // 36
    public static let keyA = TriggerKey(keyCode: 0x00)            // 0
    public static let keyQ = TriggerKey(keyCode: 0x0C)            // 12

    public static let holdableModifierKeyCodes: Set<UInt16> = [
        leftShift.keyCode, rightShift.keyCode,
        leftControl.keyCode, rightControl.keyCode,
        leftOption.keyCode, rightOption.keyCode,
        leftCommand.keyCode, rightCommand.keyCode,
        function.keyCode
    ]

    /// True for holdable modifier keys (⇧, ⌃, ⌥, ⌘, Fn). False for Caps Lock and regular keys.
    public var isModifier: Bool {
        Self.holdableModifierKeyCodes.contains(keyCode)
    }

    /// True if this keycode is Caps Lock.
    public var isCapsLock: Bool {
        keyCode == Self.capsLock.keyCode
    }

    /// Maps right-side modifier keycodes to their canonical (left-side) keycode for side-agnostic matching.
    public static func canonicalKeyCode(_ keyCode: UInt16) -> UInt16 {
        switch keyCode {
        case rightShift.keyCode: return leftShift.keyCode
        case rightControl.keyCode: return leftControl.keyCode
        case rightOption.keyCode: return leftOption.keyCode
        case rightCommand.keyCode: return leftCommand.keyCode
        default: return keyCode
        }
    }

    /// Canonical (side-agnostic) key representation.
    public var canonical: TriggerKey {
        TriggerKey(keyCode: Self.canonicalKeyCode(keyCode))
    }

    /// Normalizes this key according to the left/right modifier preference.
    public func normalized(distinguishLeftRight: Bool) -> TriggerKey {
        distinguishLeftRight ? self : canonical
    }

    /// Deterministic ordering for chip display: Fn, Control, Option, Shift, Command, then regular keys.
    public var sortPriority: Int {
        switch keyCode {
        case Self.function.keyCode: return 0
        case Self.leftControl.keyCode: return 1
        case Self.rightControl.keyCode: return 2
        case Self.leftOption.keyCode: return 3
        case Self.rightOption.keyCode: return 4
        case Self.leftShift.keyCode: return 5
        case Self.rightShift.keyCode: return 6
        case Self.leftCommand.keyCode: return 7
        case Self.rightCommand.keyCode: return 8
        default: return 100
        }
    }

    public static func < (lhs: TriggerKey, rhs: TriggerKey) -> Bool {
        if lhs.sortPriority != rhs.sortPriority {
            return lhs.sortPriority < rhs.sortPriority
        }
        let lhsLabel = lhs.displayName(distinguishLeftRight: true)
        let rhsLabel = rhs.displayName(distinguishLeftRight: true)
        if lhsLabel != rhsLabel {
            return lhsLabel < rhsLabel
        }
        return lhs.keyCode < rhs.keyCode
    }

    /// Human-readable label shown inside keycap chips.
    public func displayName(distinguishLeftRight: Bool) -> String {
        switch keyCode {
        case Self.leftControl.keyCode: return distinguishLeftRight ? "Left ⌃" : "⌃"
        case Self.rightControl.keyCode: return distinguishLeftRight ? "Right ⌃" : "⌃"
        case Self.leftOption.keyCode: return distinguishLeftRight ? "Left ⌥" : "⌥"
        case Self.rightOption.keyCode: return distinguishLeftRight ? "Right ⌥" : "⌥"
        case Self.leftShift.keyCode: return distinguishLeftRight ? "Left ⇧" : "⇧"
        case Self.rightShift.keyCode: return distinguishLeftRight ? "Right ⇧" : "⇧"
        case Self.leftCommand.keyCode: return distinguishLeftRight ? "Left ⌘" : "⌘"
        case Self.rightCommand.keyCode: return distinguishLeftRight ? "Right ⌘" : "⌘"
        case Self.function.keyCode: return "Fn"
        case Self.capsLock.keyCode: return "Caps Lock"
        default:
            return Self.nonModifierKeyLabels[keyCode] ?? "Key \(keyCode)"
        }
    }

    private static let nonModifierKeyLabels: [UInt16: String] = [
        // Letters (ANSI)
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H",
        0x05: "G", 0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V",
        0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R",
        0x10: "Y", 0x11: "T", 0x1F: "O", 0x20: "U", 0x22: "I",
        0x23: "P", 0x25: "L", 0x26: "J", 0x28: "K", 0x2D: "N",
        0x2E: "M",

        // Numbers & Symbols (ANSI)
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5",
        0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9", 0x1D: "0",
        0x18: "=", 0x1B: "-", 0x1E: "]", 0x21: "[", 0x27: "'",
        0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2F: ".",
        0x32: "`", 0x0A: "§",

        // Navigation & Editing
        0x24: "Return", 0x30: "Tab", 0x31: "Space", 0x33: "Delete",
        0x35: "Esc", 0x72: "Help", 0x73: "Home", 0x74: "PgUp",
        0x75: "Fwd Del", 0x77: "End", 0x79: "PgDn",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",

        // Function Keys
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8",
        0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16",
        0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",

        // Keypad
        0x52: "Num 0", 0x53: "Num 1", 0x54: "Num 2", 0x55: "Num 3",
        0x56: "Num 4", 0x57: "Num 5", 0x58: "Num 6", 0x59: "Num 7",
        0x5B: "Num 8", 0x5C: "Num 9", 0x41: "Num .", 0x43: "Num *",
        0x45: "Num +", 0x47: "Num Clear", 0x4B: "Num /",
        0x4C: "Num Enter", 0x4E: "Num -", 0x51: "Num =",

        // JIS / Media / Special
        0x5D: "¥", 0x5E: "_", 0x5F: "Num ,", 0x66: "Eisu", 0x68: "Kana",
        0x6E: "Menu", 0x48: "Vol Up", 0x49: "Vol Down", 0x4A: "Mute"
    ]
}

/// A validated set of 1–4 keys that must be held simultaneously to trigger the lemon radial overlay.
public struct TriggerCombo: Codable, Sendable, Equatable {
    public static let minKeyCount = 1
    public static let maxKeyCount = 4

    public let keys: [TriggerKey]

    public init(keys: [TriggerKey]) {
        var unique: [TriggerKey] = []
        var seen: Set<TriggerKey> = []
        for key in keys {
            if seen.insert(key).inserted {
                unique.append(key)
            }
        }
        self.keys = unique.sorted()
    }

    private enum CodingKeys: String, CodingKey {
        case keys
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKeys = try container.decode([TriggerKey].self, forKey: .keys)
        self.init(keys: decodedKeys)
    }

    public var keyCodes: Set<UInt16> {
        Set(keys.map(\.keyCode))
    }

    /// Deduplicated, deterministically sorted keys taking the left/right modifier preference into account.
    public func normalizedKeys(distinguishLeftRight: Bool) -> [TriggerKey] {
        var seen: Set<TriggerKey> = []
        var result: [TriggerKey] = []
        for key in keys {
            let norm = key.normalized(distinguishLeftRight: distinguishLeftRight)
            if seen.insert(norm).inserted {
                result.append(norm)
            }
        }
        return result.sorted()
    }

    /// Keycodes used for exact-set matching under the given left/right modifier preference.
    public func normalizedKeyCodes(distinguishLeftRight: Bool) -> Set<UInt16> {
        Set(normalizedKeys(distinguishLeftRight: distinguishLeftRight).map(\.keyCode))
    }

    /// Non-modifier hardware keycodes included in this combo (these are suppressed during active drags).
    public var nonModifierKeyCodes: Set<UInt16> {
        Set(keys.filter { !$0.isModifier }.map(\.keyCode))
    }

    public var containsNonModifierKey: Bool {
        !nonModifierKeyCodes.isEmpty
    }

    public func chipLabels(distinguishLeftRight: Bool) -> [String] {
        normalizedKeys(distinguishLeftRight: distinguishLeftRight)
            .map { $0.displayName(distinguishLeftRight: distinguishLeftRight) }
    }

    public func displayString(distinguishLeftRight: Bool) -> String {
        chipLabels(distinguishLeftRight: distinguishLeftRight).joined(separator: " + ")
    }
}

/// Validation errors returned when a candidate trigger keybind is invalid or unsafe.
public enum TriggerComboValidationError: Error, LocalizedError, Equatable, Sendable {
    case empty
    case tooManyKeys(max: Int)
    case unsupportedKey(String)
    case reservedCombo(reason: String)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "Hold at least 1 key to set a custom keybind."
        case .tooManyKeys(let max):
            return "Choose at most \(max) keys for a trigger keybind."
        case .unsupportedKey(let name):
            return "\(name) cannot be used as a hold-to-trigger key."
        case .reservedCombo(let reason):
            return reason
        }
    }
}

/// Validates candidate trigger combos against size limits and blocked system shortcuts.
public enum TriggerComboValidator {
    public static func validate(
        _ rawKeys: [TriggerKey],
        distinguishLeftRight: Bool
    ) -> Result<TriggerCombo, TriggerComboValidationError> {
        if rawKeys.contains(where: \.isCapsLock) {
            return .failure(.unsupportedKey("Caps Lock"))
        }

        // Preserve exact physical keycodes while deduplicating under the active mode.
        var seenNormalized: Set<TriggerKey> = []
        var preservedKeys: [TriggerKey] = []
        for key in rawKeys.sorted() {
            let norm = key.normalized(distinguishLeftRight: distinguishLeftRight)
            if seenNormalized.insert(norm).inserted {
                preservedKeys.append(key)
            }
        }

        guard !preservedKeys.isEmpty else {
            return .failure(.empty)
        }

        guard preservedKeys.count <= TriggerCombo.maxKeyCount else {
            return .failure(.tooManyKeys(max: TriggerCombo.maxKeyCount))
        }

        // Block risky system combos regardless of left/right modifier mode.
        // Note: keyQ (0x0C) corresponds to physical ANSI US-QWERTY Q.
        let canonicalCodes = Set(preservedKeys.map { TriggerKey.canonicalKeyCode($0.keyCode) })
        if canonicalCodes.contains(TriggerKey.escape.keyCode) {
            return .failure(.reservedCombo(reason: "Escape is reserved by macOS to cancel drags and key capture."))
        }
        if canonicalCodes == [TriggerKey.leftCommand.keyCode] {
            return .failure(.reservedCombo(reason: "⌘ alone conflicts with macOS drag-to-move semantics."))
        }
        if canonicalCodes == [TriggerKey.leftOption.keyCode, TriggerKey.leftCommand.keyCode] {
            return .failure(.reservedCombo(reason: "⌥ + ⌘ conflicts with macOS drag-to-alias semantics."))
        }
        if canonicalCodes == [TriggerKey.leftCommand.keyCode, TriggerKey.keyQ.keyCode] {
            return .failure(.reservedCombo(reason: "⌘ + Q is reserved by macOS to quit applications."))
        }
        if canonicalCodes == [TriggerKey.leftCommand.keyCode, TriggerKey.tab.keyCode] {
            return .failure(.reservedCombo(reason: "⌘ + Tab is reserved by macOS for App Switcher."))
        }

        return .success(TriggerCombo(keys: preservedKeys))
    }
}

/// Which trigger mechanism is currently active. Only one may be active at a time.
public enum TriggerMode: String, Codable, Sendable, Equatable, CaseIterable {
    case defaultShift
    case custom
}

/// Persisted user configuration for the radial overlay trigger keybind.
public struct TriggerKeybindConfig: Codable, Sendable, Equatable {
    public var mode: TriggerMode
    public var customCombo: TriggerCombo?
    public var distinguishLeftRightModifiers: Bool

    public static let defaultShift = TriggerKeybindConfig(
        mode: .defaultShift,
        customCombo: nil,
        distinguishLeftRightModifiers: false
    )

    public init(
        mode: TriggerMode = .defaultShift,
        customCombo: TriggerCombo? = nil,
        distinguishLeftRightModifiers: Bool = false
    ) {
        self.distinguishLeftRightModifiers = distinguishLeftRightModifiers
        if let combo = customCombo,
           case .success(let validatedCombo) = TriggerComboValidator.validate(combo.keys, distinguishLeftRight: distinguishLeftRightModifiers) {
            // Preserve the recorded physical keys non-destructively (up to maxKeyCount) so toggling
            // distinguishLeftRightModifiers back and forth never drops dual-side modifiers (e.g. Left ⇧ + Right ⇧),
            // while never persisting >maxKeyCount raw keys that would break when switching to distinguish mode.
            let rawCombo = TriggerCombo(keys: combo.keys)
            self.customCombo = rawCombo.keys.count <= TriggerCombo.maxKeyCount ? rawCombo : validatedCombo
            self.mode = mode
        } else {
            self.customCombo = nil
            self.mode = .defaultShift
        }
    }

    /// True only when custom mode is selected AND a valid custom combo is present.
    public var isCustomActive: Bool {
        mode == .custom && customCombo != nil
    }

    public var activeChipLabels: [String] {
        if isCustomActive, let combo = customCombo {
            return combo.chipLabels(distinguishLeftRight: distinguishLeftRightModifiers)
        }
        return ["⇧ Shift"]
    }

    public var activeDisplayString: String {
        if isCustomActive, let combo = customCombo {
            return combo.displayString(distinguishLeftRight: distinguishLeftRightModifiers)
        }
        return "⇧ Shift"
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case customCombo
        case distinguishLeftRightModifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMode = try container.decodeIfPresent(TriggerMode.self, forKey: .mode) ?? .defaultShift
        let decodedCombo = try container.decodeIfPresent(TriggerCombo.self, forKey: .customCombo)
        let decodedDistinguish = try container.decodeIfPresent(Bool.self, forKey: .distinguishLeftRightModifiers) ?? false
        self.init(
            mode: decodedMode,
            customCombo: decodedCombo,
            distinguishLeftRightModifiers: decodedDistinguish
        )
    }
}

/// Tracks physically held keyboard keys and evaluates exact-set trigger matching
/// plus drag-scoped non-modifier key suppression with balanced keyUp tracking.
public struct TriggerKeyMatcher: Sendable {
    public private(set) var pressedKeyCodes: Set<UInt16> = []

    public init() {}

    public mutating func reset() {
        pressedKeyCodes.removeAll()
    }

    /// Reconciles modifier keys against a raw `CGEventFlags`/`NSEvent.ModifierFlags` mask.
    /// Uses device-dependent left/right masks when present, and self-heals released modifiers.
    public mutating func reconcileModifiers(flagsRawValue: UInt64, changedModifierKeyCode: UInt16? = nil) {
        reconcileModifierPair(
            flagsRawValue: flagsRawValue,
            coarseMask: ModifierFlagsMask.shift,
            leftKeyCode: TriggerKey.leftShift.keyCode,
            leftDeviceMask: ModifierFlagsMask.deviceLeftShift,
            rightKeyCode: TriggerKey.rightShift.keyCode,
            rightDeviceMask: ModifierFlagsMask.deviceRightShift,
            changedKeyCode: changedModifierKeyCode
        )
        reconcileModifierPair(
            flagsRawValue: flagsRawValue,
            coarseMask: ModifierFlagsMask.control,
            leftKeyCode: TriggerKey.leftControl.keyCode,
            leftDeviceMask: ModifierFlagsMask.deviceLeftControl,
            rightKeyCode: TriggerKey.rightControl.keyCode,
            rightDeviceMask: ModifierFlagsMask.deviceRightControl,
            changedKeyCode: changedModifierKeyCode
        )
        reconcileModifierPair(
            flagsRawValue: flagsRawValue,
            coarseMask: ModifierFlagsMask.option,
            leftKeyCode: TriggerKey.leftOption.keyCode,
            leftDeviceMask: ModifierFlagsMask.deviceLeftOption,
            rightKeyCode: TriggerKey.rightOption.keyCode,
            rightDeviceMask: ModifierFlagsMask.deviceRightOption,
            changedKeyCode: changedModifierKeyCode
        )
        reconcileModifierPair(
            flagsRawValue: flagsRawValue,
            coarseMask: ModifierFlagsMask.command,
            leftKeyCode: TriggerKey.leftCommand.keyCode,
            leftDeviceMask: ModifierFlagsMask.deviceLeftCommand,
            rightKeyCode: TriggerKey.rightCommand.keyCode,
            rightDeviceMask: ModifierFlagsMask.deviceRightCommand,
            changedKeyCode: changedModifierKeyCode
        )

        // Fn (kVK_Function = 63): macOS also sets maskSecondaryFn on F-keys and arrow keys,
        // so only mark Fn down on an explicit flagsChanged for keyCode 63, while always clearing
        // Fn whenever maskSecondaryFn drops to 0. If an arrow/F-key keeps maskSecondaryFn == 1
        // while the user releases physical Fn, toggle Fn off instead of re-inserting it.
        let fnFlagActive = (flagsRawValue & ModifierFlagsMask.function) != 0
        if !fnFlagActive {
            pressedKeyCodes.remove(TriggerKey.function.keyCode)
        } else if changedModifierKeyCode == TriggerKey.function.keyCode {
            let hasOtherNonModifierHeld = pressedKeyCodes.contains { !TriggerKey.holdableModifierKeyCodes.contains($0) }
            if pressedKeyCodes.contains(TriggerKey.function.keyCode) && hasOtherNonModifierHeld {
                pressedKeyCodes.remove(TriggerKey.function.keyCode)
            } else {
                pressedKeyCodes.insert(TriggerKey.function.keyCode)
            }
        }
    }

    public mutating func handleFlagsChanged(keyCode: UInt16, flagsRawValue: UInt64) {
        // Caps Lock is ignored so toggling Caps Lock never breaks exact-set matching.
        if keyCode == TriggerKey.capsLock.keyCode {
            reconcileModifiers(flagsRawValue: flagsRawValue, changedModifierKeyCode: nil)
            return
        }
        reconcileModifiers(flagsRawValue: flagsRawValue, changedModifierKeyCode: keyCode)
    }

    public mutating func handleKeyDown(keyCode: UInt16, flagsRawValue: UInt64) {
        reconcileModifiers(flagsRawValue: flagsRawValue, changedModifierKeyCode: nil)
        guard keyCode != TriggerKey.capsLock.keyCode,
              !TriggerKey.holdableModifierKeyCodes.contains(keyCode) else {
            return
        }
        pressedKeyCodes.insert(keyCode)
    }

    public mutating func handleKeyUp(keyCode: UInt16, flagsRawValue: UInt64) {
        reconcileModifiers(flagsRawValue: flagsRawValue, changedModifierKeyCode: nil)
        pressedKeyCodes.remove(keyCode)
    }

    /// Removes any tracked non-modifier keys that the OS HID state reports as physically released (prevents stuck keys).
    /// Modifier keys are intentionally excluded because macOS `CGEventSource.keyState(.hidSystemState, key:)`
    /// reports `false` for right-side modifiers (60/61/62/54) and Globe/`Fn` (63) even while physically held.
    public mutating func pruneReleasedKeys(isKeyDown: (UInt16) -> Bool) {
        guard !pressedKeyCodes.isEmpty else { return }
        pressedKeyCodes = pressedKeyCodes.filter { keyCode in
            if TriggerKey.holdableModifierKeyCodes.contains(keyCode) {
                return true
            }
            return isKeyDown(keyCode)
        }
    }

    /// Removes tracked modifier keys whose coarse OS flag bit (`shift`, `control`, `option`, `command`, `function`)
    /// is currently `0`. Never inserts keys, so held left/right modifiers and active `Fn` remain untouched while
    /// ghost modifiers stuck after Lock Screen, Secure Input, or sleep/wake self-heal cleanly.
    public mutating func pruneReleasedModifiers(coarseFlagsRawValue: UInt64) {
        if (coarseFlagsRawValue & ModifierFlagsMask.shift) == 0 {
            pressedKeyCodes.remove(TriggerKey.leftShift.keyCode)
            pressedKeyCodes.remove(TriggerKey.rightShift.keyCode)
        }
        if (coarseFlagsRawValue & ModifierFlagsMask.control) == 0 {
            pressedKeyCodes.remove(TriggerKey.leftControl.keyCode)
            pressedKeyCodes.remove(TriggerKey.rightControl.keyCode)
        }
        if (coarseFlagsRawValue & ModifierFlagsMask.option) == 0 {
            pressedKeyCodes.remove(TriggerKey.leftOption.keyCode)
            pressedKeyCodes.remove(TriggerKey.rightOption.keyCode)
        }
        if (coarseFlagsRawValue & ModifierFlagsMask.command) == 0 {
            pressedKeyCodes.remove(TriggerKey.leftCommand.keyCode)
            pressedKeyCodes.remove(TriggerKey.rightCommand.keyCode)
        }
        if (coarseFlagsRawValue & ModifierFlagsMask.function) == 0 {
            pressedKeyCodes.remove(TriggerKey.function.keyCode)
        }
    }

    /// Evaluates whether the current held keys satisfy `config`.
    /// - Default Shift mode: triggers whenever Left or Right Shift is held.
    /// - Custom mode: exact-set match — all combo keys held and nothing else, in any press order.
    public func isTriggered(for config: TriggerKeybindConfig) -> Bool {
        guard config.isCustomActive, let combo = config.customCombo else {
            return pressedKeyCodes.contains(TriggerKey.leftShift.keyCode)
                || pressedKeyCodes.contains(TriggerKey.rightShift.keyCode)
        }

        let distinguish = config.distinguishLeftRightModifiers
        let expected = combo.normalizedKeyCodes(distinguishLeftRight: distinguish)
        guard !expected.isEmpty else { return false }

        let actual: Set<UInt16>
        if distinguish {
            actual = pressedKeyCodes
        } else {
            actual = Set(pressedKeyCodes.map(TriggerKey.canonicalKeyCode))
        }
        return actual == expected
    }

    /// Determines whether a non-modifier `keyDown`/`keyUp` event should be suppressed by the `CGEventTap`.
    /// - Outside a drag: never suppresses fresh `keyDown`, suppresses autorepeat only if the initial `keyDown`
    ///   was suppressed during the just-ended drag, and suppresses `keyUp` only if its matching `keyDown`
    ///   was previously suppressed (to keep downstream apps' key state balanced).
    /// - During a drag: suppresses `keyDown` (including autorepeat) and matching `keyUp` for non-modifier keys
    ///   belonging to the active custom combo.
    public static func shouldSuppressNonModifierKey(
        keyCode: UInt16,
        isKeyDown: Bool,
        isAutorepeat: Bool,
        isDragActive: Bool,
        config: TriggerKeybindConfig,
        suppressedKeyCodes: inout Set<UInt16>
    ) -> Bool {
        guard !TriggerKey.holdableModifierKeyCodes.contains(keyCode),
              keyCode != TriggerKey.capsLock.keyCode else {
            return false
        }

        if !isKeyDown {
            // Only swallow keyUp if we previously swallowed its matching keyDown.
            return suppressedKeyCodes.remove(keyCode) != nil
        }

        // If the initial keyDown was suppressed during a drag and the user is still holding the key
        // right after dropping (isDragActive == false), keep suppressing autorepeat until keyUp.
        if isAutorepeat && suppressedKeyCodes.contains(keyCode) {
            return true
        }

        guard isDragActive,
              config.isCustomActive,
              let combo = config.customCombo,
              combo.nonModifierKeyCodes.contains(keyCode) else {
            // Fresh unsuppressed keyDown self-heals any stale suppressedKeyCodes entry from a missed keyUp.
            if !isAutorepeat {
                suppressedKeyCodes.remove(keyCode)
            }
            return false
        }

        if isAutorepeat {
            // Suppress autorepeat during drag even if the initial keyDown happened before dragging
            // (autorepeat does not alter balanced keyUp delivery).
            return true
        }

        suppressedKeyCodes.insert(keyCode)
        return true
    }

    private mutating func reconcileModifierPair(
        flagsRawValue: UInt64,
        coarseMask: UInt64,
        leftKeyCode: UInt16,
        leftDeviceMask: UInt64,
        rightKeyCode: UInt16,
        rightDeviceMask: UInt64,
        changedKeyCode: UInt16?
    ) {
        let coarseActive = (flagsRawValue & coarseMask) != 0
        guard coarseActive else {
            pressedKeyCodes.remove(leftKeyCode)
            pressedKeyCodes.remove(rightKeyCode)
            return
        }

        let leftDeviceActive = (flagsRawValue & leftDeviceMask) != 0
        let rightDeviceActive = (flagsRawValue & rightDeviceMask) != 0

        if leftDeviceActive || rightDeviceActive {
            if leftDeviceActive {
                pressedKeyCodes.insert(leftKeyCode)
            } else {
                pressedKeyCodes.remove(leftKeyCode)
            }
            if rightDeviceActive {
                pressedKeyCodes.insert(rightKeyCode)
            } else {
                pressedKeyCodes.remove(rightKeyCode)
            }
        } else {
            // Synthetic / virtual events with coarse modifier flags only (no device side bits).
            if changedKeyCode == leftKeyCode {
                if pressedKeyCodes.contains(leftKeyCode) && pressedKeyCodes.contains(rightKeyCode) {
                    pressedKeyCodes.remove(leftKeyCode)
                } else {
                    pressedKeyCodes.insert(leftKeyCode)
                }
            } else if changedKeyCode == rightKeyCode {
                if pressedKeyCodes.contains(rightKeyCode) && pressedKeyCodes.contains(leftKeyCode) {
                    pressedKeyCodes.remove(rightKeyCode)
                } else {
                    pressedKeyCodes.insert(rightKeyCode)
                }
            } else if !pressedKeyCodes.contains(leftKeyCode) && !pressedKeyCodes.contains(rightKeyCode) {
                pressedKeyCodes.insert(leftKeyCode)
            }
        }
    }
}

/// Outcome produced by `TriggerComboRecorder` as the user presses and releases keys.
public enum TriggerRecordEvent: Equatable, Sendable {
    case inProgress(liveKeys: [TriggerKey])
    case committed(TriggerCombo)
    case cancelled
    case invalid(TriggerComboValidationError)
    case ignored
}

/// Pure state machine for click-Record → hold keys → save-on-release combo recording.
public struct TriggerComboRecorder: Sendable {
    public private(set) var isRecording: Bool = false
    public private(set) var distinguishLeftRight: Bool = false
    public private(set) var lastError: TriggerComboValidationError?

    private var matcher = TriggerKeyMatcher()
    private var peakKeys: [TriggerKey] = []
    private var sawKeyPress: Bool = false

    public init() {}

    /// Live preview keys for the current chord (shows peak chord steadily while fingers release).
    public var previewKeys: [TriggerKey] {
        var seen: Set<TriggerKey> = []
        var result: [TriggerKey] = []
        for key in peakKeys.sorted() {
            let norm = key.normalized(distinguishLeftRight: distinguishLeftRight)
            if seen.insert(norm).inserted {
                result.append(norm)
            }
        }
        return result.sorted()
    }

    public mutating func start(distinguishLeftRight: Bool) {
        self.isRecording = true
        self.distinguishLeftRight = distinguishLeftRight
        self.matcher.reset()
        self.peakKeys.removeAll()
        self.sawKeyPress = false
        self.lastError = nil
    }

    public mutating func cancel() {
        self.isRecording = false
        self.matcher.reset()
        self.peakKeys.removeAll()
        self.sawKeyPress = false
        self.lastError = nil
    }

    public mutating func handleKeyDown(
        keyCode: UInt16,
        flagsRawValue: UInt64,
        isAutorepeat: Bool = false,
        isKeyDown: ((UInt16) -> Bool)? = nil
    ) -> TriggerRecordEvent {
        guard isRecording else { return .ignored }
        guard !isAutorepeat else { return .ignored }

        if keyCode == TriggerKey.capsLock.keyCode {
            return invalidateCurrentChord(with: .unsupportedKey("Caps Lock"))
        }

        if let isKeyDown {
            matcher.pruneReleasedKeys(isKeyDown: isKeyDown)
        }
        matcher.reconcileModifiers(flagsRawValue: flagsRawValue)

        // Pressing Esc with no other keys held cancels recording.
        if keyCode == TriggerKey.escape.keyCode && matcher.pressedKeyCodes.isEmpty {
            cancel()
            return .cancelled
        }

        lastError = nil
        matcher.handleKeyDown(keyCode: keyCode, flagsRawValue: flagsRawValue)
        sawKeyPress = true
        peakKeys = matcher.pressedKeyCodes.map { TriggerKey(keyCode: $0) }.sorted()
        return .inProgress(liveKeys: previewKeys)
    }

    public mutating func handleKeyUp(keyCode: UInt16, flagsRawValue: UInt64) -> TriggerRecordEvent {
        guard isRecording else { return .ignored }

        matcher.handleKeyUp(keyCode: keyCode, flagsRawValue: flagsRawValue)
        guard sawKeyPress else { return .ignored }

        if matcher.pressedKeyCodes.isEmpty {
            return finalizeChord()
        }
        return .inProgress(liveKeys: previewKeys)
    }

    public mutating func handleFlagsChanged(keyCode: UInt16, flagsRawValue: UInt64) -> TriggerRecordEvent {
        guard isRecording else { return .ignored }

        if keyCode == TriggerKey.capsLock.keyCode {
            return invalidateCurrentChord(with: .unsupportedKey("Caps Lock"))
        }

        let previous = matcher.pressedKeyCodes
        matcher.handleFlagsChanged(keyCode: keyCode, flagsRawValue: flagsRawValue)
        let current = matcher.pressedKeyCodes

        let addedKeys = current.subtracting(previous)
        if !addedKeys.isEmpty {
            lastError = nil
            sawKeyPress = true
            peakKeys = current.map { TriggerKey(keyCode: $0) }.sorted()
            return .inProgress(liveKeys: previewKeys)
        }

        guard sawKeyPress else { return .ignored }

        if current.isEmpty {
            return finalizeChord()
        }
        return .inProgress(liveKeys: previewKeys)
    }

    private mutating func invalidateCurrentChord(with error: TriggerComboValidationError) -> TriggerRecordEvent {
        peakKeys.removeAll()
        sawKeyPress = false
        lastError = error
        return .invalid(error)
    }

    private mutating func finalizeChord() -> TriggerRecordEvent {
        let candidate = peakKeys
        peakKeys.removeAll()
        sawKeyPress = false

        switch TriggerComboValidator.validate(candidate, distinguishLeftRight: distinguishLeftRight) {
        case .success(let combo):
            isRecording = false
            lastError = nil
            return .committed(combo)
        case .failure(let error):
            // Keep recording active so the user can immediately press a valid combo or Esc to cancel.
            lastError = error
            return .invalid(error)
        }
    }
}
