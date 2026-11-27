import AppKit
import Foundation
import SwiftUI
import LemoninCore
import LemoninApp

@MainActor
public enum LemonSliceAnimationTests {
    public static func runAll() {
        print("  Running LemonSliceAnimationTests...")
        testLemonSliceShapeFourValueAnimatableData()
        testLemonSliceShapeDegeneratePathGuards()
        testViewModelEntranceLifecycleAndPreemption()
        testEntranceTimingBounds()
        print("  ✔ LemonSliceAnimationTests passed.")
    }

    private static func testLemonSliceShapeFourValueAnimatableData() {
        var shape = LemonSliceShape(
            startAngle: .degrees(-90),
            endAngle: .degrees(-30),
            innerRadius: 42,
            outerRadius: 110
        )

        let data = shape.animatableData
        assert(abs(data.first.first - (-90.0)) < 0.001, "startAngle should map to first.first")
        assert(abs(data.first.second - (-30.0)) < 0.001, "endAngle should map to first.second")
        assert(abs(data.second.first - 42.0) < 0.001, "innerRadius should map to second.first")
        assert(abs(data.second.second - 110.0) < 0.001, "outerRadius should map to second.second")

        shape.animatableData = AnimatablePair(
            AnimatablePair(-75.0, -15.0),
            AnimatablePair(CGFloat(48.0), CGFloat(124.0))
        )
        assert(abs(shape.startAngle.degrees - (-75.0)) < 0.001, "setter should update startAngle")
        assert(abs(shape.endAngle.degrees - (-15.0)) < 0.001, "setter should update endAngle")
        assert(abs(shape.innerRadius - 48.0) < 0.001, "setter should update innerRadius")
        assert(abs(shape.outerRadius - 124.0) < 0.001, "setter should update outerRadius")
    }

    private static func testLemonSliceShapeDegeneratePathGuards() {
        let rect = CGRect(x: 0, y: 0, width: 380, height: 380)

        let collapsedRadius = LemonSliceShape(
            startAngle: .degrees(-90),
            endAngle: .degrees(-30),
            innerRadius: 42,
            outerRadius: 42.3
        )
        assert(collapsedRadius.path(in: rect).isEmpty, "Degenerate radius slice must return empty Path")

        let invertedRadius = LemonSliceShape(
            startAngle: .degrees(-90),
            endAngle: .degrees(-30),
            innerRadius: 50,
            outerRadius: 40
        )
        assert(invertedRadius.path(in: rect).isEmpty, "Inverted radius slice must return empty Path")

        let collapsedAngle = LemonSliceShape(
            startAngle: .degrees(-45),
            endAngle: .degrees(-44.95),
            innerRadius: 42,
            outerRadius: 110
        )
        assert(collapsedAngle.path(in: rect).isEmpty, "Zero/near-zero angular span slice must return empty Path")

        let validSlice = LemonSliceShape(
            startAngle: .degrees(-90),
            endAngle: .degrees(-30),
            innerRadius: 42,
            outerRadius: 110
        )
        assert(!validSlice.path(in: rect).isEmpty, "Valid slice must produce a non-empty Path")
    }

    private static func testViewModelEntranceLifecycleAndPreemption() {
        let vm = LemonRadialViewModel()
        assert(vm.visualPhase == .interactive, "New viewModel must default to .interactive for previews and tests")

        // Prepare + start transitions to .interactive on next common-mode runloop turn
        vm.prepareEntrance()
        let gen1 = vm.presentationGeneration
        assert(gen1 == 1, "prepareEntrance must increment presentationGeneration")
        assert(vm.visualPhase == .entering, "prepareEntrance must synchronously set .entering")

        vm.startEntranceAnimation()
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        assert(vm.visualPhase == .interactive, "startEntranceAnimation must transition visualPhase to .interactive")

        // Rapid re-present preemption: gen1's queued callback must be ignored after gen2 prepareEntrance()
        vm.prepareEntrance()
        let gen2 = vm.presentationGeneration
        assert(gen2 == 2, "Second prepareEntrance must increment presentationGeneration to 2")
        vm.startEntranceAnimation()
        vm.prepareEntrance()
        let gen3 = vm.presentationGeneration
        assert(gen3 == 3, "Preempting prepareEntrance must increment presentationGeneration to 3")
        assert(vm.visualPhase == .entering, "Preempting prepareEntrance must keep visualPhase at .entering")

        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        assert(vm.visualPhase == .entering, "Stale gen2 entrance callback must not flip gen3 out of .entering")

        // resetState cancels pending entrance and restores .interactive
        vm.resetState()
        assert(vm.visualPhase == .interactive, "resetState must restore .interactive")

        // Reduce Motion override
        vm.reduceMotionOverride = true
        assert(vm.isReduceMotionEnabled == true, "reduceMotionOverride = true must enable Reduce Motion")
        vm.reduceMotionOverride = false
        assert(vm.isReduceMotionEnabled == false, "reduceMotionOverride = false must disable Reduce Motion")
    }

    private static func testEntranceTimingBounds() {
        for count in 1...12 {
            var previousDelay = -1.0
            for index in 0..<count {
                let timing = RadialMenuGeometry.entranceTiming(index: index, totalCount: count)
                assert(
                    timing.totalDuration >= RadialMenuGeometry.entranceMinDuration - 1e-9,
                    "Total entrance duration must be >= 0.50s for count \(count), got \(timing.totalDuration)"
                )
                assert(
                    timing.totalDuration <= RadialMenuGeometry.entranceMaxDuration + 1e-9,
                    "Total entrance duration must be <= 0.75s for count \(count), got \(timing.totalDuration)"
                )
                if index == 0 {
                    assert(abs(timing.delay) < 1e-9, "First slice must have zero stagger delay")
                } else {
                    assert(timing.delay > previousDelay, "Stagger delay must strictly increase across slices")
                }
                previousDelay = timing.delay
            }
        }
    }
}
