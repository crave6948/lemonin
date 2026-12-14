import AppKit
import LemoninCore
import SwiftUI

@MainActor
public final class AskInputStepBuilderViewModel: ObservableObject {
    @Published public var title: String
    @Published public var subtitle: String
    @Published public var icon: String
    @Published public var submitLabel: String
    @Published public var width: AskInputDialogWidth
    @Published public var items: [AskInputItem]
    @Published public var selectedItemID: UUID?

    public let isEditing: Bool
    private let existingID: UUID

    public static let presetIcons = ["🍋", "🎬", "🖼️", "🏷️", "🔒", "✨", "📦", "⚡"]

    public init(existingConfig: AskInputStepConfig? = nil) {
        self.isEditing = existingConfig != nil
        self.existingID = existingConfig?.id ?? UUID()
        self.title = existingConfig?.title ?? "Enter Input"
        self.subtitle = existingConfig?.subtitle ?? ""
        self.icon = existingConfig?.icon ?? "🍋"
        self.submitLabel = existingConfig?.submitLabel ?? "Continue"
        self.width = existingConfig?.width ?? .md
        if let existingItems = existingConfig?.items {
            self.items = existingItems
        } else {
            let starter = AskInputItem.field(
                AskInputFieldConfig(
                    key: "value",
                    label: "Value",
                    fieldType: .text,
                    placeholder: "Enter value…",
                    required: true
                )
            )
            self.items = [starter]
        }
        self.selectedItemID = self.items.first?.id
    }

    public func buildConfig() -> AskInputStepConfig {
        AskInputStepConfig(
            id: existingID,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter Input" : title.trimmingCharacters(in: .whitespacesAndNewlines),
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "🍋" : icon,
            submitLabel: submitLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Continue" : submitLabel.trimmingCharacters(in: .whitespacesAndNewlines),
            width: width,
            items: items
        )
    }

    public var fields: [AskInputFieldConfig] {
        items.compactMap {
            if case .field(let f) = $0.kind { return f }
            return nil
        }
    }

    public func addField(ofType type: AskInputFieldType) {
        let suffix = items.count + 1
        let field: AskInputFieldConfig
        switch type {
        case .text:
            field = AskInputFieldConfig(key: "text_\(suffix)", label: "Text Field", fieldType: .text, placeholder: "Enter text…")
        case .number:
            field = AskInputFieldConfig(key: "num_\(suffix)", label: "Number", fieldType: .number, defaultValue: "100", minValue: 0, maxValue: 9999)
        case .choice:
            field = AskInputFieldConfig(
                key: "choice_\(suffix)",
                label: "Preset",
                fieldType: .choice,
                defaultValue: "high",
                choiceStyle: .segmented,
                options: [
                    AskInputChoiceOption(label: "High", value: "high"),
                    AskInputChoiceOption(label: "Medium", value: "medium"),
                    AskInputChoiceOption(label: "Low", value: "low")
                ]
            )
        case .slider:
            field = AskInputFieldConfig(key: "quality_\(suffix)", label: "Quality", fieldType: .slider, defaultValue: "85", minValue: 1, maxValue: 100, stepValue: 1, unit: "%")
        case .toggle:
            field = AskInputFieldConfig(key: "flag_\(suffix)", label: "Enable Option", fieldType: .toggle, defaultBool: false, trueValue: "1", falseValue: "0")
        case .secret:
            field = AskInputFieldConfig(key: "password", label: "Password", fieldType: .secret, placeholder: "Enter password…", required: true)
        case .path:
            field = AskInputFieldConfig(key: "folder_\(suffix)", label: "Folder", fieldType: .path, defaultValue: "~/Desktop", pickerMode: .folder)
        }
        let item = AskInputItem.field(field)
        items.append(item)
        selectedItemID = item.id
    }

    public func addNote() {
        let item = AskInputItem.note(tone: .info, text: "Helpful note or reminder for the user.")
        items.append(item)
        selectedItemID = item.id
    }

    public func addDivider() {
        let item = AskInputItem.divider(label: "Section")
        items.append(item)
        selectedItemID = item.id
    }

    public func moveItem(from: Int, to: Int) {
        guard from >= 0 && from < items.count && to >= 0 && to < items.count else { return }
        items.swapAt(from, to)
    }

    public func removeItem(at index: Int) {
        guard index >= 0 && index < items.count else { return }
        let removed = items.remove(at: index)
        if selectedItemID == removed.id {
            selectedItemID = items.first?.id
        }
    }

    public func updateItem(at index: Int, with item: AskInputItem) {
        guard index >= 0 && index < items.count else { return }
        items[index] = item
    }
}

