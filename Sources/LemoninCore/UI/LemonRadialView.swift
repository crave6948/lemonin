import SwiftUI
import AppKit

/// Frozen snapshot of concentric outer sub-slices used to animate `S2` fold-back after synchronous exit to `.main`.
public struct ConcentricSubLayerSnapshot: Equatable, Sendable {
    public let parentIndex: Int
    public let subOptions: [SubSliceOption]
    public let pageIndex: Int

    public init(parentIndex: Int, subOptions: [SubSliceOption], pageIndex: Int) {
        self.parentIndex = parentIndex
        self.subOptions = subOptions
        self.pageIndex = pageIndex
    }
}

@MainActor
public struct LemonRadialView: View {
    public let items: [LemonSliceItem]
    public let sourceURL: URL?
    public let sourceURLs: [URL]
    public let sourceText: String?
    private let previewText: String?
    private let cachedSourceIcon: NSImage?
    public let geometry: RadialMenuGeometry
    public var onSelectItem: ((LemonSliceItem) -> Void)?
    public var onSelect: ((TargetFormat) -> Void)?
    public var onSelectSubOption: ((SubSliceOption) -> Void)?
    public var onCancel: (() -> Void)?

    @ObservedObject public var viewModel: LemonRadialViewModel
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    @StateObject private var transition = SubLayerTransitionDriver()

    private var isReduceMotionEnabled: Bool {
        if let override = viewModel.reduceMotionOverride {
            return override
        }
        return envReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public var slices: [TargetFormat] {
        items.compactMap {
            if case .format(let fmt) = $0 { return fmt }
            return nil
        }
    }

    private var paginatedMain: (items: [LemonSliceItem], totalPages: Int) {
        LemonRadialViewModel.paginatedMainItems(from: items, pageIndex: viewModel.mainPageIndex)
    }

    private var visibleItems: [LemonSliceItem] {
        paginatedMain.items
    }

    private var effectiveSourceURLs: [URL] {
        if !sourceURLs.isEmpty { return sourceURLs }
        if let sourceURL = sourceURL { return [sourceURL] }
        return []
    }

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

    public static func previewSnippet(for text: String, maxLength: Int = 18) -> String {
        nonEmptyPreviewSnippet(for: text, maxLength: maxLength) ?? "Text"
    }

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
        let resolvedURLs = !sourceURLs.isEmpty ? sourceURLs : (sourceURL.map { [$0] } ?? [])
        self.cachedSourceIcon = resolvedURLs.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
        self.geometry = geometry
        self.viewModel = viewModel
        self.onSelectItem = onSelectItem
        self.onSelect = onSelect
        self.onSelectSubOption = onSelectSubOption
        self.onCancel = onCancel
    }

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

    private var effectiveNavigationLevel: RadialNavigationLevel {
        viewModel.exitSnapshot?.navigationLevel ?? viewModel.navigationLevel
    }

    private var effectiveRadialStyle: RadialMenuStyle {
        viewModel.exitSnapshot?.radialStyle ?? viewModel.radialStyle
    }

    private var effectiveHoveredIndex: Int? {
        viewModel.exitSnapshot?.hoveredIndex ?? viewModel.hoveredIndex
    }

    private var effectiveHoveredSubIndex: Int? {
        viewModel.exitSnapshot?.hoveredSubIndex ?? viewModel.hoveredSubIndex
    }

