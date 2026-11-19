import Foundation
import CoreGraphics
import SwiftUI

/// Observable view model managing hover, triple dwell timers, pagination, and multi-layer navigation for the lemon radial menu.
@MainActor
public final class LemonRadialViewModel: ObservableObject, Sendable {
    @Published public var hoveredIndex: Int? = nil
    @Published public var navigationLevel: RadialNavigationLevel = .main
    @Published public var hoveredSubIndex: Int? = nil
    @Published public var radialStyle: RadialMenuStyle = .concentric

    // MARK: - 1. Main Layer Dwell Timer (1.0s)
    private var dwellTask: Task<Void, Never>? = nil
    private var currentDwellIndex: Int? = nil
    public let dwellDuration: TimeInterval

    // MARK: - 2. Back Slice Dwell Timer (0.5s) with Initial Overlap Guard
    private var backDwellTask: Task<Void, Never>? = nil
    public var backDwellDuration: TimeInterval = 0.5
    public private(set) var backDwellArmed: Bool = false // Disarmed initially to guard against overlap!

    // MARK: - 3. Pagination Dwell Timer (0.5s) with Anti-Repeat Debounce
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

    /// Handles cursor movement updates across main and sub-layers.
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

    // MARK: - Legacy Hover Support (Backward Compatibility)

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

    // MARK: - Main Layer Hover & Dwell Timer (1.0s)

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

        // Dwell Timer management
        if let idx = newIndex, idx < items.count {
            let item = items[idx]
            let (options, totalPages) = subOptionsProvider.subOptions(for: item, sourceURLs: sourceURLs, pageIndex: 0, pageSize: 4)

            if !options.isEmpty {
                // If cursor shifted to a different slice with sub-options, restart timer
                if currentDwellIndex != idx {
                    cancelDwell()
                    currentDwellIndex = idx
                    dwellTask = Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        do {
                            let durationNanos = UInt64(self.dwellDuration * 1_000_000_000)
                            try await Task.sleep(nanoseconds: durationNanos)
                            guard !Task.isCancelled else { return }

                            // Dwell triggered!
                            SoundFeedback.shared.playHoverSound()
                            self.activateSubLayer(
                                parentIndex: idx,
                                parentItem: item,
                                options: options,
                                pageIndex: 0,
                                totalPages: totalPages
                            )
                        } catch {
                            // Cancelled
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

    // MARK: - Concentric Hover (Style A) with Pagination Dwell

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

        // 1. Point in outer concentric ring?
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

            // Check for Pagination Dwell on Outer Ring
            let action = subOptions[subIdx].action
            handlePaginationDwell(
                action: action,
                parentIndex: parentIndex,
                parentItem: parentItem,
                sourceURLs: sourceURLs
            )
            return
        }

        // Exited outer ring
        cancelPaginationDwell()
        paginationDwellArmed = true

        // 2. Point in inner ring?
        let innerIdx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: parentTotalCount)
        if innerIdx == parentIndex {
            // Still in parent slice, keep outer ring open
            hoveredSubIndex = nil
        } else if innerIdx != nil {
            // Moved to a different inner slice: exit sub-layer and switch focus
            navigationLevel = .main
            hoveredSubIndex = nil
            cancelDwell()
            handleMainLayerHover(at: location, center: center, geometry: geometry, items: items, sourceURLs: sourceURLs)
        } else if distance > (RadialMenuGeometry.defaultConcentricOuterRadius + 24.0) {
            // Far outside: dismiss outer ring
            navigationLevel = .main
            hoveredIndex = nil
            hoveredSubIndex = nil
            cancelDwell()
        }
    }

    // MARK: - Drill-Down Hover (Style B) with Back & Pagination Dwell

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
        // Drill-down has subOptions + 1 dedicated "Back" slice at the end
        let totalCount = subOptions.count + 1
        let backSliceIndex = subOptions.count
        let sliceIdx = geometry.hoveredSliceIndex(at: location, center: center, sliceCount: totalCount)

        if sliceIdx != hoveredSubIndex {
            hoveredSubIndex = sliceIdx
            if sliceIdx != nil {
                SoundFeedback.shared.playHoverSound()
            }
        }

        // --- Back Slice Handling with Initial Overlap Guard ---
        if sliceIdx == backSliceIndex {
            // Cancel any pagination dwell
            cancelPaginationDwell()
            paginationDwellArmed = true

            // Only start back dwell if ARMED (not initially overlapping from layer 1)
            if backDwellArmed {
                if backDwellTask == nil {
                    backDwellTask = Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        do {
                            let durationNanos = UInt64(self.backDwellDuration * 1_000_000_000)
                            try await Task.sleep(nanoseconds: durationNanos)
                            guard !Task.isCancelled else { return }

                            // 0.5s elapsed on Back Slice -> Return to Main Wheel!
                            self.navigateBackToMain()
                        } catch {
                            // Cancelled
                        }
                    }
                }
            }
            return
        } else {
            // Cursor is NOT on Back slice -> Cancel timer and RE-ARM!
            cancelBackDwell()
            backDwellArmed = true
        }

