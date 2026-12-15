import AppKit
import Foundation
import LemoninApp

enum TestOverlayConfig {
    /// Off (`false`) by default so `FloatingOverlayPanel` never flashes lemon slices on screen during tests.
    /// Opt in via `SHOW_TEST_OVERLAY=1` or `--show-overlay`.
    static var isVisibleOnScreen: Bool {
        CommandLine.arguments.contains("--show-overlay")
            || ProcessInfo.processInfo.environment["SHOW_TEST_OVERLAY"] == "1"
    }

    @MainActor
    static func apply(to panel: FloatingOverlayPanel) {
        guard !isVisibleOnScreen else { return }
        panel.contentView?.isHidden = true
        panel.sharingType = .none
    }
}

@MainActor
final class LemoninTestRunner {
    var passedCount = 0
    var failedCount = 0
    
    func runSuite(_ name: String, block: () throws -> Void) {
        print("\n--- Suite: \(name) ---")
        do {
            try block()
            passedCount += 1
        } catch {
            print("  ❌ Suite failed with error: \(error)")
            failedCount += 1
        }
    }
    
    func runAsyncSuite(_ name: String, block: () async throws -> Void) async {
        print("\n--- Suite: \(name) ---")
        do {
            try await block()
            passedCount += 1
        } catch {
            print("  ❌ Suite failed with error: \(error)")
            failedCount += 1
        }
    }
    
    func run() async {
        print("🍋 Running Lemonin Test Suite...")
        
        runSuite("FileNaming") {
            try FileNamingTests.runAll()
        }
        
        runSuite("FileType") {
            try FileTypeTests.runAll()
        }
        
        await runAsyncSuite("ConversionEngine") {
            try await ConversionEngineTests.runAll()
        }
        
        runSuite("RadialMenuGeometry") {
            RadialMenuGeometryTests.run()
        }

        await runAsyncSuite("LemonSliceAnimation") {
            try await LemonSliceAnimationTests.runAll()
        }

        runSuite("DragSessionStateMachine") {
            DragSessionStateMachineTests.run()
        }

        runSuite("TriggerKeybind") {
            try TriggerKeybindTests.runAll()
        }

        runSuite("AppIdentity") {
            try AppIdentityTests.runAll()
        }

        runSuite("AppPreferences") {
            try AppPreferencesTests.runAll()
        }

        await runAsyncSuite("PipelineEngine") {
            try await PipelineEngineTests.runAll()
        }

        await runAsyncSuite("AskInput") {
            try await AskInputTests.runAll()
        }

        await runAsyncSuite("Stage9MultiFileMultiLayer") {
            try await Stage9MultiFileMultiLayerTests.runAll()
        }

        runSuite("PipelineBuilderHelper") {
            try PipelineBuilderHelperTests.runAll()
        }

        await runAsyncSuite("ClipboardConverter") {
            try await ClipboardConverterTests.runAll()
        }

        await runAsyncSuite("ExpandFormatSupport") {
            try await ExpandFormatSupportTests.runAll()
        }

        await runAsyncSuite("RecentHistory") {
            try await RecentHistoryTests.runAll()
        }

        await runAsyncSuite("TextConversion") {
            try await TextConversionTests.runAll()
        }

        await runAsyncSuite("AccessibilityPermissionGating") {
            try await AccessibilityPermissionGatingTests.runAll()
        }

        await runAsyncSuite("URLSupport") {
            try await URLSupportTests.runAll()
        }

        runSuite("SettingsViewLayout") {
            try SettingsViewLayoutTests.runAll()
        }

        if ProcessInfo.processInfo.environment["ENABLE_REAL_SAMPLES"] == "1" {
            await runAsyncSuite("RealFileSampleTests") {
                try await RealFileSampleTests.runAll()
            }
        }
        
        print("\n===============================")
        if failedCount == 0 {
            print("🎉 All Lemonin tests passed successfully! (\(passedCount) suites)")
            exit(0)
        } else {
            print("❌ Tests failed: \(failedCount) suites failed.")
            exit(1)
        }
    }
}

let runner = LemoninTestRunner()
await runner.run()
