import AppKit
import Foundation

@MainActor
public final class DragTargetView: NSView {
    public let hostView: LemonRadialHostView
    public private(set) var items: [LemonSliceItem] = []
    public var geometry: RadialMenuGeometry = RadialMenuGeometry()
    private var activeSourceURLs: [URL] = []
    private var activePayload: DragPayload? = nil

    public override var isFlipped: Bool { true }

    public var onDropPayloadItem: ((DragPayload, LemonSliceItem) -> Void)?

    public var onDropPayloadSubOption: ((DragPayload, SubSliceOption) -> Void)?

    public var onDropItem: (([URL], LemonSliceItem) -> Void)?

    public var onDropSubOption: (([URL], SubSliceOption) -> Void)?

    public var onDrop: (([URL], TargetFormat) -> Void)?

    public var slices: [TargetFormat] {
        items.compactMap {
            if case .format(let fmt) = $0 { return fmt }
            return nil
        }
    }

    public var onCancel: (() -> Void)?

    public static func preferredDragOperation(for sourceMask: NSDragOperation) -> NSDragOperation {
        if sourceMask.contains(.copy) {
            return .copy
        }
        if sourceMask.contains(.generic) {
            return .generic
        }
        return []
    }

    public override init(frame frameRect: NSRect) {
        self.items = []
        self.geometry = RadialMenuGeometry()
        self.hostView = LemonRadialHostView(
            items: [],
            sourceURL: nil,
            geometry: RadialMenuGeometry()
        )
        super.init(frame: frameRect)
        setupView()
    }

