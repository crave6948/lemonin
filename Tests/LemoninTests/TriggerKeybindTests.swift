import Foundation
import LemoninCore

struct TriggerKeybindTests {
    static func runAll() throws {
        print("  Running TriggerKeybindTests...")
        testValidationLimitsAndReservedCombos()
        testChipOrderingAndLeftRightLabels()
        testDefaultShiftMatching()
        testCustomExactSetAnyOrderMatching()
        testLeftRightModifierAgnosticVsDistinguish()
        testSimultaneousLeftAndRightModifierRelease()
        testCapsLockAndFnSecondaryFlagEdgeCases()
        testStuckKeyPruning()
        testNonModifierSuppressionAndBalancedKeyUp()
        testRecorderPeakChordCancelAndValidation()
        try testConfigEncodingAndInvariantEnforcement()
        print("  ✔ TriggerKeybindTests passed.")
    }

    private static func testValidationLimitsAndReservedCombos() {
        if case .failure(.empty) = TriggerComboValidator.validate([], distinguishLeftRight: false) {
        } else {
            assertionFailure("Empty combo must fail with .empty")
        }

        let f1 = TriggerKey(keyCode: 0x7A)
        let key1 = TriggerKey(keyCode: 0x12)
        for keys in [
            [TriggerKey.keyA],
            [f1],
            [TriggerKey.leftControl, TriggerKey.leftOption],
            [TriggerKey.leftControl, TriggerKey.leftOption, TriggerKey.keyA],
            [TriggerKey.function, TriggerKey.leftControl, TriggerKey.leftOption, key1]
        ] {
            if case .success(let combo) = TriggerComboValidator.validate(keys, distinguishLeftRight: false) {
                assert(combo.keys.count == keys.count, "Valid combo must preserve count")
            } else {
                assertionFailure("Expected valid combo for keys \(keys)")
            }
        }

        let fiveKeys = [
            TriggerKey.leftControl,
            TriggerKey.leftOption,
            TriggerKey.leftShift,
            TriggerKey.leftCommand,
            TriggerKey.keyA
        ]
        if case .failure(.tooManyKeys(let max)) = TriggerComboValidator.validate(fiveKeys, distinguishLeftRight: false) {
            assert(max == 4, "Max keys must be 4")
        } else {
            assertionFailure("5 distinct keys must fail with .tooManyKeys")
        }

        if case .failure(.unsupportedKey) = TriggerComboValidator.validate([TriggerKey.capsLock], distinguishLeftRight: false) {
        } else {
            assertionFailure("Caps Lock alone must fail with .unsupportedKey")
        }
        if case .failure(.unsupportedKey) = TriggerComboValidator.validate([TriggerKey.capsLock, TriggerKey.keyA], distinguishLeftRight: true) {
        } else {
            assertionFailure("Combo containing Caps Lock must fail with .unsupportedKey")
        }

        if case .failure(.reservedCombo) = TriggerComboValidator.validate([TriggerKey.escape], distinguishLeftRight: false) {
        } else {
            assertionFailure("Esc alone must be blocked")
        }
        if case .failure(.reservedCombo) = TriggerComboValidator.validate([TriggerKey.leftControl, TriggerKey.escape], distinguishLeftRight: false) {
        } else {
            assertionFailure("Ctrl + Esc must be blocked so Esc always cancels drags")
        }

        for cmd in [TriggerKey.leftCommand, TriggerKey.rightCommand] {
            for distinguish in [false, true] {
                if case .failure(.reservedCombo) = TriggerComboValidator.validate([cmd], distinguishLeftRight: distinguish) {
                } else {
                    assertionFailure("Cmd alone (\(cmd), distinguish=\(distinguish)) must be blocked")
                }
                if case .failure(.reservedCombo) = TriggerComboValidator.validate([TriggerKey.leftOption, cmd], distinguishLeftRight: distinguish) {
                } else {
                    assertionFailure("Opt+Cmd (\(cmd), distinguish=\(distinguish)) must be blocked")
                }
            }
        }

        for cmd in [TriggerKey.leftCommand, TriggerKey.rightCommand] {
            for distinguish in [false, true] {
                if case .failure(.reservedCombo) = TriggerComboValidator.validate([cmd, TriggerKey.keyQ], distinguishLeftRight: distinguish) {
                } else {
                    assertionFailure("Cmd+Q (\(cmd), distinguish=\(distinguish)) must be blocked")
                }

                if case .failure(.reservedCombo) = TriggerComboValidator.validate([cmd, TriggerKey.tab], distinguishLeftRight: distinguish) {
                } else {
                    assertionFailure("Cmd+Tab (\(cmd), distinguish=\(distinguish)) must be blocked")
                }
            }
        }

        if case .success = TriggerComboValidator.validate([TriggerKey.leftCommand, TriggerKey.leftOption, TriggerKey.keyQ], distinguishLeftRight: false) {
        } else {
            assertionFailure("Cmd+Opt+Q should be allowed")
        }
    }

