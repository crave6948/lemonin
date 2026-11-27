import Foundation
import CoreGraphics

/// Computed visual geometry for rendering a slice with `H3 · Magnetic Neighbor Push` hover effects.
public struct SliceDisplayGeometry: Equatable, Sendable {
    public let startDegrees: Double
    public let endDegrees: Double
    public let midDegrees: Double
    public let innerRadius: Double
    public let outerRadius: Double
    public let radialLift: Double

    public init(
        startDegrees: Double,
        endDegrees: Double,
        midDegrees: Double,
        innerRadius: Double,
        outerRadius: Double,
        radialLift: Double
    ) {
        self.startDegrees = startDegrees
        self.endDegrees = endDegrees
        self.midDegrees = midDegrees
        self.innerRadius = innerRadius
        self.outerRadius = outerRadius
        self.radialLift = radialLift
    }
}

/// Evaluated per-frame visual parameters for `X8 · Hub Checkmark Collapse` and quiet trigger release.
public struct ExitVisualMetrics: Equatable, Sendable {
    public let sliceCollapse: Double
    public let sliceScale: Double
    public let sliceOpacity: Double
    public let rindScale: Double
    public let rindOpacity: Double
    public let hubScale: Double
    public let hubOpacity: Double
    public let wheelScale: Double
    public let wheelOpacity: Double

    public static let identity = ExitVisualMetrics(
        sliceCollapse: 0.0,
        sliceScale: 1.0,
        sliceOpacity: 1.0,
        rindScale: 1.0,
        rindOpacity: 1.0,
        hubScale: 1.0,
        hubOpacity: 1.0,
        wheelScale: 1.0,
        wheelOpacity: 1.0
    )

    public init(
        sliceCollapse: Double,
        sliceScale: Double,
        sliceOpacity: Double,
        rindScale: Double,
        rindOpacity: Double,
        hubScale: Double,
        hubOpacity: Double,
        wheelScale: Double,
        wheelOpacity: Double
    ) {
        self.sliceCollapse = sliceCollapse
        self.sliceScale = sliceScale
        self.sliceOpacity = sliceOpacity
        self.rindScale = rindScale
        self.rindOpacity = rindOpacity
        self.hubScale = hubScale
        self.hubOpacity = hubOpacity
        self.wheelScale = wheelScale
        self.wheelOpacity = wheelOpacity
    }
}

public struct RadialMenuGeometry: Sendable {
    public static let defaultLayer1OuterRadius: Double = 110.0
    public static let defaultConcentricInnerRadius: Double = 116.0
    public static let defaultConcentricOuterRadius: Double = 168.0
    public static let defaultOverlaySize: Double = 380.0
    public static let entranceMinDuration: Double = 0.50
    public static let entranceMaxDuration: Double = 0.75
    public static let entranceSliceResponse: Double = 0.50
    public static let entranceMaxTotalStagger: Double = 0.22
    public static let entranceMaxPerSliceDelay: Double = 0.045
    public static let minimumVisibleLabelSpanDegrees: Double = 14.0

    public static func drillDownSliceIdentity(pageIndex: Int, optionID: String) -> String {
        "\(pageIndex)_\(optionID)"
    }

    public static func shouldShowSliceLabel(currentSpanDegrees: Double, unfoldedSpanDegrees: Double) -> Bool {
        let threshold = min(minimumVisibleLabelSpanDegrees, unfoldedSpanDegrees * 0.65)
        return currentSpanDegrees >= max(0.5, threshold)
    }

    /// Computes per-slice stagger delay, spring response, and total opening duration in `[0.50s, 0.75s]`.
    public static func entranceTiming(index: Int, totalCount: Int) -> (delay: Double, response: Double, totalDuration: Double) {
        let count = max(1, totalCount)
        let safeIndex = max(0, min(index, count - 1))
        let perSliceDelay: Double = count <= 1
            ? 0.0
            : min(entranceMaxPerSliceDelay, entranceMaxTotalStagger / Double(count - 1))
        let delay = Double(safeIndex) * perSliceDelay
        let totalDuration = Double(count - 1) * perSliceDelay + entranceSliceResponse
        return (delay: delay, response: entranceSliceResponse, totalDuration: totalDuration)
    }