    public convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 380, height: 380))
    }

    public init(
        frame frameRect: NSRect = NSRect(x: 0, y: 0, width: 380, height: 380),
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry()
    ) {
        self.items = items
        self.geometry = geometry
        self.hostView = LemonRadialHostView(
            items: items,
            sourceURL: sourceURL,
            geometry: geometry
        )
        super.init(frame: frameRect)
        setupView()
    }

    public convenience init(
        frame frameRect: NSRect = NSRect(x: 0, y: 0, width: 380, height: 380),
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        geometry: RadialMenuGeometry = RadialMenuGeometry()
    ) {
        self.init(
            frame: frameRect,
            items: slices.map { .format($0) },
            sourceURL: sourceURL,
            geometry: geometry
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        hostView.frame = bounds
        hostView.autoresizingMask = [.width, .height]
        addSubview(hostView)

        registerForDraggedTypes([.fileURL, .URL, .string])
    }

    public func configure(
        items: [LemonSliceItem],
        payload: DragPayload,
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onDropItem: ((DragPayload, LemonSliceItem) -> Void)? = nil,
        onDropSubOption: ((DragPayload, SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.items = items
        self.geometry = geometry
        self.onDropPayloadItem = onDropItem
        self.onDropPayloadSubOption = onDropSubOption
        self.onDropItem = nil
        self.onDropSubOption = nil
        self.onDrop = nil
        self.onCancel = onCancel

        let validatedPayload: DragPayload?
        let validURLs: [URL]
        let sourceText: String?

        switch payload {
        case .files(let urls):
            let filtered = DragSessionStateMachine.filterConvertibleFileURLs(urls)
            validURLs = filtered
            sourceText = nil
            validatedPayload = filtered.isEmpty ? nil : .files(filtered)
        case .text(let rawText):
            validURLs = []
            if rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceText = nil
                validatedPayload = nil
            } else {
                sourceText = rawText
                validatedPayload = .text(rawText)
            }
        case .url(let webURL):
            validURLs = []
            if WebURLClassifier.isValidWebURL(webURL) {
                sourceText = webURL.host ?? webURL.absoluteString
                validatedPayload = .url(webURL)
            } else {
                sourceText = nil
                validatedPayload = nil
            }
        }

        self.activePayload = validatedPayload
        self.activeSourceURLs = validURLs

        hostView.configure(
            items: items,
            sourceURL: validURLs.first,
            sourceURLs: validURLs,
            sourceText: sourceText,
            geometry: geometry,
            onSelectItem: { [weak self] item in
                guard let self, let active = self.activePayload else { return }
                self.dispatchDropItem(item, payload: active)
            },
            onSelectSubOption: { [weak self] subOption in
                guard let self, let active = self.activePayload else { return }
                self.dispatchDropSubOption(subOption, payload: active)
            },
            onCancel: { [weak self] in
                self?.onCancel?()
            }
        )
    }

    public func configure(
        items: [LemonSliceItem],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onDropItem: (([URL], LemonSliceItem) -> Void)? = nil,
        onDropSubOption: (([URL], SubSliceOption) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.items = items
        self.geometry = geometry
        self.onDropPayloadItem = nil
        self.onDropPayloadSubOption = nil
        self.onDropItem = onDropItem
        self.onDropSubOption = onDropSubOption
        self.onCancel = onCancel

        let effectiveURLs = !sourceURLs.isEmpty ? sourceURLs : (sourceURL != nil ? [sourceURL!] : [])
        let validURLs = DragSessionStateMachine.filterConvertibleFileURLs(effectiveURLs)
        self.activeSourceURLs = validURLs
        self.activePayload = validURLs.isEmpty ? nil : .files(validURLs)
        let primaryURL = validURLs.first

        hostView.configure(
            items: items,
            sourceURL: primaryURL,
            sourceURLs: validURLs,
            sourceText: nil,
            geometry: geometry,
            onSelectItem: { [weak self] item in
                if !validURLs.isEmpty {
                    self?.dispatchDropItem(item, payload: .files(validURLs))
                }
            },
            onSelectSubOption: { [weak self] subOption in
                if !validURLs.isEmpty {
                    self?.dispatchDropSubOption(subOption, payload: .files(validURLs))
                }
            },
            onCancel: { [weak self] in
                self?.onCancel?()
            }
        )
    }

    public func configure(
        slices: [TargetFormat],
        sourceURL: URL? = nil,
        sourceURLs: [URL] = [],
        geometry: RadialMenuGeometry = RadialMenuGeometry(),
        onDrop: (([URL], TargetFormat) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.onDrop = onDrop
        configure(
            items: slices.map { .format($0) },
            sourceURL: sourceURL,
            sourceURLs: sourceURLs,
            geometry: geometry,
            onDropItem: { [weak self] droppedURLs, item in
                if case .format(let fmt) = item {
                    self?.onDrop?(droppedURLs, fmt)
                }
            },
            onDropSubOption: nil,
            onCancel: onCancel
        )
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return updateHoverState(for: sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return updateHoverState(for: sender)
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        hostView.viewModel.cancelDwell()
        hostView.viewModel.clearHover()
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        switch hostView.viewModel.navigationLevel {
        case .main:
            return hostView.viewModel.hoveredIndex != nil
        case .subLayer:
            return hostView.viewModel.hoveredSubIndex != nil
                || (hostView.viewModel.radialStyle == .concentric && hostView.viewModel.hoveredIndex != nil)
        }
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let payload = resolveDraggedPayload(from: sender.draggingPasteboard) else {
            onCancel?()
            hostView.viewModel.clearHover()
            return false
        }

        let visibleItems = LemonRadialViewModel.paginatedMainItems(
            from: items,
            pageIndex: hostView.viewModel.mainPageIndex
        ).items

        switch hostView.viewModel.navigationLevel {
        case .main:
            if let hovered = hostView.viewModel.hoveredIndex, hovered >= 0, hovered < visibleItems.count {
                let item = visibleItems[hovered]
                if item.isPaginationControl {
                    onCancel?()
                    hostView.viewModel.clearHover()
                    return false
                }
                dispatchDropItem(item, payload: payload)
                hostView.viewModel.clearHover()
                return true
            } else {
                onCancel?()
                hostView.viewModel.clearHover()
                return false
            }

        case .subLayer(_, _, let subOptions, _, _):
            if hostView.viewModel.radialStyle == .concentric {
                if let subIdx = hostView.viewModel.hoveredSubIndex, subIdx < subOptions.count {
                    let subOption = subOptions[subIdx]
                    if subOption.action == .previousPage || subOption.action == .nextPage {
                        onCancel?()
                        hostView.viewModel.clearHover()
                        return false
                    }
                    dispatchDropSubOption(subOption, payload: payload)
                    hostView.viewModel.clearHover()
                    return true
                } else if let hovered = hostView.viewModel.hoveredIndex, hovered >= 0, hovered < visibleItems.count {
                    let item = visibleItems[hovered]
                    if item.isPaginationControl {
                        onCancel?()
                        hostView.viewModel.clearHover()
                        return false
                    }
                    dispatchDropItem(item, payload: payload)
                    hostView.viewModel.clearHover()
                    return true
                } else {
                    onCancel?()
                    hostView.viewModel.clearHover()
                    return false
                }
            } else {
                if let subIdx = hostView.viewModel.hoveredSubIndex {
                    if subIdx == subOptions.count {
                        onCancel?()
                        hostView.viewModel.clearHover()
                        return false
                    } else if subIdx < subOptions.count {
                        let subOption = subOptions[subIdx]
                        if subOption.action == .previousPage || subOption.action == .nextPage {
                            onCancel?()
                            hostView.viewModel.clearHover()
                            return false
                        }
                        dispatchDropSubOption(subOption, payload: payload)
                        hostView.viewModel.clearHover()
                        return true
                    }
                }
                onCancel?()
                hostView.viewModel.clearHover()
                return false
            }
        }
    }

    public override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        hostView.viewModel.clearHover()
    }

    private func dispatchDropItem(_ item: LemonSliceItem, payload: DragPayload) {
        onDropPayloadItem?(payload, item)
        if case .files(let urls) = payload {
            onDropItem?(urls, item)
            if case .format(let fmt) = item {
                onDrop?(urls, fmt)
            }
        }
    }

    private func dispatchDropSubOption(_ subOption: SubSliceOption, payload: DragPayload) {
        onDropPayloadSubOption?(payload, subOption)
        if case .files(let urls) = payload {
            onDropSubOption?(urls, subOption)
        }
    }

    private func resolveDraggedPayload(from pasteboard: NSPasteboard) -> DragPayload? {
        let (pasteboardPayload, hasRejectedContent) = DragSessionStateMachine.readDragPayload(from: pasteboard)
        if let pasteboardPayload {
            return pasteboardPayload
        }

        if hasRejectedContent {
            return nil
        }

        if let activePayload {
            switch activePayload {
            case .files(let urls):
                let valid = DragSessionStateMachine.filterConvertibleFileURLs(urls)
                return valid.isEmpty ? nil : .files(valid)
            case .text(let rawText):
                return rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .text(rawText)
            case .url(let webURL):
                return WebURLClassifier.isValidWebURL(webURL) ? .url(webURL) : nil
            }
        }

        let fallbackURLs = DragSessionStateMachine.filterConvertibleFileURLs(activeSourceURLs)
        return fallbackURLs.isEmpty ? nil : .files(fallbackURLs)
    }

    private func updateHoverState(for sender: NSDraggingInfo) -> NSDragOperation {
        guard let payload = resolveDraggedPayload(from: sender.draggingPasteboard) else {
            hostView.viewModel.cancelDwell()
            hostView.viewModel.clearHover()
            return []
        }

        let urls: [URL]
        if case .files(let fileURLs) = payload {
            urls = fileURLs
        } else {
            urls = []
        }

        let localPoint = convert(sender.draggingLocation, from: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        hostView.viewModel.updateCursor(
            at: localPoint,
            center: center,
            geometry: geometry,
            items: items,
            sourceURLs: urls
        )

        let dragOp = Self.preferredDragOperation(for: sender.draggingSourceOperationMask)
        switch hostView.viewModel.navigationLevel {
        case .main:
            if hostView.viewModel.hoveredIndex != nil {
                return dragOp
            }
        case .subLayer:
            if hostView.viewModel.hoveredSubIndex != nil
                || (hostView.viewModel.radialStyle == .concentric && hostView.viewModel.hoveredIndex != nil) {
                return dragOp
            }
        }
        return []
    }
}