        // --- Sub-slice Actions & Pagination Dwell Handling ---
        if let idx = sliceIdx, idx < subOptions.count {
            let action = subOptions[idx].action
            handlePaginationDwell(
                action: action,
                parentIndex: parentIndex,
                parentItem: parentItem,
                sourceURLs: sourceURLs
            )
        } else {
            // Cursor is in Center Hub or Outside -> Cancel pagination timer and re-arm
            cancelPaginationDwell()
            paginationDwellArmed = true
        }
    }

    // MARK: - Common Pagination Dwell Logic with Anti-Repeat Debounce

    private func handlePaginationDwell(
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

        // If action changed between prev and next, restart timer
        if activePaginationAction != action {
            cancelPaginationDwell()
            paginationDwellArmed = true
        }

        guard paginationDwellArmed else { return }

        if paginationDwellTask == nil {
            activePaginationAction = action
            let delta = (action == .nextPage) ? 1 : -1

            paginationDwellTask = Task { @MainActor [weak self] in
                guard let self = self else { return }
                do {
                    let durationNanos = UInt64(self.paginationDwellDuration * 1_000_000_000)
                    try await Task.sleep(nanoseconds: durationNanos)
                    guard !Task.isCancelled else { return }

                    // Dwell 0.5s complete -> Change Page!
                    self.changePage(delta: delta, parentIndex: parentIndex, parentItem: parentItem, sourceURLs: sourceURLs)
                    // Anti-repeat debounce: disarm until cursor leaves slice
                    self.paginationDwellArmed = false
                    self.paginationDwellTask = nil
                } catch {
                    // Cancelled
                }
            }
        }
    }

    // MARK: - Pagination Actions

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
        cancelBackDwell()
        cancelPaginationDwell()
        SoundFeedback.shared.playHoverSound()
    }

    // MARK: - Layer State Transitions

    public func activateSubLayer(
        parentIndex: Int,
        parentItem: LemonSliceItem,
        options: [SubSliceOption],
        pageIndex: Int,
        totalPages: Int
    ) {
        self.navigationLevel = .subLayer(
            parentIndex: parentIndex,
            parentItem: parentItem,
            subOptions: options,
            pageIndex: pageIndex,
            totalPages: totalPages
        )
        self.hoveredSubIndex = nil
        // Initial Overlap Guard: Disarm Back Dwell until cursor moves away
        self.backDwellArmed = false
        self.paginationDwellArmed = true
        cancelBackDwell()
        cancelPaginationDwell()
        self.onDwellTriggered?(parentIndex)
    }

    /// Convenience overload maintaining backward compatibility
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
    }

    public func cancelBackDwell() {
        backDwellTask?.cancel()
        backDwellTask = nil
    }

    public func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
        currentDwellIndex = nil
    }

    public func resetState() {
        cancelPaginationDwell()
        cancelBackDwell()
        cancelDwell()
        backDwellArmed = false
        paginationDwellArmed = true
        navigationLevel = .main
        hoveredIndex = nil
        hoveredSubIndex = nil
    }
}
