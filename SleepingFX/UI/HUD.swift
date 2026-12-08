import AppKit

/// A short notice in the middle-bottom of the screen, like the system's volume indicator,
/// so a global shortcut gives feedback even though SleepingFX has no window in front.
@MainActor
enum HUD {
    private static var panel: NSPanel?
    private static var label: NSTextField?
    private static var hideItem: DispatchWorkItem?

    static func show(_ text: String) {
        guard Settings.shared.hotKeyHUD else { return }
        let panel = self.panel ?? makePanel()
        guard let label else { return }
        label.stringValue = text
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 40, height: label.frame.height + 24)
        label.setFrameOrigin(NSPoint(x: 20, y: 12))
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + visible.height * 0.18,
                                  width: size.width, height: size.height), display: true)
        }
        hideItem?.cancel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let item = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { if panel.alphaValue == 0 { panel.orderOut(nil) } }
            })
        }
        hideItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.autoresizingMask = [.width, .height]
        panel.contentView = background

        let label = NSTextField(labelWithString: "")
        label.font = .preferredFont(forTextStyle: .title3)
        label.textColor = .labelColor
        background.addSubview(label)

        self.panel = panel
        self.label = label
        return panel
    }
}
