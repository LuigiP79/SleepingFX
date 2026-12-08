import AppKit
import Foundation

/// Local control channel for automated testing (Tools/sleepingfxctl). Inactive unless
/// `defaults write com.sleepingfx.SleepingFX DebugCommands -bool YES` has been set.
@MainActor
enum DebugCommands {
    /// Per bundle identifier, so a test copy of the app only obeys commands sent to it.
    static let notificationName = Notification.Name("\(Bundle.main.bundleIdentifier ?? "com.sleepingfx.SleepingFX").debug-command")
    private static var observer: NSObjectProtocol?

    static func installIfEnabled(model: AppModel) {
        guard Settings.shared.debugCommands, observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: notificationName, object: nil, queue: .main) { note in
            guard let command = note.object as? String else { return }
            MainActor.assumeIsolated { handle(command, model: model) }
        }
        Log.warn("Comandos de depuración ACTIVOS (DebugCommands = YES)")
    }

    private static func handle(_ command: String, model: AppModel) {
        Log.info("debug-command: \(command)")
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "enable": model.enabled = true
        case "disable": model.enabled = false
        case "bypass-on": model.bypass = true
        case "bypass-off": model.bypass = false
        case "select-none": model.selectPlugin(nil, slot: 0)
        case "select": select(arg, slot: 0, model: model)
        case "select-slot":
            // select-slot:<n>:<key|name>
            let p = arg.split(separator: ":", maxSplits: 1).map(String.init)
            if p.count == 2, let n = Int(p[0]) { select(p[1], slot: n - 1, model: model) }
        case "clear-slot":
            if let n = Int(arg) { model.selectPlugin(nil, slot: n - 1) }
        case "bypass-slot":
            // bypass-slot:<n>:on|off
            let p = arg.split(separator: ":").map(String.init)
            if p.count == 2, let n = Int(p[0]) { model.setSlotBypass(n - 1, p[1] == "on") }
        case "rescan": model.rescanPlugins()
        case "action":
            if let action = HotKeyAction(rawValue: arg) { model.perform(action) } else { Log.warn("debug: acción «\(arg)» desconocida") }
        case "shortcuts": ShortcutsWindowController.show()
        case "welcome": WelcomeWindowController.show()
        case "about": AboutPanel.show()
        case "check-updates": Task { await UpdateChecker.shared.check(manual: false) }
        case "simulate-clip":
            // simulate-clip:<input peak>:<output peak>, linear; feeds one stats period to the clip check.
            let p = arg.split(separator: ":").compactMap { Float($0) }
            var s = SFXEngineStats()
            if p.count == 2 { (s.inputPeakL, s.outputPeakL) = (p[0], p[1]) }
            model.checkClipping(s)
            Log.info("debug: icono «\(model.menuBarSymbol)» · \(model.clipLine ?? "sin clipping")")
        case "toggle-device":
            if let device = model.outputDevices.first(where: { $0.name == arg || $0.uid == arg }) {
                model.toggleProcessed(device)
            } else if let ref = model.processedDevices.first(where: { $0.name == arg || $0.uid == arg }) {
                model.removeProcessed(ref)
            } else {
                Log.warn("debug: dispositivo «\(arg)» no encontrado")
            }
        case "buffer":
            if let n = UInt32(arg) { model.bufferFrames = n }
        case "simulate-sleep":
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        case "simulate-wake":
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        case "open-ui": model.openPluginWindow(slot: (Int(arg) ?? 1) - 1)
        case "close-ui":
            let slot = (Int(arg) ?? 1) - 1
            if let name = model.slots[safe: slot]?.ref?.name {
                let title = PluginWindowController.title(name: name, slot: slot)
                NSApp.windows.filter { $0.title == title }.forEach { $0.performClose(nil) }
            }
        case "move-slot":
            // move-slot:<from>:<to>
            let p = arg.split(separator: ":").compactMap { Int($0) }
            if p.count == 2 { model.moveSlot(p[0] - 1, to: p[1] - 1) }
        case "save-preset":
            do { try model.savePreset(named: arg) } catch { Log.error("debug: \(error.localizedDescription)") }
        case "load-preset": model.loadPreset(named: arg)
        case "delete-preset": model.deletePreset(named: arg)
        case "chain-per-output": model.chainPerOutput = (arg == "on")
        case "save": model.savePluginStates()
        case "reconcile": model.requestReconcile()
        case "status": model.logFullStatus()
        case "snapshot": snapshotWindows(to: arg.isEmpty ? NSTemporaryDirectory() : arg)
        case "quit": NSApp.terminate(nil)
        default: Log.warn("debug: comando desconocido «\(command)»")
        }
    }

    private static func select(_ nameOrKey: String, slot: Int, model: AppModel) {
        if let info = model.pluginGroups.flatMap(\.plugins).first(where: { $0.ref.key == nameOrKey || $0.name == nameOrKey }) {
            model.selectPlugin(info, slot: slot)
        } else {
            Log.warn("debug: plugin «\(nameOrKey)» no encontrado")
        }
    }

    /// Writes a PNG of each visible window's content (own windows only).
    private static func snapshotWindows(to directory: String) {
        for (i, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let url = URL(fileURLWithPath: directory).appendingPathComponent("sleepingfx-window-\(i).png")
            try? png.write(to: url)
            Log.info("snapshot: «\(window.title)» \(Int(view.bounds.width))×\(Int(view.bounds.height)) → \(url.path)")
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
