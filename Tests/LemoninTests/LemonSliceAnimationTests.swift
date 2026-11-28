import AppKit
import Foundation
import SwiftUI
import LemoninCore
import LemoninApp

@MainActor
public enum LemonSliceAnimationTests {
    public static func runAll() async throws {
        print("  Running LemonSliceAnimationTests...")
        testLemonSliceShapeFourValueAnimatableData()
        testLemonSliceShapeDegeneratePathGuards()
        testViewModelEntranceLifecycleAndPreemption()
        testEntranceTimingBounds()
        testLemonRimArcShapeAnimatableDataAndDegenerateGuards()
        testActiveDwellStateProgressClamping()
        try await testActiveDwellMainLayerLifecycle()
        try await testActiveDwellBackOverlapGuardAndLifecycle()
        try await testActiveDwellPaginationLifecycleInBothStyles()
        try await testPaginationOverlapAntiRepeatAndBackGuard()
        testS2AngularFanAndSweepGeometryAndIdentity()
        testX8ExitVisualMetricsAndBounceCurve()
        testViewModelExitSnapshotPreservationAndPreemption()
        try await testFloatingOverlayPanelDurationDismissAndSynchronousPreemption()
        try await testNonConvertingDropsAndMouseUpGraceResolution()
        try await testExitRaceGuardsAndDrillDownHubCursorConsistency()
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

    private static func testLemonRimArcShapeAnimatableDataAndDegenerateGuards() {
        var arc = LemonRimArcShape(
            startAngle: .degrees(-90),
            endAngle: .degrees(-30),
            radius: 113
        )

        let data = arc.animatableData
        assert(abs(data.first.first - (-90.0)) < 0.001, "startAngle should map to first.first")
        assert(abs(data.first.second - (-30.0)) < 0.001, "endAngle should map to first.second")
        assert(abs(data.second - 113.0) < 0.001, "radius should map to second")

        arc.animatableData = AnimatablePair(AnimatablePair(-70.0, -10.0), CGFloat(121.0))
        assert(abs(arc.startAngle.degrees - (-70.0)) < 0.001, "setter should update startAngle")
        assert(abs(arc.endAngle.degrees - (-10.0)) < 0.001, "setter should update endAngle")
        assert(abs(arc.radius - 121.0) < 0.001, "setter should update radius")

        let rect = CGRect(x: 0, y: 0, width: 380, height: 380)
        let smallRadiusArc = LemonRimArcShape(startAngle: .degrees(-90), endAngle: .degrees(-30), radius: 0.4)
        assert(smallRadiusArc.path(in: rect).isEmpty, "Degenerate radius arc must return empty Path")

        let collapsedAngleArc = LemonRimArcShape(startAngle: .degrees(-45), endAngle: .degrees(-44.95), radius: 113)
        assert(collapsedAngleArc.path(in: rect).isEmpty, "Collapsed angular span arc must return empty Path")

        let validArc = LemonRimArcShape(startAngle: .degrees(-90), endAngle: .degrees(-30), radius: 113)
        assert(!validArc.path(in: rect).isEmpty, "Valid rim arc must produce non-empty Path")
    }

    private static func testActiveDwellStateProgressClamping() {
        let state = ActiveDwellState(
            target: .mainSlice(index: 0),
            startUptime: 100.0,
            duration: 1.0
        )
        assert(abs(state.progress(at: 99.5) - 0.0) < 1e-9, "Progress before startUptime must clamp to 0.0")
        assert(abs(state.progress(at: 100.0) - 0.0) < 1e-9, "Progress at startUptime must be 0.0")
        assert(abs(state.progress(at: 100.5) - 0.5) < 1e-9, "Progress at midpoint must be 0.5")
        assert(abs(state.progress(at: 101.0) - 1.0) < 1e-9, "Progress at end must be 1.0")
        assert(abs(state.progress(at: 102.0) - 1.0) < 1e-9, "Progress past end must clamp to 1.0")

        let zeroDuration = ActiveDwellState(
            target: .drillDownBack(index: 2),
            startUptime: 100.0,
            duration: 0.0
        )
        assert(abs(zeroDuration.progress(at: 100.0) - 1.0) < 1e-9, "Zero/non-positive duration must return 1.0")
    }

    private static func testActiveDwellMainLayerLifecycle() async throws {
        let vm = LemonRadialViewModel(dwellDuration: 0.05)
        let geometry = RadialMenuGeometry()
        let items: [LemonSliceItem] = [.format(.pdf), .format(.png), .format(.jpeg)]
        let center = CGPoint(x: 190, y: 190)
        let sourceURLs = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.png")]

        let pngPoint = geometry.labelPosition(index: 1, totalCount: items.count, center: center)
        vm.updateCursor(at: pngPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.hoveredIndex == 1, "Hovered index should be 1 (.png)")
        assert(vm.activeDwell == nil, "Non-sub slice must keep activeDwell nil")

        let pdfPoint = geometry.labelPosition(index: 0, totalCount: items.count, center: center)
        vm.updateCursor(at: pdfPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.activeDwell?.target == .mainSlice(index: 0), "Hovering PDF with 2 files must set mainSlice(0) activeDwell")
        assert(vm.activeDwell?.duration == 0.05, "activeDwell duration must match dwellDuration")

        vm.updateCursor(at: center, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.activeDwell == nil, "Moving to center hub must clear activeDwell")

        vm.updateCursor(at: pdfPoint, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        assert(vm.activeDwell?.target == .mainSlice(index: 0), "Re-hovering PDF must start activeDwell again")
        try await Task.sleep(nanoseconds: 80_000_000)

        guard case .subLayer = vm.navigationLevel else {
            fatalError("Expected .subLayer after main dwell completion")
        }
        assert(vm.activeDwell == nil, "Entering subLayer must clear activeDwell")

        let previewController = RadialStylePreviewController(stepDurationNanoseconds: 0)
        for step in 0..<RadialStylePreviewController.stepCount {
            previewController.applyStep(step)
            assert(previewController.concentricViewModel.activeDwell == nil, "Settings preview concentric step \(step) must keep activeDwell nil")
            assert(previewController.drillDownViewModel.activeDwell == nil, "Settings preview drill-down step \(step) must keep activeDwell nil")
        }
    }

    private static func testActiveDwellBackOverlapGuardAndLifecycle() async throws {
        let vm = LemonRadialViewModel(backDwellDuration: 0.05, radialStyle: .drillDown)
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)
        let subOptions: [SubSliceOption] = [.pdfSingle, .pdfMerge]
        let items: [LemonSliceItem] = [.format(.pdf)]

        vm.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: subOptions, pageIndex: 0, totalPages: 1)
        assert(vm.backDwellArmed == false, "backDwellArmed must start false")
        assert(vm.activeDwell == nil, "activeDwell must start nil in subLayer")

        let backPoint = geometry.labelPosition(index: 2, totalCount: 3, center: center)
        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.hoveredSubIndex == 2, "Back slice must be hovered")
        assert(vm.activeDwell == nil, "Disarmed Back slice must keep activeDwell nil (TC17 overlap guard)")

