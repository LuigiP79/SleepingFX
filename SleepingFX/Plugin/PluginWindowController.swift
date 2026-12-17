import AppKit
import AudioToolbox
import CoreAudioKit

/// A window that shows an Audio Unit's own interface (requestViewController) and follows
/// the size the plugin asks for (e.g. when it is resized from its own corner handle).
@MainActor
final class PluginWindowController: NSWindowController, NSWindowDelegate {
    private let plugin: LoadedPlugin
    private let slot: Int
    private var pluginViewController: NSViewController?
    private var frameObserver: NSObjectProtocol?
    private var preferredSizeObservation: NSKeyValueObservation?
    private var isLoading = false
    private var isResizing = false
    /// Called when the user closes the window (used to save the plugin state).
    var onClose: (() -> Void)?

    /// Title of the window of the plugin in `slot` (0-based).
    nonisolated static func title(name: String, slot: Int) -> String {
        L("%@ (slot %@)", name, String(slot + 1))
    }

    init(plugin: LoadedPlugin, slot: Int) {
        self.plugin = plugin
        self.slot = slot
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 200),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.title = Self.title(name: plugin.ref.name, slot: slot)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone]
        // Slot 1 keeps the name older versions used, so its saved position survives.
        window.setFrameAutosaveName(slot == 0 ? "SleepingFXPluginWindow" : "SleepingFXPluginWindow\(slot + 1)")
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        if pluginViewController != nil {
            bringToFront()
            return
        }
        guard !isLoading else { return }
        isLoading = true
        plugin.au.requestViewController { [weak self] viewController in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLoading = false
                self.install(viewController)
                self.bringToFront()
            }
        }
    }

    private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func install(_ viewController: NSViewController?) {
        guard let window else { return }
        guard let viewController else {
            let label = NSTextField(labelWithString: L("“%@” has no interface of its own.", plugin.ref.name))
            label.alignment = .center
            label.frame = NSRect(x: 20, y: 80, width: 440, height: 40)
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
            container.addSubview(label)
            window.contentView = container
            window.center()
            Log.warn("“\(plugin.ref.name)” returned no interface")
            return
        }
        pluginViewController = viewController
        let view = viewController.view
        let size = Self.initialSize(for: viewController)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        view.frame = container.bounds
        view.autoresizingMask = []
        container.addSubview(view)
        window.contentView = container
        window.setContentSize(size)
        if window.frameAutosaveName.isEmpty || !window.setFrameUsingName(window.frameAutosaveName) {
            window.center()
            // Stagger the slots so their windows do not open exactly on top of each other.
            let offset = CGFloat(slot) * 32
            window.setFrameOrigin(NSPoint(x: window.frame.minX + offset, y: window.frame.minY - offset))
        }
        // Keep the saved position but the plugin's size.
        window.setContentSize(size)

        // The plugin resizing its own view (AUv2 Cocoa views do this).
        view.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                               object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followPluginSize() }
        }
        // AUv3 view controllers announce size changes through preferredContentSize.
        preferredSizeObservation = viewController.observe(\.preferredContentSize, options: [.new]) { [weak self] vc, _ in
            DispatchQueue.main.async {
                guard let self, vc.preferredContentSize.width > 10, vc.preferredContentSize.height > 10 else { return }
                self.pluginViewController?.view.setFrameSize(vc.preferredContentSize)
                self.followPluginSize()
            }
        }
        Log.info("Interface of “\(plugin.ref.name)” opened (\(Int(size.width))×\(Int(size.height)))")
    }

    private static func initialSize(for viewController: NSViewController) -> NSSize {
        let preferred = viewController.preferredContentSize
        if preferred.width > 10 && preferred.height > 10 { return preferred }
        let frame = viewController.view.frame.size
        if frame.width > 10 && frame.height > 10 { return frame }
        let fitting = viewController.view.fittingSize
        if fitting.width > 10 && fitting.height > 10 { return fitting }
        return NSSize(width: 800, height: 500)
    }

    private func followPluginSize() {
        guard !isResizing, let window, let view = pluginViewController?.view else { return }
        let size = view.frame.size
        guard size.width > 10, size.height > 10 else { return }
        isResizing = true
        defer { isResizing = false }
        if window.contentView?.frame.size != size {
            // Keep the top-left corner where it is.
            let oldFrame = window.frame
            window.setContentSize(size)
            var frame = window.frame
            frame.origin.y = oldFrame.maxY - frame.height
            window.setFrameOrigin(frame.origin)
        }
        if view.frame.origin != .zero { view.setFrameOrigin(.zero) }
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    /// The editor is on screen, in the Dock or about to appear.
    var isInUse: Bool { isLoading || (window?.isVisible ?? false) || (window?.isMiniaturized ?? false) }

    /// Drops the plugin's editor while the window is closed. A hidden editor keeps its timers,
    /// meters and analyzers (and their GPU work) running, so keeping it costs CPU for nothing;
    /// `present()` asks the plugin for a new one. Does nothing while the window is on screen.
    func releaseInterface() {
        guard !isInUse else { return }
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        frameObserver = nil
        preferredSizeObservation?.invalidate()
        preferredSizeObservation = nil
        guard pluginViewController != nil || window?.contentView != nil else { return }
        window?.contentView = nil
        pluginViewController = nil
        Log.debug("Interface of “\(plugin.ref.name)” released (window closed)")
    }

    /// Closes the window and drops the plugin's view (before the plugin itself is released).
    func tearDown() {
        onClose = nil
        window?.delegate = nil
        window?.close()   // also from the Dock; orderOut leaves a minimized window there
        releaseInterface()
    }
}
