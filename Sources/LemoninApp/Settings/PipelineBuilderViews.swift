import SwiftUI
import AppKit
import LemoninCore

@MainActor
public final class PipelineBuilderViewModel: ObservableObject {
    @Published public var name: String
    @Published public var icon: String
    @Published public var description: String
    @Published public var selectedCategories: Set<SourceCategory>
    @Published public var steps: [PipelineStep]
    @Published public var shellInterpreter: String
    @Published public var isAdvancedMode: Bool = true
    @Published public var showingAddCommandSheet: Bool = false
    @Published public var showingAskInputSheet: Bool = false
    @Published public var showingSimpleCommandSheet: Bool = false
    @Published public var editingStepIndex: Int? = nil
    @Published public var showingIconPopover: Bool = false
    @Published public var activeTray: AddTrayKind? = nil

    public enum AddTrayKind: Equatable, Sendable {
        case convert
        case action
    }

    public let editingPipeline: ConversionPipeline?
    public var isEditing: Bool { editingPipeline != nil }

    public static let availableIcons = [
        "arrow.triangle.branch",
        "photo.stack",
        "doc.on.clipboard",
        "wand.and.stars",
        "bolt.fill",
        "sparkles",
        "folder",
        "paperplane",
        "arrow.up.doc",
        "gearshape",
        "slider.horizontal.3",
        "square.and.arrow.up",
        "film.stack"
    ]

    public init(preferences: AppPreferences = .shared, pipelineToEdit: ConversionPipeline? = nil) {
        self.editingPipeline = pipelineToEdit
        if let pipeline = pipelineToEdit {
            self.name = pipeline.name
            self.icon = pipeline.icon
            self.description = pipeline.description
            self.selectedCategories = Set(pipeline.supportedSources)
            self.steps = pipeline.steps
            self.shellInterpreter = pipeline.shellInterpreter
        } else {
            self.name = ""
            self.icon = "arrow.triangle.branch"
            self.description = ""
            self.selectedCategories = [.image]
            self.steps = []
            self.shellInterpreter = "/bin/zsh"
        }
    }

    public func moveStep(from: Int, to: Int) {
        guard from >= 0 && from < steps.count && to >= 0 && to < steps.count else { return }
        steps.swapAt(from, to)
    }

    public func removeStep(at: Int) {
        guard at >= 0 && at < steps.count else { return }
        steps.remove(at: at)
    }

    public func addStep(_ step: PipelineStep) {
        steps.append(step)
    }

    public func updateStep(at index: Int, with step: PipelineStep) {
        guard index >= 0 && index < steps.count else { return }
        steps[index] = step
    }

    public func toggleCategory(_ category: SourceCategory) {
        if selectedCategories.contains(category) {
            if selectedCategories.count > 1 {
                selectedCategories.remove(category)
            }
        } else {
            selectedCategories.insert(category)
        }
    }

    public func savePipeline(preferences: AppPreferences) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShell = shellInterpreter.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedShell = trimmedShell.isEmpty ? "/bin/zsh" : trimmedShell

        if let existing = editingPipeline {
            let updated = ConversionPipeline(
                id: existing.id,
                name: trimmedName,
                icon: icon,
                description: trimmedDesc,
                supportedSources: Array(selectedCategories),
                steps: steps,
                isEnabled: existing.isEnabled,
                shellInterpreter: resolvedShell
            )
            preferences.updatePipeline(updated)
        } else {
            let existingIDs = Set(preferences.pipelines.map(\.id))
            let slug = ConversionPipeline.makeSlug(from: trimmedName, existingIDs: existingIDs)
            let created = ConversionPipeline(
                id: slug,
                name: trimmedName,
                icon: icon,
                description: trimmedDesc,
                supportedSources: Array(selectedCategories),
                steps: steps,
                isEnabled: true,
                shellInterpreter: resolvedShell
            )
            preferences.addPipeline(created)
        }
    }
}

