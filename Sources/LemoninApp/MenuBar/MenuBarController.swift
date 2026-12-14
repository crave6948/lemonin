import AppKit
import Foundation
import LemoninCore

@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    public static var shared: MenuBarController?

    public let statusItem: NSStatusItem
    public let preferences: AppPreferences
    public let conversionEngine: ConversionEngine
    public var clipboardConverter: ClipboardConverter
    public let historyManager: ConversionHistoryManager
    public let workspaceManager: WorkspaceManaging
    public let permissionProvider: any PermissionProviding
    private weak var explicitDragMonitor: GlobalDragMonitor?

    private var launchAtLoginItem: NSMenuItem?
    public private(set) var isRepeatingConversion: Bool = false

    private var resolvedDragMonitor: GlobalDragMonitor? {
        explicitDragMonitor ?? GlobalDragMonitor.shared
    }

    public var lastConversion: (sourceName: String, outputURL: URL)? {
        guard let first = historyManager.items.first else { return nil }
        return (sourceName: first.sourceName, outputURL: first.outputURL)
    }

    public init(
        preferences: AppPreferences = .shared,
        clipboardConverter: ClipboardConverter? = nil,
        historyManager: ConversionHistoryManager? = nil,
        workspaceManager: WorkspaceManaging? = nil,
        conversionEngine: ConversionEngine? = nil,
        dragMonitor: GlobalDragMonitor? = nil,
        permissionProvider: (any PermissionProviding)? = nil
    ) {
        let resolvedEngine = conversionEngine ?? clipboardConverter?.engine ?? ConversionEngine()
        self.preferences = preferences
        self.conversionEngine = resolvedEngine
        self.clipboardConverter = clipboardConverter ?? ClipboardConverter(engine: resolvedEngine, preferences: preferences)
        self.historyManager = historyManager ?? ConversionHistoryManager.shared
        self.workspaceManager = workspaceManager ?? SystemWorkspaceManager.shared
        self.explicitDragMonitor = dragMonitor
        self.permissionProvider = permissionProvider ?? dragMonitor?.permissionProvider ?? SystemPermissionProvider.shared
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
    }

    private func setupMenu() {
        let menu = NSMenu(title: AppIdentity.displayName)
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenuItems(menu)
    }

    public func rebuildMenuItems(_ menu: NSMenu) {
        menu.removeAllItems()

        let monitor = resolvedDragMonitor
        let permissionStatus = monitor?.permissionStatus ?? GlobalDragMonitor.checkPermissionStatus(
            activeMonitor: monitor,
            permissionProvider: permissionProvider
        )
        let isTrusted = permissionStatus.isAccessibilityTrusted
        let effectiveConfig = monitor?.effectiveTriggerConfig ?? preferences.triggerKeybindConfig
        let customTapFailed = preferences.triggerKeybindConfig.isCustomActive
            && (!permissionStatus.canUseCustomKeybind || monitor?.eventTapFailed == true)
        let statusTitle: String
        let statusAction: Selector?
        if !isTrusted {
            statusTitle = "Status: Permission Needed ⚠️"
            statusAction = #selector(requestAccessibilityAction)
        } else if customTapFailed {
            statusTitle = "Status: Custom Keybind Permission Needed ⚠️"
            statusAction = #selector(openCustomKeybindPermissionsAction)
        } else {
            statusTitle = "Status: Ready (Trigger: \(effectiveConfig.activeDisplayString))"
            statusAction = nil
        }
        let statusHeader = NSMenuItem(title: statusTitle, action: statusAction, keyEquivalent: "")
        statusHeader.target = self
        if statusAction == nil {
            statusHeader.isEnabled = false
        }
        menu.addItem(statusHeader)

        menu.addItem(NSMenuItem.separator())

        let entries = ConversionHistoryActionHelper.menuEntries(
            from: historyManager,
            engine: conversionEngine,
            preferences: preferences
        )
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

                if let copyText = entry.copyOutputText {
                    let copyItem = NSMenuItem(
                        title: "Copy Cleaned URL",
                        action: #selector(copyHistoryOutputTextAction(_:)),
                        keyEquivalent: ""
                    )
                    copyItem.target = self
                    copyItem.representedObject = copyText
                    submenu.addItem(copyItem)
                } else {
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
                }

                if let sourceWebURL = entry.openSourceURL {
                    let openURLItem = NSMenuItem(
                        title: "Open Original URL",
                        action: #selector(openHistorySourceURLAction(_:)),
                        keyEquivalent: ""
                    )
                    openURLItem.target = self
                    openURLItem.representedObject = sourceWebURL
                    submenu.addItem(openURLItem)
                }

                submenu.addItem(NSMenuItem.separator())

                let repeatDescriptor = entry.repeatDescriptor
                let repeatItem = NSMenuItem(title: repeatDescriptor.menuTitle, action: nil, keyEquivalent: "")
                repeatItem.isEnabled = repeatDescriptor.isAvailable
                if repeatDescriptor.isAvailable {
                    repeatItem.submenu = buildRepeatSubmenu(for: entry.item, descriptor: repeatDescriptor)
                }
                submenu.addItem(repeatItem)

                itemMenu.submenu = submenu
                menu.addItem(itemMenu)
            }

            let clearItem = NSMenuItem(title: "Clear History", action: #selector(clearHistoryAction), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }

        menu.addItem(NSMenuItem.separator())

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

        let openFolderItem = NSMenuItem(title: "Open Output Folder", action: #selector(openOutputFolderAction), keyEquivalent: "")
        openFolderItem.target = self
        menu.addItem(openFolderItem)

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLoginAction), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = preferences.launchAtLogin ? .on : .off
        self.launchAtLoginItem = loginItem
        menu.addItem(loginItem)

        menu.addItem(NSMenuItem.separator())

        let prefsItem = NSMenuItem(title: "Preferences...", action: #selector(openPreferencesAction), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit \(AppIdentity.displayName)", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func buildRepeatSubmenu(
        for item: ConversionHistoryItem,
        descriptor: ConversionHistoryRepeatDescriptor
    ) -> NSMenu {
        let repeatSubmenu = NSMenu(title: descriptor.menuTitle)
        repeatSubmenu.autoenablesItems = false

        if let sameTitle = descriptor.sameConversionTitle {
            let sameItem = NSMenuItem(
                title: sameTitle,
                action: descriptor.sameConversionAction != nil ? #selector(repeatHistoryConversionAction(_:)) : nil,
                keyEquivalent: ""
            )
            if let sameAction = descriptor.sameConversionAction {
                sameItem.target = self
                sameItem.representedObject = RepeatHistoryPayload(item: item, action: sameAction)
                sameItem.isEnabled = true
            } else {
                sameItem.isEnabled = false
            }
            repeatSubmenu.addItem(sameItem)
        }

        if descriptor.sameConversionTitle != nil && (!descriptor.formatOptions.isEmpty || !descriptor.pipelineOptions.isEmpty) {
            repeatSubmenu.addItem(NSMenuItem.separator())
        }

        for option in descriptor.formatOptions {
            repeatSubmenu.addItem(makeRepeatOptionItem(option, historyItem: item))
        }

        if !descriptor.formatOptions.isEmpty && !descriptor.pipelineOptions.isEmpty {
            repeatSubmenu.addItem(NSMenuItem.separator())
        }

        for option in descriptor.pipelineOptions {
            repeatSubmenu.addItem(makeRepeatOptionItem(option, historyItem: item))
        }

        return repeatSubmenu
    }

    private func makeRepeatOptionItem(
        _ option: ConversionHistoryRepeatOption,
        historyItem: ConversionHistoryItem
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(
            title: option.title,
            action: option.isEnabled ? #selector(repeatHistoryConversionAction(_:)) : nil,
            keyEquivalent: ""
        )
        if option.isEnabled {
            menuItem.target = self
            menuItem.representedObject = RepeatHistoryPayload(item: historyItem, action: option.action)
        }
        menuItem.isEnabled = option.isEnabled
        return menuItem
    }

    public func menuWillOpen(_ menu: NSMenu) {
        _ = resolvedDragMonitor?.refreshPermissionAndTriggerState()
        rebuildMenuItems(menu)
    }

    public func recordLastConversion(
        sourceURL: URL,
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil
    ) {
        historyManager.record(sourceURL: sourceURL, outputURL: outputURL, conversionKind: conversionKind)
        if let menu = statusItem.menu {
            rebuildMenuItems(menu)
        }
    }

    public func recordLastConversion(
        sourceURLs: [URL],
        sourceName: String? = nil,
        outputURL: URL,
        conversionKind: ConversionHistoryKind? = nil
    ) {
        historyManager.record(
            sourceURLs: sourceURLs,
            sourceName: sourceName,
            outputURL: outputURL,
            conversionKind: conversionKind
        )
        if let menu = statusItem.menu {
            rebuildMenuItems(menu)
        }
    }

    @objc public func openHistoryFileAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        _ = ConversionHistoryActionHelper.openHistoryItem(outputURL: url, workspaceManager: workspaceManager)
    }

    @objc public func revealHistoryFileAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        _ = ConversionHistoryActionHelper.revealHistoryItem(outputURL: url, workspaceManager: workspaceManager)
    }

    @objc public func openHistorySourceURLAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL,
              WebURLClassifier.isValidWebURL(url) else { return }
        _ = workspaceManager.open(url)
    }

    @objc public func copyHistoryOutputTextAction(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        try? clipboardConverter.clipboardManager.copy(text: text)
    }

    @objc public func clearHistoryAction() {
        ConversionHistoryActionHelper.clearHistory(using: historyManager)
        if let menu = statusItem.menu {
            rebuildMenuItems(menu)
        }
    }

    @objc private func repeatHistoryConversionAction(_ sender: NSMenuItem) {
        guard !isRepeatingConversion,
              let payload = sender.representedObject as? RepeatHistoryPayload else { return }
        isRepeatingConversion = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRepeatingConversion = false
                if let menu = self.statusItem.menu {
                    self.rebuildMenuItems(menu)
                }
            }
            do {
                _ = try await ConversionHistoryActionHelper.repeatHistoryItem(
                    payload.item,
                    action: payload.action,
                    engine: self.conversionEngine,
                    preferences: self.preferences,
                    historyManager: self.historyManager,
                    clipboardManager: self.clipboardConverter.clipboardManager,
                    workspaceManager: self.workspaceManager
                )
                SoundFeedback.shared.playSuccessSound()
            } catch is CancellationError {
                return
            } catch PipelineError.executionCancelled {
                return
            } catch {
                print("❌ Repeat conversion failed: \(error.localizedDescription)")
                self.showErrorAlert(
                    title: "Lemonin: Repeat Conversion Failed",
                    message: error.localizedDescription
                )
            }
        }
    }

    @objc private func requestAccessibilityAction() {
        let trusted = permissionProvider.requestAccessibilityPrompt()
        _ = resolvedDragMonitor?.refreshPermissionAndTriggerState()
        if !trusted {
            openAccessibilitySettings()
        }
    }

    @objc private func openCustomKeybindPermissionsAction() {
        _ = resolvedDragMonitor?.refreshPermissionAndTriggerState()
        SettingsWindowController.shared.showWindow(tab: .permissions)
    }

    @objc private func convertClipboardAction(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? TargetFormat else { return }
        Task {
            do {
                let result = try await clipboardConverter.convert(to: target, destinationFolder: nil)
                if !result.outputURLs.isEmpty {
                    if WebURLClassifier.isValidWebURL(result.sourceURL) {
                        recordLastConversion(
                            sourceURLs: [result.sourceURL],
                            sourceName: result.sourceURL.host ?? result.sourceURL.absoluteString,
                            outputURL: result.outputURL,
                            conversionKind: .format(target)
                        )
                    } else if !result.isSourcePersistent {
                        recordLastConversion(
                            sourceURLs: [],
                            sourceName: result.sourceURL.lastPathComponent,
                            outputURL: result.outputURL,
                            conversionKind: .format(target)
                        )
                    } else if result.sourceURLs.count > 1 && result.outputURLs.count == 1 && target == .pdf {
                        recordLastConversion(
                            sourceURLs: result.sourceURLs,
                            outputURL: result.outputURL,
                            conversionKind: .mergePDF
                        )
                    } else if result.sourceURLs.count == result.outputURLs.count {
                        for (src, out) in zip(result.sourceURLs, result.outputURLs) {
                            historyManager.record(
                                sourceURL: src,
                                outputURL: out,
                                conversionKind: .format(target)
                            )
                        }
                        if let menu = statusItem.menu {
                            rebuildMenuItems(menu)
                        }
                    } else {
                        recordLastConversion(
                            sourceURL: result.sourceURL,
                            outputURL: result.outputURL,
                            conversionKind: .format(target)
                        )
                    }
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
                    let persistentSourceURLs: [URL]
                    let sourceName: String
                    if WebURLClassifier.isValidWebURL(result.sourceURL) {
                        persistentSourceURLs = [result.sourceURL]
                        sourceName = result.sourceURL.host ?? result.sourceURL.absoluteString
                    } else if FileManager.default.fileExists(atPath: result.sourceURL.path) {
                        persistentSourceURLs = [result.sourceURL]
                        sourceName = result.sourceURL.lastPathComponent
                    } else {
                        persistentSourceURLs = []
                        sourceName = result.sourceURL.lastPathComponent
                    }
                    recordLastConversion(
                        sourceURLs: persistentSourceURLs,
                        sourceName: sourceName,
                        outputURL: firstSaved,
                        conversionKind: .pipeline(id: pipeline.id, name: pipeline.name)
                    )
                }
                SoundFeedback.shared.playSuccessSound()
            } catch PipelineError.executionCancelled {
                print("🍋 Clipboard pipeline '\(pipeline.name)' cancelled by user.")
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

        let destinationFolder = preferences.customOutputFolderURL
        Task {
            do {
                let result = try await conversionEngine.execute(
                    pipeline: pipeline,
                    sourceURL: last.outputURL,
                    destinationFolder: destinationFolder,
                    clipboardManager: clipboardConverter.clipboardManager,
                    workspaceManager: workspaceManager
                )
                if let firstSaved = result.savedOutputURLs.first {
                    recordLastConversion(
                        sourceURL: last.outputURL,
                        outputURL: firstSaved,
                        conversionKind: .pipeline(id: pipeline.id, name: pipeline.name)
                    )
                }
                SoundFeedback.shared.playSuccessSound()
            } catch {
                print("❌ Menu pipeline execution failed: \(error.localizedDescription)")
            }
        }
    }

    @objc private func openOutputFolderAction() {
        let localSource = (lastConversion?.outputURL.isFileURL == true) ? lastConversion?.outputURL : nil
        let folderURL = preferences.resolveDestinationFolder(for: localSource)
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

    public static func createLemonIcon(isTestBuild: Bool = AppIdentity.isTestBuild) -> NSImage {
        let size = NSSize(width: isTestBuild ? 26 : 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            context.setLineWidth(1.4)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setFillColor(NSColor.black.cgColor)

            let bodyRect = CGRect(x: 3.0, y: 3.5, width: 12.0, height: 11.0)
            context.strokeEllipse(in: bodyRect)

            context.move(to: CGPoint(x: 3.0, y: 9.0))
            context.addLine(to: CGPoint(x: 1.5, y: 9.0))
            context.move(to: CGPoint(x: 15.0, y: 9.0))
            context.addLine(to: CGPoint(x: 16.5, y: 9.0))
            context.strokePath()

            context.move(to: CGPoint(x: 9.0, y: 5.5))
            context.addLine(to: CGPoint(x: 9.0, y: 12.5))
            context.move(to: CGPoint(x: 5.5, y: 9.0))
            context.addLine(to: CGPoint(x: 12.5, y: 9.0))
            context.strokePath()

            if isTestBuild {
                let badgeRect = CGRect(x: 17.5, y: 4.0, width: 8.0, height: 10.0)
                let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
                context.setLineWidth(1.2)
                context.addPath(badgePath)
                context.strokePath()

                context.setLineWidth(1.3)
                context.move(to: CGPoint(x: 19.3, y: 11.4))
                context.addLine(to: CGPoint(x: 23.7, y: 11.4))
                context.move(to: CGPoint(x: 21.5, y: 11.4))
                context.addLine(to: CGPoint(x: 21.5, y: 6.4))
                context.strokePath()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}

private struct RepeatHistoryPayload: Sendable {
    let item: ConversionHistoryItem
    let action: ConversionHistoryRepeatAction
}
