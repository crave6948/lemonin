import AppKit
import Foundation

@MainActor
public final class FloatingOverlayPanel: NSPanel {
    
    public init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 380, height: 380)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.ignoresMouseEvents = false
        self.isReleasedWhenClosed = false
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private var presentationSessionID: Int = 0
    private var isDismissing: Bool = false
    private var pendingDismissTask: Task<Void, Never>? = nil
    private var pendingDismissCompletions: [@MainActor @Sendable () -> Void] = []

    @discardableResult
    public func present(at screenPoint: CGPoint, fadeIn: Bool = true) -> CGPoint {
        pendingDismissTask?.cancel()
        pendingDismissTask = nil
        presentationSessionID += 1
        isDismissing = false
        pendingDismissCompletions.removeAll()
        ignoresMouseEvents = false
        let panelWidth = frame.width
        let panelHeight = frame.height

        var originX = screenPoint.x - (panelWidth / 2.0)
        var originY = screenPoint.y - (panelHeight / 2.0)

        let targetScreen = NSScreen.screens.first(where: { NSPointInRect(screenPoint, $0.frame) }) ?? NSScreen.main
        if let screen = targetScreen {
            let visible = screen.visibleFrame
            originX = max(visible.minX, min(originX, visible.maxX - panelWidth))
            originY = max(visible.minY, min(originY, visible.maxY - panelHeight))
        }

        setFrameOrigin(NSPoint(x: originX, y: originY))

        if fadeIn {
            alphaValue = 0.0
            orderFrontRegardless()
            let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.09 : 0.15
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1.0
            }
        } else {
            alphaValue = 1.0
            orderFrontRegardless()
        }

        return CGPoint(x: originX + (panelWidth / 2.0), y: originY + (panelHeight / 2.0))
    }

    /// Orders out the panel after waiting `delay` seconds so SwiftUI exit animations complete cleanly.
    public func dismiss(
        after delay: TimeInterval,
        fadePanelAlpha: Bool = false,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
        guard isVisible else {
            pendingDismissTask?.cancel()
            pendingDismissTask = nil
            isDismissing = false
            pendingDismissCompletions.removeAll()
            ignoresMouseEvents = false
            orderOut(nil)
            alphaValue = 1.0
            completion?()
            return
        }

        guard delay > 0 else {
            dismiss(animated: false, completion: completion)
            return
        }

        if let completion {
            pendingDismissCompletions.append(completion)
        }
        ignoresMouseEvents = true

        // Coalesce duplicate animated dismiss calls while an exit is already in flight for this session.
        guard !isDismissing else { return }

        isDismissing = true
        let currentSession = presentationSessionID

        if fadePanelAlpha {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = delay
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().alphaValue = 0.0
            }
        } else {
            alphaValue = 1.0
        }

        let nanos = UInt64(max(0.0, delay) * 1_000_000_000)
        pendingDismissTask = Task { @MainActor [weak self] in
            if nanos > 0 {
                try? await Task.sleep(nanoseconds: nanos)
            }
            guard !Task.isCancelled, let self, self.presentationSessionID == currentSession else {
                return
            }
            self.pendingDismissTask = nil
            self.isDismissing = false
            self.orderOut(nil)
            self.alphaValue = 1.0
            self.ignoresMouseEvents = false
            let completions = self.pendingDismissCompletions
            self.pendingDismissCompletions.removeAll()
            for block in completions {
                block()
            }
        }
    }

    public func dismiss(animated: Bool = true, completion: (@MainActor @Sendable () -> Void)? = nil) {
        if animated {
            dismiss(after: 0.12, fadePanelAlpha: true, completion: completion)
        } else {
            pendingDismissTask?.cancel()
            pendingDismissTask = nil
            presentationSessionID += 1
            isDismissing = false
            ignoresMouseEvents = false
            let completions = pendingDismissCompletions
            pendingDismissCompletions.removeAll()
            orderOut(nil)
            alphaValue = 1.0
            for block in completions {
                block()
            }
            completion?()
        }
    }
}