    public let outerRadius: Double
    public let innerRadius: Double
    public let sliceGapDegrees: Double
    public let selectionPadding: Double

    public init(
        outerRadius: Double = 110.0,
        innerRadius: Double = 42.0,
        sliceGapDegrees: Double = 4.0,
        selectionPadding: Double = 24.0
    ) {
        self.outerRadius = outerRadius
        self.innerRadius = innerRadius
        self.sliceGapDegrees = sliceGapDegrees
        self.selectionPadding = selectionPadding
    }

    public func sliceAngles(index: Int, totalCount: Int) -> (startDegrees: Double, endDegrees: Double, midDegrees: Double) {
        guard totalCount > 0 else {
            return (-90.0, -90.0, -90.0)
        }
        let safeIndex = max(0, min(index, totalCount - 1))
        let span = 360.0 / Double(totalCount)
        let effectiveGap = min(sliceGapDegrees, span * 0.5)
        let halfGap = effectiveGap / 2.0

        let baseStart = -90.0 + (Double(safeIndex) * span)
        let start = baseStart + halfGap
        let end = baseStart + span - halfGap
        let mid = baseStart + (span / 2.0)

        return (startDegrees: start, endDegrees: end, midDegrees: mid)
    }

    public func hoveredSliceIndex(at point: CGPoint, center: CGPoint, sliceCount: Int) -> Int? {
        guard sliceCount > 0 else { return nil }

        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let distance = hypot(dx, dy)

        if distance < innerRadius || distance > (outerRadius + selectionPadding) {
            return nil
        }

        let angleRad = atan2(dy, dx)
        let deg = angleRad * 180.0 / .pi

        var normalizedDeg = deg + 90.0
        while normalizedDeg < 0.0 {
            normalizedDeg += 360.0
        }
        while normalizedDeg >= 360.0 {
            normalizedDeg -= 360.0
        }

        let span = 360.0 / Double(sliceCount)
        let index = Int(normalizedDeg / span)
        return min(sliceCount - 1, max(0, index))
    }

    public func labelPosition(index: Int, totalCount: Int, center: CGPoint) -> CGPoint {
        let angles = sliceAngles(index: index, totalCount: totalCount)
        let midRad = angles.midDegrees * .pi / 180.0
        let midRadius = (innerRadius + outerRadius) / 2.0

        let x = center.x + CGFloat(midRadius * cos(midRad))
        let y = center.y + CGFloat(midRadius * sin(midRad))
        return CGPoint(x: x, y: y)
    }

    public func hoverOffset(index: Int, totalCount: Int, distance: Double = 6.0) -> CGSize {
        let angles = sliceAngles(index: index, totalCount: totalCount)
        let midRad = angles.midDegrees * .pi / 180.0

        let dx = CGFloat(distance * cos(midRad))
        let dy = CGFloat(distance * sin(midRad))
        return CGSize(width: dx, height: dy)
    }

    public func concentricSubSliceAngles(
        parentIndex: Int,
        parentTotalCount: Int,
        subIndex: Int,
        subTotalCount: Int
    ) -> (startDegrees: Double, endDegrees: Double, midDegrees: Double) {
        guard parentTotalCount > 0, subTotalCount > 0 else {
            return (-90.0, -90.0, -90.0)
        }

        let parentAngles = sliceAngles(index: parentIndex, totalCount: parentTotalCount)
        let parentSpan = parentAngles.endDegrees - parentAngles.startDegrees
        let subSpan = parentSpan / Double(subTotalCount)
        let subGap = 2.0

        let subBaseStart = parentAngles.startDegrees + (Double(subIndex) * subSpan)
        let subStart = subBaseStart + (subGap / 2.0)
        let subEnd = subBaseStart + subSpan - (subGap / 2.0)
        let subMid = subBaseStart + (subSpan / 2.0)

        return (startDegrees: subStart, endDegrees: subEnd, midDegrees: subMid)
    }

