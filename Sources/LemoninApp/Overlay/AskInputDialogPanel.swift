import AppKit
import LemoninCore
import SwiftUI

@MainActor
public final class AskInputFloatingPanel: NSPanel {
    public var onEscapePressed: (() -> Void)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isReleasedWhenClosed = false
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

@MainActor
public final class AskInputDialogPresenter: InputPrompting {
    public static let shared = AskInputDialogPresenter()

    private var activePanel: AskInputFloatingPanel?

    public init() {}

    public nonisolated func prompt(
        config: AskInputStepConfig,
        context: AskInputPromptContext
    ) async throws -> [String: String]? {
        try Task.checkCancellation()
        return await MainActor.run {
            self
        }.presentOnMainActor(config: config, context: context)
    }

    private func presentOnMainActor(
        config: AskInputStepConfig,
        context: AskInputPromptContext
    ) async -> [String: String]? {
        // Dismiss any stale panel cleanly before presenting a new one
        activePanel?.orderOut(nil)
        activePanel = nil

        return await withCheckedContinuation { continuation in
            var resumed = false
            let finish: ([String: String]?) -> Void = { [weak self] result in
                guard !resumed else { return }
                resumed = true
                if let panel = self?.activePanel {
                    panel.orderOut(nil)
                    panel.contentViewController = nil
                    self?.activePanel = nil
                }
                continuation.resume(returning: result)
            }

            let dialogWidth = config.width.pixelWidth
            let rootView = AskInputDialogView(
                config: config,
                context: context,
                onSubmit: { values in finish(values) },
                onCancel: { finish(nil) }
            )

            let hosting = NSHostingController(rootView: rootView)
            hosting.view.translatesAutoresizingMaskIntoConstraints = false

            let fitting = hosting.view.fittingSize
            let panelHeight = min(max(fitting.height, 220), 660)
            let panelRect = NSRect(x: 0, y: 0, width: dialogWidth, height: panelHeight)

            let panel = AskInputFloatingPanel(contentRect: panelRect)
            panel.contentViewController = hosting
            panel.onEscapePressed = { finish(nil) }

            // Center on the active screen (where the mouse cursor is, or NSScreen.main)
            let mouseLoc = NSEvent.mouseLocation
            let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
            if let screen = targetScreen {
                let visible = screen.visibleFrame
                let originX = visible.midX - (dialogWidth / 2.0)
                let originY = visible.midY - (panelHeight / 2.0)
                panel.setFrameOrigin(NSPoint(x: originX, y: originY))
            } else {
                panel.center()
            }

            self.activePanel = panel
            panel.alphaValue = 0.0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)

            let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.08 : 0.16
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        }
    }
}

@MainActor
public final class AskInputDialogViewModel: ObservableObject {
    @Published public var stringValues: [String: String]
    @Published public var boolValues: [String: Bool]
    @Published public var sliderValues: [String: Double]
    @Published public var validationMessage: String? = nil

    public init(config: AskInputStepConfig) {
        var initStrings: [String: String] = [:]
        var initBools: [String: Bool] = [:]
        var initSliders: [String: Double] = [:]

        for field in config.fields {
            let key = field.sanitizedKey
            switch field.fieldType {
            case .toggle:
                initBools[key] = field.defaultBool
            case .slider:
                let lo = field.minValue ?? 0
                let hi = field.maxValue ?? 100
                let parsed = Double(field.defaultValue) ?? lo
                initSliders[key] = min(max(parsed, lo), hi)
            case .choice:
                if !field.defaultValue.isEmpty {
                    initStrings[key] = field.defaultValue
                } else if let first = field.options.first {
                    initStrings[key] = first.value
                } else {
                    initStrings[key] = ""
                }
            case .secret:
                initStrings[key] = ""
            case .text, .number, .path:
                initStrings[key] = field.defaultValue
            }
        }

        self.stringValues = initStrings
        self.boolValues = initBools
        self.sliderValues = initSliders
    }
}

@MainActor
public struct AskInputDialogView: View {
    public let config: AskInputStepConfig
    public let context: AskInputPromptContext
    public let isPreview: Bool
    public let onSubmit: ([String: String]) -> Void
    public let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var viewModel: AskInputDialogViewModel
    @FocusState private var focusedFieldKey: String?

    private static let lemonYellow = Color(red: 0.99, green: 0.88, blue: 0.28)
    private static let lemonAmber = Color(red: 0.96, green: 0.62, blue: 0.04)
    private static let lemonOrange = Color(red: 0.98, green: 0.57, blue: 0.24)

