import Foundation
import CoreGraphics
import AppKit
import LemoninCore

@MainActor
public enum DragSessionStateMachineTests {
    public static func run() {
        print("  Running DragSessionStateMachineTests...")
        testInitialStateIsIdle()
        testStartDragWithoutShift()
        testStartDragWithShift()
        testShiftKeyDownAndUpTransitions()
        testShiftKeyDownFromIdleWithURLsTransitionsToActiveOverlay()
        testRapidShiftToggling()
        testMouseMovementUpdatesHoverSlice()
        testMouseUpOnHoveredSliceTriggersConversion()
        testDirectDropWithHandleDrop()
        testMouseUpInCenterHubCancels()
        testMouseUpOutsideRadiusCancels()
        testDragEmptyURLsRemainsIdle()
        testDragTargetViewIsFlipped()
        testAllowedSourceApplicationFinderOnly()
        testAllowedSourceApplicationCustomAllowlist()
        testFreshDragPasteboardRequiresChangeCountAdvance()
        testReuseValidatedDragSessionPreservesActiveDrag()
        testCancellingDwellTimersPreservesHoverAndNavigationForDrop()
        testFilterConvertibleFileURLsRejectsRemoteWebURLs()
        testEvaluateDragCandidateEndToEnd()
        print("  ✔ DragSessionStateMachineTests passed.")
    }

    private static func testInitialStateIsIdle() {
        let sm = DragSessionStateMachine()
        assert(sm.state == .idle, "Initial state must be .idle")
        assert(!sm.isOverlayActive, "Overlay should not be active initially")
        assert(sm.currentFileURLs.isEmpty, "Current file URLs should be empty initially")
        assert(sm.hoveredSliceIndex == nil, "Hovered slice should be nil initially")
    }

