import SwiftUI
import LemoninCore

/// @MainActor choreography controller driving the 5-step side-by-side radial style preview.
@MainActor
public final class RadialStylePreviewController: ObservableObject {
    public static let stepCount: Int = 5
    public static let sampleItems: [LemonSliceItem] = [
        .format(.pdf),
        .format(.webp),
        .format(.jpeg),
        .format(.png),
        .format(.tiff),
        .format(.mp4)
    ]
    public static let sampleSubOptions: [SubSliceOption] = [.pdfSingle, .pdfMerge]
    public static let previewCenter = CGPoint(
        x: RadialMenuGeometry.defaultOverlaySize / 2.0,
        y: RadialMenuGeometry.defaultOverlaySize / 2.0
    )

    public let geometry: RadialMenuGeometry
    public let concentricViewModel: LemonRadialViewModel
    public let drillDownViewModel: LemonRadialViewModel

    @Published public private(set) var currentStep: Int = 0
    @Published public private(set) var concentricCursorPosition: CGPoint = .zero
    @Published public private(set) var drillDownCursorPosition: CGPoint = .zero

    private var loopTask: Task<Void, Never>? = nil
    private let stepDurationNanoseconds: UInt64

    public var isLoopRunning: Bool {
        loopTask != nil
    }

    public init(
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        stepDurationNanoseconds: UInt64 = 1_450_000_000
    ) {
        self.geometry = geometry
        self.stepDurationNanoseconds = stepDurationNanoseconds
        self.concentricViewModel = LemonRadialViewModel(radialStyle: .concentric)
        self.drillDownViewModel = LemonRadialViewModel(radialStyle: .drillDown)
        applyStep(0)
    }

    isolated deinit {
        loopTask?.cancel()
        loopTask = nil
    }

    /// Applies one of the 5 deterministic choreography steps without triggering sound feedback.
    public func applyStep(_ step: Int) {
        let normalizedStep = ((step % Self.stepCount) + Self.stepCount) % Self.stepCount
        currentStep = normalizedStep

        let center = Self.previewCenter
        let parentCount = Self.sampleItems.count
        let subCount = Self.sampleSubOptions.count
        let drillDownCount = subCount + 1

        switch normalizedStep {
        case 0:
            // Step 0: Main layer, hovering parent slice index 0 (PDF)
            concentricViewModel.navigationLevel = .main
            concentricViewModel.hoveredIndex = 0
            concentricViewModel.hoveredSubIndex = nil

            drillDownViewModel.navigationLevel = .main
            drillDownViewModel.hoveredIndex = 0
            drillDownViewModel.hoveredSubIndex = nil

            let parentPos = geometry.labelPosition(index: 0, totalCount: parentCount, center: center)
            concentricCursorPosition = parentPos
            drillDownCursorPosition = parentPos

        case 1:
            // Step 1: Sub-layer activated on parent index 0 (PDF), no sub-option hovered yet
            activateSubLayer(on: concentricViewModel)
            concentricViewModel.hoveredSubIndex = nil

            activateSubLayer(on: drillDownViewModel)
            drillDownViewModel.hoveredSubIndex = nil

            let parentPos = geometry.labelPosition(index: 0, totalCount: parentCount, center: center)
            concentricCursorPosition = parentPos
            drillDownCursorPosition = parentPos

        case 2:
            // Step 2: Hover sub-option 0 (1/pdf)
            ensureSubLayerActive()
            concentricViewModel.hoveredSubIndex = 0
            drillDownViewModel.hoveredSubIndex = 0

            concentricCursorPosition = geometry.concentricSubLabelPosition(
                parentIndex: 0,
                parentTotalCount: parentCount,
                subIndex: 0,
                subTotalCount: subCount,
                center: center
            )
            drillDownCursorPosition = geometry.labelPosition(
                index: 0,
                totalCount: drillDownCount,
                center: center
            )

        case 3:
            // Step 3: Hover sub-option 1 (All/pdf)
            ensureSubLayerActive()
            concentricViewModel.hoveredSubIndex = 1
            drillDownViewModel.hoveredSubIndex = 1

            concentricCursorPosition = geometry.concentricSubLabelPosition(
                parentIndex: 0,
                parentTotalCount: parentCount,
                subIndex: 1,
                subTotalCount: subCount,
                center: center
            )
            drillDownCursorPosition = geometry.labelPosition(
                index: 1,
                totalCount: drillDownCount,
                center: center
            )

        case 4:
            // Step 4: Concentric stays on sub-option 1; Drill-down hovers dedicated Back slice (index 2)
            ensureSubLayerActive()
            concentricViewModel.hoveredSubIndex = 1
            drillDownViewModel.hoveredSubIndex = 2

            concentricCursorPosition = geometry.concentricSubLabelPosition(
                parentIndex: 0,
                parentTotalCount: parentCount,
                subIndex: 1,
                subTotalCount: subCount,
                center: center
            )
            drillDownCursorPosition = geometry.labelPosition(
                index: 2,
                totalCount: drillDownCount,
                center: center
            )

        default:
            break
        }
    }

