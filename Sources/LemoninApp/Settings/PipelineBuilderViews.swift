import SwiftUI
import AppKit
import LemoninCore

// MARK: - Pipeline Builder ViewModel

@MainActor
public final class PipelineBuilderViewModel: ObservableObject {
    @Published public var name: String
    @Published public var icon: String
    @Published public var description: String
    @Published public var selectedCategories: Set<SourceCategory>
    @Published public var steps: [PipelineStep]
    @Published public var shellInterpreter: String
    @Published public var isAdvancedMode: Bool
    @Published public var showingAddCommandSheet: Bool = false
    @Published public var showingSimpleCommandSheet: Bool = false
    @Published public var editingStepIndex: Int? = nil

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
            // Auto-detect advanced pipeline attributes to avoid silent data loss
            self.isAdvancedMode = PipelineBuilderHelper.isAdvancedPipeline(pipeline)
        } else {
            self.name = ""
            self.icon = "arrow.triangle.branch"
            self.description = ""
            self.selectedCategories = [.image]
            self.steps = []
            self.shellInterpreter = "/bin/zsh"
            self.isAdvancedMode = false
        }
    }

    public func moveStep(from: Int, to: Int) {
        guard to >= 0 && to < steps.count else { return }
        steps.swapAt(from, to)
    }

    public func removeStep(at: Int) {
        guard at >= 0 && at < steps.count else { return }
        steps.remove(at: at)
    }

    public func addStep(_ step: PipelineStep) {
        steps.append(step)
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

        let finalSteps: [PipelineStep]
        if !isAdvancedMode {
            finalSteps = PipelineBuilderHelper.normalizeSimpleModeSteps(steps)
        } else {
            finalSteps = steps
        }

        if let existing = editingPipeline {
            let updated = ConversionPipeline(
                id: existing.id,
                name: trimmedName,
                icon: icon,
                description: trimmedDesc,
                supportedSources: Array(selectedCategories),
                steps: finalSteps,
                isEnabled: existing.isEnabled,
                shellInterpreter: isAdvancedMode ? (trimmedShell.isEmpty ? "/bin/zsh" : trimmedShell) : "/bin/zsh"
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
                steps: finalSteps,
                isEnabled: true,
                shellInterpreter: isAdvancedMode ? (trimmedShell.isEmpty ? "/bin/zsh" : trimmedShell) : "/bin/zsh"
            )
            preferences.addPipeline(created)
        }
    }
}

