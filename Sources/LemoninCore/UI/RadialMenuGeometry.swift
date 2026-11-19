import Foundation
import CoreGraphics

/// Mathematical geometry calculator for polar coordinates, angles, and layout in the lemon radial menu.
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

    /// Calculates the start, end, and middle angles (in degrees) for a slice at `index`.
    /// Slice 0 begins at 12 o'clock (-90 degrees) and progresses clockwise.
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

    /// Identifies the slice index containing `point` relative to `center`.
    /// Returns `nil` if the cursor is within the center hub or beyond the outer radius tolerance.
    public func hoveredSliceIndex(at point: CGPoint, center: CGPoint, sliceCount: Int) -> Int? {
        guard sliceCount > 0 else { return nil }

        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let distance = hypot(dx, dy)

        // Inside center hub or outside outer bound + tolerance
        if distance < innerRadius || distance > (outerRadius + selectionPadding) {
            return nil
        }

        // Angle in radians: 0 = +x (3 o'clock), pi/2 = +y (6 o'clock in screen coords)
        let angleRad = atan2(dy, dx)
        let deg = angleRad * 180.0 / .pi

        // Normalize so that 12 o'clock (-90 deg) is 0.0 deg clockwise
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

    /// Calculates the center point `(x, y)` for positioning label text in slice `index`.
    public func labelPosition(index: Int, totalCount: Int, center: CGPoint) -> CGPoint {
        let angles = sliceAngles(index: index, totalCount: totalCount)
        let midRad = angles.midDegrees * .pi / 180.0
        let midRadius = (innerRadius + outerRadius) / 2.0

        let x = center.x + CGFloat(midRadius * cos(midRad))
        let y = center.y + CGFloat(midRadius * sin(midRad))
        return CGPoint(x: x, y: y)
    }

    /// Calculates the directional offset when a slice is expanded upon hover.
    public func hoverOffset(index: Int, totalCount: Int, distance: Double = 6.0) -> CGSize {
        let angles = sliceAngles(index: index, totalCount: totalCount)
        let midRad = angles.midDegrees * .pi / 180.0

        let dx = CGFloat(distance * cos(midRad))
        let dy = CGFloat(distance * sin(midRad))
        return CGSize(width: dx, height: dy)
    }

    // MARK: - Multi-Layer Geometry (Concentric Ring Style A)

    /// Calculates start, end, and middle angles for a sub-slice in Concentric Style A.
    /// Divides the angular span of the parent slice into `subTotalCount` equal segments.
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
        let subGap = 2.0 // small gap between sub-slices

        let subBaseStart = parentAngles.startDegrees + (Double(subIndex) * subSpan)
        let subStart = subBaseStart + (subGap / 2.0)
        let subEnd = subBaseStart + subSpan - (subGap / 2.0)
        let subMid = subBaseStart + (subSpan / 2.0)

        return (startDegrees: subStart, endDegrees: subEnd, midDegrees: subMid)
    }

    /// Hit-tests a point specifically for the concentric outer ring without angular dead-zones.
    /// Returns the sub-slice index if the point lies within the outer radial ring and the parent slice's angular sector.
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

        // Must be in outer radial band
        if distance < outerInnerRadius || distance > (outerOuterRadius + selectionPadding) {
            return nil
        }

        let angleRad = atan2(dy, dx)
        let deg = angleRad * 180.0 / .pi

        // Normalize so that 12 o'clock (-90 deg) is 0.0 deg clockwise
        var normalizedDeg = deg + 90.0
        while normalizedDeg < 0.0 { normalizedDeg += 360.0 }
        while normalizedDeg >= 360.0 { normalizedDeg -= 360.0 }

        let parentSpan = 360.0 / Double(parentTotalCount)
        let pStart = Double(parentIndex) * parentSpan
        let pEnd = Double(parentIndex + 1) * parentSpan

        // Check if normalizedDeg falls within parent angular bounds
        guard normalizedDeg >= pStart && normalizedDeg < pEnd else {
            return nil
        }

        let offset = normalizedDeg - pStart
        let subSpan = parentSpan / Double(subTotalCount)
        let index = Int(offset / subSpan)
        return min(subTotalCount - 1, max(0, index))
    }

    /// Calculates center position for label in concentric outer sub-slice.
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