    public var body: some View {
        GeometryReader { proxy in
            let center = CGPoint(x: proxy.size.width / 2.0, y: proxy.size.height / 2.0)
            let reduceMotion = isReduceMotionEnabled
            let activeNavigationLevel = effectiveNavigationLevel
            let activeRadialStyle = effectiveRadialStyle
            let isDrillDownSubLayer: Bool = {
                if case .subLayer = activeNavigationLevel, activeRadialStyle == .drillDown {
                    return true
                }
                return false
            }()

            ExitProgressDriver(progress: viewModel.visualPhase.isExiting ? viewModel.exitProgress : 0.0) { exitT in
                let exitMetrics = RadialMenuGeometry.exitVisualMetrics(
                    phase: viewModel.visualPhase,
                    progress: exitT,
                    reduceMotion: reduceMotion
                )

                ZStack {
                    outerRindView(exitMetrics: exitMetrics)

                    mainSlicesView(center: center, exitMetrics: exitMetrics)
                        .scaleEffect((isDrillDownSubLayer && !reduceMotion) ? 0.72 : 1.0)
                        .opacity(isDrillDownSubLayer ? 0.0 : 1.0)
                        .animation(
                            reduceMotion ? .easeOut(duration: 0.09) : .spring(response: 0.24, dampingFraction: 0.80),
                            value: isDrillDownSubLayer
                        )
                        .allowsHitTesting(!isDrillDownSubLayer)

                    if let outgoing = transition.outgoingConcentricSnapshot {
                        concentricSubSlicesView(
                            center: center,
                            parentIndex: outgoing.parentIndex,
                            subOptions: outgoing.subOptions,
                            pageIndex: outgoing.pageIndex,
                            fanProgress: transition.outgoingConcentricFanProgress,
                            isOutgoing: true,
                            exitMetrics: exitMetrics
                        )
                        .allowsHitTesting(false)
                    }

                    if case .subLayer(let parentIndex, _, let subOptions, let pageIndex, _) = activeNavigationLevel {
                        if activeRadialStyle == .concentric {
                            concentricSubSlicesView(
                                center: center,
                                parentIndex: parentIndex,
                                subOptions: subOptions,
                                pageIndex: pageIndex,
                                fanProgress: transition.activeConcentricFanProgress,
                                isOutgoing: false,
                                exitMetrics: exitMetrics
                            )
                        } else {
                            drillDownSubPieView(
                                center: center,
                                subOptions: subOptions,
                                pageIndex: pageIndex,
                                exitMetrics: exitMetrics
                            )
                        }
                    }

                    centerHubView(center: center, exitMetrics: exitMetrics)
                }
                .scaleEffect(CGFloat(exitMetrics.wheelScale))
                .opacity(exitMetrics.wheelOpacity)
                .allowsHitTesting(!viewModel.visualPhase.isExiting)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Circle())
            .onAppear {
                transition.previousNavigationLevel = viewModel.navigationLevel
            }
            .onChange(of: viewModel.visualPhase) { newPhase in
                if newPhase == .entering {
                    transition.resetForEntrance()
                }
            }
            .onChange(of: viewModel.navigationLevel) { newLevel in
                guard !viewModel.visualPhase.isExiting else {
                    transition.previousNavigationLevel = newLevel
                    return
                }
                transition.handleNavigationLevelChange(
                    from: transition.previousNavigationLevel,
                    to: newLevel,
                    radialStyle: viewModel.radialStyle,
                    reduceMotion: isReduceMotionEnabled
                )
                transition.previousNavigationLevel = newLevel
            }
            .onDisappear {
                transition.cancelOutgoingCleanup()
            }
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

    private var activeMainHoverIndex: Int? {
        switch effectiveNavigationLevel {
        case .main:
            return effectiveHoveredIndex
        case .subLayer(let parentIndex, _, _, _, _):
            return effectiveRadialStyle == .concentric ? parentIndex : nil
        }
    }

    @ViewBuilder
    private func outerRindView(exitMetrics: ExitVisualMetrics) -> some View {
        let isEntering = (viewModel.visualPhase == .entering)
        let isExiting = viewModel.visualPhase.isExiting
        let reduceMotion = isReduceMotionEnabled
        let chromeScaleAnimation: Animation? = (isEntering || isExiting)
            ? nil
            : (reduceMotion ? .easeOut(duration: 0.09) : .spring(response: RadialMenuGeometry.entranceSliceResponse, dampingFraction: 0.74))
        let chromeOpacityAnimation: Animation? = (isEntering || isExiting)
            ? nil
            : (reduceMotion ? .easeOut(duration: 0.09) : .easeOut(duration: 0.22))
        let scale: CGFloat = (isEntering && !reduceMotion) ? 0.78 : CGFloat(exitMetrics.rindScale)
        let opacity: Double = isEntering ? 0.0 : exitMetrics.rindOpacity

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
            .scaleEffect(scale)
            .animation(chromeScaleAnimation, value: viewModel.visualPhase)
            .opacity(opacity)
            .animation(chromeOpacityAnimation, value: viewModel.visualPhase)
    }

    @ViewBuilder
    private func mainSlicesView(center: CGPoint, exitMetrics: ExitVisualMetrics) -> some View {
        let isEntering = (viewModel.visualPhase == .entering)
        let isExiting = viewModel.visualPhase.isExiting
        let reduceMotion = isReduceMotionEnabled
        let activeHover = activeMainHoverIndex
        let displayedItems = visibleItems

        ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
            let display = geometry.displaySliceGeometry(
                index: index,
                totalCount: displayedItems.count,
                hoveredIndex: activeHover,
                reduceMotion: reduceMotion
            )
            let isHovered = (activeHover == index)
            let baseOuterRadius: CGFloat = (isEntering && !reduceMotion)
                ? CGFloat(geometry.innerRadius + 4.0)
                : CGFloat(display.outerRadius)
            let targetOuterRadius: CGFloat = baseOuterRadius + (CGFloat(display.innerRadius) - baseOuterRadius) * CGFloat(exitMetrics.sliceCollapse)
            let baseRadialLift: CGFloat = (isEntering && !reduceMotion)
                ? 0.0
                : CGFloat(display.radialLift)
            let targetRadialLift: CGFloat = baseRadialLift * CGFloat(1.0 - exitMetrics.sliceCollapse)
            let labelMidRadius: CGFloat = (CGFloat(display.innerRadius) + targetOuterRadius) / 2.0
            let showLabel = !isExiting || (targetOuterRadius - CGFloat(display.innerRadius) > 22.0)
            let timing = RadialMenuGeometry.entranceTiming(index: index, totalCount: displayedItems.count)
            let sliceBloomAnimation: Animation? = (isEntering || isExiting)
                ? nil
                : (reduceMotion
                    ? .easeOut(duration: 0.09)
                    : .spring(response: timing.response, dampingFraction: 0.72).delay(timing.delay))
            let sliceOpacityAnimation: Animation? = (isEntering || isExiting)
                ? nil
                : (reduceMotion
                    ? .easeOut(duration: 0.09)
                    : .easeOut(duration: 0.20).delay(timing.delay))
            let hoverAnimation: Animation = reduceMotion
                ? .easeOut(duration: 0.09)
                : .spring(response: 0.22, dampingFraction: 0.72)

            ZStack {
                LemonSliceShape(
                    startAngle: .degrees(display.startDegrees),
                    endAngle: .degrees(display.endDegrees),
                    innerRadius: CGFloat(display.innerRadius),
                    outerRadius: targetOuterRadius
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
                        startAngle: .degrees(display.startDegrees),
                        endAngle: .degrees(display.endDegrees),
                        innerRadius: CGFloat(display.innerRadius),
                        outerRadius: targetOuterRadius
                    )
                    .stroke(
                        isHovered ? Color.white : Color.white.opacity(0.45),
                        style: StrokeStyle(lineWidth: isHovered ? 2.0 : 1.5, lineJoin: .round)
                    )
                )

                if !isExiting,
                   viewModel.navigationLevel == .main,
                   let dwell = viewModel.activeDwell,
                   dwell.target == .mainSlice(index: index) {
                    DwellRimArcOverlay(
                        dwell: dwell,
                        startAngle: .degrees(display.startDegrees),
                        endAngle: .degrees(display.endDegrees),
                        radius: targetOuterRadius + 3.0
                    )
                }

                Text(item.displayName)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(isHovered ? Color.black.opacity(0.85) : Color.primary)
                    .shadow(color: isHovered ? .clear : Color.black.opacity(0.2), radius: 1, x: 0, y: 1)
                    .scaleEffect((isEntering && !reduceMotion) ? 0.72 : 1.0)
                    .opacity(showLabel ? 1.0 : 0.0)
                    .modifier(AnimatableRadialLabelPosition(midDegrees: display.midDegrees, radius: labelMidRadius, center: center))
            }
            .animation(sliceBloomAnimation, value: viewModel.visualPhase)
            .scaleEffect(CGFloat(exitMetrics.sliceScale))
            .opacity(isEntering ? 0.0 : exitMetrics.sliceOpacity)
            .animation(sliceOpacityAnimation, value: viewModel.visualPhase)
            .modifier(AnimatablePolarOffset(midDegrees: display.midDegrees, distance: targetRadialLift))
            .animation(hoverAnimation, value: activeHover)
        }
    }