// MARK: - Pipeline Builder Sheet (Top-level Modal)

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
            // Header with Title and Mode Switch Toggle
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.isEditing ? "Edit Pipeline" : "New Pipeline")
                        .font(.title3.weight(.bold))
                    Text(viewModel.isAdvancedMode ? "Power mode with fine-grained execution controls" : "Intuitive visual flow with automatic optimization")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack(spacing: 12) {
                    Toggle("Advanced", isOn: $viewModel.isAdvancedMode)
                        .toggleStyle(.switch)
                        .controlSize(.small)

                    Button("Cancel") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            Divider()

            // Main Content Area
            ScrollView {
                if viewModel.isAdvancedMode {
                    AdvancedPipelineBuilderView(viewModel: viewModel)
                } else {
                    SimplePipelineBuilderView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Footer
            HStack {
                Spacer()
                Button(viewModel.isEditing ? "Update Pipeline" : "Save Pipeline") {
                    viewModel.savePipeline(preferences: preferences)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.name.trimmingCharacters(in: .whitespaces).isEmpty || viewModel.steps.isEmpty)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 560)
        .sheet(isPresented: $viewModel.showingSimpleCommandSheet) {
            SimpleCommandStepSheet { config in
                viewModel.addStep(.runCommand(config: config))
            }
        }
        .sheet(isPresented: $viewModel.showingAddCommandSheet) {
            CommandStepBuilderSheet { config in
                viewModel.addStep(.runCommand(config: config))
            }
        }
    }
}

// MARK: - Simple Pipeline Builder View (Style A: Visual Vertical Flow)

@MainActor
public struct SimplePipelineBuilderView: View {
    @ObservedObject public var viewModel: PipelineBuilderViewModel

    public init(viewModel: PipelineBuilderViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Section 1: Source Trigger ("When dragging files or text:")
            VStack(alignment: .leading, spacing: 8) {
                Label("When dragging files or text:", systemImage: "hand.draw")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    ForEach(SourceCategory.allCases.filter { $0 != .unknown }, id: \.self) { category in
                        let isSelected = viewModel.selectedCategories.contains(category)
                        Button(action: {
                            viewModel.toggleCategory(category)
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                                Text(category.displayName)
                                    .fontWeight(isSelected ? .medium : .regular)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.accentColor.opacity(0.12) : Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Name and Icon
                HStack(spacing: 10) {
                    Menu {
                        ForEach(PipelineBuilderViewModel.availableIcons, id: \.self) { iconName in
                            Button(action: { viewModel.icon = iconName }) {
                                Label(iconName, systemImage: iconName)
                            }
                        }
                    } label: {
                        Image(systemName: viewModel.icon)
                            .font(.system(size: 18))
                            .frame(width: 34, height: 34)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 40)

                    TextField("Pipeline Name (e.g. Convert to WebP & Copy)", text: $viewModel.name)
                        .textFieldStyle(.roundedBorder)
                }

                TextField("Optional Description", text: $viewModel.description)
                    .textFieldStyle(.roundedBorder)
            }

            Divider()

            // Section 2: Vertical Flow Steps
            VStack(alignment: .leading, spacing: 10) {
                Label("Pipeline Steps", systemImage: "arrow.triangle.branch")
                    .font(.subheadline.weight(.semibold))

                if viewModel.steps.isEmpty {
                    Text("No steps added yet. Choose a format or action below to start building.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(viewModel.steps.enumerated()), id: \.element.id) { index, step in
                            if index > 0 {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.secondary)
                            }

                            HStack(spacing: 10) {
                                // Number Badge
                                ZStack {
                                    Circle()
                                        .fill(Color.accentColor.opacity(0.15))
                                        .frame(width: 22, height: 22)
                                    Text("\(index + 1)")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.accentColor)
                                }

                                Image(systemName: step.systemImageName)
                                    .foregroundColor(.accentColor)
                                    .frame(width: 20)

                                Text(step.displayName)
                                    .font(.system(size: 13, weight: .medium))

                                Spacer()

                                // Up/Down Reorder
                                Button(action: { viewModel.moveStep(from: index, to: index - 1) }) {
                                    Image(systemName: "chevron.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)

                                Button(action: { viewModel.moveStep(from: index, to: index + 1) }) {
                                    Image(systemName: "chevron.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == viewModel.steps.count - 1)

                                // Delete
                                Button(action: { viewModel.removeStep(at: index) }) {
                                    Image(systemName: "trash")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(8)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.15), lineWidth: 1))
                        }
                    }
                }

                // Step 3: Contextual "+ Then what next?" Button
                let nextOptions = PipelineBuilderHelper.compatibleNextSteps(
                    for: viewModel.steps,
                    sourceCategories: Array(viewModel.selectedCategories)
                )
                let hasNextOptions = !nextOptions.allowedFormats.isEmpty
                    || !nextOptions.allowedActions.isEmpty
                    || nextOptions.canAddCommand

                if viewModel.steps.isEmpty || hasNextOptions {
                    if !viewModel.steps.isEmpty {
                        HStack {
                            Spacer()
                            Image(systemName: "arrow.down")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                    }

                    HStack {
                        Menu {
                            if !nextOptions.allowedFormats.isEmpty {
                                Section("Convert To Format") {
                                    ForEach(nextOptions.allowedFormats) { fmt in
                                        Button {
                                            viewModel.addStep(.convert(target: fmt, saveOutput: true))
                                        } label: {
                                            Label(fmt.displayName, systemImage: fmt.systemImageName)
                                        }
                                    }
                                }
                            }

                            if !nextOptions.allowedActions.isEmpty {
                                Section("Actions") {
                                    ForEach(nextOptions.allowedActions) { action in
                                        Button {
                                            viewModel.addStep(.action(action))
                                        } label: {
                                            Label(action.displayName, systemImage: action.systemImageName)
                                        }
                                    }
                                }
                            }

                            if nextOptions.canAddCommand {
                                Section("Custom Command") {
                                    Button {
                                        viewModel.showingSimpleCommandSheet = true
                                    } label: {
                                        Label("Run Custom Command...", systemImage: "terminal")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill")
                                Text(viewModel.steps.isEmpty ? "Add First Step..." : "Then what next?...")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.accentColor.opacity(0.1))
                            .foregroundColor(.accentColor)
                            .cornerRadius(8)
                        }
                        .menuStyle(.borderlessButton)

                        Spacer()
                    }
                }
            }

            Divider()

            // Section 4: Result Summary Card
            let summary = PipelineBuilderHelper.generateResultSummary(
                for: viewModel.steps,
                sourceCategories: Array(viewModel.selectedCategories)
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text("Result Summary")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.green)
                }

                Text(summary)
                    .font(.caption)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.1))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.3), lineWidth: 1))
        }
        .padding(24)
    }
}