    private static func testChipOrderingAndLeftRightLabels() {
        let combo = TriggerCombo(keys: [TriggerKey.keyA, TriggerKey.rightOption, TriggerKey.leftControl])

        assert(
            combo.chipLabels(distinguishLeftRight: false) == ["⌃", "⌥", "A"],
            "Agnostic chips must order modifiers before regular keys: got \(combo.chipLabels(distinguishLeftRight: false))"
        )
        assert(
            combo.displayString(distinguishLeftRight: false) == "⌃ + ⌥ + A",
            "Agnostic display string must join with ' + '"
        )
        assert(
            combo.chipLabels(distinguishLeftRight: true) == ["Left ⌃", "Right ⌥", "A"],
            "Distinguish chips must show Left/Right labels: got \(combo.chipLabels(distinguishLeftRight: true))"
        )

        let fnAndF12 = TriggerCombo(keys: [TriggerKey(keyCode: 0x6F), TriggerKey.function])
        assert(fnAndF12.chipLabels(distinguishLeftRight: true) == ["Fn", "F12"], "Fn + F12 chips must match")

        let bothShifts = TriggerCombo(keys: [TriggerKey.rightShift, TriggerKey.leftShift])
        assert(bothShifts.chipLabels(distinguishLeftRight: false) == ["⇧"], "Agnostic mode must deduplicate L+R shift")
        assert(bothShifts.chipLabels(distinguishLeftRight: true) == ["Left ⇧", "Right ⇧"], "Distinguish mode must keep both L+R shift")
    }

    private static func testDefaultShiftMatching() {
        var matcher = TriggerKeyMatcher()
        let config = TriggerKeybindConfig.defaultShift

        assert(!matcher.isTriggered(for: config), "Idle matcher must not trigger")

        matcher.handleFlagsChanged(
            keyCode: TriggerKey.leftShift.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceLeftShift
        )
        assert(matcher.isTriggered(for: config), "Left Shift must trigger defaultShift")

        matcher.handleFlagsChanged(
            keyCode: TriggerKey.leftOption.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceLeftShift | ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption
        )
        assert(matcher.isTriggered(for: config), "Default Shift remains active while Shift is held")

        matcher.handleFlagsChanged(
            keyCode: TriggerKey.leftShift.keyCode,
            flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption
        )
        assert(!matcher.isTriggered(for: config), "Releasing Shift must deactivate defaultShift")

        matcher.handleFlagsChanged(
            keyCode: TriggerKey.rightShift.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift
        )
        assert(matcher.isTriggered(for: config), "Right Shift must trigger defaultShift")
    }

    private static func testCustomExactSetAnyOrderMatching() {
        let combo = TriggerCombo(keys: [TriggerKey.leftControl, TriggerKey.leftOption, TriggerKey.keyA])
        let config = TriggerKeybindConfig(mode: .custom, customCombo: combo, distinguishLeftRightModifiers: false)

        var matcher = TriggerKeyMatcher()
        matcher.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        assert(!matcher.isTriggered(for: config), "Partial combo (Ctrl) must not trigger")

        matcher.handleFlagsChanged(keyCode: TriggerKey.leftOption.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption)
        assert(!matcher.isTriggered(for: config), "Partial combo (Ctrl+Opt) must not trigger")

        matcher.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption)
        assert(matcher.isTriggered(for: config), "Exact set (Ctrl+Opt+A) must trigger")

