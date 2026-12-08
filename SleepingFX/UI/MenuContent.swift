import SwiftUI

struct MenuContent: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Text(model.statusLine)
        if let info = model.sessionInfo {
            Text(info)
        }
        if model.state == .waitingForPermission {
            Button("Conceder permiso de captura de audio…") { model.requestPermissionFromMenu() }
        }
        Toggle("Procesamiento activado", isOn: $model.enabled)
            .keyboardShortcut("e")

        Divider()

        pluginSection

        Divider()

        devicesMenu
        bufferMenu

        Divider()

        Button("Atajos de teclado…") { ShortcutsWindowController.show() }
        Toggle("Abrir al iniciar sesión", isOn: Binding(
            get: { model.launchAtLogin },
            set: { model.setLaunchAtLogin($0) }))
        if model.launchAtLoginNeedsApproval {
            Button("Aprobar en Ajustes del Sistema…") { LoginItem.openSettings() }
        }
        Button("Mostrar registro…") { NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL]) }

        Button("Salir de SleepingFX") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var devicesMenu: some View {
        Menu("Dispositivos procesados") {
            Text("Procesar cuando la salida sea:")
            ForEach(model.outputDevices) { device in
                Toggle(deviceLabel(device), isOn: Binding(
                    get: { model.isProcessed(device) },
                    set: { _ in model.toggleProcessed(device) }))
            }
            let disconnected = model.disconnectedProcessedDevices
            if !disconnected.isEmpty {
                Divider()
                Text("Desconectados (desmarcar para quitar):")
                ForEach(disconnected) { ref in
                    Toggle(ref.name, isOn: Binding(
                        get: { true },
                        set: { if !$0 { model.removeProcessed(ref) } }))
                }
            }
        }
    }

    private func deviceLabel(_ device: AudioDevice) -> String {
        device.id == model.defaultOutput?.id ? "\(device.name)  (salida actual)" : device.name
    }

    private var bufferMenu: some View {
        Menu("Tamaño de buffer: \(model.bufferFrames)") {
            ForEach(AppModel.bufferChoices, id: \.self) { frames in
                Toggle("\(frames) muestras", isOn: Binding(
                    get: { model.bufferFrames == frames },
                    set: { if $0 { model.bufferFrames = frames } }))
            }
        }
    }

    @ViewBuilder
    private var pluginSection: some View {
        Text("Cadena de plugins")
        ForEach(0..<AppModel.slotCount, id: \.self) { slot in
            slotMenu(slot)
        }
        Toggle("Bypass de toda la cadena", isOn: $model.bypass)
            .disabled(!model.hasAnyPlugin)
        if model.hasAnyPlugin {
            Text(model.latencyLine)
        }
        Button("Reescanear y recargar plugins") { model.rescanPlugins() }
    }

    private func slotTitle(_ slot: Int) -> String {
        let state = model.slots[slot]
        guard let ref = state.ref else { return "\(slot + 1) · Vacía" }
        var title = "\(slot + 1) · \(ref.name)"
        if state.loading {
            title += "  (cargando…)"
        } else if !state.loaded {
            title += "  (no cargado)"
        } else if state.bypassed {
            title += "  (bypass)"
        }
        return title
    }

    private func slotMenu(_ slot: Int) -> some View {
        let state = model.slots[slot]
        return Menu(slotTitle(slot)) {
            if let status = state.status {
                Text(status)
                Divider()
            }
            if state.loaded {
                Button("Abrir interfaz…") { model.openPluginWindow(slot: slot) }
                Toggle("Bypass", isOn: Binding(
                    get: { model.slots[slot].bypassed },
                    set: { model.setSlotBypass(slot, $0) }))
                if model.latencyMs(slot: slot) > 0 {
                    Text("Latencia: \(String(format: "%.1f", model.latencyMs(slot: slot))) ms")
                }
                Divider()
            }
            Toggle("Vacía (sin plugin)", isOn: Binding(
                get: { model.slots[slot].ref == nil },
                set: { if $0 { model.selectPlugin(nil, slot: slot) } }))
            Divider()
            if model.pluginGroups.isEmpty {
                Text("Buscando plugins…")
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
