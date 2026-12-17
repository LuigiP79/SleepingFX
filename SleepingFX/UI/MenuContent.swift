import SwiftUI

struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        if let release = updates.available {
            Button(L("Update Available: SleepingFX %@…", release.version)) { updates.openDownloadPage() }
            Divider()
        }
        Text(model.statusLine)
        if let info = model.sessionInfo {
            Text(info)
        }
        if let clip = model.clipLine {
            Text(clip)
        }
        if model.state == .waitingForPermission {
            Button("Grant Audio Capture Permission…") { model.requestPermissionFromMenu() }
        }
        Toggle("Processing Enabled", isOn: $model.enabled)
            .keyboardShortcut("e")

        Divider()

        pluginSection

        Divider()

        devicesMenu
        bufferMenu
        Toggle("Show Clipping on the Menu Bar Icon", isOn: $model.clipWarning)

        Divider()

        Button("Keyboard Shortcuts…") { ShortcutsWindowController.show() }
        Toggle("Open at Login", isOn: Binding(
            get: { model.launchAtLogin },
            set: { model.setLaunchAtLogin($0) }))
        if model.launchAtLoginNeedsApproval {
            Button("Approve in System Settings…") { LoginItem.openSettings() }
        }
        helpMenu

        Divider()

        Button("About SleepingFX") { AboutPanel.show() }
        Button("Quit SleepingFX") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var helpMenu: some View {
        Menu("Help") {
            Button("Welcome Guide…") { WelcomeWindowController.show() }
            Button("Online Tutorial") { NSWorkspace.shared.open(AppLinks.tutorial) }
            Button("Report a Problem…") { NSWorkspace.shared.open(AppLinks.newIssue) }
            Button("Show Log…") { NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL]) }
            Divider()
            Button("Check for Updates…") { updates.checkNow() }
            Toggle("Check for Updates Automatically", isOn: $updates.automatic)
        }
    }

    private var devicesMenu: some View {
        Menu("Processed Devices") {
            Text("Process when the output is:")
            ForEach(model.outputDevices) { device in
                Toggle(deviceLabel(device), isOn: Binding(
                    get: { model.isProcessed(device) },
                    set: { _ in model.toggleProcessed(device) }))
            }
            let disconnected = model.disconnectedProcessedDevices
            if !disconnected.isEmpty {
                Divider()
                Text("Disconnected (uncheck to remove):")
                ForEach(disconnected) { ref in
                    Toggle(ref.name, isOn: Binding(
                        get: { true },
                        set: { if !$0 { model.removeProcessed(ref) } }))
                }
            }
        }
    }

    private func deviceLabel(_ device: AudioDevice) -> String {
        device.id == model.defaultOutput?.id ? L("%@  (current output)", device.name) : device.name
    }

    private var bufferMenu: some View {
        Menu(L("Buffer Size: %@", String(model.bufferFrames))) {
            ForEach(AppModel.bufferChoices, id: \.self) { frames in
                Toggle(L("%@ samples", String(frames)), isOn: Binding(
                    get: { model.bufferFrames == frames },
                    set: { if $0 { model.bufferFrames = frames } }))
            }
        }
    }

    @ViewBuilder
    private var pluginSection: some View {
        Text("Plugin Chain")
        ForEach(0..<AppModel.slotCount, id: \.self) { slot in
            slotMenu(slot)
        }
        presetsMenu
        Toggle("Bypass Entire Chain", isOn: $model.bypass)
            .disabled(!model.hasAnyPlugin)
        if model.hasRunningPlugin {
            Text(model.latencyLine)
        }
        Button("Rescan and Reload Plugins") { model.rescanPlugins() }
    }

    private func slotTitle(_ slot: Int) -> String {
        let state = model.slots[slot]
        guard let ref = state.ref else { return L("%@ · Empty", String(slot + 1)) }
        var title = "\(slot + 1) · \(ref.name)"
        if state.loading {
            title += L("  (loading…)")
        } else if !state.loaded {
            title += L("  (not loaded)")
        } else if state.bypassed {
            title += L("  (bypassed)")
        }
        return title
    }

    private var presetsMenu: some View {
        Menu("Presets") {
            if model.presetNames.isEmpty {
                Text("No presets yet")
            }
            ForEach(model.presetNames, id: \.self) { name in
                Button(name) { model.loadPreset(named: name) }
            }
            Divider()
            Button("Save Current Chain as Preset…") { PresetPrompt.saveCurrentChain(model: model) }
            if !model.presetNames.isEmpty {
                Menu("Delete Preset") {
                    ForEach(model.presetNames, id: \.self) { name in
                        Button(name) { model.deletePreset(named: name) }
                    }
                }
            }
            Divider()
            Toggle("Separate Chain for Each Output", isOn: $model.chainPerOutput)
        }
    }

    private func moveMenu(_ slot: Int) -> some View {
        Menu("Move to") {
            ForEach(0..<AppModel.slotCount, id: \.self) { target in
                if target != slot {
                    Button(moveTitle(to: target)) { model.moveSlot(slot, to: target) }
                }
            }
        }
    }

    private func moveTitle(to target: Int) -> String {
        if let other = model.slots[target].ref {
            return L("Slot %@ (swap with %@)", String(target + 1), other.name)
        }
        return L("Slot %@", String(target + 1))
    }

    private func slotMenu(_ slot: Int) -> some View {
        let state = model.slots[slot]
        return Menu(slotTitle(slot)) {
            if let status = state.status {
                Text(status)
                Divider()
            }
            if state.loaded {
                Button("Open Interface…") { model.openPluginWindow(slot: slot) }
                Toggle("Bypass", isOn: Binding(
                    get: { model.slots[slot].bypassed },
                    set: { model.setSlotBypass(slot, $0) }))
                if model.latencyMs(slot: slot) > 0 {
                    Text(L("Latency: %@ ms", String(format: "%.1f", model.latencyMs(slot: slot))))
                }
            }
            if state.ref != nil {
                moveMenu(slot)
                Divider()
            }
            Toggle("Empty (No Plugin)", isOn: Binding(
                get: { model.slots[slot].ref == nil },
                set: { if $0 { model.selectPlugin(nil, slot: slot) } }))
            Divider()
            if model.pluginGroups.isEmpty {
                Text("Searching for plugins…")
            }
            ForEach(model.pluginGroups) { group in
                Menu(group.manufacturer) {
                    ForEach(group.plugins) { info in
                        Toggle(info.name, isOn: Binding(
                            get: { model.slots[slot].ref == info.ref },
                            set: { if $0 { model.selectPlugin(info, slot: slot) } }))
                    }
                }
            }
        }
    }
}
