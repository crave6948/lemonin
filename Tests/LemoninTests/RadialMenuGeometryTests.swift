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
        testMagneticNeighborPushStandardRing()
        testMagneticNeighborPushSmallSliceCounts()
        testConcentricSubSliceDisplayBoundsAndZeroAngularPush()
        testReduceMotionAndHitTestInvariance()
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

    private static func testMagneticNeighborPushStandardRing() {
        let geometry = RadialMenuGeometry()

        for count in [3, 6] {
            for hovered in 0..<count {
                let prev = (hovered - 1 + count) % count
                let next = (hovered + 1) % count

                let hoveredBase = geometry.sliceAngles(index: hovered, totalCount: count)
                let hoveredDisplay = geometry.displaySliceGeometry(index: hovered, totalCount: count, hoveredIndex: hovered)
                assert(abs(hoveredDisplay.startDegrees - (hoveredBase.startDegrees - 2.5)) < 1e-9, "Hovered start should widen -2.5°")
                assert(abs(hoveredDisplay.endDegrees - (hoveredBase.endDegrees + 2.5)) < 1e-9, "Hovered end should widen +2.5°")
                assert(abs(hoveredDisplay.outerRadius - (geometry.outerRadius + 8.0)) < 1e-9, "Hovered outerRadius should expand +8pt")
                assert(abs(hoveredDisplay.radialLift - 4.0) < 1e-9, "Hovered radialLift should be +4pt")

                let nextBase = geometry.sliceAngles(index: next, totalCount: count)
                let nextDisplay = geometry.displaySliceGeometry(index: next, totalCount: count, hoveredIndex: hovered)
                assert(abs(nextDisplay.startDegrees - (nextBase.startDegrees + 2.6)) < 1e-9, "Next neighbor start should push +2.6°")
                assert(abs(nextDisplay.endDegrees - (nextBase.endDegrees + 0.6)) < 1e-9, "Next neighbor end should push +0.6°")
                assert(abs(nextDisplay.outerRadius - geometry.outerRadius) < 1e-9, "Next neighbor outerRadius must stay base")
                assert(abs(nextDisplay.radialLift) < 1e-9, "Next neighbor radialLift must be 0")

                let prevBase = geometry.sliceAngles(index: prev, totalCount: count)
                let prevDisplay = geometry.displaySliceGeometry(index: prev, totalCount: count, hoveredIndex: hovered)
                assert(abs(prevDisplay.startDegrees - (prevBase.startDegrees - 0.6)) < 1e-9, "Prev neighbor start should push -0.6°")
                assert(abs(prevDisplay.endDegrees - (prevBase.endDegrees - 2.6)) < 1e-9, "Prev neighbor end should push -2.6°")
                assert(abs(prevDisplay.outerRadius - geometry.outerRadius) < 1e-9, "Prev neighbor outerRadius must stay base")
                assert(abs(prevDisplay.radialLift) < 1e-9, "Prev neighbor radialLift must be 0")

                // Ensure positive gap without overlap across wrap-around boundaries
                let gapAfterHovered = (next == 0 ? nextDisplay.startDegrees + 360.0 : nextDisplay.startDegrees) - hoveredDisplay.endDegrees
                let gapBeforeHovered = (hovered == 0 ? hoveredDisplay.startDegrees + 360.0 : hoveredDisplay.startDegrees) - prevDisplay.endDegrees
                assert(gapAfterHovered > 0.0, "Gap between hovered and next neighbor must remain positive")
                assert(gapBeforeHovered > 0.0, "Gap between prev neighbor and hovered must remain positive")

                if count == 6 {
                    for offset in [2, 3, 4] {
                        let nonNeighbor = (hovered + offset) % count
                        let base = geometry.sliceAngles(index: nonNeighbor, totalCount: count)
                        let display = geometry.displaySliceGeometry(index: nonNeighbor, totalCount: count, hoveredIndex: hovered)
                        assert(abs(display.startDegrees - base.startDegrees) < 1e-9, "Non-neighbor start must stay unshifted")
                        assert(abs(display.endDegrees - base.endDegrees) < 1e-9, "Non-neighbor end must stay unshifted")
                        assert(abs(display.outerRadius - geometry.outerRadius) < 1e-9, "Non-neighbor radius must stay base")
                        assert(abs(display.radialLift) < 1e-9, "Non-neighbor lift must be 0")
                    }
                }
            }
        }
    }

    private static func testMagneticNeighborPushSmallSliceCounts() {
        let geometry = RadialMenuGeometry()

        // N = 1: no angular shift (prevents >360 wrap artifact), radial grow + lift still apply
        let singleBase = geometry.sliceAngles(index: 0, totalCount: 1)
        let singleDisplay = geometry.displaySliceGeometry(index: 0, totalCount: 1, hoveredIndex: 0)
        assert(abs(singleDisplay.startDegrees - singleBase.startDegrees) < 1e-9, "N=1 must not shift startDegrees")
        assert(abs(singleDisplay.endDegrees - singleBase.endDegrees) < 1e-9, "N=1 must not shift endDegrees")
        assert(singleDisplay.endDegrees - singleDisplay.startDegrees < 360.0, "N=1 span must remain < 360°")
        assert(abs(singleDisplay.outerRadius - (geometry.outerRadius + 8.0)) < 1e-9, "N=1 outerRadius should still expand +8pt")
        assert(abs(singleDisplay.radialLift - 4.0) < 1e-9, "N=1 radialLift should still be +4pt")

        // N = 2: opposite slice compresses symmetrically without prev/next collision
        for hovered in 0..<2 {
            let other = 1 - hovered
            let hoveredBase = geometry.sliceAngles(index: hovered, totalCount: 2)
            let hoveredDisplay = geometry.displaySliceGeometry(index: hovered, totalCount: 2, hoveredIndex: hovered)
            assert(abs(hoveredDisplay.startDegrees - (hoveredBase.startDegrees - 2.5)) < 1e-9)
            assert(abs(hoveredDisplay.endDegrees - (hoveredBase.endDegrees + 2.5)) < 1e-9)

            let otherBase = geometry.sliceAngles(index: other, totalCount: 2)
            let otherDisplay = geometry.displaySliceGeometry(index: other, totalCount: 2, hoveredIndex: hovered)
            assert(abs(otherDisplay.startDegrees - (otherBase.startDegrees + 2.5)) < 1e-9, "N=2 opposite start should compress +2.5°")
            assert(abs(otherDisplay.endDegrees - (otherBase.endDegrees - 2.5)) < 1e-9, "N=2 opposite end should compress -2.5°")
            assert(otherDisplay.endDegrees > otherDisplay.startDegrees, "N=2 opposite slice must keep positive span")
        }
    }

    private static func testConcentricSubSliceDisplayBoundsAndZeroAngularPush() {
        let geometry = RadialMenuGeometry()
        let parentCount = 6
        let subCount = 4

        for subIdx in 0..<subCount {
            let base = geometry.concentricSubSliceAngles(
                parentIndex: 0,
                parentTotalCount: parentCount,
                subIndex: subIdx,
                subTotalCount: subCount
            )
            let display = geometry.displayConcentricSubSliceGeometry(
                parentIndex: 0,
                parentTotalCount: parentCount,
                subIndex: subIdx,
                subTotalCount: subCount,
                hoveredSubIndex: 1
            )

            assert(abs(display.startDegrees - base.startDegrees) < 1e-9, "Concentric sub-slices must keep zero angular push")
            assert(abs(display.endDegrees - base.endDegrees) < 1e-9, "Concentric sub-slices must keep zero angular push")

            if subIdx == 1 {
                assert(abs(display.outerRadius - (RadialMenuGeometry.defaultConcentricOuterRadius + 6.0)) < 1e-9)
                assert(abs(display.radialLift - 2.0) < 1e-9)
                let maxExtent = display.outerRadius + display.radialLift + 3.0 + 2.5 // +D1 rim arc + stroke
                assert(maxExtent < RadialMenuGeometry.defaultOverlaySize / 2.0, "Concentric hover extent must fit inside 380x380 overlay panel")
            } else {
                assert(abs(display.outerRadius - RadialMenuGeometry.defaultConcentricOuterRadius) < 1e-9)
                assert(abs(display.radialLift) < 1e-9)
            }
        }
    }

    private static func testReduceMotionAndHitTestInvariance() {
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)

        for i in 0..<6 {
            let base = geometry.sliceAngles(index: i, totalCount: 6)
            let rmDisplay = geometry.displaySliceGeometry(index: i, totalCount: 6, hoveredIndex: 0, reduceMotion: true)
            assert(abs(rmDisplay.startDegrees - base.startDegrees) < 1e-9, "Reduce Motion must disable angular push")
            assert(abs(rmDisplay.endDegrees - base.endDegrees) < 1e-9, "Reduce Motion must disable angular push")
            assert(abs(rmDisplay.outerRadius - geometry.outerRadius) < 1e-9, "Reduce Motion must disable radial grow")
            assert(abs(rmDisplay.radialLift) < 1e-9, "Reduce Motion must disable radial lift")
        }

        let rmConcentric = geometry.displayConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0,
            reduceMotion: true
        )
        assert(abs(rmConcentric.outerRadius - RadialMenuGeometry.defaultConcentricOuterRadius) < 1e-9)
        assert(abs(rmConcentric.radialLift) < 1e-9)

        // Hit-testing near sector boundary (-30 deg, boundary between slice 0 and slice 1 for 6 slices)
        // remains purely anchored to unshifted base sectors even though visual slice 0 expands +2.5 deg.
        let boundaryInsideSlice1Deg = -29.0 * .pi / 180.0
        let r = 80.0
        let pt = CGPoint(x: center.x + CGFloat(r * cos(boundaryInsideSlice1Deg)), y: center.y + CGFloat(r * sin(boundaryInsideSlice1Deg)))
        assert(geometry.hoveredSliceIndex(at: pt, center: center, sliceCount: 6) == 1, "Hit-testing must stay anchored to unshifted base sector angles")
    }
}