@MainActor
public struct PipelineBuilderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var preferences: AppPreferences
    @ObservedObject public var viewModel: PipelineBuilderViewModel

    public init(
        preferences: AppPreferences = .shared,
        pipelineToEdit: ConversionPipeline? = nil,
        viewModel: PipelineBuilderViewModel? = nil
    ) {
        self.preferences = preferences
        self.viewModel = viewModel ?? PipelineBuilderViewModel(preferences: preferences, pipelineToEdit: pipelineToEdit)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    identitySection
                    shellSection
                    triggerSourcesSection
                    stepsFlowSection
                }
                .padding(22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footerBar
        }
        .frame(width: 600, height: 610)
        .sheet(isPresented: $viewModel.showingAddCommandSheet) {
            let editingConfig: CommandStepConfig? = {
                guard let idx = viewModel.editingStepIndex,
                      idx >= 0 && idx < viewModel.steps.count,
                      case .runCommand(let config) = viewModel.steps[idx].kind else {
                    return nil
                }
                return config
            }()
            CommandStepBuilderSheet(
                existingConfig: editingConfig,
                availableInputFields: upstreamAskInputFields(before: viewModel.editingStepIndex ?? viewModel.steps.count)
            ) { config in
                if let idx = viewModel.editingStepIndex {
                    viewModel.updateStep(at: idx, with: .runCommand(config: config))
                } else {
                    viewModel.addStep(.runCommand(config: config))
                }
                viewModel.editingStepIndex = nil
            }
        }
        .sheet(isPresented: $viewModel.showingAskInputSheet) {
            let editingAskConfig: AskInputStepConfig? = {
                guard let idx = viewModel.editingStepIndex,
                      idx >= 0 && idx < viewModel.steps.count,
                      case .askInput(let config) = viewModel.steps[idx].kind else {
                    return nil
                }
                return config
            }()
            AskInputStepBuilderSheet(existingConfig: editingAskConfig) { config in
                if let idx = viewModel.editingStepIndex {
                    let existingID = viewModel.steps[idx].id
                    viewModel.updateStep(at: idx, with: .askInput(config: config, id: existingID))
                } else {
                    viewModel.addStep(.askInput(config: config))
                }
                viewModel.editingStepIndex = nil
            }
        }
    }

    private func upstreamAskInputFields(before stepIndex: Int) -> [AskInputFieldConfig] {
        let upper = min(max(0, stepIndex), viewModel.steps.count)
        var fields: [AskInputFieldConfig] = []
        var seenKeys = Set<String>()
        for idx in 0..<upper {
            if case .askInput(let cfg) = viewModel.steps[idx].kind {
                for f in cfg.fields where seenKeys.insert(f.sanitizedKey).inserted {
                    fields.append(f)
                }
            }
        }
        return fields
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.isEditing ? "Edit Pipeline" : "New Pipeline")
                    .font(.title3.weight(.bold))
                Text("Configure triggers, sequential steps, and shell execution")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Pipeline Identity")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Appears on the radial pie")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 10) {
                Button(action: { viewModel.showingIconPopover.toggle() }) {
                    Image(systemName: viewModel.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .foregroundColor(.accentColor)
                        .background(Color(NSColor.controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                        )
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .help("Choose pipeline icon")
                .popover(isPresented: $viewModel.showingIconPopover) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 5), spacing: 6) {
                        ForEach(PipelineBuilderViewModel.availableIcons, id: \.self) { iconName in
                            Button(action: {
                                viewModel.icon = iconName
                                viewModel.showingIconPopover = false
                            }) {
                                Image(systemName: iconName)
                                    .font(.system(size: 15))
                                    .frame(width: 34, height: 34)
                                    .background(viewModel.icon == iconName ? Color.accentColor.opacity(0.18) : Color(NSColor.controlBackgroundColor))
                                    .foregroundColor(viewModel.icon == iconName ? .accentColor : .primary)
                                    .cornerRadius(7)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }

                TextField("Pipeline Name (e.g. Convert to WebP & Copy)", text: $viewModel.name)
                    .textFieldStyle(.roundedBorder)
            }

            TextField("Optional description", text: $viewModel.description)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var shellSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Shell Interpreter")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Used for Run Command steps")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            TextField("/bin/zsh", text: $viewModel.shellInterpreter)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
        }
    }

    private var triggerSourcesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("When Shift-dragging…")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Select 1 or more input types")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(SourceCategory.allCases.filter { $0 != .unknown }, id: \.self) { category in
                    let isSelected = viewModel.selectedCategories.contains(category)
                    Button(action: {
                        viewModel.toggleCategory(category)
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: iconName(for: category))
                                .font(.system(size: 12))
                            Text(category.displayName)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(isSelected ? Color.accentColor.opacity(0.14) : Color(NSColor.controlBackgroundColor))
                        .foregroundColor(isSelected ? .accentColor : .secondary)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: 1)
                        )
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var stepsFlowSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Steps Flow (\(viewModel.steps.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Runs top to bottom; each step passes output to the next")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if viewModel.steps.isEmpty {
                VStack(spacing: 4) {
                    Text("No steps yet")
                        .font(.callout.weight(.medium))
                    Text("Choose Convert Format, System Action, or Run Command below.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                        .foregroundColor(.secondary.opacity(0.4))
                )
                .cornerRadius(10)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.steps.enumerated()), id: \.element.id) { idx, step in
                        if idx > 0 {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.secondary)
                                .padding(.vertical, 4)
                        }
                        stepCard(step: step, index: idx)
                    }
                }
            }

            addStepBar

            if viewModel.activeTray == .convert {
                inlineConvertTray
            } else if viewModel.activeTray == .action {
                inlineActionTray
            }
        }
    }

    @ViewBuilder
    private func stepCard(step: PipelineStep, index: Int) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.secondary.opacity(0.14))
                .clipShape(Circle())

            switch step.kind {
            case .convert(let target, let saveOutput):
                stepTypeBadge("Convert", color: .blue)

                Picker("", selection: Binding(
                    get: { target },
                    set: { newTarget in
                        viewModel.updateStep(at: index, with: .convert(target: newTarget, saveOutput: saveOutput, id: step.id))
                    }
                )) {
                    ForEach(TargetFormat.allCases, id: \.self) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .labelsHidden()
                .frame(width: 110)

                Toggle("Save output", isOn: Binding(
                    get: { saveOutput },
                    set: { newSave in
                        viewModel.updateStep(at: index, with: .convert(target: target, saveOutput: newSave, id: step.id))
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)

            case .action(let action):
                stepTypeBadge("Action", color: .green)

                Picker("", selection: Binding(
                    get: { action },
                    set: { newAction in
                        viewModel.updateStep(at: index, with: .action(newAction, id: step.id))
                    }
                )) {
                    ForEach(PipelineAction.allCases) { act in
                        Text(act.displayName).tag(act)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)

            case .runCommand(let config):
                stepTypeBadge("Command", color: .orange)

                Text(config.command)
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.1))
                    .cornerRadius(5)

                CommandOutputBadge(config: config)

                Button("Edit") {
                    viewModel.editingStepIndex = index
                    viewModel.showingAddCommandSheet = true
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.semibold))

            case .askInput(let config):
                stepTypeBadge("Ask Input", color: .yellow)

                Text("\(config.icon) \(config.title)")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                Text("\(config.fields.count) \(config.fields.count == 1 ? "field" : "fields")")
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14))
                    .foregroundColor(.secondary)
                    .cornerRadius(4)

                Button("Edit") {
                    viewModel.editingStepIndex = index
                    viewModel.showingAskInputSheet = true
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.semibold))
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Button(action: { viewModel.moveStep(from: index, to: index - 1) }) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("Move up")

                Button(action: { viewModel.moveStep(from: index, to: index + 1) }) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .disabled(index == viewModel.steps.count - 1)
                .help("Move down")

                Button(action: { viewModel.removeStep(at: index) }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove step")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .cornerRadius(10)
    }

    private func stepTypeBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundColor(color)
            .cornerRadius(6)
    }

    private var addStepBar: some View {
        HStack(spacing: 8) {
            addStepOptionButton(
                title: "Convert Format",
                subtitle: "WebP, PNG, MP4, PDF…",
                systemImage: "arrow.triangle.2.circlepath",
                isActive: viewModel.activeTray == .convert
            ) {
                viewModel.activeTray = (viewModel.activeTray == .convert) ? nil : .convert
            }

            addStepOptionButton(
                title: "System Action",
                subtitle: "Copy, Reveal, Open App",
                systemImage: "bolt.fill",
                isActive: viewModel.activeTray == .action
            ) {
                viewModel.activeTray = (viewModel.activeTray == .action) ? nil : .action
            }

            addStepOptionButton(
                title: "Run Command",
                subtitle: "Custom CLI / ffmpeg",
                systemImage: "terminal",
                isActive: false
            ) {
                viewModel.activeTray = nil
                viewModel.editingStepIndex = nil
                viewModel.showingAddCommandSheet = true
            }

            addStepOptionButton(
                title: "Ask Input",
                subtitle: "Custom dialog box",
                systemImage: "text.bubble",
                isActive: false
            ) {
                viewModel.activeTray = nil
                viewModel.editingStepIndex = nil
                viewModel.showingAskInputSheet = true
            }
        }
    }

    private func addStepOptionButton(
        title: String,
        subtitle: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(isActive ? Color.accentColor.opacity(0.12) : Color(NSColor.controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isActive ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: 1)
            )
            .cornerRadius(9)
        }
        .buttonStyle(.plain)
    }

    private var inlineConvertTray: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Choose target format")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button(action: { viewModel.activeTray = nil }) {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            FlowLayout(spacing: 6) {
                ForEach(TargetFormat.allCases, id: \.self) { fmt in
                    Button(fmt.displayName) {
                        viewModel.addStep(.convert(target: fmt, saveOutput: false))
                        viewModel.activeTray = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(11)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.accentColor, lineWidth: 1)
        )
        .cornerRadius(9)
    }

    private var inlineActionTray: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Choose system action")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button(action: { viewModel.activeTray = nil }) {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            FlowLayout(spacing: 6) {
                ForEach(PipelineAction.allCases) { act in
                    Button {
                        viewModel.addStep(.action(act))
                        viewModel.activeTray = nil
                    } label: {
                        Label(act.displayName, systemImage: act.systemImageName)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(11)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.accentColor, lineWidth: 1)
        )
        .cornerRadius(9)
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Text(liveFlowPreviewText)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            Button(viewModel.isEditing ? "Update Pipeline" : "Save Pipeline") {
                viewModel.savePipeline(preferences: preferences)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.steps.isEmpty)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private var liveFlowPreviewText: String {
        guard !viewModel.steps.isEmpty else {
            return "Add a step to preview flow"
        }
        let sources = viewModel.selectedCategories.map(\.displayName).sorted().joined(separator: "/")
        let stepNames = viewModel.steps.map { step -> String in
            switch step.kind {
            case .convert(let target, _):
                return target.displayName
            case .action(let action):
                return action.displayName
            case .runCommand(let config):
                return config.command.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(whereSeparator: \.isWhitespace)
                    .first
                    .map(String.init) ?? "cmd"
            case .askInput(let config):
                return "\(config.icon) \(config.title)"
            }
        }
        return "Flow: " + ([sources] + stepNames).joined(separator: " → ")
    }

    private func iconName(for category: SourceCategory) -> String {
        switch category {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .video: return "film"
        case .text: return "doc.plaintext"
        case .url: return "link"
        case .unknown: return "questionmark.circle"
        }
    }
}

