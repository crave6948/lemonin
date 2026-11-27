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

                assert(angles.startDegrees <= angles.endDegrees, "Slice startDegrees must be <= endDegrees for count \(count), index \(i)")

                let sectorStart = -90.0 + (Double(i) * span)
                let sectorEnd = sectorStart + span
                assert(angles.midDegrees > sectorStart && angles.midDegrees < sectorEnd, "midDegrees should lie inside sector")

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

        let centerResult = geometry.hoveredSliceIndex(at: center, center: center, sliceCount: 4)
        assert(centerResult == nil, "Points at the exact center hub must return nil")

        let insidePoint = CGPoint(x: center.x + 25, y: center.y)
        assert(geometry.hoveredSliceIndex(at: insidePoint, center: center, sliceCount: 4) == nil, "Points inside innerRadius must return nil")

        let edgeHubPoint = CGPoint(x: center.x, y: center.y - 41)
        assert(geometry.hoveredSliceIndex(at: edgeHubPoint, center: center, sliceCount: 4) == nil, "Points inside inner radius boundary must return nil")
    }

    private static func testHoveredSliceIndexOutsideRadius() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0, selectionPadding: 24.0)
        let center = CGPoint(x: 140, y: 140)

        let farPoint = CGPoint(x: center.x + 160, y: center.y)
        assert(geometry.hoveredSliceIndex(at: farPoint, center: center, sliceCount: 4) == nil, "Points beyond outer radius + tolerance must return nil")

        let veryFarPoint = CGPoint(x: center.x - 300, y: center.y - 300)
        assert(geometry.hoveredSliceIndex(at: veryFarPoint, center: center, sliceCount: 4) == nil, "Very far points must return nil")
    }

    private static func testHoveredSliceIndexCardinalDirections() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let center = CGPoint(x: 140, y: 140)
        let testRadius = 80.0

        let nePoint = CGPoint(x: center.x + CGFloat(testRadius * 0.707), y: center.y - CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: nePoint, center: center, sliceCount: 4) == 0, "North-East point should be index 0")

        let sePoint = CGPoint(x: center.x + CGFloat(testRadius * 0.707), y: center.y + CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: sePoint, center: center, sliceCount: 4) == 1, "South-East point should be index 1")

        let swPoint = CGPoint(x: center.x - CGFloat(testRadius * 0.707), y: center.y + CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: swPoint, center: center, sliceCount: 4) == 2, "South-West point should be index 2")

        let nwPoint = CGPoint(x: center.x - CGFloat(testRadius * 0.707), y: center.y - CGFloat(testRadius * 0.707))
        assert(geometry.hoveredSliceIndex(at: nwPoint, center: center, sliceCount: 4) == 3, "North-West point should be index 3")

        let topPoint = CGPoint(x: center.x, y: center.y - CGFloat(testRadius))
        assert(geometry.hoveredSliceIndex(at: topPoint, center: center, sliceCount: 4) == 0, "Top 12 o'clock point should fall into index 0")

        let rightPoint = CGPoint(x: center.x + CGFloat(testRadius), y: center.y)
        assert(geometry.hoveredSliceIndex(at: rightPoint, center: center, sliceCount: 4) == 1, "Right 3 o'clock point should fall into index 1")

        let bottomPoint = CGPoint(x: center.x, y: center.y + CGFloat(testRadius))
        assert(geometry.hoveredSliceIndex(at: bottomPoint, center: center, sliceCount: 4) == 2, "Bottom 6 o'clock point should fall into index 2")

        let leftPoint = CGPoint(x: center.x - CGFloat(testRadius), y: center.y)
        assert(geometry.hoveredSliceIndex(at: leftPoint, center: center, sliceCount: 4) == 3, "Left 9 o'clock point should fall into index 3")
    }

    private static func testLabelPosition() {
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let center = CGPoint(x: 100, y: 100)
        let expectedRadius = (42.0 + 120.0) / 2.0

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