        let slice0Point = geometry.labelPosition(index: 0, totalCount: 3, center: center)
        vm.updateCursor(at: slice0Point, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.backDwellArmed == true, "Moving to slice 0 must arm backDwellArmed")
        assert(vm.activeDwell == nil, "Non-Back slice 0 must keep activeDwell nil")

        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.activeDwell?.target == .drillDownBack(index: 2), "Armed Back hover must set drillDownBack(2) activeDwell")
        assert(vm.activeDwell?.duration == 0.05, "Back activeDwell duration must match backDwellDuration")

        vm.updateCursor(at: center, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.activeDwell == nil, "Moving off Back slice before completion must clear activeDwell")

        vm.updateCursor(at: backPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(vm.activeDwell?.target == .drillDownBack(index: 2), "Re-hovering armed Back must start activeDwell")
        try await Task.sleep(nanoseconds: 70_000_000)
        assert(vm.navigationLevel == .main, "Back dwell must navigate to .main")
        assert(vm.activeDwell == nil, "navigateBackToMain must clear activeDwell")
    }

    private static func testActiveDwellPaginationLifecycleInBothStyles() async throws {
        let pipelines = (1...6).map { i in
            ConversionPipeline(
                id: "pipeline-\(i)",
                name: "Pipeline \(i)",
                icon: "gearshape",
                description: "Test pipeline \(i)",
                supportedSources: [.image],
                steps: [],
                isEnabled: true
            )
        }
        let provider = DefaultSliceSubOptionsProvider(pipelines: pipelines)
        let hubItem = LemonSliceItem.pipelinesHub(count: pipelines.count)
        let (page0Options, totalPages) = provider.subOptions(for: hubItem, sourceURLs: [], pageIndex: 0, pageSize: 4)
        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)
        let items: [LemonSliceItem] = [hubItem]

        // Drill-down pagination dwell
        let drillVM = LemonRadialViewModel(
            paginationDwellDuration: 0.05,
            radialStyle: .drillDown,
            subOptionsProvider: provider
        )
        drillVM.activateSubLayer(parentIndex: 0, parentItem: hubItem, options: page0Options, pageIndex: 0, totalPages: totalPages)

        let nextDrillPoint = geometry.labelPosition(index: 4, totalCount: 6, center: center)
        drillVM.updateCursor(at: nextDrillPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(drillVM.activeDwell?.target == .drillDownSubSlice(index: 4, action: .nextPage), "Drill-down Next hover must set drillDownSubSlice activeDwell")

        drillVM.updateCursor(at: center, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(drillVM.activeDwell == nil, "Moving to center hub must clear drill-down pagination activeDwell")

        drillVM.updateCursor(at: nextDrillPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        try await Task.sleep(nanoseconds: 70_000_000)
        guard case .subLayer(_, _, _, let drillPage, _) = drillVM.navigationLevel else {
            fatalError("Expected drill-down subLayer after pagination dwell")
        }
        assert(drillPage == 1, "Drill-down pagination dwell must advance to page 1")
        assert(drillVM.activeDwell == nil, "Drill-down page change must clear activeDwell")
        assert(drillVM.paginationDwellArmed == false, "Pagination dwell must disarm after firing")

        // Concentric pagination dwell
        let concentricVM = LemonRadialViewModel(
            paginationDwellDuration: 0.05,
            radialStyle: .concentric,
            subOptionsProvider: provider
        )
        concentricVM.activateSubLayer(parentIndex: 0, parentItem: hubItem, options: page0Options, pageIndex: 0, totalPages: totalPages)

        let nextConcentricPoint = geometry.concentricSubLabelPosition(
            parentIndex: 0,
            parentTotalCount: items.count,
            subIndex: 4,
            subTotalCount: page0Options.count,
            center: center
        )
        concentricVM.updateCursor(at: nextConcentricPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(concentricVM.activeDwell?.target == .concentricSubSlice(index: 4, action: .nextPage), "Concentric Next hover must set concentricSubSlice activeDwell")

        let innerParentPoint = geometry.labelPosition(index: 0, totalCount: items.count, center: center)
        concentricVM.updateCursor(at: innerParentPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        assert(concentricVM.activeDwell == nil, "Moving back to inner parent slice must clear concentric pagination activeDwell")

        concentricVM.updateCursor(at: nextConcentricPoint, center: center, geometry: geometry, items: items, sourceURLs: [])
        try await Task.sleep(nanoseconds: 70_000_000)
        guard case .subLayer(_, _, _, let concentricPage, _) = concentricVM.navigationLevel else {
            fatalError("Expected concentric subLayer after pagination dwell")
        }
        assert(concentricPage == 1, "Concentric pagination dwell must advance to page 1")
        assert(concentricVM.activeDwell == nil, "Concentric page change must clear activeDwell")
    }

    private static func testPaginationOverlapAntiRepeatAndBackGuard() async throws {
        func makePipelines(count: Int) -> [ConversionPipeline] {
            (1...count).map { i in
                ConversionPipeline(
                    id: "pipeline-\(i)",
                    name: "Pipeline \(i)",
                    icon: "gearshape",
                    description: "Test pipeline \(i)",
                    supportedSources: [.image],
                    steps: [],
                    isEnabled: true
                )
            }
        }

        let geometry = RadialMenuGeometry()
        let center = CGPoint(x: 190, y: 190)

        // 1 & 4: Drill-down Next -> Prev ping-pong guard + clean re-arm
        let pipelines6 = makePipelines(count: 6)
        let provider6 = DefaultSliceSubOptionsProvider(pipelines: pipelines6)
        let hubItem6 = LemonSliceItem.pipelinesHub(count: pipelines6.count)
        let (page0Opts6, totalPages6) = provider6.subOptions(for: hubItem6, sourceURLs: [], pageIndex: 0, pageSize: 4)
        let items6: [LemonSliceItem] = [hubItem6]

        let drillVM = LemonRadialViewModel(
            backDwellDuration: 0.05,
            paginationDwellDuration: 0.05,
            radialStyle: .drillDown,
            subOptionsProvider: provider6
        )
        drillVM.activateSubLayer(parentIndex: 0, parentItem: hubItem6, options: page0Opts6, pageIndex: 0, totalPages: totalPages6)

        // Advance from Page 0 to Page 1 via Next (index 4 of 6)
        let nextPage0Point = geometry.labelPosition(index: 4, totalCount: 6, center: center)
        drillVM.updateCursor(at: nextPage0Point, center: center, geometry: geometry, items: items6, sourceURLs: [])
        try await Task.sleep(nanoseconds: 70_000_000)

        guard case .subLayer(_, _, let page1Opts6, let pageAfterNext, _) = drillVM.navigationLevel else {
            fatalError("Expected drill-down subLayer on page 1")
        }
        assert(pageAfterNext == 1, "Should be on page 1")
        assert(page1Opts6.count == 3, "Page 1 should have Prev + 2 pipelines = 3 options")
        assert(drillVM.paginationDwellArmed == false, "changePage must disarm paginationDwellArmed")
        assert(drillVM.backDwellArmed == false, "changePage must disarm backDwellArmed")

        // Immediately hover Prev (index 0 of 4) without leaving pagination slices -> must NOT ping-pong back to Page 0
        let prevPage1Point = geometry.labelPosition(index: 0, totalCount: 4, center: center)
        drillVM.updateCursor(at: prevPage1Point, center: center, geometry: geometry, items: items6, sourceURLs: [])
        assert(drillVM.paginationDwellArmed == false, "Hovering opposite pagination slice immediately after page change must stay disarmed")
        assert(drillVM.activeDwell == nil, "Disarmed Prev slice must keep activeDwell nil")
        try await Task.sleep(nanoseconds: 70_000_000)
        if case .subLayer(_, _, _, let stillPage1, _) = drillVM.navigationLevel {
            assert(stillPage1 == 1, "Page must stay 1 without ping-ponging back to Page 0")
        } else {
            fatalError("Must remain in subLayer")
        }

        // Move to a normal pipeline slice (Pipeline 5 at index 1 of 4) -> re-arms both paginationDwellArmed & backDwellArmed
        let pipeline5Point = geometry.labelPosition(index: 1, totalCount: 4, center: center)
        drillVM.updateCursor(at: pipeline5Point, center: center, geometry: geometry, items: items6, sourceURLs: [])
        assert(drillVM.paginationDwellArmed == true, "Hovering normal pipeline slice must re-arm paginationDwellArmed")
        assert(drillVM.backDwellArmed == true, "Hovering normal pipeline slice must re-arm backDwellArmed")
        assert(drillVM.activeDwell == nil, "Normal pipeline slice must keep activeDwell nil")

        // Now hover Prev -> cleanly dwells back to Page 0
        drillVM.updateCursor(at: prevPage1Point, center: center, geometry: geometry, items: items6, sourceURLs: [])
        assert(drillVM.activeDwell?.target == .drillDownSubSlice(index: 0, action: .previousPage), "Re-armed Prev must start activeDwell")
        try await Task.sleep(nanoseconds: 70_000_000)
        guard case .subLayer(_, _, _, let backToPage0, _) = drillVM.navigationLevel else {
            fatalError("Expected subLayer after re-armed Prev dwell")
        }
        assert(backToPage0 == 0, "Re-armed Prev dwell must return to Page 0")

        // 2: Pagination -> Back overlap guard (stationary cursor at 185° lands on Next on Page 0 and Back on Page 1)
        let drillBackVM = LemonRadialViewModel(
            backDwellDuration: 0.05,
            paginationDwellDuration: 0.05,
            radialStyle: .drillDown,
            subOptionsProvider: provider6
        )
        drillBackVM.activateSubLayer(parentIndex: 0, parentItem: hubItem6, options: page0Opts6, pageIndex: 0, totalPages: totalPages6)
        let overlapRad = 185.0 * .pi / 180.0
        let overlapPoint = CGPoint(x: center.x + CGFloat(70.0 * cos(overlapRad)), y: center.y + CGFloat(70.0 * sin(overlapRad)))
        drillBackVM.updateCursor(at: overlapPoint, center: center, geometry: geometry, items: items6, sourceURLs: [])
        assert(drillBackVM.hoveredSubIndex == 4, "185° must hit Next on Page 0")
        try await Task.sleep(nanoseconds: 70_000_000)
        assert(drillBackVM.backDwellArmed == false, "changePage must disarm backDwellArmed")

        drillBackVM.updateCursor(at: overlapPoint, center: center, geometry: geometry, items: items6, sourceURLs: [])
        assert(drillBackVM.hoveredSubIndex == 3, "185° must land on Back on Page 1")
        assert(drillBackVM.backDwellArmed == false, "Hovering overlapping Back immediately after changePage must keep backDwellArmed false")
        assert(drillBackVM.activeDwell == nil, "Disarmed overlapping Back slice after changePage must keep activeDwell nil")
        try await Task.sleep(nanoseconds: 70_000_000)
        guard case .subLayer(_, _, _, let stillPage1AfterBackOverlap, _) = drillBackVM.navigationLevel else {
            fatalError("Must stay in subLayer when cursor overlaps Back right after changePage")
        }
        assert(stillPage1AfterBackOverlap == 1, "Must remain on Page 1")

        // 3: Same-direction (Next -> Next) anti-repeat guard across 3 pages (9 pipelines) in both styles
        let pipelines9 = makePipelines(count: 9)
        let provider9 = DefaultSliceSubOptionsProvider(pipelines: pipelines9)
        let hubItem9 = LemonSliceItem.pipelinesHub(count: pipelines9.count)
        let (page0Opts9, totalPages9) = provider9.subOptions(for: hubItem9, sourceURLs: [], pageIndex: 0, pageSize: 4)
        let items9: [LemonSliceItem] = [hubItem9]

        let drill9VM = LemonRadialViewModel(
            backDwellDuration: 0.05,
            paginationDwellDuration: 0.05,
            radialStyle: .drillDown,
            subOptionsProvider: provider9
        )
        drill9VM.activateSubLayer(parentIndex: 0, parentItem: hubItem9, options: page0Opts9, pageIndex: 0, totalPages: totalPages9)
        drill9VM.updateCursor(at: nextPage0Point, center: center, geometry: geometry, items: items9, sourceURLs: [])
        try await Task.sleep(nanoseconds: 70_000_000)

        let nextPage1DrillPoint = geometry.labelPosition(index: 5, totalCount: 7, center: center)
        drill9VM.updateCursor(at: nextPage1DrillPoint, center: center, geometry: geometry, items: items9, sourceURLs: [])
        assert(drill9VM.paginationDwellArmed == false, "Drill-down Next on Page 1 must stay disarmed until cursor leaves pagination")
        assert(drill9VM.activeDwell == nil, "Drill-down Next on Page 1 must keep activeDwell nil")
        try await Task.sleep(nanoseconds: 70_000_000)
        guard case .subLayer(_, _, _, let drill9Page, _) = drill9VM.navigationLevel else {
            fatalError("Expected drill-down subLayer")
        }
        assert(drill9Page == 1, "Drill-down must not immediately chain Page 0 -> Page 1 -> Page 2")

        let concentric9VM = LemonRadialViewModel(
            paginationDwellDuration: 0.05,
            radialStyle: .concentric,
            subOptionsProvider: provider9
        )
        concentric9VM.activateSubLayer(parentIndex: 0, parentItem: hubItem9, options: page0Opts9, pageIndex: 0, totalPages: totalPages9)
        let nextPage0ConcentricPoint = geometry.concentricSubLabelPosition(
            parentIndex: 0,
            parentTotalCount: 1,
            subIndex: 4,
            subTotalCount: page0Opts9.count,
            center: center
        )
        concentric9VM.updateCursor(at: nextPage0ConcentricPoint, center: center, geometry: geometry, items: items9, sourceURLs: [])
        try await Task.sleep(nanoseconds: 70_000_000)

        let nextPage1ConcentricPoint = geometry.concentricSubLabelPosition(
            parentIndex: 0,
            parentTotalCount: 1,
            subIndex: 5,
            subTotalCount: 6,
            center: center
        )
        concentric9VM.updateCursor(at: nextPage1ConcentricPoint, center: center, geometry: geometry, items: items9, sourceURLs: [])
        assert(concentric9VM.paginationDwellArmed == false, "Concentric Next on Page 1 must stay disarmed until cursor leaves pagination")
        assert(concentric9VM.activeDwell == nil, "Concentric Next on Page 1 must keep activeDwell nil")
        try await Task.sleep(nanoseconds: 70_000_000)
        guard case .subLayer(_, _, _, let concentric9Page, _) = concentric9VM.navigationLevel else {
            fatalError("Expected concentric subLayer")
        }
        assert(concentric9Page == 1, "Concentric must not immediately chain Page 0 -> Page 1 -> Page 2")
    }

    private static func testS2AngularFanAndSweepGeometryAndIdentity() {
        let geometry = RadialMenuGeometry()
        let parentMid = geometry.sliceAngles(index: 0, totalCount: 6).midDegrees

        // 1. Concentric fan geometry at 0.0, 0.5, 1.0, and reduceMotion
        let unfoldedConcentric = geometry.displayConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0
        )
        let fanZero = geometry.fannedConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0,
            fanProgress: 0.0
        )
        assert(abs(fanZero.startDegrees - parentMid) < 1e-9, "At fanProgress 0.0 startDegrees must collapse to parentMid")
        assert(abs(fanZero.endDegrees - parentMid) < 1e-9, "At fanProgress 0.0 endDegrees must collapse to parentMid")
        assert(abs(fanZero.radialLift) < 1e-9, "At fanProgress 0.0 radialLift must be 0")

        let fanHalf = geometry.fannedConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0,
            fanProgress: 0.5
        )
        let expectedHalfStart = parentMid + (unfoldedConcentric.startDegrees - parentMid) * 0.5
        let expectedHalfEnd = parentMid + (unfoldedConcentric.endDegrees - parentMid) * 0.5
        assert(abs(fanHalf.startDegrees - expectedHalfStart) < 1e-9, "At fanProgress 0.5 startDegrees must be halfway")
        assert(abs(fanHalf.endDegrees - expectedHalfEnd) < 1e-9, "At fanProgress 0.5 endDegrees must be halfway")
        assert(abs(fanHalf.radialLift - unfoldedConcentric.radialLift * 0.5) < 1e-9, "At fanProgress 0.5 radialLift must scale by 0.5")

        let fanFull = geometry.fannedConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0,
            fanProgress: 1.0
        )
        assert(fanFull == unfoldedConcentric, "At fanProgress 1.0 fanned geometry must equal unfolded concentric geometry")

        let fanReduceMotion = geometry.fannedConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0,
            fanProgress: 0.0,
            reduceMotion: true
        )
        let expectedRMConcentric = geometry.displayConcentricSubSliceGeometry(
            parentIndex: 0,
            parentTotalCount: 6,
            subIndex: 0,
            subTotalCount: 2,
            hoveredSubIndex: 0,
            reduceMotion: true
        )
        assert(fanReduceMotion == expectedRMConcentric, "With reduceMotion true, fanned geometry must ignore fanProgress")

        // 2. Drill-down clockwise sweep geometry at 0.0, 0.5, 1.0, and reduceMotion
        let unfoldedDrill = geometry.displaySliceGeometry(index: 1, totalCount: 4, hoveredIndex: 1)
        let sweepZero = geometry.sweptDrillDownSliceGeometry(index: 1, totalCount: 4, hoveredIndex: 1, sweepProgress: 0.0)
        assert(abs(sweepZero.startDegrees - unfoldedDrill.startDegrees) < 1e-9, "At sweepProgress 0.0 startDegrees must remain anchored")
        assert(abs(sweepZero.endDegrees - sweepZero.startDegrees) < 1e-9, "At sweepProgress 0.0 endDegrees must collapse to startDegrees")
        assert(abs(sweepZero.radialLift) < 1e-9, "At sweepProgress 0.0 radialLift must be 0")

        let sweepHalf = geometry.sweptDrillDownSliceGeometry(index: 1, totalCount: 4, hoveredIndex: 1, sweepProgress: 0.5)
        let expectedSweepHalfEnd = unfoldedDrill.startDegrees + (unfoldedDrill.endDegrees - unfoldedDrill.startDegrees) * 0.5
        assert(abs(sweepHalf.endDegrees - expectedSweepHalfEnd) < 1e-9, "At sweepProgress 0.5 endDegrees must sweep halfway clockwise")
        assert(abs(sweepHalf.radialLift - unfoldedDrill.radialLift * 0.5) < 1e-9, "At sweepProgress 0.5 radialLift must scale by 0.5")

        let sweepFull = geometry.sweptDrillDownSliceGeometry(index: 1, totalCount: 4, hoveredIndex: 1, sweepProgress: 1.0)
        assert(sweepFull == unfoldedDrill, "At sweepProgress 1.0 swept geometry must equal unfolded displaySliceGeometry")

        let sweepReduceMotion = geometry.sweptDrillDownSliceGeometry(index: 1, totalCount: 4, hoveredIndex: 1, sweepProgress: 0.0, reduceMotion: true)
        let expectedRMDrill = geometry.displaySliceGeometry(index: 1, totalCount: 4, hoveredIndex: 1, reduceMotion: true)
        assert(sweepReduceMotion == expectedRMDrill, "With reduceMotion true, swept geometry must ignore sweepProgress")

        // 3. Page-scoped drill-down slice identity distinctness
        let page0BackID = RadialMenuGeometry.drillDownSliceIdentity(pageIndex: 0, optionID: SubSliceOption.backSlice.id)
        let page1BackID = RadialMenuGeometry.drillDownSliceIdentity(pageIndex: 1, optionID: SubSliceOption.backSlice.id)
        assert(page0BackID != page1BackID, "Same optionID on different pages must have distinct view identities")
        assert(page0BackID == "0_sub_nav_back" && page1BackID == "1_sub_nav_back")

        // 4. Label span threshold for normal (60 deg) vs narrow concentric (9.2 deg) slices
        assert(RadialMenuGeometry.shouldShowSliceLabel(currentSpanDegrees: 10.0, unfoldedSpanDegrees: 60.0) == false, "Wide slice < 14 deg must hide label")
        assert(RadialMenuGeometry.shouldShowSliceLabel(currentSpanDegrees: 14.0, unfoldedSpanDegrees: 60.0) == true, "Wide slice >= 14 deg must show label")
        assert(RadialMenuGeometry.shouldShowSliceLabel(currentSpanDegrees: 3.0, unfoldedSpanDegrees: 9.2) == false, "Narrow concentric slice at 3 deg must hide label")
        assert(RadialMenuGeometry.shouldShowSliceLabel(currentSpanDegrees: 9.2, unfoldedSpanDegrees: 9.2) == true, "Unfolded narrow concentric slice at 9.2 deg must show label")

        // 5. ConcentricSubLayerSnapshot Equatable & Sendable conformance
        func assertSendable<T: Sendable>(_ value: T) {}
        let snapA = ConcentricSubLayerSnapshot(parentIndex: 0, subOptions: [.pdfSingle, .pdfMerge], pageIndex: 0)
        let snapB = ConcentricSubLayerSnapshot(parentIndex: 0, subOptions: [.pdfSingle, .pdfMerge], pageIndex: 0)
        let snapC = ConcentricSubLayerSnapshot(parentIndex: 0, subOptions: [.pdfSingle, .pdfMerge], pageIndex: 1)
        assert(snapA == snapB && snapA != snapC, "ConcentricSubLayerSnapshot must be Equatable")
        assertSendable(snapA)
    }

    private static func testX8ExitVisualMetricsAndBounceCurve() {
        // 1. Standard Drop Confirmation (340ms): collapse -> hub bounce 1.0 -> 1.22 -> 1.0 -> late fade
        let dropStart = RadialMenuGeometry.exitVisualMetrics(phase: .exitingDrop(label: "WEBP"), progress: 0.0, reduceMotion: false)
        assert(abs(dropStart.sliceCollapse) < 1e-9, "At t=0 sliceCollapse must be 0")
        assert(abs(dropStart.hubScale - 1.0) < 1e-9, "At t=0 hubScale must be 1.0")
        assert(abs(dropStart.hubOpacity - 1.0) < 1e-9, "At t=0 hubOpacity must be 1.0")

        let dropPeak = RadialMenuGeometry.exitVisualMetrics(phase: .exitingDrop(label: "WEBP"), progress: 0.40, reduceMotion: false)
        assert(abs(dropPeak.hubScale - 1.22) < 1e-6, "At t=0.40 hubScale must peak at 1.22, got \(dropPeak.hubScale)")
        assert(abs(dropPeak.hubOpacity - 1.0) < 1e-9, "At t=0.40 hubOpacity must still be 1.0")

        let dropCollapsed = RadialMenuGeometry.exitVisualMetrics(phase: .exitingDrop(label: "WEBP"), progress: 0.42, reduceMotion: false)
        assert(abs(dropCollapsed.sliceCollapse - 1.0) < 1e-9, "At t=0.42 sliceCollapse must reach 1.0")
        assert(abs(dropCollapsed.sliceOpacity) < 1e-9, "At t=0.42 sliceOpacity must reach 0.0")
        assert(abs(dropCollapsed.rindOpacity) < 1e-9, "At t=0.42 rindOpacity must reach 0.0")

        let dropSettled = RadialMenuGeometry.exitVisualMetrics(phase: .exitingDrop(label: "WEBP"), progress: 0.80, reduceMotion: false)
        assert(abs(dropSettled.hubScale - 1.0) < 1e-6, "At t=0.80 hubScale must settle back to 1.0, got \(dropSettled.hubScale)")
        assert(dropSettled.hubOpacity > 0.0 && dropSettled.hubOpacity < 1.0, "At t=0.80 hubOpacity must be mid-fade")

        let dropEnd = RadialMenuGeometry.exitVisualMetrics(phase: .exitingDrop(label: "WEBP"), progress: 1.0, reduceMotion: false)
        assert(abs(dropEnd.hubOpacity) < 1e-9, "At t=1.0 hubOpacity must reach 0.0")

        // 2. Explicit Cancel (180ms): slices shrink 0.90x, hub shrinks 0.94x with late fade
        let cancelMid = RadialMenuGeometry.exitVisualMetrics(phase: .cancellingExplicit, progress: 0.65, reduceMotion: false)
        assert(abs(cancelMid.sliceScale - 0.90) < 1e-6, "Explicit cancel slices must shrink to 0.90")
        assert(abs(cancelMid.hubOpacity - 1.0) < 1e-9, "Explicit cancel hub must stay readable until t=0.65")

        let cancelEnd = RadialMenuGeometry.exitVisualMetrics(phase: .cancellingExplicit, progress: 1.0, reduceMotion: false)
        assert(abs(cancelEnd.hubScale - 0.94) < 1e-6, "Explicit cancel hub must settle at 0.94x")
        assert(abs(cancelEnd.hubOpacity) < 1e-9, "Explicit cancel hubOpacity must fade to 0")

        // 3. Quiet Shift-Release (120ms): 0.92x wheel shrink + fade
        let quietEnd = RadialMenuGeometry.exitVisualMetrics(phase: .dismissingQuiet, progress: 1.0, reduceMotion: false)
        assert(abs(quietEnd.wheelScale - 0.92) < 1e-6, "Quiet dismiss must shrink wheel to 0.92x")
        assert(abs(quietEnd.wheelOpacity) < 1e-9, "Quiet dismiss must fade wheelOpacity to 0")

        // 4. Reduce Motion variants: zero bounce/shrink, readable hold before fade
        let rmDropMid = RadialMenuGeometry.exitVisualMetrics(phase: .exitingDrop(label: "WEBP"), progress: 0.50, reduceMotion: true)
        assert(abs(rmDropMid.hubScale - 1.0) < 1e-9, "Reduce Motion drop must not bounce hubScale")
        assert(abs(rmDropMid.hubOpacity - 1.0) < 1e-9, "Reduce Motion drop must hold badge before fade")
        let rmQuietEnd = RadialMenuGeometry.exitVisualMetrics(phase: .dismissingQuiet, progress: 1.0, reduceMotion: true)
        assert(abs(rmQuietEnd.wheelScale - 1.0) < 1e-9, "Reduce Motion quiet dismiss must not scale wheel")
        assert(abs(rmQuietEnd.wheelOpacity) < 1e-9, "Reduce Motion quiet dismiss must fade wheelOpacity to 0")
    }

    private static func testViewModelExitSnapshotPreservationAndPreemption() {
        let vm = LemonRadialViewModel(radialStyle: .concentric)
        vm.reduceMotionOverride = false
        vm.hoveredIndex = 0
        vm.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: [.pdfSingle, .pdfMerge])
        vm.hoveredSubIndex = 1

        let duration = vm.beginExit(.exitingDrop(label: "All/pdf"))
        assert(abs(duration - 0.34) < 1e-9, "Standard drop exit duration must be 0.34s")
        assert(vm.visualPhase == .exitingDrop(label: "All/pdf"), "visualPhase must enter .exitingDrop")
        assert(vm.exitSnapshot?.hoveredIndex == 0, "exitSnapshot must capture hoveredIndex")
        assert(vm.exitSnapshot?.hoveredSubIndex == 1, "exitSnapshot must capture hoveredSubIndex")
        assert(vm.exitSnapshot?.radialStyle == .concentric, "exitSnapshot must capture radialStyle")
        if case .subLayer(let parentIdx, _, _, _, _) = vm.exitSnapshot?.navigationLevel {
            assert(parentIdx == 0, "exitSnapshot must preserve subLayer navigationLevel")
        } else {
            assertionFailure("exitSnapshot must preserve .subLayer")
        }

        // clearHover() called by performDragOperation/concludeDragOperation/draggingExited must NOT wipe exit state
        vm.clearHover()
        assert(vm.visualPhase == .exitingDrop(label: "All/pdf"), "clearHover during exit must preserve visualPhase")
        assert(vm.exitSnapshot?.hoveredSubIndex == 1, "clearHover during exit must preserve exitSnapshot")

        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        assert(abs(vm.exitProgress - 1.0) < 1e-9, "RunLoop tick must advance exitProgress to 1.0")

        // Rapid re-present preempts exiting state cleanly
        vm.prepareEntrance()
        assert(vm.visualPhase == .entering, "prepareEntrance must reset exiting state to .entering")
        assert(vm.exitSnapshot == nil, "prepareEntrance must clear exitSnapshot")
        assert(abs(vm.exitProgress) < 1e-9, "prepareEntrance must reset exitProgress to 0.0")

        // Reduce Motion durations
        vm.reduceMotionOverride = true
        assert(abs(vm.exitDuration(for: .exitingDrop(label: "PNG")) - 0.24) < 1e-9)
        assert(abs(vm.exitDuration(for: .cancellingExplicit) - 0.24) < 1e-9)
        assert(abs(vm.exitDuration(for: .dismissingQuiet) - 0.09) < 1e-9)
    }

    private static func testFloatingOverlayPanelDurationDismissAndSynchronousPreemption() async throws {
        _ = NSApplication.shared
        let panel = FloatingOverlayPanel()
        TestOverlayConfig.apply(to: panel)

        // 1. Duration-aware dismiss holds alphaValue == 1.0 and ignoresMouseEvents == true until delay elapses
        _ = panel.present(at: CGPoint(x: 200, y: 200), fadeIn: false)
        assert(panel.isVisible, "Panel must be visible after present")
        panel.dismiss(after: 0.06, fadePanelAlpha: false)
        assert(panel.isVisible, "Panel must remain visible during SwiftUI exit window")
        assert(panel.ignoresMouseEvents, "Panel must ignore mouse events immediately during exit")
        assert(abs(panel.alphaValue - 1.0) < 1e-6, "Panel must keep alphaValue 1.0 when SwiftUI owns exit animation")

        try await Task.sleep(nanoseconds: 95_000_000)
        assert(!panel.isVisible, "Panel must orderOut after exit delay")
        assert(!panel.ignoresMouseEvents, "Panel must restore ignoresMouseEvents = false after orderOut")

        // 2. Synchronous dismiss(animated: false) must preempt pending duration dismiss immediately
        _ = panel.present(at: CGPoint(x: 200, y: 200), fadeIn: false)
        panel.dismiss(after: 0.25, fadePanelAlpha: false)
        assert(panel.isVisible, "Panel should still be visible right after async dismiss(after:)")
        panel.dismiss(animated: false)
        assert(!panel.isVisible, "dismiss(animated: false) must orderOut synchronously")

        // 3. Re-presenting during an in-flight dismiss must cancel stale orderOut via presentationSessionID
        _ = panel.present(at: CGPoint(x: 200, y: 200), fadeIn: false)
        panel.dismiss(after: 0.06, fadePanelAlpha: false)
        _ = panel.present(at: CGPoint(x: 220, y: 220), fadeIn: false)
        try await Task.sleep(nanoseconds: 95_000_000)
        assert(panel.isVisible, "Stale dismiss task must not orderOut a newly presented session")
        assert(!panel.ignoresMouseEvents, "Newly presented session must accept mouse events")
        panel.dismiss(animated: false)
    }

    private static func testNonConvertingDropsAndMouseUpGraceResolution() async throws {
        _ = NSApplication.shared
        let suiteName = "com.arako.lemonin.tests.x8.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin-x8-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let prefs = AppPreferences(
            defaults: defaults,
            pipelinesDirectoryURL: tempDir.appendingPathComponent("Pipelines", isDirectory: true),
            backupsDirectoryURL: tempDir.appendingPathComponent("Backups", isDirectory: true)
        )
        prefs.isSoundEffectsEnabled = false
        prefs.saveInSameFolderAsSource = false
        prefs.customOutputFolderPath = tempDir.path

        let perms = AnimationTestPermissionProvider(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: true,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: perms,
            dropResolutionGraceNanoseconds: 40_000_000
        )
        TestOverlayConfig.apply(to: monitor.overlayPanel)
        defer {
            monitor.stop()
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Create a real tiny PNG so a confirmed .webp conversion completes inside tempDir without error alerts
        let samplePNG = tempDir.appendingPathComponent("sample.png")
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 32,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let img = ctx.makeImage(),
           let dest = CGImageDestinationCreateWithURL(samplePNG as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
        }

        let center = CGPoint(x: 200, y: 200)

        // 1. Non-converting drops must route to .cancellingExplicit (never gold checkmark)
        _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
        monitor.dragTargetView.hostView.rootView.onSelectItem?(.pipelinesHub(count: 1))
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase == .cancellingExplicit, "PipelinesHub drop must route to .cancellingExplicit")
        assert(monitor.stateMachine.state == .idle, "PipelinesHub drop must leave stateMachine .idle")
        monitor.overlayPanel.dismiss(animated: false)

        _ = monitor.presentOverlay(for: .text("hello world"), at: center)
        monitor.dragTargetView.hostView.rootView.onSelectSubOption?(.pdfMerge)
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase == .cancellingExplicit, "Text -> All/pdf drop must route to .cancellingExplicit")
        assert(monitor.stateMachine.state == .idle, "Text -> All/pdf drop must leave stateMachine .idle")
        monitor.overlayPanel.dismiss(animated: false)

        _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
        let missingPipeline = SubSliceOption(
            id: "sub_pipe_missing",
            displayName: "Missing",
            systemImageName: "gearshape",
            action: .customPipeline("nonexistent-id")
        )
        monitor.dragTargetView.hostView.rootView.onSelectSubOption?(missingPipeline)
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase == .cancellingExplicit, "Missing pipeline drop must route to .cancellingExplicit")
        monitor.overlayPanel.dismiss(animated: false)

        // 2. mouseUp grace window holds against Shift-release race, then resolves immediately on drop
        _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
        monitor.stateMachine.handleDragStarted(fileURLs: [samplePNG], isTriggerActive: true, mouseLocation: center)
        monitor.dragTargetView.hostView.viewModel.hoveredIndex = 0
        monitor.performMouseUpHandling()
        assert(monitor.isAwaitingDropResolution == true, "Hovering a slice on mouseUp must enter grace window")
        assert(monitor.overlayPanel.isVisible == true, "Overlay must stay visible during grace window")

        // Simulate releasing Shift right after mouseUp before AppKit delivers performDragOperation
        monitor.handlePassiveFlagsChanged(keyCode: TriggerKey.leftShift.keyCode, flagsRawValue: 0, isLeftMouseDown: false)
        assert(monitor.isAwaitingDropResolution == true, "Shift release during grace window must not cancel pending drop")
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase != .dismissingQuiet, "Shift release during grace window must not trigger quiet dismiss")

        monitor.dragTargetView.hostView.rootView.onSelectItem?(.format(.webp))
        assert(monitor.isAwaitingDropResolution == false, "Confirmed drop must immediately resolve grace window")
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase == .exitingDrop(label: "WebP"), "Confirmed drop must trigger .exitingDrop(label: WebP)")

        // Allow async WebP conversion to finish before cleanup
        try await Task.sleep(nanoseconds: 120_000_000)
        monitor.overlayPanel.dismiss(animated: false)

        // 3. Expired grace window falls back to .cancellingExplicit
        _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
        monitor.dragTargetView.hostView.viewModel.hoveredIndex = 0
        monitor.performMouseUpHandling()
        assert(monitor.isAwaitingDropResolution == true, "Grace task must be active")
        try await Task.sleep(nanoseconds: 75_000_000)
        assert(monitor.isAwaitingDropResolution == false, "Grace task must clear after timeout")
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase == .cancellingExplicit, "Expired grace task must route to .cancellingExplicit")
        monitor.overlayPanel.dismiss(animated: false)

        // 4. Releasing mouse in Center Hub / outside slices cancels immediately with zero grace delay
        _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
        monitor.dragTargetView.hostView.viewModel.hoveredIndex = nil
        monitor.performMouseUpHandling()
        assert(monitor.isAwaitingDropResolution == false, "Hub/outside mouseUp must not enter grace window")
        assert(monitor.dragTargetView.hostView.viewModel.visualPhase == .cancellingExplicit, "Hub/outside mouseUp must immediately enter .cancellingExplicit")
    }

    private struct AnimationTestFailure: Error, CustomStringConvertible {
        let description: String
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw AnimationTestFailure(description: message) }
    }

    private static func writePNG(to url: URL) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let img = ctx.makeImage(),
           let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
        }
    }

    private static func testExitRaceGuardsAndDrillDownHubCursorConsistency() async throws {
        _ = NSApplication.shared
        let suiteName = "com.arako.lemonin.tests.exitrace.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lemonin-exitrace-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let prefs = AppPreferences(
            defaults: defaults,
            pipelinesDirectoryURL: tempDir.appendingPathComponent("Pipelines", isDirectory: true),
            backupsDirectoryURL: tempDir.appendingPathComponent("Backups", isDirectory: true)
        )
        prefs.isSoundEffectsEnabled = false
        prefs.saveInSameFolderAsSource = false
        prefs.customOutputFolderPath = tempDir.path

        let perms = AnimationTestPermissionProvider(
            isAccessibilityTrusted: true,
            isInputMonitoringGranted: true,
            isEventTapProbeAvailable: true
        )
        let monitor = GlobalDragMonitor(
            preferences: prefs,
            workspaceManager: MockWorkspaceManager(),
            permissionProvider: perms,
            dropResolutionGraceNanoseconds: 40_000_000
        )
        TestOverlayConfig.apply(to: monitor.overlayPanel)
        let samplePNG = tempDir.appendingPathComponent("sample.png")
        writePNG(to: samplePNG)

        defer {
            NSPasteboard(name: .drag).clearContents()
            monitor.dismissOverlay(reason: .systemImmediate, endingSession: true, animated: false)
            monitor.stop()
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let center = CGPoint(x: 200, y: 200)
        let vm = monitor.dragTargetView.hostView.viewModel

        // 1A. mouseUp arriving during .exitingDrop must not clobber .converting
        do {
            _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
            vm.reduceMotionOverride = false
            monitor.stateMachine.handleDragStarted(fileURLs: [samplePNG], isTriggerActive: true, mouseLocation: center)
            let webpIndex = monitor.dragTargetView.items.firstIndex(of: .format(.webp))
            try expect(webpIndex != nil, "1A: WebP slice must exist in items")
            vm.hoveredIndex = webpIndex

            let pboard = NSPasteboard.withUniqueName()
            pboard.clearContents()
            pboard.writeObjects([samplePNG as NSURL])
            let info = MockDraggingInfo(pasteboard: pboard, location: .zero)

            let accepted = monitor.dragTargetView.performDragOperation(info)
            try expect(accepted, "1A: performDragOperation must accept the drop")
            try expect(vm.visualPhase.isExiting, "1A: drop must start exit animation")
            try expect(monitor.stateMachine.state != .idle && !monitor.stateMachine.isDragging,
                       "1A: drop must enter converting state")

            monitor.performMouseUpHandling()
            try expect(monitor.stateMachine.state != .idle,
                       "1A: mouseUp during .exitingDrop must not clobber .converting to .idle")

            var waited = 0
            while monitor.stateMachine.state != .idle && waited < 100 {
                try await Task.sleep(nanoseconds: 20_000_000)
                waited += 1
            }
            try expect(monitor.stateMachine.state == .idle, "1A: conversion must finish before temp cleanup")
            monitor.dismissOverlay(reason: .systemImmediate, endingSession: true, animated: false)
        }

        // 1B. mouseUp during quiet exit must resync the drag baseline immediately
        do {
            let dragBoard = NSPasteboard(name: .drag)
            dragBoard.clearContents()
            dragBoard.writeObjects([samplePNG as NSURL])
            try expect(monitor.inspectDraggedPayload() != nil, "1B control: drag pasteboard must be fresh before mouseUp")

            _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
            vm.reduceMotionOverride = false
            monitor.dismissOverlay(reason: .quietTriggerRelease, endingSession: false)
            try expect(monitor.overlayPanel.isVisible && vm.visualPhase == .dismissingQuiet,
                       "1B control: panel must still be in quiet exit")
            try expect(monitor.inspectDraggedPayload() != nil,
                       "1B control: endingSession=false must keep pasteboard fresh while drag is active")

            monitor.performMouseUpHandling()
            try expect(monitor.inspectDraggedPayload() == nil,
                       "1B: mouseUp during .dismissingQuiet must sync drag baseline immediately")

            try await Task.sleep(nanoseconds: 180_000_000)
            try expect(!monitor.overlayPanel.isVisible, "1B: panel must order out after quiet exit")
            try expect(monitor.inspectDraggedPayload() == nil, "1B: stale drag pasteboard must stay consumed")
            dragBoard.clearContents()
        }

        // 2. Duplicate animated dismiss must not restart an in-flight exit
        do {
            _ = monitor.presentOverlay(for: .files([samplePNG]), at: center)
            vm.reduceMotionOverride = false
            monitor.dismissOverlay(reason: .quietTriggerRelease, endingSession: false, animated: true)
            try await Task.sleep(nanoseconds: 25_000_000)
            try expect(monitor.overlayPanel.isVisible, "2: panel must still be visible before duplicate dismiss")
            try expect(vm.visualPhase == .dismissingQuiet, "2: first exit must be in flight")
            try expect(abs(vm.exitProgress - 1.0) < 1e-9, "2: first exit progress must have advanced")

            monitor.dismissOverlay(reason: .explicitCancel, endingSession: true, animated: true)
            try expect(vm.visualPhase == .dismissingQuiet, "2: duplicate dismiss must not overwrite visualPhase")
            try expect(abs(vm.exitProgress - 1.0) < 1e-9, "2: duplicate dismiss must not reset exitProgress")

            try await Task.sleep(nanoseconds: 150_000_000)
            try expect(!monitor.overlayPanel.isVisible, "2: original dismiss timer must still order out the panel")
        }

        // 4. Drill-down center hub must not advertise or accept drops; concentric inner ring still does
        do {
            let dragView = DragTargetView(frame: NSRect(x: 0, y: 0, width: 320, height: 320))
            dragView.configure(
                items: [.format(.pdf), .format(.png), .format(.webp)],
                payload: .files([samplePNG])
            )
            var cancelCount = 0
            dragView.onCancel = { cancelCount += 1 }
            let pboard = NSPasteboard.withUniqueName()
            pboard.clearContents()
            pboard.writeObjects([samplePNG as NSURL])
            let hubInfo = MockDraggingInfo(pasteboard: pboard, location: CGPoint(x: 160, y: 160))
            let hubVM = dragView.hostView.viewModel

            hubVM.radialStyle = .drillDown
            hubVM.hoveredIndex = 0
            hubVM.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: [.pdfSingle, .pdfMerge])
            hubVM.hoveredSubIndex = nil
            try expect(dragView.draggingUpdated(hubInfo) == [], "4: drill-down hub must not advertise a drag operation")
            hubVM.hoveredSubIndex = nil
            try expect(!dragView.prepareForDragOperation(hubInfo), "4: drill-down hub must reject prepareForDragOperation")
            try expect(!dragView.performDragOperation(hubInfo) && cancelCount == 1,
                       "4: drill-down hub performDragOperation must cancel and return false")

            hubVM.resetState()
            hubVM.radialStyle = .concentric
            hubVM.hoveredIndex = 0
            hubVM.activateSubLayer(parentIndex: 0, parentItem: .format(.pdf), options: [.pdfSingle, .pdfMerge])
            hubVM.hoveredSubIndex = nil
            try expect(dragView.prepareForDragOperation(hubInfo),
                       "4 control: concentric inner ring with hoveredIndex must still be accepted")
        }
    }
}

private final class MockDraggingInfo: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    let location: NSPoint

    init(pasteboard: NSPasteboard, location: NSPoint) {
        self.pasteboard = pasteboard
        self.location = location
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

@MainActor
private final class AnimationTestPermissionProvider: PermissionProviding {
    var isAccessibilityTrusted: Bool
    var isInputMonitoringGranted: Bool
    var isEventTapProbeAvailable: Bool

    init(
        isAccessibilityTrusted: Bool,
        isInputMonitoringGranted: Bool,
        isEventTapProbeAvailable: Bool
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isInputMonitoringGranted = isInputMonitoringGranted
        self.isEventTapProbeAvailable = isEventTapProbeAvailable
    }

    @discardableResult
    func requestAccessibilityPrompt() -> Bool { isAccessibilityTrusted }

    @discardableResult
    func requestInputMonitoring() -> Bool { isInputMonitoringGranted }

    func probeKeyboardEventTapAvailability() -> Bool {
        isAccessibilityTrusted && isEventTapProbeAvailable
    }
}
