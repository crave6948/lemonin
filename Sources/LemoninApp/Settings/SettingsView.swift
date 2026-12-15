import SwiftUI
import AppKit
import Combine
import CoreGraphics
import UniformTypeIdentifiers
import LemoninCore

public enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case slices = "Slices"
    case pipelines = "Pipelines"
    case permissions = "Permissions"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .slices: return "circle.hexagongrid"
        case .pipelines: return "arrow.triangle.branch"
        case .permissions: return "lock.shield"
        }
    }
}

@MainActor
public final class SettingsViewModel: ObservableObject {
    @Published public var selectedTab: SettingsTab = .general
    @Published public var selectedCategory: SourceCategory = .image
    @Published public var permissionStatus: TriggerPermissionStatus
    @Published public var isShowingAddPipelineSheet: Bool = false
    @Published public var pipelineToEdit: ConversionPipeline? = nil
    @Published public var bannerMessage: String? = nil
    @Published public var allowedAppsMessage: String? = nil

    @Published public var isRecordingKeybind: Bool = false
    @Published public var recordingPreviewChips: [String] = []
    @Published public var keybindValidationMessage: String? = nil

    public let preferences: AppPreferences
    public let permissionProvider: any PermissionProviding
    private let explicitDragMonitor: GlobalDragMonitor?
    private weak var observedMonitor: GlobalDragMonitor?
    private var monitorPermissionCancellable: AnyCancellable?
    private var permissionPollingTask: Task<Void, Never>?
    private let pollingIntervalNanoseconds: UInt64
    private var keybindRecorder = TriggerComboRecorder()

    private var resolvedDragMonitor: GlobalDragMonitor? {
        explicitDragMonitor ?? GlobalDragMonitor.shared
    }

    public var isPermissionPollingActive: Bool {
        permissionPollingTask != nil
    }

    public var isAccessibilityTrusted: Bool {
        permissionStatus.isAccessibilityTrusted
    }

    public var isEventTapAvailable: Bool {
        permissionStatus.isEventTapAvailable
    }

    public var canUseCustomKeybind: Bool {
        permissionStatus.canUseCustomKeybind
    }

    public init(
        preferences: AppPreferences = .shared,
        dragMonitor: GlobalDragMonitor? = nil,
        permissionProvider: (any PermissionProviding)? = nil,
        pollingIntervalNanoseconds: UInt64 = 1_000_000_000
    ) {
        let resolvedProvider = permissionProvider ?? dragMonitor?.permissionProvider ?? SystemPermissionProvider.shared
        self.preferences = preferences
        self.explicitDragMonitor = dragMonitor
        self.permissionProvider = resolvedProvider
        self.pollingIntervalNanoseconds = pollingIntervalNanoseconds
        self.permissionStatus = dragMonitor?.permissionStatus ?? TriggerPermissionStatus(
            isAccessibilityTrusted: resolvedProvider.isAccessibilityTrusted,
            isInputMonitoringGranted: resolvedProvider.isInputMonitoringGranted,
            isEventTapAvailable: false
        )
        bindToMonitorIfNeeded()
    }

    isolated deinit {
        permissionPollingTask?.cancel()
        permissionPollingTask = nil
        monitorPermissionCancellable?.cancel()
        monitorPermissionCancellable = nil
    }

    private func bindToMonitorIfNeeded() {
        guard let monitor = resolvedDragMonitor else { return }
        guard observedMonitor !== monitor else { return }
        observedMonitor = monitor
        monitorPermissionCancellable?.cancel()
        monitorPermissionCancellable = monitor.$permissionStatus
            .dropFirst()
            .sink { [weak self] newStatus in
                guard let self else { return }
                self.applyPermissionStatus(newStatus, deferRecordingCancel: true)
            }
    }