    public func startLoop() {
        guard loopTask == nil, stepDurationNanoseconds > 0 else { return }
        let interval = stepDurationNanoseconds
        loopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { break }
                self.applyStep(self.currentStep + 1)
            }
        }
    }

    public func stopLoop() {
        loopTask?.cancel()
        loopTask = nil
    }

    private func activateSubLayer(on viewModel: LemonRadialViewModel) {
        viewModel.activateSubLayer(
            parentIndex: 0,
            parentItem: .format(.pdf),
            options: Self.sampleSubOptions,
            pageIndex: 0,
            totalPages: 1
        )
        viewModel.hoveredIndex = 0
    }

    private func ensureSubLayerActive() {
        if case .main = concentricViewModel.navigationLevel {
            activateSubLayer(on: concentricViewModel)
        } else {
            concentricViewModel.hoveredIndex = 0
        }

        if case .main = drillDownViewModel.navigationLevel {
            activateSubLayer(on: drillDownViewModel)
        } else {
            drillDownViewModel.hoveredIndex = 0
        }
    }
}

/// Side-by-side animated comparison preview for choosing between Concentric Ring and Drill-down Sub-pie.
@MainActor
public struct RadialStyleComparisonPreview: View {
    @Binding public var selectedStyle: RadialMenuStyle
    @StateObject private var controller = RadialStylePreviewController()

    public init(selectedStyle: Binding<RadialMenuStyle>) {
        self._selectedStyle = selectedStyle
    }

    public func selectStyle(_ style: RadialMenuStyle) {
        selectedStyle = style
    }

    public var body: some View {
        HStack(spacing: 12) {
            styleCard(
                style: .concentric,
                title: "Concentric Ring",
                viewModel: controller.concentricViewModel,
                cursorPosition: controller.concentricCursorPosition
            )

            styleCard(
                style: .drillDown,
                title: "Drill-down Sub-pie",
                viewModel: controller.drillDownViewModel,
                cursorPosition: controller.drillDownCursorPosition
            )
        }
        .onAppear {
            controller.startLoop()
        }
        .onDisappear {
            controller.stopLoop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            controller.stopLoop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            controller.startLoop()
        }
    }

    @ViewBuilder
    private func styleCard(
        style: RadialMenuStyle,
        title: String,
        viewModel: LemonRadialViewModel,
        cursorPosition: CGPoint
    ) -> some View {
        let isSelected = (selectedStyle == style)

        Button(action: {
            selectStyle(style)
        }) {
            VStack(alignment: .leading, spacing: 8) {
                // Radio Indicator Header
                HStack(spacing: 6) {
                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(isSelected ? .accentColor : .secondary)

                    Text(title)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }

                // Scaled Real LemonRadialView + Backdrop + Virtual Cursor
                ZStack {
                    PreviewBackdrop()

                    ZStack {
                        LemonRadialView(
                            items: RadialStylePreviewController.sampleItems,
                            geometry: controller.geometry,
                            viewModel: viewModel
                        )
                        .allowsHitTesting(false)

                        VirtualCursorIndicator()
                            .position(cursorPosition)
                            .animation(.easeInOut(duration: 0.35), value: cursorPosition)
                            .allowsHitTesting(false)
                    }
                    .frame(
                        width: RadialMenuGeometry.defaultOverlaySize,
                        height: RadialMenuGeometry.defaultOverlaySize
                    )
                    .scaleEffect(0.50)
                }
                .frame(width: 190, height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.08) : Color(NSColor.controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PreviewBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.14, green: 0.15, blue: 0.19), Color(red: 0.09, green: 0.10, blue: 0.13)]
                    : [Color(red: 0.94, green: 0.95, blue: 0.98), Color(red: 0.87, green: 0.89, blue: 0.94)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Canvas { context, size in
                let step: CGFloat = 16
                let lineColor = (colorScheme == .dark ? Color.white : Color.black).opacity(0.05)
                var path = Path()
                var x: CGFloat = step
                while x < size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                var y: CGFloat = step
                while y < size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += step
                }
                context.stroke(path, with: .color(lineColor), lineWidth: 1)
            }
        }
    }
}

private struct VirtualCursorIndicator: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.accentColor.opacity(0.28))
                .frame(width: 28, height: 28)

            Image(systemName: "cursorarrow")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .shadow(color: Color.black.opacity(0.65), radius: 2, x: 0, y: 1)
        }
    }
}
