import AppKit
import Foundation
import LemoninApp
import LemoninCore
import SwiftUI

@MainActor
private final class StaticPermissionProvider: PermissionProviding {
    var isAccessibilityTrusted: Bool { true }
    var isInputMonitoringGranted: Bool { true }
    func requestAccessibilityPrompt() -> Bool { true }
    func requestInputMonitoring() -> Bool { true }
    func probeKeyboardEventTapAvailability() -> Bool { true }
}

@MainActor
enum SettingsViewLayoutTests {
    static func runAll() throws {
        print("  Running SettingsViewLayoutTests...")
        try testPipelinesTabDoesNotOverflow500pxWindow()
        print("  ✔ SettingsViewLayoutTests passed.")
    }

    private static func testPipelinesTabDoesNotOverflow500pxWindow() throws {
        let suiteName = "com.arako.lemonin.test.layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pipesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin_layout_pipes_\(UUID().uuidString)")
        let backupsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin_layout_backups_\(UUID().uuidString)")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pipesDir)
            try? FileManager.default.removeItem(at: backupsDir)
        }

        let prefs = AppPreferences(
            defaults: defaults,
            pipelinesDirectoryURL: pipesDir,
            backupsDirectoryURL: backupsDir
        )

        let longCmdPipeline = ConversionPipeline(
            id: "long-cmd-script",
            name: "Convert & Optimize Video With Custom Homebrew Script",
            icon: "film.stack",
            description: "Runs a long command path and reveals the result in Finder.",
            supportedSources: [.image, .pdf, .video, .text, .url],
            steps: [
                .runCommand(config: CommandStepConfig(
                    command: "/opt/homebrew/bin/very-long-command-name-that-exceeds-available-card-width-easily.sh {input} {output}"
                )),
                .action(.revealInFinder)
            ],
            isEnabled: true
        )

        let thaiAskPipeline = ConversionPipeline(
            id: "thai-ask-empty-desc",
            name: "แปลงรูปเป็น WebP และคัดลอกลงคลิปบอร์ดสำหรับงานออกแบบ",
            icon: "sparkles",
            description: "",
            supportedSources: [.image, .pdf],
            steps: [
                .askInput(config: AskInputStepConfig(
                    title: "ปรับขนาดและใส่ลายน้ำอัตโนมัติก่อนส่งออกด้วยความละเอียดสูง",
                    icon: "🖼️",
                    items: [.field(AskInputFieldConfig(key: "quality", label: "Quality", defaultValue: "85"))]
                )),
                .convert(target: .webp, saveOutput: false),
                .action(.copyToClipboard)
            ],
            isEnabled: true
        )

        prefs.addPipeline(longCmdPipeline)
        prefs.addPipeline(thaiAskPipeline)

        let viewModel = SettingsViewModel(
            preferences: prefs,
            permissionProvider: StaticPermissionProvider(),
            pollingIntervalNanoseconds: 60_000_000_000
        )
        defer { viewModel.stopPermissionPolling() }

        viewModel.selectedTab = .pipelines
        viewModel.bannerMessage = "Backup failed: You don't have permission to save the file \"lemonin-pipelines-2026-12-15T18-37-00Z-manual.json\" in the folder \"backups\"."

        let settingsView = SettingsView(viewModel: viewModel, preferences: prefs)
        let host = NSHostingView(rootView: settingsView)
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 460)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()

        let fittingWidth = host.fittingSize.width
        assert(
            fittingWidth <= 500.5,
            "SettingsView Pipelines tab fitting width (\(fittingWidth)) exceeded 500pt window width"
        )

        // Verify no subview (header controls, scroll view, cards, footer) overflows horizontally outside 0...500
        var checkedScrollViews = 0
        func inspect(_ view: NSView) {
            let rectInHost = view.convert(view.bounds, to: host)
            if view is NSScrollView {
                checkedScrollViews += 1
                assert(
                    rectInHost.minX >= -0.5 && rectInHost.maxX <= 500.5,
                    "NSScrollView overflowed 500pt window bounds: \(rectInHost)"
                )
            }
            if let button = view as? NSButton, !button.isHidden, rectInHost.width > 0 {
                assert(
                    rectInHost.minX >= -0.5 && rectInHost.maxX <= 500.5,
                    "Button '\(button.title)' overflowed 500pt window bounds: \(rectInHost)"
                )
            }
            for subview in view.subviews {
                inspect(subview)
            }
        }
        inspect(host)

        assert(checkedScrollViews >= 1, "Expected at least one NSScrollView in Pipelines tab")
    }
}
