import Foundation
import CoreGraphics
import LemoninCore

public enum RadialMenuGeometryTests {
    public static func run() {
        print("  Running RadialMenuGeometryTests...")
        testSliceAnglesPartition()
        testHoveredSliceIndexCenterHub()
        testHoveredSliceIndexOutsideRadius()
        testHoveredSliceIndexCardinalDirections()
        testLabelPosition()
        testHoverOffset()
        print("  ✔ RadialMenuGeometryTests passed.")
    }

    private static func testSliceAnglesPartition() {
        let geometry = RadialMenuGeometry()
        let testCounts = [3, 4, 6, 8]

        for count in testCounts {
            let span = 360.0 / Double(count)
            var previousEnd: Double? = nil

            for i in 0..<count {
                let angles = geometry.sliceAngles(index: i, totalCount: count)

                // Start angle should be less than or equal to end angle
                assert(angles.startDegrees <= angles.endDegrees, "Slice startDegrees must be <= endDegrees for count \(count), index \(i)")

                // Mid angle must lie strictly between the sector boundaries
                let sectorStart = -90.0 + (Double(i) * span)
                let sectorEnd = sectorStart + span
                assert(angles.midDegrees > sectorStart && angles.midDegrees < sectorEnd, "midDegrees should lie inside sector")

                // Gap check between consecutive slices
                if let prevEnd = previousEnd {
                    let gap = angles.startDegrees - prevEnd
                    assert(abs(gap - geometry.sliceGapDegrees) < 0.001, "Gap between slice \(i-1) and \(i) should match sliceGapDegrees")
                }
                previousEnd = angles.endDegrees
            }
        }
    }

    private static func testHoveredSliceIndexCenterHub() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let center = CGPoint(x: 140, y: 140)

        // Exact center point
        let centerResult = geometry.hoveredSliceIndex(at: center, center: center, sliceCount: 4)
        assert(centerResult == nil, "Points at the exact center hub must return nil")

        // Points inside innerRadius (e.g. radius 20, 35, 41)
        let insidePoint = CGPoint(x: center.x + 25, y: center.y)
        assert(geometry.hoveredSliceIndex(at: insidePoint, center: center, sliceCount: 4) == nil, "Points inside innerRadius must return nil")

        let edgeHubPoint = CGPoint(x: center.x, y: center.y - 41)
        assert(geometry.hoveredSliceIndex(at: edgeHubPoint, center: center, sliceCount: 4) == nil, "Points inside inner radius boundary must return nil")
    }

    private static func testHoveredSliceIndexOutsideRadius() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0, selectionPadding: 24.0)
        let center = CGPoint(x: 140, y: 140)

        // Beyond outerRadius + tolerance (120 + 24 = 144)
        let farPoint = CGPoint(x: center.x + 160, y: center.y)
        assert(geometry.hoveredSliceIndex(at: farPoint, center: center, sliceCount: 4) == nil, "Points beyond outer radius + tolerance must return nil")

        let veryFarPoint = CGPoint(x: center.x - 300, y: center.y - 300)
        assert(geometry.hoveredSliceIndex(at: veryFarPoint, center: center, sliceCount: 4) == nil, "Very far points must return nil")
    }

    private static func testHoveredSliceIndexCardinalDirections() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let center = CGPoint(x: 140, y: 140)
        let testRadius = 80.0 // comfortably inside the slice band [42, 120]

        // 4 Slices:
        // Index 0: 12 o'clock to 3 o'clock (-90° to 0° -> North-East)
        // Index 1: 3 o'clock to 6 o'clock (0° to 90° -> South-East)
        // Index 2: 6 o'clock to 9 o'clock (90° to 180° -> South-West)
        // Index 3: 9 o'clock to 12 o'clock (180° to 270° -> North-West)

        // North-East quadrant (45° up and right)
        let nePoint = CGPoint(x: center.x + CGFloat(testRadius * 0.707), y: center.y - CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: nePoint, center: center, sliceCount: 4) == 0, "North-East point should be index 0")

        // South-East quadrant (45° down and right)
        let sePoint = CGPoint(x: center.x + CGFloat(testRadius * 0.707), y: center.y + CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: sePoint, center: center, sliceCount: 4) == 1, "South-East point should be index 1")

        // South-West quadrant (45° down and left)
        let swPoint = CGPoint(x: center.x - CGFloat(testRadius * 0.707), y: center.y + CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: swPoint, center: center, sliceCount: 4) == 2, "South-West point should be index 2")

        // North-West quadrant (45° up and left)
        let nwPoint = CGPoint(x: center.x - CGFloat(testRadius * 0.707), y: center.y - CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: nwPoint, center: center, sliceCount: 4) == 3, "North-West point should be index 3")

        // Cardinal top edge (12 o'clock)
        let topPoint = CGPoint(x: center.x, y: center.y - CGFloat(testRadius))
        assert(geometry.hoveredSliceIndex(at: topPoint, center: center, sliceCount: 4) == 0, "Top 12 o'clock point should fall into index 0")

        // Cardinal right edge (3 o'clock)
        let rightPoint = CGPoint(x: center.x + CGFloat(testRadius), y: center.y)
        assert(geometry.hoveredSliceIndex(at: rightPoint, center: center, sliceCount: 4) == 1, "Right 3 o'clock point should fall into index 1")

        // Cardinal bottom edge (6 o'clock)
        let bottomPoint = CGPoint(x: center.x, y: center.y + CGFloat(testRadius))
        assert(geometry.hoveredSliceIndex(at: bottomPoint, center: center, sliceCount: 4) == 2, "Bottom 6 o'clock point should fall into index 2")

        // Cardinal left edge (9 o'clock)
        let leftPoint = CGPoint(x: center.x - CGFloat(testRadius), y: center.y)
        assert(geometry.hoveredSliceIndex(at: leftPoint, center: center, sliceCount: 4) == 3, "Left 9 o'clock point should fall into index 3")
    }

    private static func testLabelPosition() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let center = CGPoint(x: 100, y: 100)
        let expectedRadius = (42.0 + 120.0) / 2.0 // 81.0

        for i in 0..<4 {
            let pos = geometry.labelPosition(index: i, totalCount: 4, center: center)
            let dx = Double(pos.x - center.x)
            let dy = Double(pos.y - center.y)
            let distance = hypot(dx, dy)
            assert(abs(distance - expectedRadius) < 0.001, "Label position distance should be halfway between inner and outer radius")
        }
    }

    private static func testHoverOffset() {
        let geometry = RadialMenuGeometry()
        let distance: Double = 6.0

        for i in 0..<4 {
            let offset = geometry.hoverOffset(index: i, totalCount: 4, distance: distance)
            let len = hypot(Double(offset.width), Double(offset.height))
            assert(abs(len - distance) < 0.001, "Hover offset length must equal requested distance")
        }
    }
}