    public func hoveredConcentricSubSliceIndex(
        at point: CGPoint,
        center: CGPoint,
        parentIndex: Int,
        parentTotalCount: Int,
        subTotalCount: Int,
        outerInnerRadius: Double = 116.0,
        outerOuterRadius: Double = 168.0,
        selectionPadding: Double = 20.0
    ) -> Int? {
        guard parentTotalCount > 0, subTotalCount > 0 else { return nil }

        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let distance = hypot(dx, dy)

        if distance < outerInnerRadius || distance > (outerOuterRadius + selectionPadding) {
            return nil
        }

        let angleRad = atan2(dy, dx)
        let deg = angleRad * 180.0 / .pi

        var normalizedDeg = deg + 90.0
        while normalizedDeg < 0.0 { normalizedDeg += 360.0 }
        while normalizedDeg >= 360.0 { normalizedDeg -= 360.0 }

        let parentSpan = 360.0 / Double(parentTotalCount)
        let pStart = Double(parentIndex) * parentSpan
        let pEnd = Double(parentIndex + 1) * parentSpan

        guard normalizedDeg >= pStart && normalizedDeg < pEnd else {
            return nil
        }

        let offset = normalizedDeg - pStart
        let subSpan = parentSpan / Double(subTotalCount)
        let index = Int(offset / subSpan)
        return min(subTotalCount - 1, max(0, index))
    }

    public func concentricSubLabelPosition(
        parentIndex: Int,
        parentTotalCount: Int,
        subIndex: Int,
        subTotalCount: Int,
        center: CGPoint,
        midRadius: Double = 142.0
    ) -> CGPoint {
        let angles = concentricSubSliceAngles(
            parentIndex: parentIndex,
            parentTotalCount: parentTotalCount,
            subIndex: subIndex,
            subTotalCount: subTotalCount
        )
        let midRad = angles.midDegrees * .pi / 180.0
        let x = center.x + CGFloat(midRadius * cos(midRad))
        let y = center.y + CGFloat(midRadius * sin(midRad))
        return CGPoint(x: x, y: y)
    }

    // MARK: - H3 · Magnetic Neighbor Push Display Geometry

    /// Computes visual display geometry for a ring slice with `H3 · Magnetic Neighbor Push` hover effects.
    /// Hit-testing remains anchored to unshifted `sliceAngles(index:totalCount:)`.
    public func displaySliceGeometry(
        index: Int,
        totalCount: Int,
        hoveredIndex: Int?,
        reduceMotion: Bool = false
    ) -> SliceDisplayGeometry {
        let base = sliceAngles(index: index, totalCount: totalCount)
        guard totalCount > 0 else {
            return SliceDisplayGeometry(
                startDegrees: base.startDegrees,
                endDegrees: base.endDegrees,
                midDegrees: base.midDegrees,
                innerRadius: innerRadius,
                outerRadius: outerRadius,
                radialLift: 0.0
            )
        }

        let safeIndex = max(0, min(index, totalCount - 1))
        guard !reduceMotion,
              let activeHover = hoveredIndex,
              activeHover >= 0,
              activeHover < totalCount else {
            return SliceDisplayGeometry(
                startDegrees: base.startDegrees,
                endDegrees: base.endDegrees,
                midDegrees: base.midDegrees,
                innerRadius: innerRadius,
                outerRadius: outerRadius,
                radialLift: 0.0
            )
        }

        var startShift = 0.0
        var endShift = 0.0
        var displayOuterRadius = outerRadius
        var radialLift = 0.0

        if safeIndex == activeHover {
            displayOuterRadius += 8.0
            radialLift = 4.0
            if totalCount >= 2 {
                startShift = -2.5
                endShift = 2.5
            }
        } else if totalCount == 2 {
            // Symmetric compression on the opposite slice when N == 2 so prev/next never collide.
            startShift = 2.5
            endShift = -2.5
        } else if totalCount >= 3 {
            let prevNeighbor = (activeHover - 1 + totalCount) % totalCount
            let nextNeighbor = (activeHover + 1) % totalCount
            if safeIndex == nextNeighbor {
                startShift = 2.6
                endShift = 0.6
            } else if safeIndex == prevNeighbor {
                startShift = -0.6
                endShift = -2.6
            }
        }

        let start = base.startDegrees + startShift
        let end = base.endDegrees + endShift
        let mid = (start + end) / 2.0

        return SliceDisplayGeometry(
            startDegrees: start,
            endDegrees: end,
            midDegrees: mid,
            innerRadius: innerRadius,
            outerRadius: displayOuterRadius,
            radialLift: radialLift
        )
    }

