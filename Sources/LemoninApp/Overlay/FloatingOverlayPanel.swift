import AppKit
import Foundation

/// Borderless, transparent, non-activating floating panel positioned at the cursor for the lemon radial menu.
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

    /// Positions and presents the panel centered at `screenPoint` using a subtle fade-in animation.
    /// Returns the clamped center point of the window in screen coordinates.
    @discardableResult
    public func present(at screenPoint: CGPoint) -> CGPoint {
        presentationSessionID += 1
        let panelWidth = frame.width
        let panelHeight = frame.height

        var originX = screenPoint.x - (panelWidth / 2.0)
        var originY = screenPoint.y - (panelHeight / 2.0)

        // Find containing or main screen and clamp to visible bounds
        let targetScreen = NSScreen.screens.first(where: { NSPointInRect(screenPoint, $0.frame) }) ?? NSScreen.main
        if let screen = targetScreen {
            let visible = screen.visibleFrame
            originX = max(visible.minX, min(originX, visible.maxX - panelWidth))
            originY = max(visible.minY, min(originY, visible.maxY - panelHeight))
        }

        setFrameOrigin(NSPoint(x: originX, y: originY))
        alphaValue = 0.0
        orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1.0
        }

        return CGPoint(x: originX + (panelWidth / 2.0), y: originY + (panelHeight / 2.0))
    }

    /// Dismisses the panel with a fade-out animation and orders it out.
    public func dismiss(animated: Bool = true, completion: (() -> Void)? = nil) {
        guard isVisible else {
            orderOut(nil)
            completion?()
            return
        }

        let currentSession = presentationSessionID

        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self, self.presentationSessionID == currentSession else {
                        completion?()
                        return
                    }
                    self.orderOut(nil)
                    self.alphaValue = 1.0
                    completion?()
                }
            })
        } else {
            orderOut(nil)
            alphaValue = 1.0
            completion?()
        }
    }
}
