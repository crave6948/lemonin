import SwiftUI
import AppKit

/// The interactive lemon-slice radial pie menu view supporting both main slices and multi-layer navigation.
@MainActor
public struct LemonRadialView: View {
    public let items: [LemonSliceItem]
    public let sourceURL: URL?
    public let sourceURLs: [URL]
    public let sourceText: String?
    private let previewText: String?
    public let geometry: RadialMenuGeometry
    public var onSelectItem: ((LemonSliceItem) -> Void)?
    public var onSelect: ((TargetFormat) -> Void)?
    public var onSelectSubOption: ((SubSliceOption) -> Void)?
    public var onCancel: (() -> Void)?

    @ObservedObject public var viewModel: LemonRadialViewModel

    /// Legacy slices accessor returning only format items for backward compatibility.
    public var slices: [TargetFormat] {
        items.compactMap {
            if case .format(let fmt) = $0 { return fmt }
            return nil
        }
    }

    private var effectiveSourceURLs: [URL] {
        if !sourceURLs.isEmpty { return sourceURLs }
        if let sourceURL = sourceURL { return [sourceURL] }
        return []
    }

    /// Returns the precomputed center-hub preview snippet for dragged text, if non-empty.
    public var centerHubPreviewText: String? {
        previewText
    }

    private static func nonEmptyPreviewSnippet(for text: String?, maxLength: Int = 18) -> String? {
        guard let text else { return nil }
        let limit = max(1, maxLength)
        let maxScannedScalars = max(limit * 4, 256)
        let whitespace = CharacterSet.whitespacesAndNewlines
        let newlines = CharacterSet.newlines

        var scalars = text.unicodeScalars.makeIterator()
        var firstNonWhitespace: UnicodeScalar?
        var leadingScanned = 0
        while leadingScanned < 1024, let scalar = scalars.next() {
            leadingScanned += 1
            if !whitespace.contains(scalar) {
                firstNonWhitespace = scalar
                break
            }
        }

        guard let startScalar = firstNonWhitespace else {
            return leadingScanned >= 1024 ? "Text" : nil
        }

        var collapsed = String.UnicodeScalarView()
        collapsed.append(startScalar)
        var lineScanned = 1
        var pendingSpace = false

        while lineScanned < maxScannedScalars, let scalar = scalars.next() {
            lineScanned += 1
            if newlines.contains(scalar) {
                break
            }
            if whitespace.contains(scalar) {
                pendingSpace = true
                continue
            }
            if pendingSpace {
                collapsed.append(" ")
                pendingSpace = false
            }
            collapsed.append(scalar)
        }

        let result = String(collapsed)
        guard !result.isEmpty else { return nil }
        if result.count <= limit {
            return result
        }
        return String(result.prefix(limit)) + "…"
    }

    /// Formats a compact single-line preview snippet for dragged text in the center hub.
    public static func previewSnippet(for text: String, maxLength: Int = 18) -> String {
        nonEmptyPreviewSnippet(for: text, maxLength: maxLength) ?? "Text"
    }

    // MARK: - Initializers