    /// Computes visual display geometry for a concentric outer sub-slice without angular neighbor push.
    public func displayConcentricSubSliceGeometry(
        parentIndex: Int,
        parentTotalCount: Int,
        subIndex: Int,
        subTotalCount: Int,
        hoveredSubIndex: Int?,
        outerInnerRadius: Double = RadialMenuGeometry.defaultConcentricInnerRadius,
        outerOuterRadius: Double = RadialMenuGeometry.defaultConcentricOuterRadius,
        reduceMotion: Bool = false
    ) -> SliceDisplayGeometry {
        let base = concentricSubSliceAngles(
            parentIndex: parentIndex,
            parentTotalCount: parentTotalCount,
            subIndex: subIndex,
            subTotalCount: subTotalCount
        )

        let isHovered = !reduceMotion
            && hoveredSubIndex == subIndex
            && subIndex >= 0
            && subIndex < subTotalCount

        let displayOuterRadius = isHovered ? (outerOuterRadius + 6.0) : outerOuterRadius
        let radialLift = isHovered ? 2.0 : 0.0

        return SliceDisplayGeometry(
            startDegrees: base.startDegrees,
            endDegrees: base.endDegrees,
            midDegrees: base.midDegrees,
            innerRadius: outerInnerRadius,
            outerRadius: displayOuterRadius,
            radialLift: radialLift
        )
    }

    // MARK: - S2 · Angular Fan Unfold & Clockwise Sweep Geometry

    /// Computes concentric sub-slice geometry interpolated from its parent midpoint for `S2 · Angular Fan Unfold`.
    public func fannedConcentricSubSliceGeometry(
        parentIndex: Int,
        parentTotalCount: Int,
        subIndex: Int,
        subTotalCount: Int,
        hoveredSubIndex: Int?,
        fanProgress: Double,
        outerInnerRadius: Double = RadialMenuGeometry.defaultConcentricInnerRadius,
        outerOuterRadius: Double = RadialMenuGeometry.defaultConcentricOuterRadius,
        reduceMotion: Bool = false
    ) -> SliceDisplayGeometry {
        let display = displayConcentricSubSliceGeometry(
            parentIndex: parentIndex,
            parentTotalCount: parentTotalCount,
            subIndex: subIndex,
            subTotalCount: subTotalCount,
            hoveredSubIndex: hoveredSubIndex,
            outerInnerRadius: outerInnerRadius,
            outerOuterRadius: outerOuterRadius,
            reduceMotion: reduceMotion
        )
        if reduceMotion {
            return display
        }

        let t = min(1.0, max(0.0, fanProgress))
        let parentMid = sliceAngles(index: parentIndex, totalCount: parentTotalCount).midDegrees
        let start = parentMid + (display.startDegrees - parentMid) * t
        let end = parentMid + (display.endDegrees - parentMid) * t
        let mid = (start + end) / 2.0

        return SliceDisplayGeometry(
            startDegrees: start,
            endDegrees: end,
            midDegrees: mid,
            innerRadius: display.innerRadius,
            outerRadius: display.outerRadius,
            radialLift: display.radialLift * t
        )
    }

    /// Computes drill-down sub-pie slice geometry swept clockwise from `startDegrees` for `S2 · Angular Fan Unfold`.
    public func sweptDrillDownSliceGeometry(
        index: Int,
        totalCount: Int,
        hoveredIndex: Int?,
        sweepProgress: Double,
        reduceMotion: Bool = false
    ) -> SliceDisplayGeometry {
        let display = displaySliceGeometry(
            index: index,
            totalCount: totalCount,
            hoveredIndex: hoveredIndex,
            reduceMotion: reduceMotion
        )
        if reduceMotion {
            return display
        }

        let t = min(1.0, max(0.0, sweepProgress))
        let start = display.startDegrees
        let end = start + (display.endDegrees - start) * t
        let mid = (start + end) / 2.0

        return SliceDisplayGeometry(
            startDegrees: start,
            endDegrees: end,
            midDegrees: mid,
            innerRadius: display.innerRadius,
            outerRadius: display.outerRadius,
            radialLift: display.radialLift * t
        )
    }

