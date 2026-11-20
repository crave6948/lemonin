import AppKit
import Foundation
import ApplicationServices
import LemoninCore

/// Manages the system menu bar companion icon and context menu for lemonin.
@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    public static var shared: MenuBarController?

    public let statusItem: NSStatusItem
    public let preferences: AppPreferences
    public var clipboardConverter: ClipboardConverter
    public let historyManager: ConversionHistoryManager
    public let workspaceManager: WorkspaceManaging

    private var launchAtLoginItem: NSMenuItem?

    /// Backward-compatible property returning the most recent conversion item.
    public var lastConversion: (sourceName: String, outputURL: URL)? {
        guard let first = historyManager.items.first else { return nil }
        return (sourceName: first.sourceName, outputURL: first.outputURL)
    }

    public init(
        preferences: AppPreferences = .shared,
        clipboardConverter: ClipboardConverter? = nil,
        historyManager: ConversionHistoryManager? = nil,
        workspaceManager: WorkspaceManaging? = nil
    ) {
        self.preferences = preferences
        self.clipboardConverter = clipboardConverter ?? ClipboardConverter(preferences: preferences)
        self.historyManager = historyManager ?? ConversionHistoryManager.shared
        self.workspaceManager = workspaceManager ?? SystemWorkspaceManager.shared
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        MenuBarController.shared = self
        setupStatusButton()
        setupMenu()
    }

    private func setupStatusButton() {
        guard let button = statusItem.button else { return }
        button.image = Self.createLemonIcon()
        button.imagePosition = .imageOnly
        button.toolTip = "lemonin - Drag & Drop Converter"
    }

    private func setupMenu() {
        let menu = NSMenu(title: "lemonin")
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenuItems(menu)
    }

    // MARK: - Menu Construction

    public func rebuildMenuItems(_ menu: NSMenu) {
        menu.removeAllItems()

        // 1. Accessibility Status Header
        let isTrusted = AXIsProcessTrusted()
        let statusTitle = isTrusted ? "Status: Ready (Accessibility Granted)" : "Status: Permission Needed ⚠️"
        let statusHeader = NSMenuItem(title: statusTitle, action: isTrusted ? nil : #selector(requestAccessibilityAction), keyEquivalent: "")
        statusHeader.target = self
        if isTrusted {
            statusHeader.isEnabled = false
        }
        menu.addItem(statusHeader)

        menu.addItem(NSMenuItem.separator())

        // 2. Recent Conversions Section (up to 10 items)
        let entries = ConversionHistoryActionHelper.menuEntries(from: historyManager)
        let historyHeader = NSMenuItem(title: "Recent Conversions", action: nil, keyEquivalent: "")
        historyHeader.isEnabled = false
        menu.addItem(historyHeader)

        if entries.isEmpty {
            let emptyItem = NSMenuItem(title: "No Recent Conversions", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for entry in entries {
                let itemMenu = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                itemMenu.toolTip = entry.toolTip
                let submenu = NSMenu(title: entry.title)
                submenu.autoenablesItems = false

                let openItem = NSMenuItem(
                    title: entry.openTitle,
                    action: entry.fileExists ? #selector(openHistoryFileAction(_:)) : nil,
                    keyEquivalent: ""
                )
                openItem.target = self
                openItem.representedObject = entry.outputURL
                openItem.isEnabled = entry.fileExists
                submenu.addItem(openItem)

                let revealItem = NSMenuItem(
                    title: entry.revealTitle,
                    action: entry.fileExists ? #selector(revealHistoryFileAction(_:)) : nil,
                    keyEquivalent: ""
                )
                revealItem.target = self
                revealItem.representedObject = entry.outputURL
                revealItem.isEnabled = entry.fileExists
                submenu.addItem(revealItem)

                itemMenu.submenu = submenu
                menu.addItem(itemMenu)
            }

            let clearItem = NSMenuItem(title: "Clear History", action: #selector(clearHistoryAction), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }

        menu.addItem(NSMenuItem.separator())

        // 3. Convert from Clipboard Submenu
        let clipboardItem = NSMenuItem(title: "Convert from Clipboard", action: nil, keyEquivalent: "")
        let clipboardContent = clipboardConverter.inspectContent()
        let clipboardTargets = clipboardConverter.availableTargets(for: clipboardContent)
        let clipboardPipelines = clipboardConverter.availablePipelines(for: clipboardContent)
        if clipboardTargets.isEmpty && clipboardPipelines.isEmpty {
            clipboardItem.isEnabled = false
            let emptyItem = NSMenuItem(title: "No Convertible Content", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            let emptySubmenu = NSMenu(title: "Convert from Clipboard")
            emptySubmenu.addItem(emptyItem)
            clipboardItem.submenu = emptySubmenu
        } else {
            clipboardItem.isEnabled = true
            let clipboardSubmenu = NSMenu(title: "Convert from Clipboard")
            for target in clipboardTargets {
                let item = NSMenuItem(title: "To \(target.displayName)", action: #selector(convertClipboardAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = target
                clipboardSubmenu.addItem(item)
            }
            if !clipboardTargets.isEmpty && !clipboardPipelines.isEmpty {
                clipboardSubmenu.addItem(NSMenuItem.separator())
            }
            for pipeline in clipboardPipelines {
                let item = NSMenuItem(title: pipeline.name, action: #selector(runClipboardPipelineAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = pipeline
                clipboardSubmenu.addItem(item)
            }
            clipboardItem.submenu = clipboardSubmenu
        }
        menu.addItem(clipboardItem)

        // 4. Pipelines Submenu
        let pipelinesItem = NSMenuItem(title: "Pipelines", action: nil, keyEquivalent: "")
        let pipelinesSubmenu = NSMenu(title: "Pipelines")
        let activePipelines = preferences.pipelines.filter { $0.isEnabled }
        if activePipelines.isEmpty {
            let emptyItem = NSMenuItem(title: "No Active Pipelines", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            pipelinesSubmenu.addItem(emptyItem)
        } else {
            for pipeline in activePipelines {
                let pItem = NSMenuItem(title: "\(pipeline.name) (\(pipeline.steps.count) steps)", action: #selector(runPipelineAction(_:)), keyEquivalent: "")
                pItem.target = self
                pItem.representedObject = pipeline
                pItem.isEnabled = (lastConversion != nil)
                pipelinesSubmenu.addItem(pItem)
            }
        }
        pipelinesItem.submenu = pipelinesSubmenu
        menu.addItem(pipelinesItem)

        menu.addItem(NSMenuItem.separator())

        // 4. Open Output Folder
        let openFolderItem = NSMenuItem(title: "Open Output Folder", action: #selector(openOutputFolderAction), keyEquivalent: "")
        openFolderItem.target = self
        menu.addItem(openFolderItem)

        // 5. Launch at Login Toggle
        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLoginAction), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = preferences.launchAtLogin ? .on : .off
        self.launchAtLoginItem = loginItem
        menu.addItem(loginItem)

        menu.addItem(NSMenuItem.separator())

        // 6. Preferences Window
        let prefsItem = NSMenuItem(title: "Preferences...", action: #selector(openPreferencesAction), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        menu.addItem(NSMenuItem.separator())

        // 7. Quit
        let quitItem = NSMenuItem(title: "Quit lemonin", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - NSMenuDelegate

    public func menuWillOpen(_ menu: NSMenu) {
        rebuildMenuItems(menu)
    }

    // MARK: - Public Actions

    /// Records conversion details to display in the menu bar and recent history.
    public func recordLastConversion(sourceURL: URL, outputURL: URL) {
        historyManager.record(sourceURL: sourceURL, outputURL: outputURL)
        if let menu = statusItem.menu {
            rebuildMenuItems(menu)
        }
    }

    // MARK: - Actions

    @objc public func openHistoryFileAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        _ = ConversionHistoryActionHelper.openHistoryItem(outputURL: url, workspaceManager: workspaceManager)
    }

    @objc public func revealHistoryFileAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        _ = ConversionHistoryActionHelper.revealHistoryItem(outputURL: url, workspaceManager: workspaceManager)
    }

    @objc public func clearHistoryAction() {
        ConversionHistoryActionHelper.clearHistory(using: historyManager)
        if let menu = statusItem.menu {
            rebuildMenuItems(menu)
        }
    }

    @objc private func requestAccessibilityAction() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            openAccessibilitySettings()
        }
    }

    @objc private func convertClipboardAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? TargetFormat else { return }
        Task {
            do {
                let result = try await clipboardConverter.convert(to: target, destinationFolder: nil)
                if !result.outputURLs.isEmpty {
                    recordLastConversion(sourceURL: result.sourceURL, outputURL: result.outputURL)
                }
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ Clipboard conversion failed: \(error.localizedDescription)")
                showErrorAlert(
                    title: "Lemonin: Clipboard Conversion Failed",
                    message: error.localizedDescription
                )
            }
        }
    }

    @objc private func runClipboardPipelineAction(_ sender: NSMenuItem) {
        guard let pipeline = sender.representedObject as? ConversionPipeline else { return }
        Task {
            do {
                let result = try await clipboardConverter.execute(pipeline: pipeline, destinationFolder: nil)
                if let firstSaved = result.savedOutputURLs.first {
                    recordLastConversion(sourceURL: result.sourceURL, outputURL: firstSaved)
                }
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ Clipboard pipeline execution failed: \(error.localizedDescription)")
                showErrorAlert(
                    title: "Lemonin: Clipboard Pipeline Failed",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func showErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    @objc private func runPipelineAction(_ sender: NSMenuItem) {
        guard let pipeline = sender.representedObject as? ConversionPipeline,
              let last = lastConversion else { return }

        let engine = ConversionEngine()
        let destinationFolder = preferences.customOutputFolderURL
        Task {
            do {
                let result = try await engine.execute(
                    pipeline: pipeline,
                    sourceURL: last.outputURL,
                    destinationFolder: destinationFolder
                )
                if let firstSaved = result.savedOutputURLs.first {
                    recordLastConversion(sourceURL: last.outputURL, outputURL: firstSaved)
                }
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ Menu pipeline execution failed: \(error.localizedDescription)")
            }
        }
    }

    @objc private func openOutputFolderAction() {
        let folderURL = preferences.resolveDestinationFolder(for: lastConversion?.outputURL)
        if FileManager.default.fileExists(atPath: folderURL.path) {
            _ = workspaceManager.open(folderURL)
        } else {
            _ = workspaceManager.open(AppPreferences.defaultDownloadsURL)
        }
    }

    @objc private func toggleLaunchAtLoginAction() {
        preferences.launchAtLogin.toggle()
        launchAtLoginItem?.state = preferences.launchAtLogin ? .on : .off
    }

    @objc private func openPreferencesAction() {
        SettingsWindowController.shared.showWindow()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            _ = workspaceManager.open(url)
        }
    }

    // MARK: - Template Icon Generator

    public static func createLemonIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            
            context.setLineWidth(1.4)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setFillColor(NSColor.black.cgColor)

            // Lemon elliptical body
            let bodyRect = CGRect(x: 3.0, y: 3.5, width: 12.0, height: 11.0)
            context.strokeEllipse(in: bodyRect)

            // Small pointed tips at lemon ends
            context.move(to: CGPoint(x: 3.0, y: 9.0))
            context.addLine(to: CGPoint(x: 1.5, y: 9.0))
            context.move(to: CGPoint(x: 15.0, y: 9.0))
            context.addLine(to: CGPoint(x: 16.5, y: 9.0))
            context.strokePath()

            // Interior segment lines for lemon citrus character
            context.move(to: CGPoint(x: 9.0, y: 5.5))
            context.addLine(to: CGPoint(x: 9.0, y: 12.5))
            context.move(to: CGPoint(x: 5.5, y: 9.0))
            context.addLine(to: CGPoint(x: 12.5, y: 9.0))
            context.strokePath()

            return true
        }
        image.isTemplate = true
        return image
    }
}