        matcher.handleKeyDown(keyCode: 0x0B, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption)
        assert(!matcher.isTriggered(for: config), "Extra key held must fail exact-set match")

        matcher.handleKeyUp(keyCode: 0x0B, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption)
        assert(matcher.isTriggered(for: config), "Releasing extra key must restore exact-set match")

        matcher.handleFlagsChanged(keyCode: TriggerKey.leftOption.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        assert(!matcher.isTriggered(for: config), "Releasing any combo key must deactivate")

        var reverseMatcher = TriggerKeyMatcher()
        reverseMatcher.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: 0)
        assert(!reverseMatcher.isTriggered(for: config))
        reverseMatcher.handleFlagsChanged(keyCode: TriggerKey.rightOption.keyCode, flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceRightOption)
        assert(!reverseMatcher.isTriggered(for: config))
        reverseMatcher.handleFlagsChanged(
            keyCode: TriggerKey.rightControl.keyCode,
            flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceRightOption | ModifierFlagsMask.control | ModifierFlagsMask.deviceRightControl
        )
        assert(reverseMatcher.isTriggered(for: config), "Reverse press order (A -> Right Opt -> Right Ctrl) must trigger when agnostic")

        let f2Config = TriggerKeybindConfig(mode: .custom, customCombo: TriggerCombo(keys: [TriggerKey(keyCode: 0x78)]), distinguishLeftRightModifiers: false)
        var f2Matcher = TriggerKeyMatcher()
        f2Matcher.handleKeyDown(keyCode: 0x78, flagsRawValue: ModifierFlagsMask.function)
        assert(f2Matcher.isTriggered(for: f2Config), "F2 alone must trigger even though macOS sets maskSecondaryFn")
        f2Matcher.handleFlagsChanged(keyCode: TriggerKey.leftShift.keyCode, flagsRawValue: ModifierFlagsMask.function | ModifierFlagsMask.shift | ModifierFlagsMask.deviceLeftShift)
        assert(!f2Matcher.isTriggered(for: f2Config), "F2 + Shift must not trigger F2-only exact combo")
    }

    private static func testLeftRightModifierAgnosticVsDistinguish() {
        let rightOptA = TriggerCombo(keys: [TriggerKey.rightOption, TriggerKey.keyA])

        let agnosticConfig = TriggerKeybindConfig(mode: .custom, customCombo: rightOptA, distinguishLeftRightModifiers: false)
        let distinguishConfig = TriggerKeybindConfig(mode: .custom, customCombo: rightOptA, distinguishLeftRightModifiers: true)

        var matcher = TriggerKeyMatcher()
        matcher.handleFlagsChanged(keyCode: TriggerKey.leftOption.keyCode, flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption)
        matcher.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption)

        assert(matcher.isTriggered(for: agnosticConfig), "Agnostic mode must accept Left Opt for Right Opt combo")
        assert(!matcher.isTriggered(for: distinguishConfig), "Distinguish mode must reject Left Opt for Right Opt combo")

        matcher.handleFlagsChanged(keyCode: TriggerKey.leftOption.keyCode, flagsRawValue: 0)
        matcher.handleFlagsChanged(keyCode: TriggerKey.rightOption.keyCode, flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceRightOption)

        assert(matcher.isTriggered(for: agnosticConfig), "Agnostic mode must accept Right Opt")
        assert(matcher.isTriggered(for: distinguishConfig), "Distinguish mode must accept Right Opt")

        matcher.handleFlagsChanged(
            keyCode: TriggerKey.leftOption.keyCode,
            flagsRawValue: ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption | ModifierFlagsMask.deviceRightOption
        )
        assert(matcher.isTriggered(for: agnosticConfig), "Agnostic mode treats both Opt keys as the same key")
        assert(!matcher.isTriggered(for: distinguishConfig), "Distinguish mode treats Left Opt as an extra key")
    }

    private static func testSimultaneousLeftAndRightModifierRelease() {
        let rightShiftOnly = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.rightShift]),
            distinguishLeftRightModifiers: true
        )
        var matcher = TriggerKeyMatcher()

        matcher.handleFlagsChanged(keyCode: TriggerKey.leftShift.keyCode, flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceLeftShift)
        matcher.handleFlagsChanged(keyCode: TriggerKey.rightShift.keyCode, flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceLeftShift | ModifierFlagsMask.deviceRightShift)
        assert(!matcher.isTriggered(for: rightShiftOnly), "Both shifts held must not match Right Shift only")

        matcher.handleFlagsChanged(keyCode: TriggerKey.leftShift.keyCode, flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift)
        assert(matcher.pressedKeyCodes == [TriggerKey.rightShift.keyCode], "Only Right Shift must remain tracked")
        assert(matcher.isTriggered(for: rightShiftOnly), "Releasing Left Shift while holding Right Shift must match Right Shift only")

        matcher.handleFlagsChanged(keyCode: TriggerKey.rightShift.keyCode, flagsRawValue: 0)
        assert(matcher.pressedKeyCodes.isEmpty, "All shifts released must clear tracked keys")
        assert(!matcher.isTriggered(for: rightShiftOnly))
    }

    private static func testCapsLockAndFnSecondaryFlagEdgeCases() {
        let optAConfig = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.leftOption, TriggerKey.keyA]),
            distinguishLeftRightModifiers: false
        )
        var matcher = TriggerKeyMatcher()

        matcher.handleFlagsChanged(keyCode: TriggerKey.capsLock.keyCode, flagsRawValue: ModifierFlagsMask.capsLock)
        assert(matcher.pressedKeyCodes.isEmpty, "Caps Lock must not enter pressedKeyCodes")

        let flagsWithCaps = ModifierFlagsMask.capsLock | ModifierFlagsMask.option | ModifierFlagsMask.deviceLeftOption
        matcher.handleFlagsChanged(keyCode: TriggerKey.leftOption.keyCode, flagsRawValue: flagsWithCaps)
        matcher.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: flagsWithCaps)
        assert(matcher.isTriggered(for: optAConfig), "Caps Lock being ON must not break exact-set matching")

        let fnAConfig = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.function, TriggerKey.keyA]),
            distinguishLeftRightModifiers: false
        )
        var fnMatcher = TriggerKeyMatcher()

        fnMatcher.handleKeyDown(keyCode: 0x7B, flagsRawValue: ModifierFlagsMask.function)
        assert(!fnMatcher.pressedKeyCodes.contains(TriggerKey.function.keyCode), "Arrow key setting maskSecondaryFn must not register physical Fn")
        fnMatcher.handleKeyUp(keyCode: 0x7B, flagsRawValue: 0)

        fnMatcher.handleFlagsChanged(keyCode: TriggerKey.function.keyCode, flagsRawValue: ModifierFlagsMask.function)
        fnMatcher.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: ModifierFlagsMask.function)
        assert(fnMatcher.isTriggered(for: fnAConfig), "Physical Fn + A must trigger")

        fnMatcher.handleFlagsChanged(keyCode: TriggerKey.function.keyCode, flagsRawValue: 0)
        assert(!fnMatcher.isTriggered(for: fnAConfig), "Releasing Fn must deactivate")

        var fnArrowMatcher = TriggerKeyMatcher()
        fnArrowMatcher.handleKeyDown(keyCode: 0x7B, flagsRawValue: ModifierFlagsMask.function)
        fnArrowMatcher.handleFlagsChanged(keyCode: TriggerKey.function.keyCode, flagsRawValue: ModifierFlagsMask.function)
        assert(fnArrowMatcher.pressedKeyCodes.contains(TriggerKey.function.keyCode), "Physical Fn down must register while arrow key held")
        fnArrowMatcher.handleFlagsChanged(keyCode: TriggerKey.function.keyCode, flagsRawValue: ModifierFlagsMask.function)
        assert(!fnArrowMatcher.pressedKeyCodes.contains(TriggerKey.function.keyCode), "Physical Fn release while arrow key keeps maskSecondaryFn must remove Fn")

        var syntheticMatcher = TriggerKeyMatcher()
        syntheticMatcher.handleFlagsChanged(keyCode: TriggerKey.leftShift.keyCode, flagsRawValue: ModifierFlagsMask.shift)
        assert(syntheticMatcher.pressedKeyCodes == [TriggerKey.leftShift.keyCode], "Coarse-only Left Shift press must register Left Shift")
        syntheticMatcher.handleFlagsChanged(keyCode: TriggerKey.rightShift.keyCode, flagsRawValue: ModifierFlagsMask.shift)
        assert(syntheticMatcher.pressedKeyCodes == [TriggerKey.leftShift.keyCode, TriggerKey.rightShift.keyCode], "Coarse-only Right Shift press while Left Shift held must add Right Shift")
        syntheticMatcher.handleFlagsChanged(keyCode: TriggerKey.leftShift.keyCode, flagsRawValue: ModifierFlagsMask.shift)
        assert(syntheticMatcher.pressedKeyCodes == [TriggerKey.rightShift.keyCode], "Coarse-only Left Shift release while both held must remove Left Shift")
        syntheticMatcher.handleFlagsChanged(keyCode: TriggerKey.rightShift.keyCode, flagsRawValue: 0)
        assert(syntheticMatcher.pressedKeyCodes.isEmpty, "Coarse shift cleared must remove remaining shift")
    }

    private static func testStuckKeyPruning() {
        var matcher = TriggerKeyMatcher()
        matcher.handleFlagsChanged(
            keyCode: TriggerKey.rightShift.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift
        )
        matcher.handleFlagsChanged(
            keyCode: TriggerKey.rightControl.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift | ModifierFlagsMask.control | ModifierFlagsMask.deviceRightControl
        )
        matcher.handleFlagsChanged(
            keyCode: TriggerKey.function.keyCode,
            flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift | ModifierFlagsMask.control | ModifierFlagsMask.deviceRightControl | ModifierFlagsMask.function
        )
        matcher.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift | ModifierFlagsMask.control | ModifierFlagsMask.deviceRightControl | ModifierFlagsMask.function)
        matcher.handleKeyDown(keyCode: 0x0B, flagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.deviceRightShift | ModifierFlagsMask.control | ModifierFlagsMask.deviceRightControl | ModifierFlagsMask.function)

        matcher.pruneReleasedKeys { keyCode in
            keyCode == TriggerKey.keyA.keyCode
        }
        assert(
            matcher.pressedKeyCodes == [
                TriggerKey.rightShift.keyCode,
                TriggerKey.rightControl.keyCode,
                TriggerKey.function.keyCode,
                TriggerKey.keyA.keyCode
            ],
            "Stale released non-modifier key B must be pruned while held A and all modifiers (including Right Shift/Ctrl/Fn) remain untouched"
        )

        matcher.pruneReleasedModifiers(coarseFlagsRawValue: ModifierFlagsMask.shift | ModifierFlagsMask.option)
        assert(
            matcher.pressedKeyCodes == [
                TriggerKey.rightShift.keyCode,
                TriggerKey.keyA.keyCode
            ],
            "pruneReleasedModifiers must remove Control & Fn (coarse 0), preserve Right Shift & A, and never insert Option"
        )
    }

    private static func testNonModifierSuppressionAndBalancedKeyUp() {
        let optAConfig = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.leftOption, TriggerKey.keyA]),
            distinguishLeftRightModifiers: false
        )
        var suppressed: Set<UInt16> = []

        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: false,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Must never suppress keyDown outside drag")
        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: false, isAutorepeat: false,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Must never suppress unsuppressed keyUp outside drag")

        assert(TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: false,
            isDragActive: true, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Must suppress combo non-modifier keyDown during drag")
        assert(TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: true,
            isDragActive: true, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Must suppress autorepeat during drag")
        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: 0x0B, isKeyDown: true, isAutorepeat: false,
            isDragActive: true, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Must NOT suppress unrelated key B during drag")

        assert(TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: true,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Post-drop autorepeat for a suppressed keyDown must still be suppressed until keyUp")
        assert(TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: false, isAutorepeat: false,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Orphan keyUp for suppressed keyDown must be suppressed even after drag ends")
        assert(suppressed.isEmpty, "Suppressed set must be empty after balanced keyUp")

        suppressed.insert(TriggerKey.keyA.keyCode)
        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: false,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Fresh keyDown outside drag must pass through")
        assert(!suppressed.contains(TriggerKey.keyA.keyCode), "Fresh unsuppressed keyDown must clear stale suppressedKeyCodes entry")
        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: false, isAutorepeat: false,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Matching keyUp for fresh unsuppressed keyDown must pass through")

        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: false,
            isDragActive: false, config: optAConfig, suppressedKeyCodes: &suppressed
        ))
        assert(TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: true,
            isDragActive: true, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "Autorepeat during drag should still be suppressed")
        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: false, isAutorepeat: false,
            isDragActive: true, config: optAConfig, suppressedKeyCodes: &suppressed
        ), "keyUp for keyDown that went to front app before drag must pass through")

        assert(!TriggerKeyMatcher.shouldSuppressNonModifierKey(
            keyCode: TriggerKey.keyA.keyCode, isKeyDown: true, isAutorepeat: false,
            isDragActive: true, config: .defaultShift, suppressedKeyCodes: &suppressed
        ))
    }

    private static func testRecorderPeakChordCancelAndValidation() {
        var recorder = TriggerComboRecorder()

        recorder.start(distinguishLeftRight: false)
        assert(recorder.isRecording)

        let e1 = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        assert(e1 == .inProgress(liveKeys: [TriggerKey.leftControl]))

        let e2 = recorder.handleFlagsChanged(
            keyCode: TriggerKey.rightOption.keyCode,
            flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceRightOption
        )
        assert(e2 == .inProgress(liveKeys: [TriggerKey.leftControl, TriggerKey.leftOption]))

        let e3 = recorder.handleKeyDown(
            keyCode: TriggerKey.keyA.keyCode,
            flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceRightOption
        )
        assert(e3 == .inProgress(liveKeys: [TriggerKey.leftControl, TriggerKey.leftOption, TriggerKey.keyA]))

        let e4 = recorder.handleKeyUp(
            keyCode: TriggerKey.keyA.keyCode,
            flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.option | ModifierFlagsMask.deviceRightOption
        )
        assert(e4 == .inProgress(liveKeys: [TriggerKey.leftControl, TriggerKey.leftOption, TriggerKey.keyA]))

        let e5 = recorder.handleFlagsChanged(keyCode: TriggerKey.rightOption.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        assert(e5 == .inProgress(liveKeys: [TriggerKey.leftControl, TriggerKey.leftOption, TriggerKey.keyA]))

        let e6 = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: 0)
        if case .committed(let combo) = e6 {
            assert(combo.displayString(distinguishLeftRight: false) == "⌃ + ⌥ + A")
            assert(combo.displayString(distinguishLeftRight: true) == "Left ⌃ + Right ⌥ + A")
        } else {
            assertionFailure("Expected .committed, got \(e6)")
        }
        assert(!recorder.isRecording, "Recorder must exit recording after valid commit")

        recorder.start(distinguishLeftRight: false)
        let escEvent = recorder.handleKeyDown(keyCode: TriggerKey.escape.keyCode, flagsRawValue: 0)
        assert(escEvent == .cancelled, "Esc alone must cancel recording")
        assert(!recorder.isRecording)

        recorder.start(distinguishLeftRight: false)
        _ = recorder.handleFlagsChanged(keyCode: TriggerKey.leftCommand.keyCode, flagsRawValue: ModifierFlagsMask.command | ModifierFlagsMask.deviceLeftCommand)
        _ = recorder.handleKeyDown(keyCode: TriggerKey.keyQ.keyCode, flagsRawValue: ModifierFlagsMask.command | ModifierFlagsMask.deviceLeftCommand)
        _ = recorder.handleKeyUp(keyCode: TriggerKey.keyQ.keyCode, flagsRawValue: ModifierFlagsMask.command | ModifierFlagsMask.deviceLeftCommand)
        let cmdQRelease = recorder.handleFlagsChanged(keyCode: TriggerKey.leftCommand.keyCode, flagsRawValue: 0)
        if case .invalid(.reservedCombo) = cmdQRelease {
            assert(recorder.isRecording, "Invalid combo should keep recorder ready for retry or Esc cancel")
        } else {
            assertionFailure("Cmd+Q must fail with .invalid(.reservedCombo), got \(cmdQRelease)")
        }

        _ = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        _ = recorder.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        _ = recorder.handleKeyUp(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        _ = recorder.handleKeyDown(keyCode: 0x0B, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        _ = recorder.handleKeyUp(keyCode: 0x0B, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        let retargeted = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: 0)
        if case .committed(let combo) = retargeted {
            assert(combo.displayString(distinguishLeftRight: false) == "⌃ + B", "Retargeted chord must commit Ctrl+B, got \(combo.displayString(distinguishLeftRight: false))")
        } else {
            assertionFailure("Expected retargeted .committed, got \(retargeted)")
        }

        recorder.start(distinguishLeftRight: false)
        _ = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        let capsEvent = recorder.handleFlagsChanged(
            keyCode: TriggerKey.capsLock.keyCode,
            flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl | ModifierFlagsMask.capsLock
        )
        if case .invalid(.unsupportedKey) = capsEvent {
        } else {
            assertionFailure("Caps Lock must fail immediately with .invalid(.unsupportedKey)")
        }
        let ctrlReleaseAfterCaps = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: ModifierFlagsMask.capsLock)
        assert(ctrlReleaseAfterCaps == .ignored, "Releasing Ctrl after mid-chord Caps Lock must NOT commit Ctrl, got \(ctrlReleaseAfterCaps)")
        assert(recorder.isRecording, "Recorder must stay ready after invalidated mid-chord")

        recorder.start(distinguishLeftRight: false)
        let repeatEvent = recorder.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: 0, isAutorepeat: true)
        assert(repeatEvent == .ignored, "Autorepeat keyDown must be ignored during recording")

        _ = recorder.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: 0)
        _ = recorder.handleKeyDown(keyCode: 0x0B, flagsRawValue: 0)
        _ = recorder.handleKeyDown(keyCode: 0x08, flagsRawValue: 0)
        _ = recorder.handleKeyDown(keyCode: 0x02, flagsRawValue: 0)
        _ = recorder.handleKeyDown(keyCode: 0x0E, flagsRawValue: 0)
        _ = recorder.handleKeyUp(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: 0)
        _ = recorder.handleKeyUp(keyCode: 0x0B, flagsRawValue: 0)
        _ = recorder.handleKeyUp(keyCode: 0x08, flagsRawValue: 0)
        _ = recorder.handleKeyUp(keyCode: 0x02, flagsRawValue: 0)
        let fiveKeyResult = recorder.handleKeyUp(keyCode: 0x0E, flagsRawValue: 0)
        if case .invalid(.tooManyKeys(let max)) = fiveKeyResult {
            assert(max == 4 && recorder.isRecording, ">4 keys must fail with .tooManyKeys(max: 4) and keep recording")
        } else {
            assertionFailure("Expected .invalid(.tooManyKeys(4)), got \(fiveKeyResult)")
        }

        recorder.start(distinguishLeftRight: false)
        _ = recorder.handleKeyDown(keyCode: TriggerKey.keyA.keyCode, flagsRawValue: 0)
        let escWithPrune = recorder.handleKeyDown(
            keyCode: TriggerKey.escape.keyCode,
            flagsRawValue: 0,
            isKeyDown: { _ in false }
        )
        assert(escWithPrune == .cancelled && !recorder.isRecording, "Esc must cancel recording when stale non-modifier keys are pruned")

        recorder.start(distinguishLeftRight: false)
        _ = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        let ctrlEscDown = recorder.handleKeyDown(keyCode: TriggerKey.escape.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        assert(ctrlEscDown != .cancelled && recorder.isRecording, "Ctrl + Esc press must not immediately cancel recording")
        _ = recorder.handleKeyUp(keyCode: TriggerKey.escape.keyCode, flagsRawValue: ModifierFlagsMask.control | ModifierFlagsMask.deviceLeftControl)
        let ctrlEscRelease = recorder.handleFlagsChanged(keyCode: TriggerKey.leftControl.keyCode, flagsRawValue: 0)
        if case .invalid(.reservedCombo) = ctrlEscRelease {
            assert(recorder.isRecording, "Ctrl + Esc release must fail with .invalid(.reservedCombo) and keep recording active")
        } else {
            assertionFailure("Expected .invalid(.reservedCombo) for Ctrl+Esc, got \(ctrlEscRelease)")
        }
    }

    private static func testConfigEncodingAndInvariantEnforcement() throws {
        let nilCustom = TriggerKeybindConfig(mode: .custom, customCombo: nil, distinguishLeftRightModifiers: true)
        assert(nilCustom.mode == .defaultShift && !nilCustom.isCustomActive, "Custom mode without combo must enforce defaultShift invariant")

        let reservedCustom = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.leftCommand, TriggerKey.keyQ]),
            distinguishLeftRightModifiers: false
        )
        assert(reservedCustom.mode == .defaultShift && reservedCustom.customCombo == nil, "Reserved combo in config must normalize to defaultShift")

        let maliciousJSON = """
        {
            "mode": "custom",
            "customCombo": { "keys": [{ "keyCode": 55 }, { "keyCode": 12 }] },
            "distinguishLeftRightModifiers": false
        }
        """.data(using: .utf8)!
        let decodedMalicious = try JSONDecoder().decode(TriggerKeybindConfig.self, from: maliciousJSON)
        assert(decodedMalicious == .defaultShift, "JSON-decoded reserved combo must normalize to .defaultShift")

        let dualShift = TriggerCombo(keys: [TriggerKey.leftShift, TriggerKey.rightShift])
        let distOn = TriggerKeybindConfig(mode: .custom, customCombo: dualShift, distinguishLeftRightModifiers: true)
        assert(distOn.activeDisplayString == "Left ⇧ + Right ⇧")
        let distOff = TriggerKeybindConfig(mode: distOn.mode, customCombo: distOn.customCombo, distinguishLeftRightModifiers: false)
        assert(distOff.activeDisplayString == "⇧", "Agnostic projection must display single ⇧")
        let distBackOn = TriggerKeybindConfig(mode: distOff.mode, customCombo: distOff.customCombo, distinguishLeftRightModifiers: true)
        assert(distBackOn.activeDisplayString == "Left ⇧ + Right ⇧", "Toggling distinguish off and back on must preserve dual L+R modifiers losslessly")

        let unsortedComboJSON = """
        { "keys": [{ "keyCode": 0 }, { "keyCode": 58 }, { "keyCode": 0 }] }
        """.data(using: .utf8)!
        let decodedCombo = try JSONDecoder().decode(TriggerCombo.self, from: unsortedComboJSON)
        assert(decodedCombo.keys == [TriggerKey.leftOption, TriggerKey.keyA], "Standalone TriggerCombo decode must deduplicate and sort keys")

        let fiveKeyAgnosticJSON = """
        {
            "mode": "custom",
            "customCombo": { "keys": [{ "keyCode": 56 }, { "keyCode": 60 }, { "keyCode": 58 }, { "keyCode": 59 }, { "keyCode": 0 }] },
            "distinguishLeftRightModifiers": false
        }
        """.data(using: .utf8)!
        let decodedFiveKey = try JSONDecoder().decode(TriggerKeybindConfig.self, from: fiveKeyAgnosticJSON)
        assert(decodedFiveKey.isCustomActive, "5-key agnostic JSON with 4 distinct canonical keys must stay active")
        assert((decodedFiveKey.customCombo?.keys.count ?? 0) <= TriggerCombo.maxKeyCount, "Persisted combo must never exceed 4 physical keys")
        let toggledDistinguish = TriggerKeybindConfig(
            mode: decodedFiveKey.mode,
            customCombo: decodedFiveKey.customCombo,
            distinguishLeftRightModifiers: true
        )
        assert(toggledDistinguish.isCustomActive, "Toggling distinguishLeftRightModifiers to true must keep normalized 4-key combo valid")

        let valid = TriggerKeybindConfig(
            mode: .custom,
            customCombo: TriggerCombo(keys: [TriggerKey.rightOption, TriggerKey.keyA]),
            distinguishLeftRightModifiers: true
        )
        let encoded = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(TriggerKeybindConfig.self, from: encoded)
        assert(decoded == valid, "TriggerKeybindConfig must round-trip cleanly")
        assert(decoded.isCustomActive)
        assert(decoded.activeDisplayString == "Right ⌥ + A")
    }
}