    /// Primary initializer with LemonSliceItems creating its own view model.
    public init(
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        sourceText: String? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onSelectItem: ((LemonSliceItem) -> Void)? = nil,
        onSelect: ((TargetFormat) -> Void)? = nil,
        onSelectSubOption: ((SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            items: items,
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            sourceText: sourceText,
            geometry: geometry,
            viewModel: LemonRadialViewModel(),
            onSelectItem: onSelectItem,
            onSelect: onSelect,
            onSelectSubOption: onSelectSubOption,
            onCancel: onCancel
        )
    }

    /// Primary initializer with LemonSliceItems and explicit viewModel.
    public init(
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        sourceText: String? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        viewModel: LemonRadialViewModel,
        onSelectItem: ((LemonSliceItem) -> Void)? = nil,
        onSelect: ((TargetFormat) -> Void)? = nil,
        onSelectSubOption: ((SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.items = items
        self.sourceURL = sourceURL
        self.sourceURLs = sourceURLs
        self.sourceText = sourceText
        self.previewText = Self.nonEmptyPreviewSnippet(for: sourceText)
        self.geometry = geometry
        self.viewModel = viewModel
        self.onSelectItem = onSelectItem
        self.onSelect = onSelect
        self.onSelectSubOption = onSelectSubOption
        self.onCancel = onCancel
    }

    /// Convenience initializer using TargetFormat slices for backward compatibility.
    public init(
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onSelect: ((TargetFormat) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            items: slices.map { .format($0) },
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            sourceText: nil,
            geometry: geometry,
            viewModel: LemonRadialViewModel(),
            onSelectItem: nil,
            onSelect: onSelect,
            onSelectSubOption: nil,
            onCancel: onCancel
        )
    }

    /// Convenience initializer using TargetFormat slices and explicit viewModel.
    public init(
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        viewModel: LemonRadialViewModel,
        onSelect: ((TargetFormat) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            items: slices.map { .format($0) },
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            sourceText: nil,
            geometry: geometry,
            viewModel: viewModel,
            onSelectItem: nil,
            onSelect: onSelect,
            onSelectSubOption: nil,
            onCancel: onCancel
        )
    }

    // MARK: - View Body

    public var body: some View {
        GeometryReader { proxy in
            let center = CGPoint(x: proxy.size.width / 2.0, y: proxy.size.height / 2.0)

            ZStack {
                switch viewModel.navigationLevel {
                case .main:
                    mainSlicesView(center: center)

                case .subLayer(let parentIndex, _, let subOptions, _, _):
                    if viewModel.radialStyle == .concentric {
                        concentricLayersView(center: center, parentIndex: parentIndex, subOptions: subOptions)
                    } else {
                        drillDownSubPieView(center: center, subOptions: subOptions)
                    }
                }

                // Center Hub (Cancel / Status indicator / Back button)
                centerHubView(center: center)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        viewModel.updateCursor(
                            at: value.location,
                            center: center,
                            geometry: geometry,
                            items: items,
                            sourceURLs: effectiveSourceURLs
                        )
                    }
                    .onEnded { value in
                        handleEndedGesture(at: value.location, center: center)
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    viewModel.updateCursor(
                        at: location,
                        center: center,
                        geometry: geometry,
                        items: items,
                        sourceURLs: effectiveSourceURLs
                    )
                case .ended:
                    viewModel.clearHover()
                }
            }
        }
        .frame(width: RadialMenuGeometry.defaultOverlaySize, height: RadialMenuGeometry.defaultOverlaySize)
    }

    // MARK: - Main Slices Layer

    @ViewBuilder
    private func mainSlicesView(center: CGPoint) -> some View {
        // Outer Rind (Lemon Peel rim & Frosted Glass Backing)
        Circle()
            .strokeBorder(
                Color(red: 1.0, green: 0.88, blue: 0.15).opacity(0.35),
                lineWidth: 4
            )
            .background(
                Circle()
                    .fill(.ultraThinMaterial)
            )
            .frame(width: geometry.outerRadius * 2.0 + 8.0, height: geometry.outerRadius * 2.0 + 8.0)
            .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)

        // Lemon Slices
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let angles = geometry.sliceAngles(index: index, totalCount: items.count)
            let isHovered = (viewModel.hoveredIndex == index)
            let sliceOffset = isHovered ? geometry.hoverOffset(index: index, totalCount: items.count, distance: 6.0) : .zero

            ZStack {
                // Slice wedge shape
                LemonSliceShape(
                    startAngle: .degrees(angles.startDegrees),
                    endAngle: .degrees(angles.endDegrees),
                    innerRadius: CGFloat(geometry.innerRadius),
                    outerRadius: CGFloat(geometry.outerRadius)
                )
                .fill(
                    isHovered
                        ? AnyShapeStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.84, blue: 0.0),
                                    Color(red: 1.0, green: 0.96, blue: 0.31)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ).opacity(0.85)
                        )
                        : AnyShapeStyle(Color(red: 1.0, green: 0.95, blue: 0.31).opacity(0.25))
                )
                .overlay(
                    LemonSliceShape(
                        startAngle: .degrees(angles.startDegrees),
                        endAngle: .degrees(angles.endDegrees),
                        innerRadius: CGFloat(geometry.innerRadius),
                        outerRadius: CGFloat(geometry.outerRadius)
                    )
                    .stroke(
                        isHovered ? Color.white : Color.white.opacity(0.45),
                        style: StrokeStyle(lineWidth: isHovered ? 2.0 : 1.5, lineJoin: .round)
                    )
                )