@MainActor
public struct AskInputStepBuilderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: AskInputStepBuilderViewModel
    private let onSave: (AskInputStepConfig) -> Void

    private static let samplePreviewContext = AskInputPromptContext(
        primaryFileURL: URL(fileURLWithPath: "/Users/demo/Desktop/sample_video.mov"),
        fileCount: 1,
        fileSizeBytes: 48_200_000
    )

    public init(
        existingConfig: AskInputStepConfig? = nil,
        onSave: @escaping (AskInputStepConfig) -> Void
    ) {
        _viewModel = StateObject(wrappedValue: AskInputStepBuilderViewModel(existingConfig: existingConfig))
        self.onSave = onSave
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            HStack(spacing: 0) {
                // Left: Step Configuration Editor
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        dialogBasicsSection
                        Divider()
                        itemsListSection
                    }
                    .padding(18)
                }
                .frame(width: 470)

                Divider()

                // Right: Live WYSIWYG Preview
                livePreviewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            footerBar
        }
        .frame(width: 920, height: 640)
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.isEditing ? "Edit Ask Input Dialog" : "Add Ask Input Dialog")
                    .font(.headline)
                Text("Design a custom floating prompt and bind user answers to {var:key} placeholders")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
    }

    private var dialogBasicsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dialog Header & Size")
                .font(.subheadline.weight(.semibold))

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Icon")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 4), spacing: 4) {
                        ForEach(AskInputStepBuilderViewModel.presetIcons, id: \.self) { ic in
                            Button(action: { viewModel.icon = ic }) {
                                Text(ic)
                                    .font(.system(size: 14))
                                    .frame(width: 28, height: 28)
                                    .background(viewModel.icon == ic ? Color.orange.opacity(0.22) : Color(NSColor.controlBackgroundColor))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(viewModel.icon == ic ? Color.orange : Color.primary.opacity(0.12), lineWidth: 1)
                                    )
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Title")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("e.g. Trim & Compress Video", text: $viewModel.title)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Subtitle (optional)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("Short instructions for the user", text: $viewModel.subtitle)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Submit Button Text")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("Continue", text: $viewModel.submitLabel)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Dialog Width")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Picker("", selection: $viewModel.width) {
                        ForEach(AskInputDialogWidth.allCases) { w in
                            Text(w.displayName).tag(w)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
        }
    }

    private var itemsListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Form Fields & Elements (\(viewModel.items.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Click a row to edit")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if viewModel.items.isEmpty {
                Text("No items yet. Add a field below.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color(NSColor.controlBackgroundColor).opacity(0.5))
                    .cornerRadius(8)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { idx, item in
                        itemEditorCard(item: item, index: idx)
                    }
                }
            }

            // Add Palette
            VStack(alignment: .leading, spacing: 6) {
                Text("Add Field or Element")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                FlowLayout(spacing: 6) {
                    ForEach(AskInputFieldType.allCases) { ft in
                        Button {
                            viewModel.addField(ofType: ft)
                        } label: {
                            Label(ft.displayName, systemImage: ft.systemImageName)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Button {
                        viewModel.addNote()
                    } label: {
                        Label("Note", systemImage: "lightbulb")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewModel.addDivider()
                    } label: {
                        Label("Divider", systemImage: "minus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(10)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.55))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundColor(.secondary.opacity(0.35))
            )
            .cornerRadius(9)
        }
    }

    @ViewBuilder
    private func itemEditorCard(item: AskInputItem, index: Int) -> some View {
        let isExpanded = viewModel.selectedItemID == item.id
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                itemBadge(for: item)

                Text(itemTitle(for: item))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                if case .field(let f) = item.kind {
                    Text(f.placeholderToken)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.orange)
                    if f.layout == .half {
                        Text("1/2")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .cornerRadius(4)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    Button(action: { viewModel.moveItem(from: index, to: index - 1) }) {
                        Image(systemName: "arrow.up").font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .disabled(index == 0)

                    Button(action: { viewModel.moveItem(from: index, to: index + 1) }) {
                        Image(systemName: "arrow.down").font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .disabled(index == viewModel.items.count - 1)

                    Button(action: { viewModel.removeItem(at: index) }) {
                        Image(systemName: "xmark").font(.system(size: 10.5)).foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.selectedItemID = isExpanded ? nil : item.id
            }

            if isExpanded {
                Divider()
                itemDetailEditor(item: item, index: index)
                    .padding(10)
            }
        }
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(isExpanded ? Color.orange.opacity(0.7) : Color.primary.opacity(0.12), lineWidth: isExpanded ? 1.5 : 1)
        )
        .cornerRadius(9)
    }

    @ViewBuilder
    private func itemDetailEditor(item: AskInputItem, index: Int) -> some View {
        switch item.kind {
        case .divider(let label):
            VStack(alignment: .leading, spacing: 4) {
                Text("Section Label (optional)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("e.g. Export Quality", text: Binding(
                    get: { label },
                    set: { viewModel.updateItem(at: index, with: .divider(label: $0, id: item.id)) }
                ))
                .textFieldStyle(.roundedBorder)
            }

        case .note(let tone, let text):
            HStack(spacing: 8) {
                Picker("Tone", selection: Binding(
                    get: { tone },
                    set: { viewModel.updateItem(at: index, with: .note(tone: $0, text: text, id: item.id)) }
                )) {
                    ForEach(AskInputNoteTone.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }
                .labelsHidden()
                .frame(width: 90)

                TextField("Note message", text: Binding(
                    get: { text },
                    set: { viewModel.updateItem(at: index, with: .note(tone: tone, text: $0, id: item.id)) }
                ))
                .textFieldStyle(.roundedBorder)
            }

        case .field(let field):
            fieldDetailEditor(field: field, itemID: item.id, index: index)
        }
    }

    @ViewBuilder
    private func fieldDetailEditor(field: AskInputFieldConfig, itemID: UUID, index: Int) -> some View {
        let updateField: (AskInputFieldConfig) -> Void = { updated in
            viewModel.updateItem(at: index, with: .field(updated, id: itemID))
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Label").font(.caption2).foregroundColor(.secondary)
                    TextField("Field Label", text: Binding(
                        get: { field.label },
                        set: {
                            var copy = field
                            copy.label = $0
                            updateField(copy)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Variable Key ({var:...})").font(.caption2).foregroundColor(.secondary)
                    TextField("key", text: Binding(
                        get: { field.key },
                        set: {
                            var copy = field
                            copy.key = AskInputStepConfig.sanitizeVariableKey($0)
                            updateField(copy)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                }
            }

            switch field.fieldType {
            case .text, .secret:
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Placeholder").font(.caption2).foregroundColor(.secondary)
                        TextField("Placeholder…", text: Binding(
                            get: { field.placeholder },
                            set: {
                                var copy = field
                                copy.placeholder = $0
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    if field.fieldType == .text {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Default Value").font(.caption2).foregroundColor(.secondary)
                            TextField("Optional default", text: Binding(
                                get: { field.defaultValue },
                                set: {
                                    var copy = field
                                    copy.defaultValue = $0
                                    updateField(copy)
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        }
                    }
                }

            case .number, .slider:
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default").font(.caption2).foregroundColor(.secondary)
                        TextField("0", text: Binding(
                            get: { field.defaultValue },
                            set: {
                                var copy = field
                                copy.defaultValue = $0
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Min").font(.caption2).foregroundColor(.secondary)
                        TextField("0", text: Binding(
                            get: { field.minValue.map { String(format: "%g", $0) } ?? "" },
                            set: {
                                var copy = field
                                copy.minValue = Double($0)
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Max").font(.caption2).foregroundColor(.secondary)
                        TextField("100", text: Binding(
                            get: { field.maxValue.map { String(format: "%g", $0) } ?? "" },
                            set: {
                                var copy = field
                                copy.maxValue = Double($0)
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }

                    if field.fieldType == .slider {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Unit").font(.caption2).foregroundColor(.secondary)
                            TextField("%", text: Binding(
                                get: { field.unit ?? "" },
                                set: {
                                    var copy = field
                                    copy.unit = $0.isEmpty ? nil : $0
                                    updateField(copy)
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                        }
                    }
                }

            case .choice:
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Style").font(.caption2).foregroundColor(.secondary)
                        Picker("", selection: Binding(
                            get: { field.choiceStyle },
                            set: {
                                var copy = field
                                copy.choiceStyle = $0
                                updateField(copy)
                            }
                        )) {
                            ForEach(AskInputChoiceStyle.allCases) { st in
                                Text(st.displayName).tag(st)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Options (Label=Value, comma-separated)").font(.caption2).foregroundColor(.secondary)
                        TextField("720p=1280, 1080p=1920", text: Binding(
                            get: {
                                field.options.map { "\($0.label)=\($0.value)" }.joined(separator: ", ")
                            },
                            set: { raw in
                                let parsed: [AskInputChoiceOption] = raw
                                    .split(separator: ",")
                                    .compactMap { part in
                                        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !trimmed.isEmpty else { return nil }
                                        let pieces = trimmed.split(separator: "=", maxSplits: 1).map {
                                            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                                        }
                                        let lbl = pieces[0]
                                        let val = pieces.count > 1 ? pieces[1] : lbl
                                        return AskInputChoiceOption(label: lbl, value: val)
                                    }
                                var copy = field
                                copy.options = parsed
                                if !parsed.contains(where: { $0.value == copy.defaultValue }), let first = parsed.first {
                                    copy.defaultValue = first.value
                                }
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }
                }

            case .toggle:
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Value when ON").font(.caption2).foregroundColor(.secondary)
                        TextField("1", text: Binding(
                            get: { field.trueValue },
                            set: {
                                var copy = field
                                copy.trueValue = $0
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Value when OFF").font(.caption2).foregroundColor(.secondary)
                        TextField("0", text: Binding(
                            get: { field.falseValue },
                            set: {
                                var copy = field
                                copy.falseValue = $0
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }

                    Toggle("Default ON", isOn: Binding(
                        get: { field.defaultBool },
                        set: {
                            var copy = field
                            copy.defaultBool = $0
                            updateField(copy)
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .padding(.top, 14)
                }

            case .path:
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Picker Mode").font(.caption2).foregroundColor(.secondary)
                        Picker("", selection: Binding(
                            get: { field.pickerMode },
                            set: {
                                var copy = field
                                copy.pickerMode = $0
                                updateField(copy)
                            }
                        )) {
                            ForEach(AskInputPathPickerMode.allCases) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Path").font(.caption2).foregroundColor(.secondary)
                        TextField("~/Desktop", text: Binding(
                            get: { field.defaultValue },
                            set: {
                                var copy = field
                                copy.defaultValue = $0
                                updateField(copy)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    }
                }
            }

            HStack(spacing: 14) {
                if field.fieldType != .toggle {
                    Toggle("Required", isOn: Binding(
                        get: { field.required },
                        set: {
                            var copy = field
                            copy.required = $0
                            updateField(copy)
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                }

                if field.fieldType != .toggle && field.fieldType != .slider {
                    Toggle("Half-width (2-column pair)", isOn: Binding(
                        get: { field.layout == .half },
                        set: {
                            var copy = field
                            copy.layout = $0 ? .half : .full
                            updateField(copy)
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                }
            }
        }
    }

    private var livePreviewPane: some View {
        let previewConfig = viewModel.buildConfig()
        let scale: CGFloat = previewConfig.width == .lg ? 0.76 : (previewConfig.width == .md ? 0.88 : 0.96)

        return VStack(spacing: 10) {
            HStack {
                Text("Live Preview")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(previewConfig.width.displayName) · \(Int(previewConfig.width.pixelWidth))px")
                    .font(.system(size: 10.5, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.15))
                    .foregroundColor(.orange)
                    .cornerRadius(5)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.11, green: 0.11, blue: 0.13), Color(red: 0.16, green: 0.15, blue: 0.17)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                AskInputDialogView(
                    config: previewConfig,
                    context: Self.samplePreviewContext,
                    isPreview: true,
                    onSubmit: { _ in },
                    onCancel: {}
                )
                .id(previewConfig)
                .scaleEffect(scale)
                .disabled(true)
                .allowsHitTesting(false)
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)

            // Created variable chips
            VStack(alignment: .leading, spacing: 5) {
                Text("Variables available to downstream Command steps")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)

                if viewModel.fields.isEmpty {
                    Text("Add a field to create {var:...} variables")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    FlowLayout(spacing: 5) {
                        ForEach(viewModel.fields) { f in
                            Text(f.fieldType == .secret ? "\"$\(f.envVarName)\"" : f.placeholderToken)
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.orange.opacity(0.14))
                                .foregroundColor(.orange)
                                .cornerRadius(5)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var footerBar: some View {
        HStack {
            Text("Users will be prompted once per drop; values always start from defaults.")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Button(viewModel.isEditing ? "Save Dialog Step" : "Add Dialog Step") {
                onSave(viewModel.buildConfig())
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.fields.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func itemBadge(for item: AskInputItem) -> some View {
        let title: String
        let color: Color
        switch item.kind {
        case .field(let f):
            title = f.fieldType.displayName
            color = .orange
        case .note(let tone, _):
            title = tone.displayName
            color = tone == .warning ? .yellow : .blue
        case .divider:
            title = "Divider"
            color = .secondary
        }
        return Text(title)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .cornerRadius(5)
    }

    private func itemTitle(for item: AskInputItem) -> String {
        switch item.kind {
        case .field(let f): return f.label.isEmpty ? "(Untitled)" : f.label
        case .note(_, let text): return text.isEmpty ? "(Empty note)" : text
        case .divider(let label): return label.isEmpty ? "Divider" : label
        }
    }
}
