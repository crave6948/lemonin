import AppKit
import Foundation
import CoreGraphics
import SwiftUI

/// Visual presentation lifecycle phase for animating entrance/exit without disturbing hit-testing.
public enum OverlayVisualPhase: Equatable, Sendable {
    case entering
    case interactive
}

/// Identifies the slice currently driving a `D1 · Outer Rim Arc Sweep` dwell countdown.
public enum ActiveDwellTarget: Equatable, Sendable {
    case mainSlice(index: Int)
    case concentricSubSlice(index: Int, action: SubSliceAction)
    case drillDownSubSlice(index: Int, action: SubSliceAction)
    case drillDownBack(index: Int)
}

/// Monotonic-uptime snapshot describing an active dwell countdown without wall-clock jitter.
public struct ActiveDwellState: Equatable, Sendable {
    public let target: ActiveDwellTarget
    public let startUptime: TimeInterval
    public let duration: TimeInterval

    public init(
        target: ActiveDwellTarget,
        startUptime: TimeInterval,
        duration: TimeInterval
    ) {
        self.target = target
        self.startUptime = startUptime
        self.duration = duration
    }

    public func progress(at uptime: TimeInterval) -> Double {
        guard duration > 0 else { return 1.0 }
        return min(1.0, max(0.0, (uptime - startUptime) / duration))
    }
}

/// Observable view model managing hover, triple dwell timers, pagination, and multi-layer navigation for the lemon radial menu.
@MainActor
public final class LemonRadialViewModel: ObservableObject, Sendable {
    @Published public var hoveredIndex: Int? = nil
    @Published public var navigationLevel: RadialNavigationLevel = .main
    @Published public var hoveredSubIndex: Int? = nil
    @Published public var radialStyle: RadialMenuStyle = .concentric
    @Published public private(set) var visualPhase: OverlayVisualPhase = .interactive
    @Published public private(set) var presentationGeneration: UInt64 = 0
    @Published public private(set) var activeDwell: ActiveDwellState? = nil

    /// Optional override for Reduce Motion (used by deterministic tests). When `nil`, reads macOS Accessibility setting.
    public var reduceMotionOverride: Bool? = nil

    public var isReduceMotionEnabled: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var pendingEntranceGeneration: UInt64? = nil

    private var dwellTask: Task<Void, Never>? = nil
    private var currentDwellIndex: Int? = nil
    public let dwellDuration: TimeInterval

    private var backDwellTask: Task<Void, Never>? = nil
    public var backDwellDuration: TimeInterval = 0.5
    public private(set) var backDwellArmed: Bool = false

    private var paginationDwellTask: Task<Void, Never>? = nil
    public var paginationDwellDuration: TimeInterval = 0.5
    public private(set) var paginationDwellArmed: Bool = true
    private var activePaginationAction: SubSliceAction? = nil

    public var onDwellTriggered: ((Int) -> Void)?
    public var subOptionsProvider: SliceSubOptionsProvider

    public init(
        hoveredIndex: Int? = nil,
        dwellDuration: TimeInterval = 1.0,
        backDwellDuration: TimeInterval = 0.5,
        paginationDwellDuration: TimeInterval = 0.5,
        radialStyle: RadialMenuStyle = .concentric,
        subOptionsProvider: SliceSubOptionsProvider = DefaultSliceSubOptionsProvider()
    ) {
        self.hoveredIndex = hoveredIndex
        self.dwellDuration = dwellDuration
        self.backDwellDuration = backDwellDuration
        self.paginationDwellDuration = paginationDwellDuration
        self.radialStyle = radialStyle
        self.subOptionsProvider = subOptionsProvider
    }

