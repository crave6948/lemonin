import AppKit
import Foundation
import CoreGraphics
import SwiftUI

/// Visual presentation lifecycle phase for animating entrance/exit without disturbing hit-testing.
public enum OverlayVisualPhase: Equatable, Sendable {
    case entering
    case interactive
    case exitingDrop(label: String)
    case cancellingExplicit
    case dismissingQuiet

    public var isExiting: Bool {
        switch self {
        case .exitingDrop, .cancellingExplicit, .dismissingQuiet:
            return true
        case .entering, .interactive:
            return false
        }
    }
}

/// Frozen navigation and hover snapshot preserved while `X8` exit animations play out.
public struct OverlayExitSnapshot: Equatable, Sendable {
    public let navigationLevel: RadialNavigationLevel
    public let radialStyle: RadialMenuStyle
    public let hoveredIndex: Int?
    public let hoveredSubIndex: Int?

    public init(
        navigationLevel: RadialNavigationLevel,
        radialStyle: RadialMenuStyle,
        hoveredIndex: Int?,
        hoveredSubIndex: Int?
    ) {
        self.navigationLevel = navigationLevel
        self.radialStyle = radialStyle
        self.hoveredIndex = hoveredIndex
        self.hoveredSubIndex = hoveredSubIndex
    }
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

@MainActor
public final class LemonRadialViewModel: ObservableObject, Sendable {
    public nonisolated static let maxSinglePageMainSlices = 8
    public nonisolated static let mainPageSize = 6

    /// Splits main-layer items into pages when exceeding `maxSinglePageMainSlices`,
    /// inserting `.previousPage` / `.nextPage` navigation slices matching sub-layer pagination.
    public nonisolated static func paginatedMainItems(
        from allItems: [LemonSliceItem],
        pageIndex: Int
    ) -> (items: [LemonSliceItem], totalPages: Int) {
        guard allItems.count > maxSinglePageMainSlices else {
            return (items: allItems, totalPages: 1)
        }
        let totalPages = max(1, Int(ceil(Double(allItems.count) / Double(mainPageSize))))
        let safePage = min(max(0, pageIndex), totalPages - 1)
        let startIndex = safePage * mainPageSize
        let endIndex = min(startIndex + mainPageSize, allItems.count)

        var result: [LemonSliceItem] = []
        if safePage > 0 {
            result.append(.previousPage)
        }
        result.append(contentsOf: allItems[startIndex..<endIndex])
        if safePage < totalPages - 1 {
            result.append(.nextPage)
        }
        return (items: result, totalPages: totalPages)
    }

    @Published public var hoveredIndex: Int? = nil
    @Published public var mainPageIndex: Int = 0
    @Published public var navigationLevel: RadialNavigationLevel = .main
    @Published public var hoveredSubIndex: Int? = nil
    @Published public var radialStyle: RadialMenuStyle = .concentric
    @Published public private(set) var visualPhase: OverlayVisualPhase = .interactive
    @Published public private(set) var presentationGeneration: UInt64 = 0
    @Published public private(set) var activeDwell: ActiveDwellState? = nil
    @Published public private(set) var exitSnapshot: OverlayExitSnapshot? = nil
    @Published public private(set) var exitProgress: Double = 0.0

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
    private var mainPaginationDwellTask: Task<Void, Never>? = nil
    private var activeMainPaginationItem: LemonSliceItem? = nil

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
        guard !visualPhase.isExiting else { return }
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
            let visibleItems = Self.paginatedMainItems(from: items, pageIndex: mainPageIndex).items
            if radialStyle == .concentric {
                handleConcentricHover(
                    at: location,
                    center: center,
                    geometry: geometry,
                    parentIndex: parentIndex,
                    parentTotalCount: visibleItems.count,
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
        guard !visualPhase.isExiting else { return }
        let newIndex = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: sliceCount)
        if newIndex != hoveredIndex {
            if newIndex != nil {
                SoundFeedback.shared.playHoverSound()
            }
            hoveredIndex = newIndex
        }
    }

    public func clearHover() {
        guard !visualPhase.isExiting else {
            cancelMainPaginationDwell()
            cancelPaginationDwell()
            cancelBackDwell()
            cancelDwell()
            activeDwell = nil
            return
        }
        resetState()
    }

    private func handleMainLayerHover(
        at location: CGPoint,
        center: CGPoint,
        geometry: RadialMenuGeometry,
        items: [LemonSliceItem],
        sourceURLs: [URL]
    ) {
        let visibleItems = Self.paginatedMainItems(from: items, pageIndex: mainPageIndex).items
        let newIndex = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: visibleItems.count)

        if newIndex != hoveredIndex {
            hoveredIndex = newIndex
            if newIndex != nil {
                SoundFeedback.shared.playHoverSound()
            }
        }

        if let idx = newIndex, idx < visibleItems.count {
            let item = visibleItems[idx]
            if item.isPaginationControl {
                cancelDwell()
                handleMainPaginationDwell(sliceIndex: idx, item: item, totalItemsCount: items.count)
                return
            }

            cancelMainPaginationDwell()
            paginationDwellArmed = true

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
            cancelMainPaginationDwell()
            paginationDwellArmed = true
            cancelDwell()
        }
    }