private struct CommandOutputBadge: View {
    let config: CommandStepConfig

    var body: some View {
        Text(labelText)
            .font(.system(size: 10.5, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.14))
            .foregroundColor(.secondary)
            .cornerRadius(4)
    }

    private var labelText: String {
        switch config.outputMode {
        case .file:
            return "file"
        case .stdoutText:
            return config.stdoutBehavior.shortBadge(fileExtension: config.stdoutFileExtension)
        case .none:
            return "run only"
        }
    }
}

@MainActor
public final class CommandStepBuilderViewModel: ObservableObject {
    @Published public var command: String
    @Published public var customArguments: String
    @Published public var isDirectOutput: Bool
    @Published public var expectedOutputPath: String
    @Published public var workingDirectory: String
    @Published public var onErrorCommand: String
    @Published public var outputMode: CommandOutputMode
    @Published public var stdoutBehavior: StdoutOutputBehavior
    @Published public var stdoutFileExtension: String
    @Published public var showAdvancedOptions: Bool

    public let isEditing: Bool

    public init(existingConfig: CommandStepConfig? = nil) {
        self.isEditing = existingConfig != nil
        self.command = existingConfig?.command ?? ""
        self.customArguments = existingConfig?.customArguments ?? ""
        self.isDirectOutput = existingConfig?.isDirectOutput ?? false
        self.expectedOutputPath = existingConfig?.expectedOutputPath ?? ""
        self.workingDirectory = existingConfig?.workingDirectory ?? ""
        self.onErrorCommand = existingConfig?.onErrorCommand ?? ""
        self.outputMode = existingConfig?.outputMode ?? .file
        self.stdoutBehavior = existingConfig?.stdoutBehavior ?? .passAsText
        self.stdoutFileExtension = existingConfig?.stdoutFileExtension ?? ".txt"
        self.showAdvancedOptions = !(existingConfig?.customArguments.isEmpty ?? true)
            || (existingConfig?.isDirectOutput ?? false)
            || !(existingConfig?.expectedOutputPath?.isEmpty ?? true)
            || !(existingConfig?.workingDirectory?.isEmpty ?? true)
            || !(existingConfig?.onErrorCommand?.isEmpty ?? true)
    }