    private func applyPermissionStatus(_ updated: TriggerPermissionStatus, deferRecordingCancel: Bool = false) {
        if updated != permissionStatus {
            permissionStatus = updated
        }
        if !updated.canUseCustomKeybind && isRecordingKeybind {
            if deferRecordingCancel {
                // Defer cancelling recording out of Combine's `@Published` willSet callback
                // so `endKeybindRecording()` never re-enters `refreshPermissionAndTriggerState()` mid-publish.
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.canUseCustomKeybind, self.isRecordingKeybind else { return }
                    self.cancelKeybindRecording()
                }
            } else {
                cancelKeybindRecording()
            }
        }
    }

    public func refreshAccessibilityStatus(forceTapProbe: Bool = true) {
        bindToMonitorIfNeeded()
        let updated: TriggerPermissionStatus
        if let monitor = resolvedDragMonitor {
            updated = monitor.refreshPermissionAndTriggerState(forceTapProbe: forceTapProbe)
        } else {
            updated = GlobalDragMonitor.checkPermissionStatus(
                activeMonitor: nil,
                permissionProvider: permissionProvider,
                previousStatus: forceTapProbe ? nil : permissionStatus
            )
        }
        applyPermissionStatus(updated)
    }

    public func startPermissionPolling() {
        bindToMonitorIfNeeded()
        guard permissionPollingTask == nil else { return }
        let interval = pollingIntervalNanoseconds
        permissionPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if interval > 0 {
                    try? await Task.sleep(nanoseconds: interval)
                }
                guard !Task.isCancelled, let self else { break }
                self.refreshAccessibilityStatus(forceTapProbe: false)
            }
        }
    }

    public func stopPermissionPolling() {
        permissionPollingTask?.cancel()
        permissionPollingTask = nil
    }

    public func requestAccessibility() {
        _ = permissionProvider.requestAccessibilityPrompt()
        refreshAccessibilityStatus()
    }

    public func requestInputMonitoring() {
        _ = permissionProvider.requestInputMonitoring()
        refreshAccessibilityStatus()
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    public func selectTriggerMode(_ mode: TriggerMode) {
        keybindValidationMessage = nil
        switch mode {
        case .defaultShift:
            cancelKeybindRecording()
            var config = preferences.triggerKeybindConfig
            config.mode = .defaultShift
            preferences.triggerKeybindConfig = config
            _ = resolvedDragMonitor?.refreshPermissionAndTriggerState()

        case .custom:
            refreshAccessibilityStatus()
            guard canUseCustomKeybind else {
                keybindValidationMessage = "Grant required permissions in the Permissions tab before using a custom keybind."
                return
            }
            var config = preferences.triggerKeybindConfig
            if config.customCombo != nil {
                config.mode = .custom
                preferences.triggerKeybindConfig = config
                _ = resolvedDragMonitor?.refreshPermissionAndTriggerState()
            } else {
                startKeybindRecording()
            }
        }
    }

    public func setDistinguishLeftRightModifiers(_ distinguish: Bool) {
        guard canUseCustomKeybind, !isRecordingKeybind else { return }
        keybindValidationMessage = nil
        var config = preferences.triggerKeybindConfig
        config.distinguishLeftRightModifiers = distinguish
        preferences.triggerKeybindConfig = config
        _ = resolvedDragMonitor?.refreshPermissionAndTriggerState()
    }

    public func startKeybindRecording() {
        refreshAccessibilityStatus()
        guard canUseCustomKeybind else {
            keybindValidationMessage = "Grant required permissions in the Permissions tab before recording a custom keybind."
            return
        }

        let distinguish = preferences.triggerKeybindConfig.distinguishLeftRightModifiers
        keybindRecorder.start(distinguishLeftRight: distinguish)
        recordingPreviewChips = []
        keybindValidationMessage = nil

        guard let monitor = resolvedDragMonitor else {
            keybindRecorder.cancel()
            keybindValidationMessage = "Keyboard monitor is not active."
            return
        }

        let started = monitor.beginKeybindRecording(
            handler: { [weak self] type, keyCode, flagsRaw, isAutorepeat in
                self?.handleRecordedEvent(type: type, keyCode: keyCode, flagsRawValue: flagsRaw, isAutorepeat: isAutorepeat)
            },
            onInterrupted: { [weak self] message in
                guard let self else { return }
                self.keybindRecorder.cancel()
                self.isRecordingKeybind = false
                self.recordingPreviewChips = []
                self.refreshAccessibilityStatus()
                self.keybindValidationMessage = message
            }
        )

        if started {
            isRecordingKeybind = true
        } else {
            let tapError = monitor.lastEventTapError
            keybindRecorder.cancel()
            isRecordingKeybind = false
            refreshAccessibilityStatus()
            keybindValidationMessage = tapError ?? "Unable to capture keystrokes. Check permissions in the Permissions tab."
        }
    }

    public func cancelKeybindRecording() {
        guard isRecordingKeybind else { return }
        keybindRecorder.cancel()
        isRecordingKeybind = false
        recordingPreviewChips = []
        keybindValidationMessage = nil
        resolvedDragMonitor?.endKeybindRecording()
    }

    private func handleRecordedEvent(
        type: CGEventType,
        keyCode: UInt16,
        flagsRawValue: UInt64,
        isAutorepeat: Bool
    ) {
        let event: TriggerRecordEvent
        switch type {
        case .keyDown:
            event = keybindRecorder.handleKeyDown(
                keyCode: keyCode,
                flagsRawValue: flagsRawValue,
                isAutorepeat: isAutorepeat,
                isKeyDown: { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
            )
        case .keyUp:
            event = keybindRecorder.handleKeyUp(keyCode: keyCode, flagsRawValue: flagsRawValue)
        case .flagsChanged:
            event = keybindRecorder.handleFlagsChanged(keyCode: keyCode, flagsRawValue: flagsRawValue)
        default:
            return
        }

        let distinguish = keybindRecorder.distinguishLeftRight
        switch event {
        case .inProgress(let liveKeys):
            recordingPreviewChips = liveKeys.map { $0.displayName(distinguishLeftRight: distinguish) }
            keybindValidationMessage = nil

        case .committed(let combo):
            isRecordingKeybind = false
            recordingPreviewChips = []
            keybindValidationMessage = nil
            preferences.triggerKeybindConfig = TriggerKeybindConfig(
                mode: .custom,
                customCombo: combo,
                distinguishLeftRightModifiers: distinguish
            )
            resolvedDragMonitor?.endKeybindRecording()

        case .cancelled:
            isRecordingKeybind = false
            recordingPreviewChips = []
            keybindValidationMessage = nil
            resolvedDragMonitor?.endKeybindRecording()

        case .invalid(let error):
            recordingPreviewChips = []
            keybindValidationMessage = error.localizedDescription

        case .ignored:
            break
        }
    }

    public var displayCustomFolderPath: String {
        preferences.configuredOutputFolderURL.path
    }

    public func chooseCustomFolder() {
        cancelKeybindRecording()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Folder"
        if panel.runModal() == .OK, let url = panel.url {
            preferences.customOutputFolderPath = url.path
            // INVARIANT: Do NOT touch preferences.saveInSameFolderAsSource!
        }
    }

    public func toggleSlice(_ target: TargetFormat, enable: Bool) {
        var current = preferences.enabledSlices(for: selectedCategory)
        if enable {
            if !current.contains(target) {
                current.append(target)
            }
        } else {
            if current.count > 1 {
                current.removeAll { $0 == target }
            }
        }
        preferences.setEnabledSlices(current, for: selectedCategory)
    }

    public func moveSlice(_ target: TargetFormat, direction: Int) {
        var current = preferences.enabledSlices(for: selectedCategory)
        guard let idx = current.firstIndex(of: target) else { return }
        let newIdx = idx + direction
        guard newIdx >= 0 && newIdx < current.count else { return }
        current.swapAt(idx, newIdx)
        preferences.setEnabledSlices(current, for: selectedCategory)
    }

    public func togglePipeline(_ pipeline: ConversionPipeline) {
        var updated = pipeline
        updated.isEnabled.toggle()
        preferences.updatePipeline(updated)
    }

    public func deletePipeline(_ pipeline: ConversionPipeline) {
        preferences.deletePipeline(id: pipeline.id)
    }

    public func resetPipelines() {
        preferences.resetPipelines()
    }

    public func openPipelinesFolder() {
        try? FileManager.default.createDirectory(at: preferences.pipelinesDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(preferences.pipelinesDirectoryURL)
    }

    public func reloadPipelines() {
        preferences.reloadPipelinesFromDisk()
        bannerMessage = "Pipelines reloaded from disk."
    }

    public func backupNow() {
        do {
            let url = try preferences.createBackup(reason: "manual")
            bannerMessage = "Backup created: \(url.lastPathComponent)"
        } catch {
            bannerMessage = "Backup failed: \(error.localizedDescription)"
        }
    }

    public func openBackupsFolder() {
        try? FileManager.default.createDirectory(at: preferences.backupsDirectoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(preferences.backupsDirectoryURL)
    }

    public func allowedSourceAppDescriptors() -> [AllowedSourceAppDescriptor] {
        preferences.allowedSourceBundleIDs.map {
            AllowedSourceAppHelper.resolveDescriptor(bundleIdentifier: $0)
        }
    }

    public func chooseAllowedSourceApplication() {
        cancelKeybindRecording()
        allowedAppsMessage = nil
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = "Add App"
        if FileManager.default.fileExists(atPath: "/Applications") {
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            addAllowedSourceApplication(at: url)
        }
    }

    public func addAllowedSourceApplication(at url: URL) {
        switch AllowedSourceAppHelper.addApplication(at: url, to: preferences) {
        case .added:
            allowedAppsMessage = nil
        case .alreadyExists(let bundleID, let displayName):
            if bundleID.lowercased() == DragSessionStateMachine.finderBundleIdentifier.lowercased() {
                allowedAppsMessage = "Finder is already enabled by default."
            } else {
                allowedAppsMessage = "\(displayName) is already in the allowed applications list."
            }
        case .invalidBundle:
            allowedAppsMessage = "The selected item does not have a valid application bundle identifier."
        case .selfApplicationRejected:
            allowedAppsMessage = "lemonin cannot be added as a source application."
        }
    }

    public func removeAllowedSourceApplication(bundleIdentifier: String) {
        preferences.removeAllowedSourceApplication(bundleIdentifier: bundleIdentifier)
        allowedAppsMessage = nil
    }
}

@MainActor
public struct SettingsView: View {
    @ObservedObject public var viewModel: SettingsViewModel
    @ObservedObject public var preferences: AppPreferences

    @MainActor
    public init(viewModel: SettingsViewModel? = nil, preferences: AppPreferences = .shared) {
        self.preferences = preferences
        self.viewModel = viewModel ?? SettingsViewModel(preferences: preferences)
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: Binding(
                get: { viewModel.selectedTab },
                set: { viewModel.selectedTab = $0 }
            )) {
                ForEach(SettingsTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.systemImage).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            Group {
                switch viewModel.selectedTab {
                case .general:
                    generalTabView
                case .slices:
                    slicesTabView
                case .pipelines:
                    pipelinesTabView
                case .permissions:
                    permissionsTabView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        }
        .frame(width: 500, height: 460)
        .onAppear {
            viewModel.refreshAccessibilityStatus()
            viewModel.startPermissionPolling()
            viewModel.allowedAppsMessage = nil
        }
        .onDisappear {
            viewModel.stopPermissionPolling()
            viewModel.cancelKeybindRecording()
        }
        .onChange(of: viewModel.selectedTab) { newTab in
            viewModel.cancelKeybindRecording()
            if newTab == .permissions || newTab == .general {
                viewModel.refreshAccessibilityStatus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshAccessibilityStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            viewModel.cancelKeybindRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            viewModel.cancelKeybindRecording()
        }
        .sheet(isPresented: $viewModel.isShowingAddPipelineSheet, onDismiss: {
            viewModel.pipelineToEdit = nil
        }) {
            PipelineBuilderSheet(preferences: preferences, pipelineToEdit: viewModel.pipelineToEdit)
        }
    }

    private var generalTabView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                triggerKeybindSection

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Enable Sound Effects", isOn: Binding(
                        get: { preferences.isSoundEffectsEnabled },
                        set: { preferences.isSoundEffectsEnabled = $0 }
                    ))
                    .font(.headline)

                    Text("Plays sound feedback when hovering over radial slices and upon successful conversion.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    Text("Converted File Destination")
                        .font(.headline)

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Save in the same folder as the source file", isOn: Binding(
                            get: { preferences.saveInSameFolderAsSource },
                            set: { preferences.saveInSameFolderAsSource = $0 }
                        ))
                        .toggleStyle(.checkbox)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Custom Output Folder:")
                                .font(.subheadline)
                                .foregroundColor(.primary)

                            HStack(spacing: 8) {
                                Text(viewModel.displayCustomFolderPath)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(NSColor.controlBackgroundColor))
                                    .cornerRadius(6)

                                Button("Choose...") {
                                    viewModel.chooseCustomFolder()
                                }
                            }
                        }
                        .padding(.leading, 20)

                        Text("When enabled, dropped files save alongside originals. Dragged text, clipboard conversions, and fallback outputs save to the custom folder (or Downloads).")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.leading, 20)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Multi-layer Slices Style")
                        .font(.headline)

                    RadialStyleComparisonPreview(selectedStyle: Binding(
                        get: { preferences.radialMenuStyle },
                        set: { preferences.radialMenuStyle = $0 }
                    ))

                    Text(preferences.radialMenuStyle.detailDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Allowed Source Applications")
                                .font(.headline)

                            Text("Only files or text dragged from these applications trigger the lemon radial menu. Finder is always enabled.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Button(action: { viewModel.chooseAllowedSourceApplication() }) {
                            Label("Add App...", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let message = viewModel.allowedAppsMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    let apps = viewModel.allowedSourceAppDescriptors()
                    VStack(spacing: 6) {
                        ForEach(apps) { app in
                            HStack(spacing: 10) {
                                Image(nsImage: AllowedSourceAppHelper.icon(for: app))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 22, height: 22)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.displayName)
                                        .fontWeight(.medium)
                                        .lineLimit(1)

                                    Text(app.isInstalled ? app.bundleIdentifier : "\(app.bundleIdentifier) • Not installed")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if app.isPinnedDefault {
                                    Label("Always On", systemImage: "lock.fill")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .help("Finder is always enabled and cannot be removed.")
                                } else {
                                    Button(action: {
                                        viewModel.removeAllowedSourceApplication(bundleIdentifier: app.bundleIdentifier)
                                    }) {
                                        Image(systemName: "trash")
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Remove \(app.displayName)")
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                            .cornerRadius(6)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Launch lemonin at Login", isOn: Binding(
                        get: { preferences.launchAtLogin },
                        set: { preferences.launchAtLogin = $0 }
                    ))
                    .font(.headline)

                    Text("Automatically launches lemonin in the background to keep the radial companion active.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            viewModel.allowedAppsMessage = nil
            viewModel.keybindValidationMessage = nil
        }
    }

    private var triggerKeybindSection: some View {
        let config = preferences.triggerKeybindConfig
        let effectiveMode: TriggerMode = (viewModel.canUseCustomKeybind && (config.isCustomActive || viewModel.isRecordingKeybind))
            ? .custom
            : .defaultShift
        let distinguish = config.distinguishLeftRightModifiers

        return VStack(alignment: .leading, spacing: 10) {
            Text("Trigger Keybind")
                .font(.headline)

            Text("Hold this trigger while dragging files or text to open the radial menu. Only one trigger is active at a time.")
                .font(.caption)
                .foregroundColor(.secondary)

            Picker("Active Trigger", selection: Binding<TriggerMode>(
                get: { effectiveMode },
                set: { viewModel.selectTriggerMode($0) }
            )) {
                Text("Use default Shift (⇧)").tag(TriggerMode.defaultShift)
                Text("Custom keybind").tag(TriggerMode.custom)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(!viewModel.canUseCustomKeybind)

            if !viewModel.canUseCustomKeybind {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(permissionLockMessage)
                            .font(.caption)
                            .foregroundColor(.primary)

                        HStack(spacing: 8) {
                            Button("Open Permissions") {
                                viewModel.selectedTab = .permissions
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if config.isCustomActive {
                                Button("Use Default Shift") {
                                    viewModel.selectTriggerMode(.defaultShift)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    Group {
                        if viewModel.isRecordingKeybind {
                            if viewModel.recordingPreviewChips.isEmpty {
                                Text("Hold 1–4 keys, then release…")
                                    .font(.caption)
                                    .foregroundColor(.accentColor)
                            } else {
                                keyChipsRow(viewModel.recordingPreviewChips, highlighted: true)
                            }
                        } else if let combo = config.customCombo {
                            keyChipsRow(
                                combo.chipLabels(distinguishLeftRight: distinguish),
                                highlighted: config.isCustomActive && viewModel.canUseCustomKeybind
                            )
                            .opacity((config.isCustomActive && viewModel.canUseCustomKeybind) ? 1.0 : 0.6)
                        } else {
                            Text("No custom keybind set")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(NSColor.controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(viewModel.isRecordingKeybind ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: viewModel.isRecordingKeybind ? 1.5 : 1)
                    )

                    if viewModel.isRecordingKeybind {
                        Button("Cancel") {
                            viewModel.cancelKeybindRecording()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("Record") {
                            viewModel.startKeybindRecording()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!viewModel.canUseCustomKeybind)
                    }
                }

                if viewModel.isRecordingKeybind {
                    Text("Hold 1–4 keys in any order and release to save. Press Esc to cancel.")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                } else if config.isCustomActive && viewModel.canUseCustomKeybind {
                    HStack(spacing: 8) {
                        Text("Exact match in any press order. Non-modifier keys are blocked only while dragging.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 4)
                        Button("Use Default Shift") {
                            viewModel.selectTriggerMode(.defaultShift)
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }

                if let warning = viewModel.keybindValidationMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(.orange)
                        Text(warning)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Left / Right Modifiers:")
                        .font(.subheadline)
                        .foregroundColor(.primary)

                    Picker("Left / Right Modifiers", selection: Binding<Bool>(
                        get: { preferences.triggerKeybindConfig.distinguishLeftRightModifiers },
                        set: { viewModel.setDistinguishLeftRightModifiers($0) }
                    )) {
                        Text("Treat left & right as the same (e.g., ⇧, ⌥)").tag(false)
                        Text("Distinguish left & right (e.g., Left ⌥, Right ⌥)").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .disabled(!viewModel.canUseCustomKeybind || viewModel.isRecordingKeybind)
                }
                .padding(.top, 2)
            }
            .padding(.leading, 18)
        }
    }

    private var permissionLockMessage: String {
        if !viewModel.isAccessibilityTrusted {
            return "Accessibility permission is required for drag detection and trigger keybinds."
        }
        return "Keyboard event tap permission is not granted (check Input Monitoring or re-enable Accessibility). lemonin stays on default Shift until granted."
    }

    @ViewBuilder
    private func keyChipsRow(_ chips: [String], highlighted: Bool) -> some View {
        FlowLayout(spacing: 5, alignment: .leading) {
            ForEach(Array(chips.enumerated()), id: \.offset) { idx, label in
                Text(label)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(highlighted ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.14))
                    .foregroundColor(highlighted ? .accentColor : .primary)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(highlighted ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .cornerRadius(5)

                if idx < chips.count - 1 {
                    Text("+")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private var slicesTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Source Category:")
                    .font(.headline)

                Picker("", selection: Binding(
                    get: { viewModel.selectedCategory },
                    set: { viewModel.selectedCategory = $0 }
                )) {
                    Text("Images").tag(SourceCategory.image)
                    Text("PDFs").tag(SourceCategory.pdf)
                    Text("Videos").tag(SourceCategory.video)
                    Text("Text").tag(SourceCategory.text)
                    Text("URLs").tag(SourceCategory.url)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Text("Select and reorder conversion formats displayed in the radial lemon pie. Same-format or unsupported targets are hidden automatically.")
                .font(.caption)
                .foregroundColor(.secondary)

            if viewModel.selectedCategory == .url {
                HStack {
                    Text("Markdown Link Format:")
                        .font(.subheadline)
                        .fontWeight(.medium)
                    Picker("", selection: Binding(
                        get: { preferences.urlMarkdownFormat },
                        set: { preferences.urlMarkdownFormat = $0 }
                    )) {
                        ForEach(URLMarkdownFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                .cornerRadius(6)
            }

            let currentSlices = preferences.enabledSlices(for: viewModel.selectedCategory)
            let allCandidates = viewModel.selectedCategory.allPossibleTargetFormats
            let displayFormats = currentSlices + allCandidates.filter { !currentSlices.contains($0) }

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(displayFormats) { target in
                        let isEnabled = currentSlices.contains(target)
                        HStack {
                            Image(systemName: target.systemImageName)
                                .frame(width: 20)
                                .foregroundColor(.accentColor)

                            Text(target.displayName)
                                .fontWeight(.medium)

                            if let badge = target.sliceBadgeLabel {
                                Text("(\(badge))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            if isEnabled {
                                let index = currentSlices.firstIndex(of: target) ?? 0

                                Button(action: { viewModel.moveSlice(target, direction: -1) }) {
                                    Image(systemName: "chevron.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)

                                Button(action: { viewModel.moveSlice(target, direction: 1) }) {
                                    Image(systemName: "chevron.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == currentSlices.count - 1)
                            }

                            Toggle("", isOn: Binding(
                                get: { isEnabled },
                                set: { viewModel.toggleSlice(target, enable: $0) }
                            ))
                            .labelsHidden()
                            .disabled(isEnabled && currentSlices.count <= 1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                        .cornerRadius(6)
                    }
                }
                .padding(.trailing, 10)
            }
            .frame(maxHeight: .infinity)

            HStack {
                Text("\(currentSlices.count) slices enabled")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Button("Reset to Defaults") {
                    preferences.setEnabledSlices(viewModel.selectedCategory.defaultTargetFormats, for: viewModel.selectedCategory)
                }
                .buttonStyle(.link)
            }
        }
    }

    private var pipelinesTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("🍋 Custom Pipelines")
                        .font(.headline)
                    Text("Automate multi-step conversions & actions on the lemon pie.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Button(action: {
                        viewModel.pipelineToEdit = nil
                        viewModel.isShowingAddPipelineSheet = true
                    }) {
                        Label("New Pipeline", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Menu {
                        Button {
                            viewModel.openPipelinesFolder()
                        } label: {
                            Label("Open Folder", systemImage: "folder")
                        }

                        Button {
                            viewModel.reloadPipelines()
                        } label: {
                            Label("Reload from Disk", systemImage: "arrow.clockwise")
                        }

                        Button {
                            viewModel.backupNow()
                        } label: {
                            Label("Backup Now", systemImage: "arrow.down.doc")
                        }

                        Button {
                            viewModel.openBackupsFolder()
                        } label: {
                            Label("Backups…", systemImage: "archivebox")
                        }

                        Divider()

                        Button(role: .destructive) {
                            viewModel.resetPipelines()
                        } label: {
                            Label("Reset to Default Presets", systemImage: "arrow.counterclockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 14))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("More pipeline actions")
                }
                .fixedSize()
            }

            if let msg = viewModel.bannerMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundColor(.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }

            let pipelinesList = preferences.pipelines

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 8) {
                    ForEach(pipelinesList) { pipeline in
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: pipeline.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 32, height: 32)
                                .foregroundColor(.accentColor)
                                .background(Color.accentColor.opacity(0.12))
                                .cornerRadius(8)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(pipeline.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if !pipeline.description.isEmpty {
                                    Text(pipeline.description)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }

                                FlowLayout(spacing: 4) {
                                    ForEach(pipeline.supportedSources, id: \.self) { source in
                                        let badgeColor = sourceCategoryPillColor(source)
                                        Text(sourceCategoryPillText(source))
                                            .font(.system(size: 10, weight: .semibold))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(badgeColor.opacity(0.14))
                                            .foregroundColor(badgeColor)
                                            .cornerRadius(4)
                                    }

                                    ForEach(pipeline.steps) { step in
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundColor(.secondary)

                                        Text(pipelineStepPillText(step))
                                            .font(.system(size: 10, weight: .semibold, design: stepIsCommand(step) ? .monospaced : .rounded))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(pipelineStepPillColor(step).opacity(0.14))
                                            .foregroundColor(pipelineStepPillColor(step))
                                            .cornerRadius(4)
                                    }
                                }
                                .padding(.top, 2)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 6) {
                                Button(action: {
                                    viewModel.pipelineToEdit = pipeline
                                    viewModel.isShowingAddPipelineSheet = true
                                }) {
                                    Image(systemName: "pencil")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("Edit Pipeline")

                                Toggle("", isOn: Binding(
                                    get: { pipeline.isEnabled },
                                    set: { _ in viewModel.togglePipeline(pipeline) }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()

                                Button(action: { viewModel.deletePipeline(pipeline) }) {
                                    Image(systemName: "trash")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .disabled(pipelinesList.count <= 1)
                                .help("Delete Pipeline")
                            }
                            .fixedSize()
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(NSColor.controlBackgroundColor).opacity(0.7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                        .cornerRadius(9)
                        .opacity(pipeline.isEnabled ? 1.0 : 0.6)
                    }
                }
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text("\(pipelinesList.filter { $0.isEnabled }.count) / \(pipelinesList.count) pipelines active")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                Text("Changes apply immediately to radial pie")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            preferences.reloadPipelinesFromDisk()
        }
    }

    private func sourceCategoryPillText(_ category: SourceCategory) -> String {
        switch category {
        case .image: return "🖼️ \(category.displayName)"
        case .pdf: return "📄 \(category.displayName)"
        case .video: return "🎬 \(category.displayName)"
        case .text: return "📝 \(category.displayName)"
        case .url: return "🔗 \(category.displayName)"
        case .unknown: return "📁 \(category.displayName)"
        }
    }

    private func sourceCategoryPillColor(_ category: SourceCategory) -> Color {
        switch category {
        case .image: return .purple
        case .pdf: return .red
        case .video: return .indigo
        case .text: return .teal
        case .url: return .pink
        case .unknown: return .secondary
        }
    }

    private func stepIsCommand(_ step: PipelineStep) -> Bool {
        if case .runCommand = step.kind { return true }
        return false
    }

    private func pipelineStepPillText(_ step: PipelineStep) -> String {
        switch step.kind {
        case .convert(let target, _):
            return "→ \(target.displayName)"
        case .action(let action):
            return action.displayName
        case .runCommand(let config):
            let bin = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isWhitespace)
                .first
                .map(String.init) ?? "cmd"
            return "$ \(bin)"
        case .askInput(let config):
            return "\(config.icon) \(config.title)"
        }
    }

    private func pipelineStepPillColor(_ step: PipelineStep) -> Color {
        switch step.kind {
        case .convert: return .blue
        case .action: return .green
        case .runCommand: return .orange
        case .askInput: return .yellow
        }
    }

    private var permissionsTabView: some View {
        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 14) {
                    Spacer(minLength: 0)

                    Image(systemName: viewModel.canUseCustomKeybind ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .foregroundColor(viewModel.canUseCustomKeybind ? .green : .orange)

                    Text(permissionsHeading)
                        .font(.title3)
                        .fontWeight(.semibold)

                    Text("lemonin requires Accessibility permission to detect your trigger keybind (default Shift or a custom keybind) and cursor position when you drag files in Finder, Desktop, or other apps.")
                        .multilineTextAlignment(.center)
                        .font(.body)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 16)

                    VStack(alignment: .leading, spacing: 8) {
                        permissionStatusRow(
                            title: "Accessibility",
                            detail: viewModel.isAccessibilityTrusted
                                ? "Granted — drag detection and default Shift are ready."
                                : "Required for global drag detection and trigger keybinds.",
                            isGranted: viewModel.isAccessibilityTrusted
                        )

                        Divider()

                        permissionStatusRow(
                            title: "Custom Keybind Event Tap",
                            detail: viewModel.canUseCustomKeybind
                                ? "Ready — custom multi-key triggers and drag key blocking are enabled."
                                : (!viewModel.isAccessibilityTrusted
                                    ? "Locked until Accessibility permission is granted."
                                    : "Blocked by macOS — grant Input Monitoring or re-enable Accessibility."),
                            isGranted: viewModel.canUseCustomKeybind
                        )
                    }
                    .padding(12)
                    .background(Color(NSColor.controlBackgroundColor).opacity(0.65))
                    .cornerRadius(8)
                    .padding(.horizontal, 12)

                    if !viewModel.canUseCustomKeybind {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                                .padding(.top, 1)

                            Text(
                                !viewModel.isAccessibilityTrusted
                                    ? "Drag detection and trigger keybinds are disabled until Accessibility permission is granted."
                                    : "Keyboard event tap could not be created. Grant Input Monitoring permission (or toggle lemonin off and on in Accessibility after updating; macOS may require relaunching lemonin for Input Monitoring). lemonin will stay on default Shift until granted."
                            )
                            .font(.caption)
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.12))
                        .cornerRadius(8)
                        .padding(.horizontal, 12)
                    }

                    FlowLayout(spacing: 10, alignment: .center) {
                        if !viewModel.isAccessibilityTrusted {
                            Button("Grant Permission") {
                                viewModel.requestAccessibility()
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Open Accessibility Settings") {
                                viewModel.openAccessibilitySettings()
                            }
                        } else if !viewModel.isEventTapAvailable {
                            Button("Grant Input Monitoring") {
                                viewModel.requestInputMonitoring()
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Open Input Monitoring") {
                                viewModel.openInputMonitoringSettings()
                            }

                            Button("Open Accessibility") {
                                viewModel.openAccessibilitySettings()
                            }
                        }

                        Button("Refresh Status") {
                            viewModel.refreshAccessibilityStatus()
                        }
                    }
                    .padding(.top, 4)

                    Spacer(minLength: 0)
                }
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private var permissionsHeading: String {
        if viewModel.canUseCustomKeybind {
            return "All Permissions Granted"
        }
        if !viewModel.isAccessibilityTrusted {
            return "Accessibility Permission Needed"
        }
        return "Custom Keybind Permission Needed"
    }

    private func permissionStatusRow(title: String, detail: String, isGranted: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundColor(isGranted ? .green : .orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 0)
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        computeRows(proposalWidth: proposal.width, subviews: subviews).totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = computeRows(proposalWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in result.rows {
            let rowWidth = row.items.reduce(CGFloat.zero) { $0 + $1.size.width }
                + spacing * CGFloat(max(0, row.items.count - 1))

            let startX: CGFloat
            switch alignment {
            case .center:
                startX = bounds.minX + (bounds.width - rowWidth) / 2
            case .trailing:
                startX = bounds.maxX - rowWidth
            default:
                startX = bounds.minX
            }

            var x = startX
            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }

            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(proposalWidth: CGFloat?, subviews: Subviews) -> (rows: [Row], totalSize: CGSize) {
        let maxWidth: CGFloat
        if let proposalWidth, proposalWidth.isFinite {
            maxWidth = max(0, proposalWidth)
        } else {
            maxWidth = .infinity
        }

        var rows: [Row] = []
        var currentRow = Row()

        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if maxWidth.isFinite && size.width > maxWidth {
                let constrained = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                size = CGSize(width: min(constrained.width, maxWidth), height: constrained.height)
            }
            let neededWidth = currentRow.items.isEmpty ? size.width : currentRow.width + spacing + size.width

            if !currentRow.items.isEmpty && neededWidth > maxWidth {
                rows.append(currentRow)
                currentRow = Row()
            }

            if !currentRow.items.isEmpty {
                currentRow.width += spacing
            }
            currentRow.items.append((subview: subview, size: size))
            currentRow.width += size.width
            currentRow.height = max(currentRow.height, size.height)
        }

        if !currentRow.items.isEmpty {
            rows.append(currentRow)
        }

        let totalHeight = rows.reduce(CGFloat.zero) { $0 + $1.height }
            + spacing * CGFloat(max(0, rows.count - 1))
        let maxRowWidth = rows.map(\.width).max() ?? 0
        let reportedWidth = maxWidth.isFinite ? min(maxRowWidth, maxWidth) : maxRowWidth

        return (rows: rows, totalSize: CGSize(width: reportedWidth, height: totalHeight))
    }
}