    private static func testStartDragWithoutShift() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.png")]
        let initialPoint = CGPoint(x: 200, y: 300)

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: false, mouseLocation: initialPoint)
        assert(sm.state == .draggingWithoutTrigger(fileURLs: dummyURLs), "Should be in draggingWithoutTrigger state")
        assert(!sm.isOverlayActive, "Overlay must remain inactive without Shift")
        assert(sm.isDragging, "isDragging must be true in draggingWithoutTrigger state")
        assert(sm.currentFileURLs == dummyURLs, "Current file URLs should match")

        // Also verify isDragging across text drag states
        var textSM = DragSessionStateMachine()
        textSM.handleDragStarted(payload: .text("hello"), isTriggerActive: false, mouseLocation: initialPoint)
        assert(textSM.isDragging && !textSM.isOverlayActive, "isDragging must be true in draggingTextWithoutTrigger")
        textSM.handleTriggerActivated(mouseLocation: initialPoint)
        assert(textSM.isDragging && textSM.isOverlayActive, "isDragging must be true in activeTextOverlay")
        textSM.handleDrop(target: .txt)
        assert(!textSM.isDragging && !textSM.isOverlayActive, "isDragging must be false in convertingText")
        textSM.finishConverting()
        assert(!textSM.isDragging && textSM.state == .idle, "isDragging must be false in idle")
    }

    private static func testStartDragWithShift() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.png")]
        let initialPoint = CGPoint(x: 200, y: 300)

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: true, mouseLocation: initialPoint)
        assert(sm.state == .activeOverlay(fileURLs: dummyURLs, centerPoint: initialPoint, hoveredSlice: nil), "Should immediately enter activeOverlay with centerPoint")
        assert(sm.isOverlayActive, "Overlay must be active")
        assert(sm.centerPoint == initialPoint, "Center point must match mouse location")
        assert(sm.hoveredSliceIndex == nil, "Hovered slice should initially be nil")
    }

    private static func testShiftKeyDownAndUpTransitions() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.png")]
        let dragPoint = CGPoint(x: 100, y: 150)
        let shiftPoint = CGPoint(x: 120, y: 180)

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: false, mouseLocation: dragPoint)
        assert(sm.state == .draggingWithoutTrigger(fileURLs: dummyURLs), "State should be draggingWithoutTrigger")

        // Activate trigger
        sm.handleTriggerActivated(mouseLocation: shiftPoint)
        assert(sm.state == .activeOverlay(fileURLs: dummyURLs, centerPoint: shiftPoint, hoveredSlice: nil), "State should transition to activeOverlay with shiftPoint as center")
        assert(sm.isOverlayActive, "Overlay should now be active")

        // Deactivate trigger
        sm.handleTriggerDeactivated()
        assert(sm.state == .draggingWithoutTrigger(fileURLs: dummyURLs), "State should return to draggingWithoutTrigger when trigger is released")
        assert(!sm.isOverlayActive, "Overlay should be dismissed")
    }

    private static func testRapidShiftToggling() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/document.pdf")]
        let startPoint = CGPoint(x: 250, y: 250)

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: false, mouseLocation: startPoint)

        // Rapid trigger toggling 10 times in a row
        for i in 0..<10 {
            let loc = CGPoint(x: 250 + i, y: 250 + i)
            sm.handleTriggerActivated(mouseLocation: loc)
            assert(sm.isOverlayActive, "Overlay must be active on iteration \(i) when trigger is pressed")
            assert(sm.centerPoint == loc, "Center point must be updated on trigger activation")

            sm.handleTriggerDeactivated()
            assert(!sm.isOverlayActive, "Overlay must be inactive on iteration \(i) when trigger is released")
            assert(sm.state == .draggingWithoutTrigger(fileURLs: dummyURLs), "Must maintain draggingWithoutTrigger state")
        }
    }

    private static func testMouseMovementUpdatesHoverSlice() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.jpg")]
        let center = CGPoint(x: 140, y: 140)
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let slices: [TargetFormat] = [.png, .webp, .pdf, .tiff] // 4 slices

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: true, mouseLocation: center)

        // Move into slice 0 (North-East quadrant)
        let slice0Point = CGPoint(x: center.x + 60, y: center.y - 60)
        sm.handleMouseMoved(to: slice0Point, geometry: geometry, sliceCount: slices.count)
        assert(sm.hoveredSliceIndex == 0, "Hovered slice must be 0")

        // Move into slice 2 (South-West quadrant)
        let slice2Point = CGPoint(x: center.x - 60, y: center.y + 60)
        sm.handleMouseMoved(to: slice2Point, geometry: geometry, sliceCount: slices.count)
        assert(sm.hoveredSliceIndex == 2, "Hovered slice must be 2")

        // Move back to center hub (distance < innerRadius)
        let hubPoint = CGPoint(x: center.x + 10, y: center.y + 10)
        sm.handleMouseMoved(to: hubPoint, geometry: geometry, sliceCount: slices.count)
        assert(sm.hoveredSliceIndex == nil, "Hovered slice must be nil inside center hub")
    }

    private static func testMouseUpOnHoveredSliceTriggersConversion() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.jpg")]
        let center = CGPoint(x: 140, y: 140)
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let slices: [TargetFormat] = [.png, .webp, .pdf, .tiff]

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: true, mouseLocation: center)

        // Hover over slice 1 (South-East)
        let slice1Point = CGPoint(x: center.x + 60, y: center.y + 60)
        sm.handleMouseMoved(to: slice1Point, geometry: geometry, sliceCount: slices.count)
        assert(sm.hoveredSliceIndex == 1, "Must hover slice 1")

        // Release mouse
        sm.handleMouseUp(at: slice1Point, availableSlices: slices, geometry: geometry)
        assert(sm.state == .converting(fileURLs: dummyURLs, target: .webp), "State must transition to converting with target webp")

        // Complete conversion
        sm.finishConverting()
        assert(sm.state == .idle, "State must reset to idle after conversion")
    }

    private static func testMouseUpInCenterHubCancels() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.jpg")]
        let center = CGPoint(x: 140, y: 140)
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let slices: [TargetFormat] = [.png, .webp]

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: true, mouseLocation: center)

        // Mouse released in center hub
        sm.handleMouseUp(at: center, availableSlices: slices, geometry: geometry)
        assert(sm.state == .idle, "Releasing mouse in center hub must cancel and reset to .idle")
    }

    private static func testMouseUpOutsideRadiusCancels() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.jpg")]
        let center = CGPoint(x: 140, y: 140)
        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0, selectionPadding: 24.0)
        let slices: [TargetFormat] = [.png, .webp]

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: true, mouseLocation: center)

        // Mouse released far away
        let farPoint = CGPoint(x: 500, y: 500)
        sm.handleMouseUp(at: farPoint, availableSlices: slices, geometry: geometry)
        assert(sm.state == .idle, "Releasing mouse outside menu must cancel and reset to .idle")
    }

    private static func testDragEmptyURLsRemainsIdle() {
        var sm = DragSessionStateMachine()
        sm.handleDragStarted(fileURLs: [], isTriggerActive: true, mouseLocation: .zero)
        assert(sm.state == .idle, "Empty fileURLs must leave state as .idle")
    }

    private static func testShiftKeyDownFromIdleWithURLsTransitionsToActiveOverlay() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.png")]
        let point = CGPoint(x: 150, y: 150)

        // Calling handleTriggerActivated from .idle without URLs should remain idle
        sm.handleTriggerActivated(mouseLocation: point)
        assert(sm.state == .idle, "handleTriggerActivated without URLs from idle must remain .idle")

        // Calling handleTriggerActivated from .idle with URLs should enter .activeOverlay
        sm.handleTriggerActivated(mouseLocation: point, fileURLs: dummyURLs)
        assert(sm.state == .activeOverlay(fileURLs: dummyURLs, centerPoint: point, hoveredSlice: nil), "handleTriggerActivated with URLs from idle must transition to .activeOverlay")
        assert(sm.isOverlayActive, "Overlay must be active")
        assert(sm.centerPoint == point, "Center point must match")
    }

    private static func testDirectDropWithHandleDrop() {
        var sm = DragSessionStateMachine()
        let dummyURLs = [URL(fileURLWithPath: "/tmp/sample.png")]
        let center = CGPoint(x: 100, y: 100)

        sm.handleDragStarted(fileURLs: dummyURLs, isTriggerActive: true, mouseLocation: center)
        assert(sm.isOverlayActive, "Overlay must be active")
        assert(sm.isDragging, "isDragging must be true while overlay is active")

        sm.handleDrop(target: .pdf)
        assert(sm.state == .converting(fileURLs: dummyURLs, target: .pdf), "State must be .converting with target .pdf")
        assert(!sm.isDragging, "isDragging must be false during post-drop .converting state")

        sm.finishConverting()
        assert(sm.state == .idle, "State must reset to .idle after finishConverting")
        assert(!sm.isDragging, "isDragging must be false when .idle")
    }

    @MainActor
    private static func testDragTargetViewIsFlipped() {
        let view = DragTargetView()
        assert(view.isFlipped == true, "DragTargetView.isFlipped must be true so AppKit coordinates match SwiftUI and RadialMenuGeometry")
    }

    @MainActor
    private static func testAllowedSourceApplicationFinderOnly() {
        assert(DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.apple.finder"), "Finder must be allowed")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.apple.Safari"), "Safari must be rejected")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.google.Chrome"), "Chrome must be rejected")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.arako.lemonin"), "Lemonin itself must be rejected")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: ""), "Empty bundle identifier must be rejected")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: nil), "Nil bundle identifier must be rejected")

        let workspace = MockWorkspaceManager()
        assert(workspace.frontmostApplicationBundleIdentifier == "com.apple.finder", "MockWorkspaceManager must default to Finder")
        workspace.frontmostApplicationBundleIdentifier = "com.apple.Safari"
        assert(workspace.frontmostApplicationBundleIdentifier == "com.apple.Safari", "MockWorkspaceManager must allow overriding frontmost bundle ID")
        workspace.reset()
        assert(workspace.frontmostApplicationBundleIdentifier == "com.apple.finder", "MockWorkspaceManager.reset() must restore Finder default")
    }

    private static func testAllowedSourceApplicationCustomAllowlist() {
        // Finder must always be allowed even when allowedBundleIdentifiers is empty or excludes Finder
        assert(DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.apple.finder", allowedBundleIdentifiers: []), "Finder must be allowed even with empty allowlist")
        assert(DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "COM.APPLE.FINDER", allowedBundleIdentifiers: ["com.apple.Safari"]), "Case-variant Finder must be allowed even when omitted from allowlist")

        let allowlist: Set<String> = ["com.apple.Safari", " ", ""]
        assert(DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.apple.Safari", allowedBundleIdentifiers: allowlist), "Exact allowed bundle ID must be permitted")
        assert(DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.apple.safari", allowedBundleIdentifiers: allowlist), "Case-insensitive allowed bundle ID must be permitted")
        assert(DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "  com.apple.Safari  ", allowedBundleIdentifiers: allowlist), "Whitespace-padded candidate matching allowlist must be permitted")

        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "com.google.Chrome", allowedBundleIdentifiers: allowlist), "Unlisted bundle ID must be rejected")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "", allowedBundleIdentifiers: allowlist), "Empty bundle ID must be rejected even if allowlist contains empty strings")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: "   ", allowedBundleIdentifiers: allowlist), "Whitespace bundle ID must be rejected even if allowlist contains whitespace")
        assert(!DragSessionStateMachine.isAllowedSourceApplication(bundleIdentifier: nil, allowedBundleIdentifiers: allowlist), "Nil bundle ID must be rejected")

        // evaluateDragCandidate with custom allowlist
        let localPNG = URL(fileURLWithPath: "/tmp/photo.png")
        let remotePNG = URL(string: "https://example.com/photo.png")!

        let safariLocal = DragSessionStateMachine.evaluateDragCandidate(
            urls: [localPNG],
            frontmostBundleIdentifier: "com.apple.Safari",
            currentChangeCount: 11,
            baselineChangeCount: 10,
            allowedBundleIdentifiers: ["com.apple.Safari"]
        )
        assert(safariLocal == [localPNG], "Allowed Safari + fresh pasteboard + local convertible URL must succeed")

        let safariRemote = DragSessionStateMachine.evaluateDragCandidate(
            urls: [remotePNG],
            frontmostBundleIdentifier: "com.apple.Safari",
            currentChangeCount: 11,
            baselineChangeCount: 10,
            allowedBundleIdentifiers: ["com.apple.Safari"]
        )
        assert(safariRemote.isEmpty, "Allowed Safari must still reject remote web URLs")

        let chromeLocal = DragSessionStateMachine.evaluateDragCandidate(
            urls: [localPNG],
            frontmostBundleIdentifier: "com.google.Chrome",
            currentChangeCount: 11,
            baselineChangeCount: 10,
            allowedBundleIdentifiers: ["com.apple.Safari"]
        )
        assert(chromeLocal.isEmpty, "Unlisted Chrome must be rejected")

        let finderLocal = DragSessionStateMachine.evaluateDragCandidate(
            urls: [localPNG],
            frontmostBundleIdentifier: "com.apple.finder",
            currentChangeCount: 11,
            baselineChangeCount: 10,
            allowedBundleIdentifiers: ["com.apple.Safari"]
        )
        assert(finderLocal == [localPNG], "Finder must still succeed when omitted from custom allowlist")
    }

    private static func testFreshDragPasteboardRequiresChangeCountAdvance() {
        assert(!DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: -1, baselineChangeCount: -1), "(-1, -1) must be rejected")
        assert(!DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: 42, baselineChangeCount: -1), "(42, -1) must be rejected")
        assert(!DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: -1, baselineChangeCount: 42), "(-1, 42) must be rejected")
        assert(!DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: 42, baselineChangeCount: 42), "(42, 42) must be rejected")
        assert(!DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: 0, baselineChangeCount: 0), "(0, 0) must be rejected")
        assert(DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: 43, baselineChangeCount: 42), "(43, 42) must be accepted")
        assert(DragSessionStateMachine.isFreshDragPasteboard(currentChangeCount: 1, baselineChangeCount: 0), "(1, 0) must be accepted")
    }

    @MainActor
    private static func testFilterConvertibleFileURLsRejectsRemoteWebURLs() {
        let remotePNG = URL(string: "https://example.com/photo.png")!
        let remoteMP4 = URL(string: "http://example.com/clip.mp4")!
        let dataURL = URL(string: "data:image/png;base64,AAAA")!
        let unknownZIP = URL(fileURLWithPath: "/tmp/archive.zip")

        let validPNG = URL(fileURLWithPath: "/tmp/photo.png")
        let validUpperPNG = URL(fileURLWithPath: "/tmp/PHOTO.PNG")
        let validPDF = URL(fileURLWithPath: "/tmp/doc.pdf")
        let validMP4 = URL(fileURLWithPath: "/tmp/clip.mp4")
        let validTXT = URL(fileURLWithPath: "/tmp/notes.txt")
        let validMD = URL(fileURLWithPath: "/tmp/README.md")

        assert(DragSessionStateMachine.filterConvertibleFileURLs([remotePNG, remoteMP4, dataURL, unknownZIP]).isEmpty, "Remote, data, and unsupported local URLs must be rejected")
        assert(DragSessionStateMachine.filterConvertibleFileURLs([validPNG, validUpperPNG, validPDF, validMP4, validTXT, validMD]) == [validPNG, validUpperPNG, validPDF, validMP4, validTXT, validMD], "Valid local convertible URLs including .txt and .md must be accepted")

        let mixed = [remotePNG, unknownZIP, validPNG, dataURL, validPDF, validTXT]
        assert(DragSessionStateMachine.filterConvertibleFileURLs(mixed) == [validPNG, validPDF, validTXT], "Mixed array must keep only valid local convertible file URLs")

        // Verify DragTargetView.configure also filters non-file and unsupported URLs
        let targetView = DragTargetView()
        var dropTriggered = false
        targetView.configure(
            items: [.format(.pdf)],
            sourceURLs: [remotePNG, unknownZIP, validPNG],
            onDropItem: { _, _ in dropTriggered = true }
        )
        assert(targetView.hostView.rootView.sourceURL == validPNG, "DragTargetView.configure must pass filtered primaryURL")
        assert(targetView.hostView.rootView.sourceURLs == [validPNG], "DragTargetView.configure must pass only valid local URLs to hostView")

        targetView.configure(
            items: [.format(.pdf)],
            sourceURL: remotePNG,
            onDropItem: { _, _ in dropTriggered = true }
        )
        assert(targetView.hostView.rootView.sourceURL == nil, "DragTargetView.configure must clear primaryURL when all URLs are rejected")
        assert(targetView.hostView.rootView.sourceURLs.isEmpty, "DragTargetView.configure must pass empty sourceURLs when all URLs are rejected")
        targetView.hostView.rootView.onSelectItem?(.format(.pdf))
        assert(!dropTriggered, "onDropItem must not fire when DragTargetView.configure filtered out all URLs")
    }

    private static func testEvaluateDragCandidateEndToEnd() {
        let localPNG = URL(fileURLWithPath: "/tmp/photo.png")
        let remotePNG = URL(string: "https://example.com/photo.png")!

        let accepted = DragSessionStateMachine.evaluateDragCandidate(
            urls: [localPNG],
            frontmostBundleIdentifier: "com.apple.finder",
            currentChangeCount: 11,
            baselineChangeCount: 10
        )
        assert(accepted == [localPNG], "Finder + fresh changeCount + local PNG must succeed")

        let nonFinder = DragSessionStateMachine.evaluateDragCandidate(
            urls: [localPNG],
            frontmostBundleIdentifier: "com.apple.Safari",
            currentChangeCount: 11,
            baselineChangeCount: 10
        )
        assert(nonFinder.isEmpty, "Non-Finder source must return empty URLs")

        let stalePasteboard = DragSessionStateMachine.evaluateDragCandidate(
            urls: [localPNG],
            frontmostBundleIdentifier: "com.apple.finder",
            currentChangeCount: 10,
            baselineChangeCount: 10
        )
        assert(stalePasteboard.isEmpty, "Stale drag pasteboard must return empty URLs")

        let remotePayload = DragSessionStateMachine.evaluateDragCandidate(
            urls: [remotePNG],
            frontmostBundleIdentifier: "com.apple.finder",
            currentChangeCount: 11,
            baselineChangeCount: 10
        )
        assert(remotePayload.isEmpty, "Remote web URL payload must return empty URLs")

        // State machine rejection of non-file / remote URLs
        var sm = DragSessionStateMachine()
        sm.handleDragStarted(fileURLs: [remotePNG], isTriggerActive: true, mouseLocation: .zero)
        assert(sm.state == .idle && !sm.isOverlayActive, "handleDragStarted with remote URL must stay .idle")

        sm.handleTriggerActivated(mouseLocation: .zero, fileURLs: [remotePNG])
        assert(sm.state == .idle && !sm.isOverlayActive, "handleTriggerActivated from .idle with remote URL must stay .idle")

        sm.handleDragStarted(fileURLs: [localPNG], isTriggerActive: false, mouseLocation: .zero)
        assert(sm.state == .draggingWithoutTrigger(fileURLs: [localPNG]), "Precondition: valid drag enters draggingWithoutTrigger")
        sm.handleTriggerActivated(mouseLocation: .zero, fileURLs: [remotePNG])
        assert(sm.state == .idle && !sm.isOverlayActive, "handleTriggerActivated from draggingWithoutTrigger with remote URL must reset to .idle")
    }

    private static func testReuseValidatedDragSessionPreservesActiveDrag() {
        assert(
            DragSessionStateMachine.shouldReuseValidatedDragSession(
                currentChangeCount: 187,
                baselineChangeCount: 186,
                lastValidatedChangeCount: 187,
                hasCachedPayload: true
            ),
            "Active drag with matching validated changeCount and cached payload must be preserved"
        )
        assert(
            !DragSessionStateMachine.shouldReuseValidatedDragSession(
                currentChangeCount: 187,
                baselineChangeCount: 187,
                lastValidatedChangeCount: 187,
                hasCachedPayload: true
            ),
            "Stale pasteboard (matching baseline) must not reuse cached session"
        )
        assert(
            !DragSessionStateMachine.shouldReuseValidatedDragSession(
                currentChangeCount: 188,
                baselineChangeCount: 186,
                lastValidatedChangeCount: 187,
                hasCachedPayload: true
            ),
            "New pasteboard changeCount must be re-validated against allowed source apps"
        )
        assert(
            !DragSessionStateMachine.shouldReuseValidatedDragSession(
                currentChangeCount: 187,
                baselineChangeCount: 186,
                lastValidatedChangeCount: 187,
                hasCachedPayload: false
            ),
            "Must not reuse session when cached payload is nil"
        )
    }

    private static func testCancellingDwellTimersPreservesHoverAndNavigationForDrop() {
        let items: [LemonSliceItem] = [.format(.pdf), .format(.png)]
        let options = [
            SubSliceOption(id: "sub_pdf_single", displayName: "1/pdf", systemImageName: "doc.badge.plus", action: .separateConvert(.pdf)),
            SubSliceOption(id: "sub_pdf_merge", displayName: "All/pdf", systemImageName: "doc.on.doc", action: .mergePDF)
        ]

        // 1. Active main-layer dwell timer cancelled before firing must not transition to .subLayer,
        //    while preserving hoveredIndex for drop completion.
        let vm = LemonRadialViewModel(dwellDuration: 0.02)
        var dwellFired = false
        vm.onDwellTriggered = { _ in dwellFired = true }

        let geometry = RadialMenuGeometry(outerRadius: 120.0, innerRadius: 42.0)
        let center = CGPoint(x: 140, y: 140)
        // North-East quadrant hits slice 0 (.format(.pdf)), which has sub-options for multiple PNGs and arms dwellTask
        let slice0Point = CGPoint(x: center.x + 60, y: center.y - 60)
        let sampleURLs = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.png")]
        vm.updateCursor(at: slice0Point, center: center, geometry: geometry, items: items, sourceURLs: sampleURLs)
        assert(vm.hoveredIndex == 0, "Precondition: cursor over slice 0 must set hoveredIndex == 0")

        vm.cancelDwell()
        vm.cancelBackDwell()
        vm.cancelPaginationDwell()

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        assert(!dwellFired, "Cancelled dwell timer must not fire after dismissal")
        assert(vm.navigationLevel == .main, "Cancelled dwell timer must remain on .main layer")
        assert(vm.hoveredIndex == 0, "Cancelling dwell timers must preserve hoveredIndex for drop completion")

        // 2. Sub-layer dwell cancellation preserves hoveredIndex, hoveredSubIndex, and .subLayer navigation.
        vm.hoveredIndex = 0
        vm.activateSubLayer(parentIndex: 0, parentItem: items[0], options: options)
        vm.hoveredSubIndex = 1

        vm.cancelDwell()
        vm.cancelBackDwell()
        vm.cancelPaginationDwell()

        assert(vm.hoveredIndex == 0, "Cancelling dwell timers must preserve hoveredIndex for drop completion")
        assert(vm.hoveredSubIndex == 1, "Cancelling dwell timers must preserve hoveredSubIndex for drop completion")
        if case .subLayer(let parentIndex, _, let subOptions, _, _) = vm.navigationLevel {
            assert(parentIndex == 0 && subOptions.count == 2, "Cancelling dwell timers must preserve subLayer navigation state")
        } else {
            assertionFailure("Cancelling dwell timers must not reset navigationLevel to .main")
        }

        // 3. clearHover() (used on Shift-release without drop) resets hover and navigation back to .main.
        vm.clearHover()
        assert(vm.hoveredIndex == nil, "clearHover must clear hoveredIndex")
        assert(vm.hoveredSubIndex == nil, "clearHover must clear hoveredSubIndex")
        assert(vm.navigationLevel == .main, "clearHover must reset navigationLevel to .main")
    }
}