    private func handleMainPaginationDwell(sliceIndex: Int, item: LemonSliceItem, totalItemsCount: Int) {
        guard item.isPaginationControl else { return }
        guard paginationDwellArmed else { return }
        if activeMainPaginationItem != item {
            cancelMainPaginationDwell()
            activeMainPaginationItem = item
        }
        if mainPaginationDwellTask == nil {
            let delta = (item == .nextPage) ? 1 : -1
            activeDwell = ActiveDwellState(
                target: .mainSlice(index: sliceIndex),
                startUptime: ProcessInfo.processInfo.systemUptime,
                duration: paginationDwellDuration
            )
            mainPaginationDwellTask = Task { @MainActor [weak self] in
                guard let self = self else { return }
                do {
                    let durationNanos = UInt64(self.paginationDwellDuration * 1_000_000_000)
                    try await Task.sleep(nanoseconds: durationNanos)
                    guard !Task.isCancelled else { return }

                    self.changeMainPage(delta: delta, totalItemsCount: totalItemsCount)
                } catch {
                }
            }
        }
    }

    public func changeMainPage(delta: Int, totalItemsCount: Int) {
        let totalPages = totalItemsCount <= Self.maxSinglePageMainSlices
            ? 1
            : max(1, Int(ceil(Double(totalItemsCount) / Double(Self.mainPageSize))))
        let newPage = mainPageIndex + delta
        guard newPage >= 0 && newPage < totalPages else { return }

        mainPageIndex = newPage
        navigationLevel = .main
        hoveredIndex = nil
        hoveredSubIndex = nil
        backDwellArmed = false
        paginationDwellArmed = false
        cancelMainPaginationDwell()
        cancelPaginationDwell()
        cancelBackDwell()
        cancelDwell()
        activeDwell = nil
        SoundFeedback.shared.playHoverSound()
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
        cancelMainPaginationDwell()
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

    public func cancelMainPaginationDwell() {
        mainPaginationDwellTask?.cancel()
        mainPaginationDwellTask = nil
        if activeMainPaginationItem != nil {
            activeMainPaginationItem = nil
            if case .mainSlice = activeDwell?.target {
                activeDwell = nil
            }
        }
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
        if currentDwellIndex != nil {
            currentDwellIndex = nil
            if case .mainSlice = activeDwell?.target {
                activeDwell = nil
            }
        }
    }

    /// Returns the total animation duration (in seconds) for the requested exit phase.
    public func exitDuration(for phase: OverlayVisualPhase) -> TimeInterval {
        if isReduceMotionEnabled {
            switch phase {
            case .exitingDrop, .cancellingExplicit:
                return 0.24
            case .dismissingQuiet:
                return 0.09
            case .entering, .interactive:
                return 0.0
            }
        }

        switch phase {
        case .exitingDrop:
            return 0.34
        case .cancellingExplicit:
            return 0.18
        case .dismissingQuiet:
            return 0.12
        case .entering, .interactive:
            return 0.0
        }
    }

    /// Captures the active visual state, enters an `X8` exit phase, and drives `exitProgress` from `0` to `1`.
    @discardableResult
    public func beginExit(_ phase: OverlayVisualPhase) -> TimeInterval {
        guard phase.isExiting else { return 0.0 }

        cancelMainPaginationDwell()
        cancelPaginationDwell()
        cancelBackDwell()
        cancelDwell()
        activeDwell = nil
        pendingEntranceGeneration = nil

        if !visualPhase.isExiting {
            exitSnapshot = OverlayExitSnapshot(
                navigationLevel: navigationLevel,
                radialStyle: radialStyle,
                hoveredIndex: hoveredIndex,
                hoveredSubIndex: hoveredSubIndex
            )
        }

        presentationGeneration &+= 1
        let generation = presentationGeneration
        let duration = exitDuration(for: phase)

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            self.visualPhase = phase
            self.exitProgress = 0.0
        }

        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.presentationGeneration == generation,
                      self.visualPhase == phase else {
                    return
                }
                withAnimation(.linear(duration: duration)) {
                    self.exitProgress = 1.0
                }
            }
        }

        return duration
    }

    /// Synchronously prepares the radial menu in its collapsed pre-entrance state without animation.
    public func prepareEntrance() {
        presentationGeneration &+= 1
        let generation = presentationGeneration
        pendingEntranceGeneration = generation

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.exitSnapshot = nil
            self.exitProgress = 0.0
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
        cancelMainPaginationDwell()
        cancelPaginationDwell()
        cancelBackDwell()
        cancelDwell()
        activeDwell = nil
        pendingEntranceGeneration = nil
        backDwellArmed = false
        paginationDwellArmed = true
        exitSnapshot = nil
        exitProgress = 0.0
        visualPhase = .interactive
        mainPageIndex = 0
        navigationLevel = .main
        hoveredIndex = nil
        hoveredSubIndex = nil
    }
}