    @ViewBuilder
    private func concentricSubSlicesView(
        center: CGPoint,
        parentIndex: Int,
        subOptions: [SubSliceOption],
        pageIndex: Int,
        fanProgress: Double,
        isOutgoing: Bool,
        exitMetrics: ExitVisualMetrics
    ) -> some View {
        let reduceMotion = isReduceMotionEnabled
        let isExiting = viewModel.visualPhase.isExiting
        let hoveredSubIndex = isOutgoing ? nil : effectiveHoveredSubIndex
        let hoverAnimation: Animation = reduceMotion
            ? .easeOut(duration: 0.09)
            : .spring(response: 0.22, dampingFraction: 0.72)
        let entries = subOptions.enumerated().map { idx, opt in
            ConcentricSliceEntry(
                id: "\(isOutgoing ? "out" : "in")_\(parentIndex)_\(pageIndex)_\(opt.id)",
                index: idx,
                option: opt
            )
        }

        ForEach(entries) { entry in
            let subIndex = entry.index
            let subOption = entry.option
            let parentTotal = visibleItems.count
            let display = geometry.fannedConcentricSubSliceGeometry(
                parentIndex: parentIndex,
                parentTotalCount: parentTotal,
                subIndex: subIndex,
                subTotalCount: subOptions.count,
                hoveredSubIndex: hoveredSubIndex,
                fanProgress: fanProgress,
                reduceMotion: reduceMotion
            )
            let unfolded = geometry.displayConcentricSubSliceGeometry(
                parentIndex: parentIndex,
                parentTotalCount: parentTotal,
                subIndex: subIndex,
                subTotalCount: subOptions.count,
                hoveredSubIndex: hoveredSubIndex,
                reduceMotion: reduceMotion
            )
            let isHovered = (hoveredSubIndex == subIndex)
            let effectiveOuterRadius = CGFloat(display.outerRadius) + (CGFloat(display.innerRadius) - CGFloat(display.outerRadius)) * CGFloat(exitMetrics.sliceCollapse)
            let effectiveRadialLift = CGFloat(display.radialLift) * CGFloat(1.0 - exitMetrics.sliceCollapse)
            let labelRadius = (CGFloat(display.innerRadius) + effectiveOuterRadius) / 2.0
            let showLabel = RadialMenuGeometry.shouldShowSliceLabel(
                currentSpanDegrees: display.endDegrees - display.startDegrees,
                unfoldedSpanDegrees: unfolded.endDegrees - unfolded.startDegrees
            ) && (!isExiting || (effectiveOuterRadius - CGFloat(display.innerRadius) > 22.0))

            ZStack {
                LemonSliceShape(
                    startAngle: .degrees(display.startDegrees),
                    endAngle: .degrees(display.endDegrees),
                    innerRadius: CGFloat(display.innerRadius),
                    outerRadius: effectiveOuterRadius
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
                        startAngle: .degrees(display.startDegrees),
                        endAngle: .degrees(display.endDegrees),
                        innerRadius: CGFloat(display.innerRadius),
                        outerRadius: effectiveOuterRadius
                    )
                    .stroke(
                        isHovered ? Color.white : Color.white.opacity(0.55),
                        style: StrokeStyle(lineWidth: isHovered ? 2.5 : 1.5, lineJoin: .round)
                    )
                )

                if !isOutgoing,
                   !isExiting,
                   let dwell = viewModel.activeDwell,
                   dwell.target == .concentricSubSlice(index: subIndex, action: subOption.action) {
                    DwellRimArcOverlay(
                        dwell: dwell,
                        startAngle: .degrees(display.startDegrees),
                        endAngle: .degrees(display.endDegrees),
                        radius: effectiveOuterRadius + 3.0
                    )
                }

                VStack(spacing: 2) {
                    Image(systemName: subOption.systemImageName)
                        .font(.system(size: 13, weight: .bold))
                    Text(subOption.displayName)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                }
                .foregroundColor(isHovered ? Color.black : Color.primary)
                .opacity(showLabel ? 1.0 : 0.0)
                .modifier(AnimatableRadialLabelPosition(midDegrees: display.midDegrees, radius: labelRadius, center: center))
            }
            .scaleEffect(CGFloat(exitMetrics.sliceScale))
            .opacity(fanProgress * exitMetrics.sliceOpacity)
            .modifier(AnimatablePolarOffset(midDegrees: display.midDegrees, distance: effectiveRadialLift))
            .animation(hoverAnimation, value: hoveredSubIndex)
        }
    }

    @ViewBuilder
    private func drillDownSubPieView(
        center: CGPoint,
        subOptions: [SubSliceOption],
        pageIndex: Int,
        exitMetrics: ExitVisualMetrics
    ) -> some View {
        let totalCount = subOptions.count + 1
        let reduceMotion = isReduceMotionEnabled
        let isExiting = viewModel.visualPhase.isExiting
        let activeHoveredSub = effectiveHoveredSubIndex
        let hoverAnimation: Animation = reduceMotion
            ? .easeOut(duration: 0.09)
            : .spring(response: 0.22, dampingFraction: 0.72)
        let entries = (0..<totalCount).map { idx -> DrillDownSliceEntry in
            let isBack = (idx == subOptions.count)
            let option = isBack ? SubSliceOption.backSlice : subOptions[idx]
            return DrillDownSliceEntry(
                id: RadialMenuGeometry.drillDownSliceIdentity(pageIndex: pageIndex, optionID: option.id),
                index: idx,
                isBack: isBack,
                option: option
            )
        }

        ForEach(entries) { entry in
            let index = entry.index
            let isBack = entry.isBack
            let option = entry.option
            let display = geometry.sweptDrillDownSliceGeometry(
                index: index,
                totalCount: totalCount,
                hoveredIndex: activeHoveredSub,
                sweepProgress: transition.drillDownSweepProgress,
                reduceMotion: reduceMotion
            )
            let unfolded = geometry.displaySliceGeometry(
                index: index,
                totalCount: totalCount,
                hoveredIndex: activeHoveredSub,
                reduceMotion: reduceMotion
            )
            let isHovered = (activeHoveredSub == index)
            let effectiveOuterRadius = CGFloat(display.outerRadius) + (CGFloat(display.innerRadius) - CGFloat(display.outerRadius)) * CGFloat(exitMetrics.sliceCollapse)
            let effectiveRadialLift = CGFloat(display.radialLift) * CGFloat(1.0 - exitMetrics.sliceCollapse)
            let labelRadius = (CGFloat(display.innerRadius) + effectiveOuterRadius) / 2.0
            let showLabel = RadialMenuGeometry.shouldShowSliceLabel(
                currentSpanDegrees: display.endDegrees - display.startDegrees,
                unfoldedSpanDegrees: unfolded.endDegrees - unfolded.startDegrees
            ) && (!isExiting || (effectiveOuterRadius - CGFloat(display.innerRadius) > 22.0))
            let sweepAnimation: Animation = reduceMotion
                ? .easeOut(duration: 0.09)
                : .easeOut(duration: 0.22).delay(Double(index) * 0.025)

            ZStack {
                LemonSliceShape(
                    startAngle: .degrees(display.startDegrees),
                    endAngle: .degrees(display.endDegrees),
                    innerRadius: CGFloat(display.innerRadius),
                    outerRadius: effectiveOuterRadius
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
                        startAngle: .degrees(display.startDegrees),
                        endAngle: .degrees(display.endDegrees),
                        innerRadius: CGFloat(display.innerRadius),
                        outerRadius: effectiveOuterRadius
                    )
                    .stroke(
                        isHovered ? Color.white : Color.white.opacity(0.45),
                        style: StrokeStyle(lineWidth: isHovered ? 2.0 : 1.5, lineJoin: .round)
                    )
                )

                if !isExiting,
                   let dwell = viewModel.activeDwell,
                   (isBack
                       ? dwell.target == .drillDownBack(index: index)
                       : dwell.target == .drillDownSubSlice(index: index, action: option.action)) {
                    DwellRimArcOverlay(
                        dwell: dwell,
                        startAngle: .degrees(display.startDegrees),
                        endAngle: .degrees(display.endDegrees),
                        radius: effectiveOuterRadius + 3.0
                    )
                }

                VStack(spacing: 2) {
                    Image(systemName: option.systemImageName)
                        .font(.system(size: 14, weight: .bold))
                    Text(option.displayName)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundColor(isHovered ? Color.white : Color.primary)
                .opacity(showLabel ? 1.0 : 0.0)
                .modifier(AnimatableRadialLabelPosition(midDegrees: display.midDegrees, radius: labelRadius, center: center))
            }
            .scaleEffect(CGFloat(exitMetrics.sliceScale))
            .opacity(transition.drillDownSweepProgress * exitMetrics.sliceOpacity)
            .animation(sweepAnimation, value: transition.drillDownSweepProgress)
            .modifier(AnimatablePolarOffset(midDegrees: display.midDegrees, distance: effectiveRadialLift))
            .animation(hoverAnimation, value: activeHoveredSub)
        }
    }

    @ViewBuilder
    private func centerHubView(center: CGPoint, exitMetrics: ExitVisualMetrics) -> some View {
        let hubRadius = CGFloat(geometry.innerRadius - 4.0)
        let isEntering = (viewModel.visualPhase == .entering)
        let isExiting = viewModel.visualPhase.isExiting
        let reduceMotion = isReduceMotionEnabled
        let chromeScaleAnimation: Animation? = (isEntering || isExiting)
            ? nil
            : (reduceMotion ? .easeOut(duration: 0.09) : .spring(response: RadialMenuGeometry.entranceSliceResponse, dampingFraction: 0.74))
        let chromeOpacityAnimation: Animation? = (isEntering || isExiting)
            ? nil
            : (reduceMotion ? .easeOut(duration: 0.09) : .easeOut(duration: 0.22))
        let isDropConfirm: Bool = {
            if case .exitingDrop = viewModel.visualPhase { return true }
            return false
        }()
        let isExplicitCancel = (viewModel.visualPhase == .cancellingExplicit)
        let hubScale: CGFloat = (isEntering && !reduceMotion) ? 0.78 : CGFloat(exitMetrics.hubScale)
        let hubOpacity: Double = isEntering ? 0.0 : exitMetrics.hubOpacity

        ZStack {
            Circle()
                .fill(isDropConfirm ? AnyShapeStyle(Color(red: 1.0, green: 0.84, blue: 0.0)) : AnyShapeStyle(.regularMaterial))
                .overlay(
                    Circle()
                        .strokeBorder(
                            isDropConfirm
                                ? Color.white
                                : (isExplicitCancel
                                    ? Color(red: 0.97, green: 0.44, blue: 0.44).opacity(0.9)
                                    : Color.white.opacity(0.5)),
                            lineWidth: isDropConfirm ? 2.0 : (isExplicitCancel ? 2.5 : 1.5)
                        )
                )
                .frame(width: hubRadius * 2.0, height: hubRadius * 2.0)
                .shadow(
                    color: isDropConfirm ? Color(red: 1.0, green: 0.84, blue: 0.0).opacity(0.45) : Color.black.opacity(0.12),
                    radius: isDropConfirm ? 8 : 4,
                    x: 0,
                    y: isDropConfirm ? 0 : 2
                )

            if case .exitingDrop(let targetLabel) = viewModel.visualPhase {
                VStack(spacing: 1) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .black))
                    Text(targetLabel)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: hubRadius * 1.65)
                }
                .foregroundColor(Color(red: 0.06, green: 0.09, blue: 0.16))
            } else if isExplicitCancel {
                VStack(spacing: 1) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(red: 0.97, green: 0.44, blue: 0.44))
                    Text("Cancelled")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundColor(.secondary)
                }
            } else {
                VStack(spacing: 2) {
                    switch effectiveNavigationLevel {
                    case .main:
                        let pageInfo = paginatedMain
                        let displayedItems = pageInfo.items
                        if pageInfo.totalPages > 1 {
                            let safePage = min(max(0, viewModel.mainPageIndex), pageInfo.totalPages - 1)
                            Text("Page \(safePage + 1)/\(pageInfo.totalPages)")
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundColor(.secondary)
                        }
                        if let hovered = effectiveHoveredIndex, hovered < displayedItems.count {
                            let hoveredItem = displayedItems[hovered]
                            Text(hoveredItem.isPaginationControl ? hoveredItem.displayName : "→ \(hoveredItem.displayName)")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            if hoveredItem.isPaginationControl {
                                Text("Hold 0.5s")
                                    .font(.system(size: 8, weight: .medium, design: .rounded))
                                    .foregroundColor(.secondary)
                            }
                        } else if let sourceURL = effectiveSourceURLs.first {
                            if let cachedSourceIcon {
                                Image(nsImage: cachedSourceIcon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 20, height: 20)
                            }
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
                        if let subIdx = effectiveHoveredSubIndex {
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
                            } else if subIdx == subOptions.count && effectiveRadialStyle == .drillDown {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.secondary)
                                Text("Hold 0.5s")
                                    .font(.system(size: 8, weight: .medium, design: .rounded))
                                    .foregroundColor(.secondary)
                            }
                        } else if parentIndex < visibleItems.count {
                            Text(visibleItems[parentIndex].displayName)
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .scaleEffect(hubScale)
        .animation(chromeScaleAnimation, value: viewModel.visualPhase)
        .opacity(hubOpacity)
        .animation(chromeOpacityAnimation, value: viewModel.visualPhase)
    }

    private func handleEndedGesture(at location: CGPoint, center: CGPoint) {
        let displayedItems = visibleItems
        switch viewModel.navigationLevel {
        case .main:
            let selected = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: displayedItems.count)
            if let selectedIndex = selected, selectedIndex < displayedItems.count {
                let chosenItem = displayedItems[selectedIndex]
                if chosenItem == .previousPage {
                    viewModel.changeMainPage(delta: -1, totalItemsCount: items.count)
                    return
                } else if chosenItem == .nextPage {
                    viewModel.changeMainPage(delta: 1, totalItemsCount: items.count)
                    return
                }
                SoundFeedback.shared.playSuccessSound()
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
                    parentTotalCount: displayedItems.count,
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
                } else if let innerIdx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: displayedItems.count), innerIdx < displayedItems.count {
                    let chosenItem = displayedItems[innerIdx]
                    if chosenItem == .previousPage {
                        viewModel.changeMainPage(delta: -1, totalItemsCount: items.count)
                        return
                    } else if chosenItem == .nextPage {
                        viewModel.changeMainPage(delta: 1, totalItemsCount: items.count)
                        return
                    }
                    SoundFeedback.shared.playSuccessSound()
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

/// Positions a slice label in polar coordinates so it smoothly rides animated radius/angle changes.
private struct AnimatableRadialLabelPosition: ViewModifier, Animatable {
    var midDegrees: Double
    var radius: CGFloat
    let center: CGPoint

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(midDegrees, radius) }
        set {
            midDegrees = newValue.first
            radius = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let rad = midDegrees * .pi / 180.0
        let x = center.x + radius * CGFloat(cos(rad))
        let y = center.y + radius * CGFloat(sin(rad))
        return content.position(x: x, y: y)
    }
}

/// Translates a slice wedge outward along its polar midpoint so radial lift animates smoothly with angle shifts.
private struct AnimatablePolarOffset: ViewModifier, Animatable {
    var midDegrees: Double
    var distance: CGFloat

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(midDegrees, distance) }
        set {
            midDegrees = newValue.first
            distance = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let rad = midDegrees * .pi / 180.0
        return content.offset(
            x: distance * CGFloat(cos(rad)),
            y: distance * CGFloat(sin(rad))
        )
    }
}

/// Conditional `D1 · Outer Rim Arc Sweep` overlay mounted only while a slice has an active dwell countdown.
private struct DwellRimArcOverlay: View {
    let dwell: ActiveDwellState
    let startAngle: Angle
    let endAngle: Angle
    let radius: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let _ = context.date
            let progress = CGFloat(dwell.progress(at: ProcessInfo.processInfo.systemUptime))
            if progress > 0.005 {
                LemonRimArcShape(
                    startAngle: startAngle,
                    endAngle: endAngle,
                    radius: radius
                )
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color(red: 1.0, green: 0.94, blue: 0.55),
                            Color.white
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                )
                .shadow(color: Color(red: 1.0, green: 0.84, blue: 0.0).opacity(0.85), radius: 4, x: 0, y: 0)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ConcentricSliceEntry: Identifiable {
    let id: String
    let index: Int
    let option: SubSliceOption
}

private struct DrillDownSliceEntry: Identifiable {
    let id: String
    let index: Int
    let isBack: Bool
    let option: SubSliceOption
}

@MainActor
private final class SubLayerTransitionDriver: ObservableObject, Sendable {
    var previousNavigationLevel: RadialNavigationLevel = .main
    var transitionGeneration: UInt64 = 0
    @Published var activeConcentricFanProgress: Double = 1.0
    @Published var outgoingConcentricSnapshot: ConcentricSubLayerSnapshot? = nil
    @Published var outgoingConcentricFanProgress: Double = 1.0
    @Published var drillDownSweepProgress: Double = 1.0
    private var outgoingCleanupTask: Task<Void, Never>? = nil

    isolated deinit {
        outgoingCleanupTask?.cancel()
        outgoingCleanupTask = nil
    }

    func resetForEntrance() {
        transitionGeneration &+= 1
        outgoingCleanupTask?.cancel()
        outgoingCleanupTask = nil
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            outgoingConcentricSnapshot = nil
            activeConcentricFanProgress = 1.0
            outgoingConcentricFanProgress = 1.0
            drillDownSweepProgress = 1.0
        }
    }

    func cancelOutgoingCleanup() {
        outgoingCleanupTask?.cancel()
        outgoingCleanupTask = nil
        outgoingConcentricSnapshot = nil
    }

    func handleNavigationLevelChange(
        from oldLevel: RadialNavigationLevel,
        to newLevel: RadialNavigationLevel,
        radialStyle: RadialMenuStyle,
        reduceMotion: Bool
    ) {
        transitionGeneration &+= 1
        let generation = transitionGeneration
        outgoingCleanupTask?.cancel()
        outgoingCleanupTask = nil

        switch (oldLevel, newLevel) {
        case (_, .subLayer):
            outgoingConcentricSnapshot = nil
            var tx = Transaction()
            tx.disablesAnimations = true
            if radialStyle == .concentric {
                withTransaction(tx) {
                    activeConcentricFanProgress = 0.0
                }
                RunLoop.main.perform(inModes: [.common]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.transitionGeneration == generation else { return }
                        let anim: Animation = reduceMotion
                            ? .easeOut(duration: 0.09)
                            : .spring(response: 0.24, dampingFraction: 0.76)
                        withAnimation(anim) {
                            self.activeConcentricFanProgress = 1.0
                        }
                    }
                }
            } else {
                withTransaction(tx) {
                    drillDownSweepProgress = 0.0
                }
                RunLoop.main.perform(inModes: [.common]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.transitionGeneration == generation else { return }
                        let anim: Animation = reduceMotion
                            ? .easeOut(duration: 0.09)
                            : .easeOut(duration: 0.22)
                        withAnimation(anim) {
                            self.drillDownSweepProgress = 1.0
                        }
                    }
                }
            }

        case (.subLayer(let oldParent, _, let oldOptions, let oldPage, _), .main):
            guard radialStyle == .concentric else {
                outgoingConcentricSnapshot = nil
                return
            }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                outgoingConcentricSnapshot = ConcentricSubLayerSnapshot(
                    parentIndex: oldParent,
                    subOptions: oldOptions,
                    pageIndex: oldPage
                )
                outgoingConcentricFanProgress = 1.0
            }
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.transitionGeneration == generation else { return }
                    let anim: Animation = reduceMotion
                        ? .easeOut(duration: 0.09)
                        : .easeIn(duration: 0.18)
                    withAnimation(anim) {
                        self.outgoingConcentricFanProgress = 0.0
                    }
                }
            }
            let cleanupNanos: UInt64 = reduceMotion ? 110_000_000 : 220_000_000
            outgoingCleanupTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: cleanupNanos)
                guard !Task.isCancelled, let self, self.transitionGeneration == generation else { return }
                self.outgoingConcentricSnapshot = nil
                self.outgoingCleanupTask = nil
            }

        case (.main, .main):
            break
        }
    }
}

/// Samples interpolated `exitProgress` every animation frame on macOS 13+ without `KeyframeAnimator`.
private struct ExitProgressDriver<Content: View>: View, Animatable {
    var progress: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        content(progress)
    }
}