    public func appendPlaceholder(_ token: String) {
        let trimmedTail = command.last?.isWhitespace ?? true
        if command.isEmpty || trimmedTail {
            command += token
        } else {
            command += " " + token
        }
    }

    public func buildConfig() -> CommandStepConfig {
        let trimmedExt = stdoutFileExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        return CommandStepConfig(
            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
            customArguments: customArguments.trimmingCharacters(in: .whitespacesAndNewlines),
            isDirectOutput: (outputMode == .file) ? isDirectOutput : false,
            expectedOutputPath: expectedOutputPath.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            workingDirectory: workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            onErrorCommand: onErrorCommand.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            outputMode: outputMode,
            stdoutBehavior: (outputMode == .stdoutText) ? stdoutBehavior : .passAsText,
            stdoutFileExtension: (outputMode == .stdoutText && stdoutBehavior == .saveToFile) ? (trimmedExt.isEmpty ? ".txt" : trimmedExt) : nil
        )
    }
}

@MainActor
public struct CommandStepBuilderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: CommandStepBuilderViewModel
    private let availableInputFields: [AskInputFieldConfig]
    private let onSave: (CommandStepConfig) -> Void

    private static let placeholders = [
        "{input}", "{output}", "{filename}", "{ext}",
        "{dir}", "{text}", "\"$LEMONIN_TEXT\"", "{url}", "{domain}", "\"$LEMONIN_URL\"", "{arguments}"
    ]

    public init(
        existingConfig: CommandStepConfig? = nil,
        availableInputFields: [AskInputFieldConfig] = [],
        onSave: @escaping (CommandStepConfig) -> Void
    ) {
        let vm = CommandStepBuilderViewModel(existingConfig: existingConfig)
        _viewModel = StateObject(wrappedValue: vm)
        self.availableInputFields = availableInputFields
        self.onSave = onSave
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.isEditing ? "Edit Command Step" : "Add Command Step")
                        .font(.headline)
                    Text("Run a shell tool and pass its result to the next step")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    outputModeSection
                    if viewModel.outputMode == .stdoutText {
                        stdoutBehaviorSection
                    }
                    commandTemplateSection
                    advancedDisclosureSection
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button(viewModel.isEditing ? "Save Step" : "Add Step") {
                    onSave(viewModel.buildConfig())
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 520)
    }

    private var outputModeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Output Mode")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 8) {
                ForEach(CommandOutputMode.allCases) { mode in
                    let isSelected = viewModel.outputMode == mode
                    Button(action: { viewModel.outputMode = mode }) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: mode.systemImageName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                                Text(mode.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.primary)
                            }
                            Text(mode.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(9)
                        .background(isSelected ? Color.accentColor.opacity(0.12) : Color(NSColor.controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: 1)
                        )
                        .cornerRadius(9)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var stdoutBehaviorSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("How should Lemonin use stdout?")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("Choose how printed output flows to the next step")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(StdoutOutputBehavior.allCases) { behavior in
                    let isSelected = viewModel.stdoutBehavior == behavior
                    Button(action: { viewModel.stdoutBehavior = behavior }) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Image(systemName: behavior.systemImageName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                                Text(behavior.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.primary)
                            }
                            Text(behavior.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(9)
                        .background(isSelected ? Color.accentColor.opacity(0.12) : Color(NSColor.controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: 1)
                        )
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
            }

            if viewModel.stdoutBehavior == .saveToFile {
                HStack(spacing: 8) {
                    Text("Output Extension:")
                        .font(.caption.weight(.semibold))
                    TextField(".txt", text: $viewModel.stdoutFileExtension)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 110)
                    Text("Used when saving stdout as a file")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .cornerRadius(10)
    }

    private var commandTemplateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Shell Command Template")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Click pills below to insert")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            TextField("e.g. ffmpeg -i {input} -c copy {output}", text: $viewModel.command)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))

            FlowLayout(spacing: 6) {
                ForEach(Self.placeholders, id: \.self) { token in
                    Button(token) {
                        viewModel.appendPlaceholder(token)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .font(.system(size: 11, design: .monospaced))
                }
            }

            if !availableInputFields.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("From Ask Input step(s):")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.orange)

                    FlowLayout(spacing: 6) {
                        ForEach(availableInputFields) { field in
                            let token = field.fieldType == .secret ? "\"$\(field.envVarName)\"" : field.placeholderToken
                            Button("\(token) (\(field.label))") {
                                viewModel.appendPlaceholder(token)
                            }
                            .buttonStyle(.bordered)
                            .tint(.orange)
                            .controlSize(.mini)
                            .font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.28), lineWidth: 1)
                )
                .cornerRadius(8)
            }
        }
    }

    private var advancedDisclosureSection: some View {
        DisclosureGroup("Advanced Execution Options", isExpanded: $viewModel.showAdvancedOptions) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom Arguments (optional, {arguments})")
                        .font(.caption.weight(.medium))
                    TextField("e.g. -v error -y", text: $viewModel.customArguments)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                }

                if viewModel.outputMode == .file {
                    Toggle("Command writes directly to final destination (skip temp file)", isOn: $viewModel.isDirectOutput)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Expected Output Path (optional)")
                        .font(.caption.weight(.medium))
                    TextField("e.g. {dir}/{filename}_fixed.mp4", text: $viewModel.expectedOutputPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Working Directory (optional)")
                        .font(.caption.weight(.medium))
                    TextField("e.g. {dir}", text: $viewModel.workingDirectory)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("On Error Command (optional fallback)")
                        .font(.caption.weight(.medium))
                    TextField("e.g. osascript -e 'display notification \"Failed\"'", text: $viewModel.onErrorCommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                }
            }
            .padding(.top, 8)
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .cornerRadius(9)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
