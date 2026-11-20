import AppKit
import SwiftUI

/// AppKit hosting view that wraps `LemonRadialView` for embedding in macOS overlay windows and panels.
public final class LemonRadialHostView: NSHostingView<LemonRadialView> {
    public let viewModel: LemonRadialViewModel

    // MARK: - LemonSliceItem Initializers

    public convenience init(
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        sourceText: String? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onSelectItem: ((LemonSliceItem) -> Void)? = nil,
        onSelectSubOption: ((SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            items: items,
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            sourceText: sourceText,
            geometry: geometry,
            viewModel: LemonRadialViewModel(),
            onSelectItem: onSelectItem,
            onSelectSubOption: onSelectSubOption,
            onCancel: onCancel
        )
    }

    public init(
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        sourceText: String? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        viewModel: LemonRadialViewModel,
        onSelectItem: ((LemonSliceItem) -> Void)? = nil,
        onSelectSubOption: ((SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        let radialView = LemonRadialView(
            items: items,
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            sourceText: sourceText,
            geometry: geometry,
            viewModel: viewModel,
            onSelectItem: onSelectItem,
            onSelectSubOption: onSelectSubOption,
            onCancel: onCancel
        )
        super.init(rootView: radialView)
    }

    // MARK: - Legacy TargetFormat Initializers (Backward Compatibility)

    public convenience init(
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onSelect: ((TargetFormat) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            slices: slices,
            sourceURL: sourceURL,
            geometry: geometry,
            viewModel: LemonRadialViewModel(),
            onSelect: onSelect,
            onCancel: onCancel
        )
    }

    public init(
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        viewModel: LemonRadialViewModel,
        onSelect: ((TargetFormat) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        let radialView = LemonRadialView(
            slices: slices,
            sourceURL: sourceURL,
            geometry: geometry,
            viewModel: viewModel,
            onSelect: onSelect,
            onCancel: onCancel
        )
        super.init(rootView: radialView)
    }

    // MARK: - Configuration Methods

    public func configure(
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        sourceText: String? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onSelectItem: ((LemonSliceItem) -> Void)? = nil,
        onSelectSubOption: ((SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.rootView = LemonRadialView(
            items: items,
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            sourceText: sourceText,
            geometry: geometry,
            viewModel: self.viewModel,
            onSelectItem: onSelectItem,
            onSelectSubOption: onSelectSubOption,
            onCancel: onCancel
        )
    }

    public func configure(
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onSelect: ((TargetFormat) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.rootView = LemonRadialView(
            slices: slices,
            sourceURL: sourceURL,
            geometry: geometry,
            viewModel: self.viewModel,
            onSelect: onSelect,
            onCancel: onCancel
        )
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @MainActor required init(rootView: LemonRadialView) {
        self.viewModel = rootView.viewModel
        super.init(rootView: rootView)
    }
}
