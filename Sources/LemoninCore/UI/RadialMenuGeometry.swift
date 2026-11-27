import Foundation
import CoreGraphics

public struct RadialMenuGeometry: Sendable {
    public static let defaultLayer1OuterRadius: Double = 110.0
    public static let defaultConcentricInnerRadius: Double = 116.0
    public static let defaultConcentricOuterRadius: Double = 168.0
    public static let defaultOverlaySize: Double = 380.0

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
}