    // MARK: - X8 · Hub Checkmark Collapse & Quiet Exit Curves

    private static func easeInCubic(_ x: Double) -> Double {
        let clamped = min(1.0, max(0.0, x))
        return clamped * clamped * clamped
    }

    /// Evaluates macOS 13-compatible `X8` exit curves at normalized progress `0.0...1.0`.
    public static func exitVisualMetrics(
        phase: OverlayVisualPhase,
        progress: Double,
        reduceMotion: Bool
    ) -> ExitVisualMetrics {
        let t = min(1.0, max(0.0, progress))

        switch phase {
        case .entering, .interactive:
            return .identity

        case .exitingDrop:
            if reduceMotion {
                let fastSliceFade = 1.0 - min(1.0, t / 0.35)
                let hubFade = t < 0.625 ? 1.0 : 1.0 - easeInCubic((t - 0.625) / 0.375)
                return ExitVisualMetrics(
                    sliceCollapse: 0.0,
                    sliceScale: 1.0,
                    sliceOpacity: fastSliceFade,
                    rindScale: 1.0,
                    rindOpacity: fastSliceFade,
                    hubScale: 1.0,
                    hubOpacity: hubFade,
                    wheelScale: 1.0,
                    wheelOpacity: 1.0
                )
            }

            let collapse = easeInCubic(min(1.0, t / 0.41))
            let rindCollapse = easeInCubic(min(1.0, t / 0.42))
            let hubBounce = 1.0 + 0.22 * sin(min(1.0, t * 1.25) * .pi)
            let hubFade = t < 0.72 ? 1.0 : 1.0 - easeInCubic((t - 0.72) / 0.28)
            return ExitVisualMetrics(
                sliceCollapse: collapse,
                sliceScale: 1.0,
                sliceOpacity: 1.0 - rindCollapse,
                rindScale: 1.0 + (0.42 - 1.0) * rindCollapse,
                rindOpacity: 1.0 - rindCollapse,
                hubScale: hubBounce,
                hubOpacity: hubFade,
                wheelScale: 1.0,
                wheelOpacity: 1.0
            )

        case .cancellingExplicit:
            if reduceMotion {
                let fastSliceFade = 1.0 - min(1.0, t / 0.375)
                let hubFade = t < 0.625 ? 1.0 : 1.0 - easeInCubic((t - 0.625) / 0.375)
                return ExitVisualMetrics(
                    sliceCollapse: 0.0,
                    sliceScale: 1.0,
                    sliceOpacity: fastSliceFade,
                    rindScale: 1.0,
                    rindOpacity: fastSliceFade,
                    hubScale: 1.0,
                    hubOpacity: hubFade,
                    wheelScale: 1.0,
                    wheelOpacity: 1.0
                )
            }

            let sliceShrinkT = easeInCubic(min(1.0, t / 0.65))
            let sliceFadeT = easeInCubic(min(1.0, t / 0.72))
            let hubFade = t < 0.65 ? 1.0 : 1.0 - easeInCubic((t - 0.65) / 0.35)
            return ExitVisualMetrics(
                sliceCollapse: 0.0,
                sliceScale: 1.0 + (0.90 - 1.0) * sliceShrinkT,
                sliceOpacity: 1.0 - sliceFadeT,
                rindScale: 1.0 + (0.90 - 1.0) * sliceShrinkT,
                rindOpacity: 1.0 - sliceShrinkT,
                hubScale: 1.0 + (0.94 - 1.0) * easeInCubic(t),
                hubOpacity: hubFade,
                wheelScale: 1.0,
                wheelOpacity: 1.0
            )

        case .dismissingQuiet:
            let fade = 1.0 - easeInCubic(t)
            let scale = reduceMotion ? 1.0 : (1.0 + (0.92 - 1.0) * easeInCubic(t))
            return ExitVisualMetrics(
                sliceCollapse: 0.0,
                sliceScale: 1.0,
                sliceOpacity: 1.0,
                rindScale: 1.0,
                rindOpacity: 1.0,
                hubScale: 1.0,
                hubOpacity: 1.0,
                wheelScale: scale,
                wheelOpacity: fade
            )
        }
    }
}