                // Label text placed at mid-point
                let labelPos = geometry.labelPosition(index: index, totalCount: items.count, center: center)
                Text(item.displayName)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(isHovered ? Color.black.opacity(0.85) : Color.primary)
                    .shadow(color: isHovered ? .clear : Color.black.opacity(0.2), radius: 1, x: 0, y: 1)
                    .position(labelPos)
            }
            .scaleEffect(isHovered ? 1.08 : 1.0, anchor: .center)
            .offset(sliceOffset)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isHovered)
        }
    }

    // MARK: - Concentric Layer View (Style A)

    @ViewBuilder
    private func concentricLayersView(center: CGPoint, parentIndex: Int, subOptions: [SubSliceOption]) -> some View {
        // Render inner layer
        mainSlicesView(center: center)

        // Render outer concentric sub-slices
        ForEach(Array(subOptions.enumerated()), id: \.element.id) { subIndex, subOption in
            let angles = geometry.concentricSubSliceAngles(
                parentIndex: parentIndex,
                parentTotalCount: items.count,
                subIndex: subIndex,
                subTotalCount: subOptions.count
            )
            let isHovered = (viewModel.hoveredSubIndex == subIndex)

            ZStack {
                LemonSliceShape(
                    startAngle: .degrees(angles.startDegrees),
                    endAngle: .degrees(angles.endDegrees),
                    innerRadius: CGFloat(RadialMenuGeometry.defaultConcentricInnerRadius),
                    outerRadius: CGFloat(RadialMenuGeometry.defaultConcentricOuterRadius)
                )
                .fill(
                    isHovered
                        ? AnyShapeStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.65, blue: 0.0),
                                    Color(red: 1.0, green: 0.88, blue: 0.2)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ).opacity(0.92)
                        )
                        : AnyShapeStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.85, blue: 0.25).opacity(0.4),
                                    Color(red: 1.0, green: 0.70, blue: 0.15).opacity(0.3)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    LemonSliceShape(
                        startAngle: .degrees(angles.startDegrees),
                        endAngle: .degrees(angles.endDegrees),
                        innerRadius: CGFloat(RadialMenuGeometry.defaultConcentricInnerRadius),
                        outerRadius: CGFloat(RadialMenuGeometry.defaultConcentricOuterRadius)
                    )
                    .stroke(
                        isHovered ? Color.white : Color.white.opacity(0.55),
                        style: StrokeStyle(lineWidth: isHovered ? 2.5 : 1.5, lineJoin: .round)
                    )
                )

                let labelPos = geometry.concentricSubLabelPosition(
                    parentIndex: parentIndex,
                    parentTotalCount: items.count,
                    subIndex: subIndex,
                    subTotalCount: subOptions.count,
                    center: center
                )

                VStack(spacing: 2) {
                    Image(systemName: subOption.systemImageName)
                        .font(.system(size: 13, weight: .bold))
                    Text(subOption.displayName)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                }
                .foregroundColor(isHovered ? Color.black : Color.primary)
                .position(labelPos)
            }
            .scaleEffect(isHovered ? 1.06 : 1.0, anchor: .center)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isHovered)
        }
    }

    // MARK: - Drill-Down Sub-Pie View (Style B)

    @ViewBuilder
    private func drillDownSubPieView(center: CGPoint, subOptions: [SubSliceOption]) -> some View {
        let totalCount = subOptions.count + 1

        Circle()
            .strokeBorder(
                Color(red: 1.0, green: 0.88, blue: 0.15).opacity(0.35),
                lineWidth: 4
            )
            .background(
                Circle()
                    .fill(.ultraThinMaterial)
            )
            .frame(width: geometry.outerRadius * 2.0 + 8.0, height: geometry.outerRadius * 2.0 + 8.0)
            .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)

        ForEach(0..<totalCount, id: \.self) { index in
            let isBack = (index == subOptions.count)
            let option = isBack ? SubSliceOption.backSlice : subOptions[index]
            let angles = geometry.sliceAngles(index: index, totalCount: totalCount)
            let isHovered = (viewModel.hoveredSubIndex == index)
            let sliceOffset = isHovered ? geometry.hoverOffset(index: index, totalCount: totalCount, distance: 6.0) : .zero

            ZStack {
                LemonSliceShape(
                    startAngle: .degrees(angles.startDegrees),
                    endAngle: .degrees(angles.endDegrees),
                    innerRadius: CGFloat(geometry.innerRadius),
                    outerRadius: CGFloat(geometry.outerRadius)
                )
                .fill(
                    isBack
                        ? (isHovered
                            ? AnyShapeStyle(Color.blue.opacity(0.75))
                            : AnyShapeStyle(Color.secondary.opacity(0.35)))
                        : (isHovered
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color(red: 1.0, green: 0.84, blue: 0.0),
                                        Color(red: 1.0, green: 0.96, blue: 0.31)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ).opacity(0.85)
                            )
                            : AnyShapeStyle(Color(red: 1.0, green: 0.95, blue: 0.31).opacity(0.25)))
                )
                .overlay(
                    LemonSliceShape(
                        startAngle: .degrees(angles.startDegrees),
                        endAngle: .degrees(angles.endDegrees),
                        innerRadius: CGFloat(geometry.innerRadius),
                        outerRadius: CGFloat(geometry.outerRadius)
                    )
                    .stroke(
                        isHovered ? Color.white : Color.white.opacity(0.45),
                        style: StrokeStyle(lineWidth: isHovered ? 2.0 : 1.5, lineJoin: .round)
                    )
                )

                let labelPos = geometry.labelPosition(index: index, totalCount: totalCount, center: center)
                VStack(spacing: 2) {
                    Image(systemName: option.systemImageName)
                        .font(.system(size: 14, weight: .bold))
                    Text(option.displayName)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundColor(isHovered ? Color.white : Color.primary)
                .position(labelPos)
            }
            .scaleEffect(isHovered ? 1.08 : 1.0, anchor: .center)
            .offset(sliceOffset)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isHovered)
        }
    }

    // MARK: - Center Hub

    @ViewBuilder
    private func centerHubView(center: CGPoint) -> some View {
        let hubRadius = CGFloat(geometry.innerRadius - 4.0)
        ZStack {
            Circle()
                .fill(.regularMaterial)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5)
                )
                .frame(width: hubRadius * 2.0, height: hubRadius * 2.0)
                .shadow(color: Color.black.opacity(0.12), radius: 4, x: 0, y: 2)

            VStack(spacing: 2) {
                switch viewModel.navigationLevel {
                case .main:
                    if let hovered = viewModel.hoveredIndex, hovered < items.count {
                        Text("→ \(items[hovered].displayName)")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    } else if let sourceURL = effectiveSourceURLs.first {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: sourceURL.path))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 20, height: 20)
                        Text(effectiveSourceURLs.count > 1 ? "\(effectiveSourceURLs.count) files" : sourceURL.lastPathComponent)
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: hubRadius * 1.6)
                    } else if let snippet = previewText {
                        Image(systemName: "doc.plaintext")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.accentColor)
                        Text(snippet)
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: hubRadius * 1.6)
                    } else {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.secondary)
                        Text("Cancel")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(.secondary)
                    }

                case .subLayer(let parentIndex, _, let subOptions, let pageIndex, let totalPages):
                    if totalPages > 1 {
                        Text("Page \(pageIndex + 1)/\(totalPages)")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                    if let subIdx = viewModel.hoveredSubIndex {
                        if subIdx < subOptions.count {
                            let opt = subOptions[subIdx]
                            Text(opt.displayName)
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            if opt.action == .nextPage || opt.action == .previousPage {
                                Text("Hold 0.5s")
                                    .font(.system(size: 8, weight: .medium, design: .rounded))
                                    .foregroundColor(.secondary)
                            }
                        } else if subIdx == subOptions.count && viewModel.radialStyle == .drillDown {
                            // Hovering Back slice
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.secondary)
                            Text("Hold 0.5s")
                                .font(.system(size: 8, weight: .medium, design: .rounded))
                                .foregroundColor(.secondary)
                        }
                    } else if parentIndex < items.count {
                        Text(items[parentIndex].displayName)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: - Gesture Handling

    private func handleEndedGesture(at location: CGPoint, center: CGPoint) {
        switch viewModel.navigationLevel {
        case .main:
            let selected = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: items.count)
            if let selectedIndex = selected, selectedIndex < items.count {
                SoundFeedback.shared.playSuccessSound()
                let chosenItem = items[selectedIndex]
                onSelectItem?(chosenItem)
                if case .format(let fmt) = chosenItem {
                    onSelect?(fmt)
                }
            } else {
                onCancel?()
            }
            viewModel.clearHover()

        case .subLayer(let parentIndex, let parentItem, let subOptions, _, _):
            if viewModel.radialStyle == .concentric {
                if let subIdx = geometry.hoveredConcentricSubSliceIndex(
                    at: location,
                    center: center,
                    parentIndex: parentIndex,
                    parentTotalCount: items.count,
                    subTotalCount: subOptions.count
                ) {
                    let option = subOptions[subIdx]
                    if option.action == .previousPage {
                        viewModel.changePage(delta: -1, parentIndex: parentIndex, parentItem: parentItem, sourceURLs: effectiveSourceURLs)
                    } else if option.action == .nextPage {
                        viewModel.changePage(delta: 1, parentIndex: parentIndex, parentItem: parentItem, sourceURLs: effectiveSourceURLs)
                    } else {
                        SoundFeedback.shared.playSuccessSound()
                        onSelectSubOption?(option)
                        viewModel.clearHover()
                    }
                } else if let innerIdx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: items.count), innerIdx < items.count {
                    SoundFeedback.shared.playSuccessSound()
                    let chosenItem = items[innerIdx]
                    onSelectItem?(chosenItem)
                    if case .format(let fmt) = chosenItem {
                        onSelect?(fmt)
                    }
                    viewModel.clearHover()
                } else {
                    onCancel?()
                    viewModel.clearHover()
                }
            } else {
                let totalCount = subOptions.count + 1
                if let idx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: totalCount) {
                    if idx == subOptions.count {
                        viewModel.navigateBackToMain()
                    } else {
                        let option = subOptions[idx]
                        if option.action == .previousPage {
                            viewModel.changePage(delta: -1, parentIndex: parentIndex, parentItem: parentItem, sourceURLs: effectiveSourceURLs)
                        } else if option.action == .nextPage {
                            viewModel.changePage(delta: 1, parentIndex: parentIndex, parentItem: parentItem, sourceURLs: effectiveSourceURLs)
                        } else {
                            SoundFeedback.shared.playSuccessSound()
                            onSelectSubOption?(option)
                            viewModel.clearHover()
                        }
                    }
                } else {
                    onCancel?()
                    viewModel.clearHover()
                }
            }
        }
    }
}
