import AppKit
import SwiftUI

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class DesktopWidgetPanel: NSPanel {
    private static let originXKey = "TokenMeter.widgetOriginX"
    private static let originYKey = "TokenMeter.widgetOriginY"

    init(rootView: some View, floatAboveWindows: Bool) {
        let initialRect = NSRect(x: 0, y: 0, width: 352, height: 350)
        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovable = true
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        self.applyFloatMode(floatAboveWindows)

        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.autoresizingMask = [.width, .height]
        self.contentView = hosting
        let fitting = hosting.fittingSize
        if fitting.width > 0 && fitting.height > 0 {
            self.setContentSize(NSSize(width: 352, height: fitting.height))
        }

        restoreOrDefaultPosition()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidMoveNotification),
            name: NSWindow.didMoveNotification,
            object: self
        )
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func applyFloatMode(_ floatAboveWindows: Bool) {
        if floatAboveWindows {
            self.isFloatingPanel = true
            self.level = .floating
        } else {
            self.isFloatingPanel = false
            let desktopIconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
            self.level = NSWindow.Level(rawValue: desktopIconLevel + 1)
        }
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.originXKey)
        UserDefaults.standard.removeObject(forKey: Self.originYKey)
        positionTopRight()
    }

    func resizeToFitContentKeepingTopAnchor() {
        guard let view = self.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        guard fitting.height > 100 else { return }
        let newHeight = ceil(fitting.height)
        guard abs(newHeight - frame.height) > 1 else { return }
        let topY = frame.maxY
        let newOrigin = NSPoint(x: frame.origin.x, y: topY - newHeight)
        setFrame(NSRect(origin: newOrigin, size: NSSize(width: 352, height: newHeight)), display: true, animate: false)
    }

    private func restoreOrDefaultPosition() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.originXKey) != nil,
           defaults.object(forKey: Self.originYKey) != nil {
            let x = defaults.double(forKey: Self.originXKey)
            let y = defaults.double(forKey: Self.originYKey)
            setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            positionTopRight()
        }
    }

    private func positionTopRight() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let margin: CGFloat = 24
        let x = visible.maxX - frame.width - margin
        let y = visible.maxY - frame.height - margin
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    @objc private func windowDidMoveNotification() {
        UserDefaults.standard.set(Double(frame.origin.x), forKey: Self.originXKey)
        UserDefaults.standard.set(Double(frame.origin.y), forKey: Self.originYKey)
    }
}
