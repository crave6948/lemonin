import Foundation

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

        await runAsyncSuite("EndToEndIntegration") {
            try await EndToEndIntegrationTests.runAll()
        }

        await runAsyncSuite("PipelineEngine") {
            try await PipelineEngineTests.runAll()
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

        // RealFileSampleTests is temporarily disabled to prevent cluttering samples/output/
        // To run, pass ENABLE_REAL_SAMPLES=1: ENABLE_REAL_SAMPLES=1 swift run LemoninTestRunner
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