    public init(
        config: AskInputStepConfig,
        context: AskInputPromptContext,
        isPreview: Bool = false,
        onSubmit: @escaping ([String: String]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.config = config
        self.context = context
        self.isPreview = isPreview
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        _viewModel = StateObject(wrappedValue: AskInputDialogViewModel(config: config))
    }

    private var isDark: Bool { colorScheme == .dark }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(
                LinearGradient(
                    colors: isDark
                        ? [Color(red: 0.145, green: 0.14, blue: 0.13), Color(red: 0.105, green: 0.105, blue: 0.12)]
                        : [Color(red: 1.0, green: 0.992, blue: 0.96), Color.white],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
    }

    private var borderStrokeColor: Color {
        isDark ? Self.lemonYellow.opacity(0.28) : Self.lemonAmber.opacity(0.32)
    }

    private var dividerColor: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top citrus gradient bar
            LinearGradient(
                colors: [Self.lemonYellow, Self.lemonAmber, Self.lemonOrange],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 6)

            headerSection
            Divider().overlay(dividerColor)

            fileContextBar
            Divider().overlay(dividerColor)

            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    renderGroupedItems()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        renderGroupedItems()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 420)
            }

            if let validationMessage = viewModel.validationMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(validationMessage)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(.red)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.red.opacity(0.35), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            Divider().overlay(dividerColor)
            footerSection
        }
        .frame(width: config.width.pixelWidth)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(borderStrokeColor, lineWidth: 1.5)
        )
        .onAppear {
            guard !isPreview else { return }
            if let firstTextual = config.fields.first(where: {
                $0.fieldType == .text || $0.fieldType == .number || $0.fieldType == .secret
            }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    focusedFieldKey = firstTextual.sanitizedKey
                }
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Self.lemonYellow.opacity(0.26), Self.lemonOrange.opacity(0.24)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Self.lemonAmber.opacity(0.45), lineWidth: 1)
                    )
                Text(config.icon)
                    .font(.system(size: 20))
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(config.title.isEmpty ? "Enter Input" : config.title)
                    .font(.system(size: 14.5, weight: .bold))
                    .lineLimit(1)
                if !config.subtitle.isEmpty {
                    Text(config.subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel (Esc)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var fileContextBar: some View {
        HStack(spacing: 8) {
            Image(systemName: fileIconName(for: context.primaryFileURL))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Self.lemonAmber)

            Text(context.displayFileName)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            Text(context.displayMetaLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Self.lemonAmber.opacity(isDark ? 0.07 : 0.09))
    }

    private var footerSection: some View {
        HStack(spacing: 10) {
            Spacer()

            Button(action: onCancel) {
                HStack(spacing: 5) {
                    Text("Cancel")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("⎋")
                        .font(.system(size: 10.5, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .overlay(
                    Capsule()
                        .stroke(Color.primary.opacity(0.16), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)

            Button(action: handleSubmit) {
                HStack(spacing: 5) {
                    Text(config.submitLabel.isEmpty ? "Continue" : config.submitLabel)
                        .font(.system(size: 12.5, weight: .bold))
                    Text("↩")
                        .font(.system(size: 10.5, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.black.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .foregroundColor(Color(red: 0.11, green: 0.10, blue: 0.09))
                .padding(.horizontal, 18)
                .padding(.vertical, 7.5)
                .background(
                    LinearGradient(
                        colors: [Self.lemonYellow, Self.lemonAmber],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(Capsule())
                .shadow(color: Self.lemonAmber.opacity(0.35), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(isDark ? Color.black.opacity(0.16) : Self.lemonYellow.opacity(0.12))
    }

    @ViewBuilder
    private func renderGroupedItems() -> some View {
        let rows = groupItemsIntoRows(config.items)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            switch row {
            case .single(let item):
                renderItem(item)
            case .pair(let left, let right):
                HStack(alignment: .top, spacing: 12) {
                    renderField(left)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    renderField(right)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private enum FormRow {
        case single(AskInputItem)
        case pair(AskInputFieldConfig, AskInputFieldConfig)
    }

    private func groupItemsIntoRows(_ items: [AskInputItem]) -> [FormRow] {
        var rows: [FormRow] = []
        var idx = 0
        while idx < items.count {
            let current = items[idx]
            if case .field(let f1) = current.kind,
               f1.layout == .half,
               idx + 1 < items.count,
               case .field(let f2) = items[idx + 1].kind,
               f2.layout == .half {
                rows.append(.pair(f1, f2))
                idx += 2
            } else {
                rows.append(.single(current))
                idx += 1
            }
        }
        return rows
    }

    @ViewBuilder
    private func renderItem(_ item: AskInputItem) -> some View {
        switch item.kind {
        case .field(let field):
            renderField(field)

        case .divider(let label):
            HStack(spacing: 8) {
                if !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(label.uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                Rectangle()
                    .fill(dividerColor)
                    .frame(height: 1)
            }
            .padding(.top, 4)

        case .note(let tone, let text):
            let isWarning = tone == .warning
            let accent: Color = isWarning ? Self.lemonAmber : .blue
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "lightbulb.fill")
                    .font(.system(size: 12))
                    .foregroundColor(accent)
                    .padding(.top, 1)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundColor(.primary.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(isDark ? 0.14 : 0.10))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(accent.opacity(0.32), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func renderField(_ field: AskInputFieldConfig) -> some View {
        let key = field.sanitizedKey

        if field.fieldType == .toggle {
            HStack(spacing: 10) {
                Text(field.label)
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { viewModel.boolValues[key] ?? field.defaultBool },
                    set: { viewModel.boolValues[key] = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Self.lemonAmber)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(isDark ? Color.white.opacity(0.05) : Self.lemonYellow.opacity(0.14))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(dividerColor, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(field.label)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if field.required {
                        Text("*")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Self.lemonAmber)
                    }
                    Spacer(minLength: 4)
                    Text(field.placeholderToken)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary.opacity(0.65))
                }

                switch field.fieldType {
                case .text, .number:
                    TextField(
                        field.placeholder,
                        text: Binding(
                            get: { viewModel.stringValues[key] ?? "" },
                            set: {
                                viewModel.stringValues[key] = $0
                                viewModel.validationMessage = nil
                            }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(isDark ? Color.white.opacity(0.06) : Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(
                                focusedFieldKey == key ? Self.lemonAmber : Color.primary.opacity(0.14),
                                lineWidth: focusedFieldKey == key ? 1.6 : 1
                            )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .focused($focusedFieldKey, equals: key)

                case .secret:
                    SecureField(
                        field.placeholder,
                        text: Binding(
                            get: { viewModel.stringValues[key] ?? "" },
                            set: {
                                viewModel.stringValues[key] = $0
                                viewModel.validationMessage = nil
                            }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(isDark ? Color.white.opacity(0.06) : Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(
                                focusedFieldKey == key ? Self.lemonAmber : Color.primary.opacity(0.14),
                                lineWidth: focusedFieldKey == key ? 1.6 : 1
                            )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .focused($focusedFieldKey, equals: key)

                case .choice:
                    if field.choiceStyle == .segmented && !field.options.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(field.options) { opt in
                                let isSelected = (viewModel.stringValues[key] ?? "") == opt.value
                                Button(action: {
                                    viewModel.stringValues[key] = opt.value
                                    viewModel.validationMessage = nil
                                }) {
                                    Text(opt.label)
                                        .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                                        .foregroundColor(isSelected ? Color(red: 0.11, green: 0.10, blue: 0.09) : .primary.opacity(0.8))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(
                                            Group {
                                                if isSelected {
                                                    LinearGradient(
                                                        colors: [Self.lemonYellow, Self.lemonAmber],
                                                        startPoint: .topLeading,
                                                        endPoint: .bottomTrailing
                                                    )
                                                } else {
                                                    Color.clear
                                                }
                                            }
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .background(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(dividerColor, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    } else {
                        Picker("", selection: Binding(
                            get: { viewModel.stringValues[key] ?? field.options.first?.value ?? "" },
                            set: {
                                viewModel.stringValues[key] = $0
                                viewModel.validationMessage = nil
                            }
                        )) {
                            ForEach(field.options) { opt in
                                Text(opt.label).tag(opt.value)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                case .slider:
                    let lo = field.minValue ?? 0
                    let hi = max(lo + 1, field.maxValue ?? 100)
                    let current = viewModel.sliderValues[key] ?? lo
                    VStack(spacing: 3) {
                        HStack(spacing: 10) {
                            Slider(
                                value: Binding(
                                    get: { viewModel.sliderValues[key] ?? lo },
                                    set: { viewModel.sliderValues[key] = $0 }
                                ),
                                in: lo...hi,
                                step: field.stepValue ?? 1
                            )
                            .tint(Self.lemonAmber)

                            Text(formattedSliderValue(current, unit: field.unit))
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundColor(isDark ? Self.lemonYellow : Color(red: 0.45, green: 0.27, blue: 0.0))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Self.lemonAmber.opacity(isDark ? 0.18 : 0.22))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .frame(minWidth: 54)
                        }

                        if let left = field.hintLeft, let right = field.hintRight, (!left.isEmpty || !right.isEmpty) {
                            HStack {
                                Text(left)
                                Spacer()
                                Text(right)
                            }
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        }
                    }

                case .path:
                    HStack(spacing: 8) {
                        Text((viewModel.stringValues[key] ?? "").isEmpty ? "Not selected" : (viewModel.stringValues[key] ?? ""))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor((viewModel.stringValues[key] ?? "").isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .background(isDark ? Color.white.opacity(0.06) : Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button(action: { openPathPicker(for: field) }) {
                            Label(
                                field.pickerMode == .folder ? "Choose…" : "Browse…",
                                systemImage: field.pickerMode == .folder ? "folder" : "doc"
                            )
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .background(Self.lemonAmber.opacity(isDark ? 0.18 : 0.22))
                            .foregroundColor(isDark ? Self.lemonYellow : Color(red: 0.45, green: 0.27, blue: 0.0))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Self.lemonAmber.opacity(0.4), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                case .toggle:
                    EmptyView()
                }
            }
        }
    }

    private func openPathPicker(for field: AskInputFieldConfig) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = (field.pickerMode == .file)
        panel.canChooseDirectories = (field.pickerMode == .folder)
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = (field.pickerMode == .folder)
        let current = viewModel.stringValues[field.sanitizedKey] ?? ""
        if !current.isEmpty {
            let expanded = (current as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            panel.directoryURL = field.pickerMode == .folder ? url : url.deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let selected = panel.url {
            viewModel.stringValues[field.sanitizedKey] = selected.path
            viewModel.validationMessage = nil
        }
    }

    private func handleSubmit() {
        var result: [String: String] = [:]

        for field in config.fields {
            let key = field.sanitizedKey
            switch field.fieldType {
            case .toggle:
                let on = viewModel.boolValues[key] ?? field.defaultBool
                result[key] = on ? field.trueValue : field.falseValue

            case .slider:
                let val = viewModel.sliderValues[key] ?? field.minValue ?? 0
                result[key] = formattedNumericString(val)

            case .number:
                let raw = (viewModel.stringValues[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if field.required && raw.isEmpty {
                    viewModel.validationMessage = "\"\(field.label)\" is required."
                    focusedFieldKey = key
                    return
                }
                if !raw.isEmpty {
                    guard let num = Double(raw) else {
                        viewModel.validationMessage = "\"\(field.label)\" must be a valid number."
                        focusedFieldKey = key
                        return
                    }
                    if let minVal = field.minValue, num < minVal {
                        viewModel.validationMessage = "\"\(field.label)\" must be at least \(formattedNumericString(minVal))."
                        focusedFieldKey = key
                        return
                    }
                    if let maxVal = field.maxValue, num > maxVal {
                        viewModel.validationMessage = "\"\(field.label)\" must be at most \(formattedNumericString(maxVal))."
                        focusedFieldKey = key
                        return
                    }
                }
                result[key] = raw

            case .text, .secret, .choice, .path:
                let raw = viewModel.stringValues[key] ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if field.required && trimmed.isEmpty {
                    viewModel.validationMessage = "\"\(field.label)\" is required."
                    focusedFieldKey = key
                    return
                }
                result[key] = field.fieldType == .path ? (raw as NSString).expandingTildeInPath : raw
            }
        }

        viewModel.validationMessage = nil
        onSubmit(result)
    }

    private func formattedNumericString(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }

    private func formattedSliderValue(_ value: Double, unit: String?) -> String {
        let num = formattedNumericString(value)
        guard let unit, !unit.isEmpty else { return num }
        return unit == "%" ? "\(num)%" : "\(num) \(unit)"
    }

    private func fileIconName(for url: URL) -> String {
        switch SourceCategory.from(url: url) {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .video: return "film"
        case .text: return "doc.plaintext"
        case .url: return "globe"
        case .unknown: return "doc"
        }
    }
}