// MARK: - Advanced Pipeline Builder View

@MainActor
public struct AdvancedPipelineBuilderView: View {
    @ObservedObject public var viewModel: PipelineBuilderViewModel

    public init(viewModel: PipelineBuilderViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Basic Details
            VStack(alignment: .leading, spacing: 8) {
                Text("Pipeline Details").font(.subheadline).fontWeight(.semibold)

                HStack(spacing: 12) {
                    Menu {
                        ForEach(PipelineBuilderViewModel.availableIcons, id: \.self) { iconName in
                            Button(action: { viewModel.icon = iconName }) {
                                Label(iconName, systemImage: iconName)
                            }
                        }
                    } label: {
                        Image(systemName: viewModel.icon)
                            .font(.system(size: 20))
                            .frame(width: 36, height: 36)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 44)

                    TextField("Pipeline Name (e.g. WebP to Optimized JPEG)", text: $viewModel.name)
                        .textFieldStyle(.roundedBorder)
                }

                TextField("Optional Description", text: $viewModel.description)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    Text("Shell Interpreter:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("/bin/zsh", text: $viewModel.shellInterpreter)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
            }

            Divider()

            // Applicable Sources
            VStack(alignment: .leading, spacing: 8) {
                Text("Applicable Sources").font(.subheadline).fontWeight(.semibold)
                HStack(spacing: 12) {
                    ForEach(SourceCategory.allCases.filter { $0 != .unknown }, id: \.self) { category in
                        let isSelected = viewModel.selectedCategories.contains(category)
                        Button(action: {
                            viewModel.toggleCategory(category)
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                                Text(category.displayName)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.accentColor.opacity(0.12) : Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // Sequential Steps Builder (with fine-grained toggles)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Sequential Steps (\(viewModel.steps.count))").font(.subheadline).fontWeight(.semibold)
                    Spacer()
                }

                if viewModel.steps.isEmpty {
                    Text("No steps added yet. Add a conversion, action, or command step below.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(viewModel.steps.enumerated()), id: \.element.id) { index, step in
                            HStack(spacing: 8) {
                                Text("\(index + 1).")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 18)

                                Image(systemName: step.systemImageName)
                                    .foregroundColor(.accentColor)
                                    .frame(width: 20)

                                Text(step.displayName)
                                    .font(.system(size: 13, weight: .medium))

                                if case .convert(let target, let saveOutput) = step.kind {
                                    Button(action: {
                                        viewModel.steps[index] = .convert(target: target, saveOutput: !saveOutput, id: step.id)
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: saveOutput ? "externaldrive.badge.checkmark" : "clock.arrow.circlepath")
                                            Text(saveOutput ? "Save to disk" : "Temp only")
                                        }
                                        .font(.system(size: 11))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(saveOutput ? Color.green.opacity(0.15) : Color.orange.opacity(0.15))
                                        .foregroundColor(saveOutput ? .green : .orange)
                                        .cornerRadius(4)
                                    }
                                    .buttonStyle(.plain)
                                }

                                if case .runCommand(let config) = step.kind {
                                    CommandOutputBadge(config: config)
                                }

                                Spacer()

                                Button(action: { viewModel.moveStep(from: index, to: index - 1) }) {
                                    Image(systemName: "chevron.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)

                                Button(action: { viewModel.moveStep(from: index, to: index + 1) }) {
                                    Image(systemName: "chevron.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == viewModel.steps.count - 1)

                                Button(action: { viewModel.removeStep(at: index) }) {
                                    Image(systemName: "trash").foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(8)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                            .cornerRadius(6)
                        }
                    }
                }

                // Add Step Controls
                HStack(spacing: 10) {
                    Menu {
                        ForEach(TargetFormat.allCases) { fmt in
                            Menu(fmt.displayName) {
                                Button("Save to disk (\(fmt.fileExtension))") {
                                    viewModel.addStep(.convert(target: fmt, saveOutput: true))
                                }
                                Button("Temporary intermediate only") {
                                    viewModel.addStep(.convert(target: fmt, saveOutput: false))
                                }
                            }
                        }
                    } label: {
                        Label("Add Conversion Step", systemImage: "plus.circle")
                    }

                    Menu {
                        ForEach(PipelineAction.allCases) { action in
                            Button(action.displayName) {
                                viewModel.addStep(.action(action))
                            }
                        }
                    } label: {
                        Label("Add Action Step", systemImage: "plus.circle")
                    }

                    Button(action: { viewModel.showingAddCommandSheet = true }) {
                        Label("Add Command Step", systemImage: "terminal")
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
    }
}

private struct CommandOutputBadge: View {
    let config: CommandStepConfig

    private var badgeText: String {
        switch config.outputMode {
        case .file: return config.isDirectOutput ? "Direct" : "Temp"
        case .stdoutText: return "Stdout"
        case .none: return "No Output"
        }
    }

    private var badgeColor: Color {
        switch config.outputMode {
        case .file: return config.isDirectOutput ? .blue : .purple
        case .stdoutText: return .teal
        case .none: return .secondary
        }
    }

    var body: some View {
        Text(badgeText)
            .font(.system(size: 11))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.15))
            .foregroundColor(badgeColor)
            .cornerRadius(4)
    }
}

// MARK: - Simple Command Step ViewModel & Sheet

@MainActor
public final class SimpleCommandStepViewModel: ObservableObject {
    @Published public var command: String = ""
    @Published public var selectedExtension: String = "mp4"
    @Published public var outputMode: CommandOutputMode = .file
    public let availableExtensions: [String] = ["mp4", "gif", "webp", "png", "jpg", "pdf", "txt", "md"]

    public init() {}
}

@MainActor
public struct SimpleCommandStepSheet: View {
    @Environment(\.dismiss) private var dismiss
    public let onSave: (CommandStepConfig) -> Void
    @ObservedObject public var viewModel: SimpleCommandStepViewModel

    public init(
        viewModel: SimpleCommandStepViewModel? = nil,
        onSave: @escaping (CommandStepConfig) -> Void
    ) {
        self.viewModel = viewModel ?? SimpleCommandStepViewModel()
        self.onSave = onSave
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Add Custom Command")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Output Mode Picker
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Output Mode:")
                            .font(.caption)
                            .fontWeight(.medium)

                        Picker("Output Mode", selection: $viewModel.outputMode) {
                            ForEach(CommandOutputMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    // Command input
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Command Template:")
                            .font(.caption)
                            .fontWeight(.medium)

                        TextField(
                            viewModel.outputMode == .stdoutText
                                ? "printf '%s' {text} | tr '[:lower:]' '[:upper:]'"
                                : (viewModel.outputMode == .none ? "curl -X POST -d \"$LEMONIN_TEXT\" https://example.com" : "ffmpeg -i {input} -vf fps=10 {output}"),
                            text: $viewModel.command
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    }

                    // Quick Insert Chips
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Insert:")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 6)], alignment: .leading, spacing: 6) {
                            Button("+ Input ({input})") {
                                if !viewModel.command.contains("{input}") {
                                    viewModel.command += (viewModel.command.isEmpty || viewModel.command.hasSuffix(" ") ? "" : " ") + "{input}"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("+ Text ({text})") {
                                if !viewModel.command.contains("{text}") {
                                    viewModel.command += (viewModel.command.isEmpty || viewModel.command.hasSuffix(" ") ? "" : " ") + "{text}"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("+ $LEMONIN_TEXT") {
                                if !viewModel.command.contains("$LEMONIN_TEXT") {
                                    viewModel.command += (viewModel.command.isEmpty || viewModel.command.hasSuffix(" ") ? "" : " ") + "\"$LEMONIN_TEXT\""
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if viewModel.outputMode == .file {
                                Button("+ Output ({output})") {
                                    if !viewModel.command.contains("{output}") {
                                        viewModel.command += (viewModel.command.isEmpty || viewModel.command.hasSuffix(" ") ? "" : " ") + "{output}"
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        Text("Use {text} as a standalone shell token, or \"$LEMONIN_TEXT\" inside double-quoted/JSON strings.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    // Live Validation Warning Banner
                    let validation = PipelineBuilderHelper.validateCommandTemplate(viewModel.command)
                    let hasNonEmptyCommand = !viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if !validation.isValid,
                       hasNonEmptyCommand,
                       let warning = validation.warningMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text(warning)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12))
                        .cornerRadius(6)
                    }

                    // Output Format Selection (File mode only)
                    if viewModel.outputMode == .file {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Output Format:")
                                .font(.caption)
                                .fontWeight(.medium)

                            Picker("", selection: $viewModel.selectedExtension) {
                                Text("Same as original / Auto").tag("")
                                ForEach(viewModel.availableExtensions, id: \.self) { ext in
                                    Text(ext.uppercased()).tag(ext)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    } else if viewModel.outputMode == .stdoutText {
                        Text("Captures UTF-8 stdout as text (auto-copies to clipboard if this is the final step).")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("Runs for side effects only (exit code 0 succeeds with no output file).")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(20)
            }

            Divider()

            // Footer
            HStack {
                Spacer()
                Button("Add Step") {
                    let config = PipelineBuilderHelper.makeSimpleCommandConfig(
                        command: viewModel.command,
                        targetExtension: viewModel.selectedExtension.isEmpty ? nil : viewModel.selectedExtension,
                        outputMode: viewModel.outputMode
                    )
                    onSave(config)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!PipelineBuilderHelper.validateCommandTemplate(viewModel.command).isValid)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 440)
    }
}

// MARK: - Advanced Command Step Builder ViewModel & Sheet

@MainActor
public final class CommandStepBuilderViewModel: ObservableObject {
    @Published public var command: String = ""
    @Published public var customArguments: String = ""
    @Published public var outputMode: CommandOutputMode = .file
    @Published public var isDirectOutput: Bool = false
    @Published public var expectedOutputPath: String = ""
    @Published public var workingDirectory: String = ""
    @Published public var onErrorCommand: String = ""
    @Published public var copiedFeedback: String? = nil

    public init() {}

    public var embeddedQuotedPlaceholder: String? {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArgs = customArguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOnErr = onErrorCommand.trimmingCharacters(in: .whitespacesAndNewlines)

        let expandedCommand = expandCommandArguments(in: trimmedCommand, arguments: trimmedArgs)
        if let embedded = findQuoteEmbeddedPlaceholder(in: expandedCommand) {
            return embedded
        }
        if let embedded = findQuoteEmbeddedPlaceholder(in: trimmedArgs) {
            return embedded
        }
        if !trimmedOnErr.isEmpty {
            let expandedOnErr = expandCommandArguments(in: trimmedOnErr, arguments: trimmedArgs)
            if let embedded = findQuoteEmbeddedPlaceholder(in: expandedOnErr) {
                return embedded
            }
        }
        return nil
    }

    public var isValid: Bool {
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else { return false }
        guard embeddedQuotedPlaceholder == nil else { return false }
        if outputMode == .file && isDirectOutput {
            let trimmedExpected = expectedOutputPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedExpected.isEmpty else { return false }
        }
        return true
    }
}

@MainActor
public struct CommandStepBuilderSheet: View {
    @Environment(\.dismiss) private var dismiss
    public let onSave: (CommandStepConfig) -> Void
    @ObservedObject public var viewModel: CommandStepBuilderViewModel

    private let placeholders = ["{input}", "{text}", "$LEMONIN_TEXT", "{output}", "{filename}", "{ext}", "{dir}", "{arguments}"]

    public init(
        viewModel: CommandStepBuilderViewModel? = nil,
        onSave: @escaping (CommandStepConfig) -> Void
    ) {
        self.viewModel = viewModel ?? CommandStepBuilderViewModel()
        self.onSave = onSave
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Add Terminal Command Step")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Output Mode Picker
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Output Mode:")
                            .font(.caption)
                            .fontWeight(.medium)
                        Picker("Output Mode", selection: $viewModel.outputMode) {
                            ForEach(CommandOutputMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    // Placeholder Chips
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Dynamic Placeholders (Click to Copy):")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            if let copied = viewModel.copiedFeedback {
                                Text("Copied \(copied)!")
                                    .font(.caption2)
                                    .foregroundColor(.green)
                            }
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(placeholders, id: \.self) { chip in
                                Button(action: {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(chip, forType: .string)
                                    viewModel.copiedFeedback = chip
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                        if viewModel.copiedFeedback == chip {
                                            viewModel.copiedFeedback = nil
                                        }
                                    }
                                }) {
                                    Text(chip)
                                        .font(.system(size: 11, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.accentColor.opacity(0.12))
                                        .cornerRadius(4)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text("Use {text} standalone (not inside quotes), or \"$LEMONIN_TEXT\" inside double-quoted/JSON contexts.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    // Command
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Shell Command Template:")
                            .font(.caption)
                            .fontWeight(.medium)
                        TextField("e.g. ffmpeg -i {input} -c copy {output}", text: $viewModel.command)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    // Custom Arguments
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Custom Arguments (optional):")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("e.g. -v error -y", text: $viewModel.customArguments)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    if viewModel.outputMode == .file {
                        // Direct Output Toggle
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Is File Already Output During Execute?", isOn: $viewModel.isDirectOutput)
                                .font(.subheadline)

                            Text(viewModel.isDirectOutput
                                ? "Command produces output file directly on disk. Expected Output Path is required."
                                : "Command writes to {output} in temp directory, Lemonin will manage and persist the file."
                            )
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }

                        // Expected Output Path
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Expected Output Path:")
                                    .font(.caption)
                                    .fontWeight(.medium)
                                if viewModel.isDirectOutput {
                                    Text("(Required)")
                                        .font(.caption2)
                                        .foregroundColor(.red)
                                } else {
                                    Text("(Optional)")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            TextField("e.g. {dir}/{filename}_fixed.mp4 or {filename}.webp", text: $viewModel.expectedOutputPath)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }

                    // Working Directory
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Working Directory (optional, defaults to file dir):")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("e.g. {dir}", text: $viewModel.workingDirectory)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    // On Error Command
                    VStack(alignment: .leading, spacing: 4) {
                        Text("On Error Command (optional, triggered if exitCode != 0):")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("e.g. printf 'Failed: %s\\n' {input} >> error.log", text: $viewModel.onErrorCommand)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    if let embedded = viewModel.embeddedQuotedPlaceholder {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text("Unsafe quoted \(embedded): use \(embedded) standalone without surrounding quotes, or use \"$LEMONIN_TEXT\" inside quoted strings.")
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12))
                        .cornerRadius(6)
                    }
                }
                .padding(20)
            }

            Divider()

            // Footer
            HStack {
                Spacer()
                Button("Add Step") {
                    let trimmedExpected = viewModel.expectedOutputPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let config = CommandStepConfig(
                        command: viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines),
                        customArguments: viewModel.customArguments.trimmingCharacters(in: .whitespacesAndNewlines),
                        isDirectOutput: viewModel.outputMode == .file ? viewModel.isDirectOutput : false,
                        expectedOutputPath: (viewModel.outputMode == .file && !trimmedExpected.isEmpty) ? trimmedExpected : nil,
                        workingDirectory: viewModel.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : viewModel.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines),
                        onErrorCommand: viewModel.onErrorCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : viewModel.onErrorCommand.trimmingCharacters(in: .whitespacesAndNewlines),
                        outputMode: viewModel.outputMode
                    )
                    onSave(config)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.isValid)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 500)
    }
}