    public func updateCursor(
        at location: CGPoint,
        center: CGPoint,
        geometry: RadialMenuGeometry,
        items: [LemonSliceItem],
        sourceURLs: [URL]
    ) {
        switch navigationLevel {
        case .main:
            handleMainLayerHover(
                at: location,
                center: center,
                geometry: geometry,
                items: items,
                sourceURLs: sourceURLs
            )

        case .subLayer(let parentIndex, let parentItem, let subOptions, let pageIndex, let totalPages):
            if radialStyle == .concentric {
                handleConcentricHover(
                    at: location,
                    center: center,
                    geometry: geometry,
                    parentIndex: parentIndex,
                    parentTotalCount: items.count,
                    parentItem: parentItem,
                    subOptions: subOptions,
                    items: items,
                    sourceURLs: sourceURLs
                )
            } else {
                handleDrillDownHover(
                    at: location,
                    center: center,
                    geometry: geometry,
                    parentIndex: parentIndex,
                    parentItem: parentItem,
                    subOptions: subOptions,
                    pageIndex: pageIndex,
                    totalPages: totalPages,
                    sourceURLs: sourceURLs
                )
            }
        }
    }

    public func updateHover(at location: CGPoint, center: CGPoint, geometry: RadialMenuGeometry, sliceCount: Int) {
        let newIndex = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: sliceCount)
        if newIndex != hoveredIndex {
            if newIndex != nil {
                SoundFeedback.shared.playHoverSound()
            }
            hoveredIndex = newIndex
        }
    }

    public func clearHover() {
        resetState()
    }

    private func handleMainLayerHover(
        at location: CGPoint,
        center: CGPoint,
        geometry: RadialMenuGeometry,
        items: [LemonSliceItem],
        sourceURLs: [URL]
    ) {
        let newIndex = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: items.count)

        if newIndex != hoveredIndex {
            hoveredIndex = newIndex
            if newIndex != nil {
                SoundFeedback.shared.playHoverSound()
            }
        }

        if let idx = newIndex, idx < items.count {
            let item = items[idx]
            let (options, totalPages) = subOptionsProvider.subOptions(for: item, sourceURLs: sourceURLs, pageIndex: 0, pageSize: 4)

            if !options.isEmpty {
                if currentDwellIndex != idx {
                    cancelDwell()
                    currentDwellIndex = idx
                    activeDwell = ActiveDwellState(
                        target: .mainSlice(index: idx),
                        startUptime: ProcessInfo.processInfo.systemUptime,
                        duration: dwellDuration
                    )
                    dwellTask = Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        do {
                            let durationNanos = UInt64(self.dwellDuration * 1_000_000_000)
                            try await Task.sleep(nanoseconds: durationNanos)
                            guard !Task.isCancelled else { return }

                            SoundFeedback.shared.playHoverSound()
                            self.activateSubLayer(
                                parentIndex: idx,
                                parentItem: item,
                                options: options,
                                pageIndex: 0,
                                totalPages: totalPages
                            )
                        } catch {
                        }
                    }
                }
            } else {
                cancelDwell()
            }
        } else {
            cancelDwell()
        }
    }

    private func handleConcentricHover(
        at location: CGPoint,
        center: CGPoint,
        geometry: RadialMenuGeometry,
        parentIndex: Int,
        parentTotalCount: Int,
        parentItem: LemonSliceItem,
        subOptions: [SubSliceOption],
        items: [LemonSliceItem],
        sourceURLs: [URL]
    ) {
        cancelBackDwell()
        let dx = Double(location.x - center.x)
        let dy = Double(location.y - center.y)
        let distance = hypot(dx, dy)

        if let subIdx = geometry.hoveredConcentricSubSliceIndex(
            at: location,
            center: center,
            parentIndex: parentIndex,
            parentTotalCount: parentTotalCount,
            subTotalCount: subOptions.count
        ) {
            if hoveredSubIndex != subIdx {
                hoveredSubIndex = subIdx
                SoundFeedback.shared.playHoverSound()
            }

            let action = subOptions[subIdx].action
            handlePaginationDwell(
                subIndex: subIdx,
                action: action,
                parentIndex: parentIndex,
                parentItem: parentItem,
                sourceURLs: sourceURLs
            )
            return
        }

        cancelPaginationDwell()
        paginationDwellArmed = true

        let innerIdx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: parentTotalCount)
        if innerIdx == parentIndex {
            hoveredSubIndex = nil
        } else if innerIdx != nil {
            navigationLevel = .main
            hoveredSubIndex = nil
            cancelDwell()
            handleMainLayerHover(at: location, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        } else if distance > (RadialMenuGeometry.defaultConcentricOuterRadius + 24.0) {
            navigationLevel = .main
            hoveredIndex = nil
            hoveredSubIndex = nil
            cancelDwell()
        }
    }

    private func handleDrillDownHover(
        at location: CGPoint,
        center: CGPoint,
        geometry: RadialMenuGeometry,
        parentIndex: Int,
        parentItem: LemonSliceItem,
        subOptions: [SubSliceOption],
        pageIndex: Int,
        totalPages: Int,
        sourceURLs: [URL]
    ) {
        let totalCount = subOptions.count + 1
        let backSliceIndex = subOptions.count
        let sliceIdx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: totalCount)

        if sliceIdx != hoveredSubIndex {
            hoveredSubIndex = sliceIdx
            if sliceIdx != nil {
                SoundFeedback.shared.playHoverSound()
            }
        }

        if sliceIdx == backSliceIndex {
            cancelPaginationDwell()
            paginationDwellArmed = true

            if backDwellArmed {
                if backDwellTask == nil {
                    activeDwell = ActiveDwellState(
                        target: .drillDownBack(index: backSliceIndex),
                        startUptime: ProcessInfo.processInfo.systemUptime,
                        duration: backDwellDuration
                    )
                    backDwellTask = Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        do {
                            let durationNanos = UInt64(self.backDwellDuration * 1_000_000_000)
                            try await Task.sleep(nanoseconds: durationNanos)
                            guard !Task.isCancelled else { return }

                            self.navigateBackToMain()
                        } catch {
                        }
                    }
                }
            }
            return
        } else {
            cancelBackDwell()
            backDwellArmed = true
        }

        if let idx = sliceIdx, idx < subOptions.count {
            let action = subOptions[idx].action
            handlePaginationDwell(
                subIndex: idx,
                action: action,
                parentIndex: parentIndex,
                parentItem: parentItem,
                sourceURLs: sourceURLs
            )
        } else {
            cancelPaginationDwell()
            paginationDwellArmed = true
        }
    }

    private func handlePaginationDwell(
        subIndex: Int,
        action: SubSliceAction,
        parentIndex: Int,
        parentItem: LemonSliceItem,
        sourceURLs: [URL]
    ) {
        guard action == .nextPage || action == .previousPage else {
            cancelPaginationDwell()
            paginationDwellArmed = true
            return
        }

        guard paginationDwellArmed else { return }

        if activePaginationAction != action {
            cancelPaginationDwell()
        }

        if paginationDwellTask == nil {
            activePaginationAction = action
            let delta = (action == .nextPage) ? 1 : -1
            let target: ActiveDwellTarget = (radialStyle == .concentric)
                ? .concentricSubSlice(index: subIndex, action: action)
                : .drillDownSubSlice(index: subIndex, action: action)
            activeDwell = ActiveDwellState(
                target: target,
                startUptime: ProcessInfo.processInfo.systemUptime,
                duration: paginationDwellDuration
            )

            paginationDwellTask = Task { @MainActor [weak self] in
                guard let self = self else { return }
                do {
                    let durationNanos = UInt64(self.paginationDwellDuration * 1_000_000_000)
                    try await Task.sleep(nanoseconds: durationNanos)
                    guard !Task.isCancelled else { return }

                    self.changePage(delta: delta, parentIndex: parentIndex, parentItem: parentItem, sourceURLs: sourceURLs)
                    self.paginationDwellArmed = false
                    self.paginationDwellTask = nil
                } catch {
                }
            }
        }
    }

    public func changePage(delta: Int, parentIndex: Int, parentItem: LemonSliceItem, sourceURLs: [URL]) {
        guard case .subLayer(_, _, _, let currentPage, let totalPages) = navigationLevel else { return }
        let newPage = currentPage + delta
        guard newPage >= 0 && newPage < totalPages else { return }

        let (newOptions, _) = subOptionsProvider.subOptions(
            for: parentItem,
            sourceURLs: sourceURLs,
            pageIndex: newPage,
            pageSize: 4
        )
        self.navigationLevel = .subLayer(
            parentIndex: parentIndex,
            parentItem: parentItem,
            subOptions: newOptions,
            pageIndex: newPage,
            totalPages: totalPages
        )
        self.hoveredSubIndex = nil
        self.backDwellArmed = false
        self.paginationDwellArmed = false
        cancelBackDwell()
        cancelPaginationDwell()
        activeDwell = nil
        SoundFeedback.shared.playHoverSound()
    }

    public func activateSubLayer(
        parentIndex: Int,
        parentItem: LemonSliceItem,
        options: [SubSliceOption],
        pageIndex: Int,
        totalPages: Int
    ) {
        cancelDwell()
        self.navigationLevel = .subLayer(
            parentIndex: parentIndex,
            parentItem: parentItem,
            subOptions: options,
            pageIndex: pageIndex,
            totalPages: totalPages
        )
        self.hoveredSubIndex = nil
        self.backDwellArmed = false
        self.paginationDwellArmed = true
        cancelBackDwell()
        cancelPaginationDwell()
        activeDwell = nil
        self.onDwellTriggered?(parentIndex)
    }

    public func activateSubLayer(
        parentIndex: Int,
        parentItem: LemonSliceItem,
        options: [SubSliceOption]
    ) {
        activateSubLayer(
            parentIndex: parentIndex,
            parentItem: parentItem,
            options: options,
            pageIndex: 0,
            totalPages: 1
        )
    }

    public func navigateBackToMain() {
        cancelBackDwell()
        cancelPaginationDwell()
        cancelDwell()
        activeDwell = nil
        self.backDwellArmed = false
        self.paginationDwellArmed = true
        self.navigationLevel = .main
        self.hoveredSubIndex = nil
        SoundFeedback.shared.playHoverSound()
    }

    public func cancelPaginationDwell() {
        paginationDwellTask?.cancel()
        paginationDwellTask = nil
        activePaginationAction = nil
        if case .concentricSubSlice = activeDwell?.target {
            activeDwell = nil
        } else if case .drillDownSubSlice = activeDwell?.target {
            activeDwell = nil
        }
    }

    public func cancelBackDwell() {
        backDwellTask?.cancel()
        backDwellTask = nil
        if case .drillDownBack = activeDwell?.target {
            activeDwell = nil
        }
    }

    public func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
        currentDwellIndex = nil
        if case .mainSlice = activeDwell?.target {
            activeDwell = nil
        }
    }

    /// Synchronously prepares the radial menu in its collapsed pre-entrance state without animation.
    public func prepareEntrance() {
        presentationGeneration &+= 1
        let generation = presentationGeneration
        pendingEntranceGeneration = generation

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.visualPhase = .entering
        }
    }

    /// Advances `visualPhase` to `.interactive` on the next common-mode run-loop tick so SwiftUI animates entrance.
    public func startEntranceAnimation() {
        let generation = presentationGeneration
        pendingEntranceGeneration = generation

        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.presentationGeneration == generation,
                      self.pendingEntranceGeneration == generation,
                      self.visualPhase == .entering else {
                    return
                }
                self.pendingEntranceGeneration = nil
                self.visualPhase = .interactive
            }
        }
    }

    public func resetState() {
        cancelPaginationDwell()
        cancelBackDwell()
        cancelDwell()
        activeDwell = nil
        pendingEntranceGeneration = nil
        backDwellArmed = false
        paginationDwellArmed = true
        visualPhase = .interactive
        navigationLevel = .main
        hoveredIndex = nil
        hoveredSubIndex = nil
    }
}
