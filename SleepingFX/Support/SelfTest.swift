import AppKit
import AudioToolbox
import Carbon.HIToolbox
import AVFoundation
import CoreAudio
import Foundation
import SwiftUI

/// Hardware-free checks, run with `SleepingFX.app/Contents/MacOS/SleepingFX --selftest [--plugins]`.
/// They exercise the routing logic, the real-time engine (fed with synthetic buffers) and,
/// with --plugins, real Audio Units. Needs no permissions and touches no audio device.
enum SelfTest {
    private static var failures = 0
    private static var passes = 0

    static func runAndExit(arguments: [String]) -> Never {
        print("SleepingFX self-test")
        routingTests()
        enginePassthroughTests()
        miscTests()
        shortcutTests()
        localizationTests()
        presetStoreTests()
        updateCheckerTests()
        if arguments.contains("--plugins") {
            pluginTests(filter: arguments.first { $0.hasPrefix("--only=") }.map { String($0.dropFirst(7)) })
        }
        if let dir = arguments.first(where: { $0.hasPrefix("--snapshot-ui=") })?.dropFirst(14) {
            MainActor.assumeIsolated { snapshotWindows(to: String(dir)) }
        }
        print("\n\(passes) OK, \(failures) FALLOS")
        exit(failures == 0 ? 0 : 1)
    }

    static func expect(_ condition: Bool, _ message: String) {
        if condition { passes += 1; print("  ok   \(message)") } else { failures += 1; print("  FALLO \(message)") }
    }

    // MARK: Routing

    private static func routingTests() {
        print("\n[routing]")
        // USB interface with 12 inputs (own stream) + capture of its 6-channel output stream.
        do {
            let r = try CaptureSession.makeRouting(kind: .deviceStream, inputLayout: [12, 6], deviceInputBufferCount: 1,
                                               tapChannels: 6, outputLayout: [6], preferredStereo: (1, 2))
            expect(r == .init(firstInputBuffer: 1, map: [0, 1, 2, 3, 4, 5], inL: 0, inR: 1, outL: 0, outR: 1),
                   "interfaz USB (in [12,6], out [6]) → captura en buffer 1, mapa identidad, procesa 1-2: \(r)")
        } catch { expect(false, "routing de la interfaz USB lanzó \(error)") }

        // Same device with stereo pair set to 3-4 in Audio MIDI Setup.
        do {
            let r = try CaptureSession.makeRouting(kind: .deviceStream, inputLayout: [12, 6], deviceInputBufferCount: 1,
                                               tapChannels: 6, outputLayout: [6], preferredStereo: (3, 4))
            expect(r.inL == 2 && r.inR == 3 && r.outL == 2 && r.outR == 3 && r.map == [0, 1, 2, 3, 4, 5],
                   "par estéreo 3-4 → procesa canales 3-4")
        } catch { expect(false, "routing 3-4 lanzó \(error)") }

        // Output-only device (built-in speakers): no device inputs.
        do {
            let r = try CaptureSession.makeRouting(kind: .deviceStream, inputLayout: [2], deviceInputBufferCount: 0,
                                               tapChannels: 2, outputLayout: [2], preferredStereo: (1, 2))
            expect(r == .init(firstInputBuffer: 0, map: [0, 1], inL: 0, inR: 1, outL: 0, outR: 1),
                   "dispositivo solo-salida → captura en buffer 0")
        } catch { expect(false, "routing solo-salida lanzó \(error)") }

        // Global stereo fallback on a 6-channel device.
        do {
            let r = try CaptureSession.makeRouting(kind: .globalStereo, inputLayout: [12, 2], deviceInputBufferCount: 1,
                                               tapChannels: 2, outputLayout: [6], preferredStereo: (1, 2))
            expect(r == .init(firstInputBuffer: 1, map: [0, 1, -1, -1, -1, -1], inL: 0, inR: 1, outL: 0, outR: 1),
                   "captura global estéreo → solo salidas 1-2")
        } catch { expect(false, "routing global lanzó \(error)") }

        // Unexpected layout must fail instead of guessing.
        do {
            _ = try CaptureSession.makeRouting(kind: .deviceStream, inputLayout: [12, 4], deviceInputBufferCount: 1,
                                           tapChannels: 6, outputLayout: [6], preferredStereo: (1, 2))
            expect(false, "layout incoherente debería fallar")
        } catch { expect(true, "layout incoherente → error controlado") }

        // Out-of-range stereo preference falls back to 1-2.
        do {
            let r = try CaptureSession.makeRouting(kind: .deviceStream, inputLayout: [2], deviceInputBufferCount: 0,
                                               tapChannels: 2, outputLayout: [2], preferredStereo: (7, 8))
            expect(r.outL == 0 && r.outR == 1, "par estéreo fuera de rango → 1-2")
        } catch { expect(false, "routing fuera de rango lanzó \(error)") }
    }

    // MARK: Engine (synthetic buffers)

    /// Owns interleaved Float32 buffers described by a layout, with an AudioBufferList over them.
    final class TestBuffers {
        let layout: [UInt32]
        let frames: Int
        let storage: [UnsafeMutablePointer<Float>?]
        let list: UnsafeMutableAudioBufferListPointer

        /// `nullBuffers`: indices whose mData is NULL (streams turned off).
        init(layout: [UInt32], frames: Int, nullBuffers: Set<Int> = []) {
            self.layout = layout
            self.frames = frames
            list = AudioBufferList.allocate(maximumBuffers: layout.count)
            var s: [UnsafeMutablePointer<Float>?] = []
            for (i, ch) in layout.enumerated() {
                let count = Int(ch) * frames
                if nullBuffers.contains(i) {
                    s.append(nil)
                    list[i] = AudioBuffer(mNumberChannels: ch, mDataByteSize: UInt32(count * 4), mData: nil)
                } else {
                    let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
                    p.initialize(repeating: 0, count: count)
                    s.append(p)
                    list[i] = AudioBuffer(mNumberChannels: ch, mDataByteSize: UInt32(count * 4), mData: UnsafeMutableRawPointer(p))
                }
            }
            storage = s
        }

        deinit {
            storage.forEach { $0?.deallocate() }
            free(list.unsafeMutablePointer)
        }

        func set(buffer: Int, channel: Int, _ value: (Int) -> Float) {
            guard let p = storage[buffer] else { return }
            let ch = Int(layout[buffer])
            for i in 0..<frames { p[i * ch + channel] = value(i) }
        }

        func get(buffer: Int, channel: Int, frame: Int) -> Float {
            guard let p = storage[buffer] else { return .nan }
            return p[frame * Int(layout[buffer]) + channel]
        }

        func fillGarbage() {
            for (b, p) in storage.enumerated() { if let p { p.update(repeating: 9, count: Int(layout[b]) * frames) } }
        }
    }

    static func makeTestEngine() -> SFXIOEngine? {
        SFXIOEngine(device: AudioObjectID(kAudioObjectUnknown),
                    inputLayout: [12, 6], firstInputBuffer: 1, outputLayout: [6],
                    passthroughMap: [0, 1, 2, 3, 4, 5],
                    inputL: 0, inputR: 1, outputL: 0, outputR: 1, capacityFrames: 16384)
    }

    private static func enginePassthroughTests() {
        print("\n[motor RT, sin plugin]")
        guard let engine = makeTestEngine() else { expect(false, "no se pudo crear el engine"); return }
        let frames = 512
        let input = TestBuffers(layout: [12, 6], frames: frames, nullBuffers: [0])
        for ch in 0..<6 { input.set(buffer: 1, channel: ch) { i in Float(ch + 1) * 0.01 + Float(i) * 1e-6 } }
        let output = TestBuffers(layout: [6], frames: frames)
        output.fillGarbage()
        engine.processOfflineInput(input.list.unsafePointer, output: output.list.unsafeMutablePointer)

        var exact = true
        for ch in 0..<6 {
            for i in stride(from: 0, to: frames, by: 37) where output.get(buffer: 0, channel: ch, frame: i) != input.get(buffer: 1, channel: ch, frame: i) {
                exact = false
            }
        }
        expect(exact, "passthrough exacto de los 6 canales con el buffer de entradas propias a NULL")
        let stats = engine.readStats()
        expect(stats.layoutMismatches == 0 && stats.cycles == 1 && stats.lastFrameCount == UInt32(frames),
               "contadores: 1 ciclo, \(frames) frames, 0 desajustes (\(stats.cycles)/\(stats.lastFrameCount)/\(stats.layoutMismatches))")
        expect(abs(stats.inputPeakL - (0.01 + Float(frames - 1) * 1e-6)) < 1e-6, "medidor de pico de entrada")

        // Wrong layout → silence + mismatch counter, never garbage.
        let wrongOut = TestBuffers(layout: [2], frames: frames)
        wrongOut.fillGarbage()
        engine.processOfflineInput(input.list.unsafePointer, output: wrongOut.list.unsafeMutablePointer)
        expect(wrongOut.get(buffer: 0, channel: 0, frame: 10) == 0 && engine.readStats().layoutMismatches == 1,
               "layout inesperado → salida en silencio y contador de desajustes")

        // Bypass with no plugin is a no-op; a cycle larger than capacity is passed through dry.
        let big = 20000
        let bigIn = TestBuffers(layout: [12, 6], frames: big, nullBuffers: [0])
        bigIn.set(buffer: 1, channel: 0) { _ in 0.5 }
        let bigOut = TestBuffers(layout: [6], frames: big)
        engine.processOfflineInput(bigIn.list.unsafePointer, output: bigOut.list.unsafeMutablePointer)
        expect(bigOut.get(buffer: 0, channel: 0, frame: big - 1) == 0.5, "ciclo mayor que la capacidad → passthrough seco")

        print("\n[aviso de clipping]")
        _ = engine.readStats()
        let hot = TestBuffers(layout: [12, 6], frames: frames, nullBuffers: [0])
        hot.set(buffer: 1, channel: 0) { i in i == 100 ? -1.4 : 0.2 }
        hot.set(buffer: 1, channel: 1) { _ in 0.3 }
        let hotOut = TestBuffers(layout: [6], frames: frames)
        engine.processOfflineInput(hot.list.unsafePointer, output: hotOut.list.unsafeMutablePointer)
        let st = engine.readStats()
        let clip = AppModel.clipEvent(inputPeak: max(st.inputPeakL, st.inputPeakR), outputPeak: max(st.outputPeakL, st.outputPeakR), at: Date())
        expect(st.outputPeakL == 1.4 && clip?.inSource == true && abs((clip?.peakDB ?? 0) - 2.92) < 0.01,
               "un solo pico de -1,4 en la salida del motor → aviso de \(String(format: "%+.2f", clip?.peakDB ?? 0)) dB, ya en el origen")
        expect(engine.readStats().outputPeakL == 0, "los picos se ponen a cero en cada lectura")
        expect(AppModel.clipEvent(inputPeak: 0.5, outputPeak: 1.0, at: Date()) == nil, "exactamente 0 dBFS no es clipping")
        expect(AppModel.clipEvent(inputPeak: 0.9, outputPeak: 1.2, at: Date())?.inSource == false, "entrada bajo 0 dBFS y salida encima → lo suben los plugins")
        expect(AppModel.clipEvent(inputPeak: 2, outputPeak: .infinity, at: Date()) == nil, "un valor no finito no cuenta")
    }

    // MARK: Misc

    private static func miscTests() {
        print("\n[varios]")
        for name in ["waveform", "waveform.circle", "waveform.circle.fill", "exclamationmark.triangle", AppModel.clipSymbol] {
            expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "símbolo «\(name)» existe")
        }
        let usb = AudioDevice(id: 1, uid: "AppleUSBAudioEngine:Maker:USB Interface:110000:1,2", name: "USB Interface",
                              modelUID: "USBIF:1234:0001", transportType: 0, outputChannels: 6)
        let usbOtherPort = AudioDevice(id: 2, uid: "AppleUSBAudioEngine:Maker:USB Interface:220000:1,2", name: "USB Interface",
                                       modelUID: "USBIF:1234:0001", transportType: 0, outputChannels: 6)
        let speakers = AudioDevice(id: 3, uid: "BuiltInSpeakerDevice", name: "Altavoces", modelUID: "Speakers", transportType: 0, outputChannels: 2)
        let ref = DeviceRef(usb)
        expect(ref.matches(usb), "DeviceRef: mismo UID")
        expect(ref.matches(usbOtherPort), "DeviceRef: la misma interfaz en otro puerto USB (mismo modelo y nombre)")
        expect(!ref.matches(speakers), "DeviceRef: otro dispositivo no coincide")
        let uidOnly = DeviceRef(uid: usb.uid, name: usb.name, modelUID: nil)
        expect(uidOnly.matches(usb) && !uidOnly.matches(usbOtherPort), "referencia sin modelUID: solo UID exacto")
        let pref = PluginRef(type: kAudioUnitType_MusicEffect, subtype: 0x44656D6F, manufacturer: 0x41636D65, name: "Demo EQ")
        expect(pref.key == "aumf-Demo-Acme", "clave de estado del plugin «\(pref.key)»")
        expect(AppModel.formatRate(44100) == "44.1 kHz" && AppModel.formatRate(48000) == "48 kHz", "formato de sample rate")
    }

    // MARK: Slots and shortcuts

    private static func shortcutTests() {
        print("\n[ranuras y atajos]")
        expect(Settings.slotArray([1], filler: 0) == [1, 0, 0] && Settings.slotArray([1, 2, 3, 4], filler: 0) == [1, 2, 3],
               "las listas por ranura siempre tienen \(Settings.pluginSlotCount) elementos")
        let current = Settings.shared.selectedPlugins   // read only: never writes the user's settings
        expect(current.count == Settings.pluginSlotCount,
               "plugins elegidos ahora (lectura, migra la versión de un plugin): \(current.map { $0?.name ?? "—" })")
        let pref = PluginRef(type: kAudioUnitType_MusicEffect, subtype: 0x44656D6F, manufacturer: 0x41636D65, name: "Demo EQ")
        expect(PluginStateStore.url(for: pref, slot: 1).lastPathComponent == "slot2-aumf-Demo-Acme.plist"
               && PluginStateStore.url(for: pref).lastPathComponent == "aumf-Demo-Acme.plist",
               "archivos de estado: por ranura y el último usado")
        expect(PluginWindowController.title(name: "Demo EQ", slot: 2) == L("%@ (slot %@)", "Demo EQ", "3"), "título de ventana por ranura")

        let ctrlOptB = KeyCombo(keyCode: UInt16(kVK_ANSI_B), flags: [.control, .option])
        expect(ctrlOptB.display == "⌃⌥B" && ctrlOptB.problem == nil, "⌃⌥B se muestra «\(ctrlOptB.display)» y es válido")
        let shiftCmdF5 = KeyCombo(keyCode: UInt16(kVK_F5), flags: [.command, .shift])
        expect(shiftCmdF5.display == "⇧⌘F5" && shiftCmdF5.modifiers == UInt32(cmdKey | shiftKey), "⇧⌘F5: orden ⌃⌥⇧⌘ y modificadores Carbon")
        expect(KeyCombo(keyCode: UInt16(kVK_F13), flags: []).problem == nil, "F13 sola es válida")
        expect(KeyCombo(keyCode: UInt16(kVK_ANSI_B), flags: [.option]).problem != nil, "⌥B se rechaza (macOS no lo permite)")
        expect(KeyCombo(keyCode: UInt16(kVK_ANSI_B), flags: [.option, .shift]).problem != nil, "⌥⇧B se rechaza")
        expect(KeyCombo(keyCode: UInt16(kVK_ANSI_B), flags: []).problem != nil, "B sola se rechaza")
        expect(KeyCombo(keyCode: UInt16(kVK_ANSI_1), flags: [.control]).display == "⌃1", "⌃1 se muestra «⌃1»")
        expect(KeyCombo(keyCode: UInt16(kVK_ANSI_Keypad1), flags: [.command]).display == "⌘Num 1", "teclado numérico: «⌘Num 1»")
        if let data = try? JSONEncoder().encode([HotKeyAction.bypassSlot2.rawValue: ctrlOptB]),
           let back = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            expect(back["bypassSlot2"] == ctrlOptB, "los atajos se guardan y se leen igual")
        } else {
            expect(false, "codificar atajos")
        }
        let titles = HotKeyAction.allCases.map(\.title)
        expect(Set(titles).count == titles.count && HotKeyAction.allCases.count == 9, "\(titles.count) acciones con nombres distintos")
        expect(HotKeyAction.bypassSlot3.slot == 2 && HotKeyAction.windowSlot1.slot == 0 && HotKeyAction.bypassChain.slot == nil,
               "cada acción apunta a su ranura")

        // The system accepts a hot key of the kind we register (then it is removed again).
        var ref: EventHotKeyRef?
        let combo = KeyCombo(keyCode: UInt16(kVK_F19), flags: [.control, .option, .shift, .command])
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: 0x5446_5354, id: 99),
                                         GetApplicationEventTarget(), 0, &ref)
        expect(status == noErr && ref != nil, "registro de un atajo global de prueba (\(combo.display)): \(status)")
        if let ref { UnregisterEventHotKey(ref) }
    }

    // MARK: Presets

    private static func presetStoreTests() {
        print("\n[presets de cadena (carpeta temporal)]")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("sleepingfx-presets-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let store = ChainStore(directory: dir)
        expect(store.names().isEmpty, "carpeta sin crear → sin presets")
        let eq = PluginRef(type: kAudioUnitType_Effect, subtype: kAudioUnitSubType_NBandEQ,
                           manufacturer: kAudioUnitManufacturer_Apple, name: "AUNBandEQ")
        let snapshot = ChainSnapshot(slots: [
            .init(plugin: eq, bypassed: false, state: Data([1, 2, 3])),
            .init(),
            .init(plugin: eq, bypassed: true, state: nil),
        ])
        let odd = "Música / Cine: 2"
        do {
            try store.save(snapshot, as: odd)
            for name in ["b", "a10", "a2"] { try store.save(ChainSnapshot(slots: []), as: name) }
        } catch { expect(false, "guardar: \(error)") }
        expect(ChainStore.cleanName(odd) == "Música ∕ Cine∶ 2" && store.contains(odd), "nombre con / y : → «\(ChainStore.cleanName(odd))»")
        expect(store.load(odd) == snapshot, "se recupera igual (plugins, bypass y estado)")
        expect(store.names() == ["a2", "a10", "b", "Música ∕ Cine∶ 2"], "orden como el Finder: \(store.names())")
        expect(ChainStore.cleanName("  ..oculto ") == "oculto", "sin puntos iniciales ni espacios")
        let usb = DeviceRef(uid: "AppleUSBAudioEngine:Maker:USB Interface:110000:1,2", name: "USB Interface", modelUID: "USBIF:1234:0001")
        let otherPort = DeviceRef(uid: "AppleUSBAudioEngine:Maker:USB Interface:220000:1,2", name: "USB Interface", modelUID: "USBIF:1234:0001")
        let speakers = DeviceRef(uid: "BuiltInSpeakerDevice", name: "Altavoces", modelUID: nil)
        expect(usb.storageKey == otherPort.storageKey && usb.storageKey != speakers.storageKey,
               "cadena por salida: la misma interfaz en otro puerto comparte cadena («\(usb.storageKey)»)")
    }

    // MARK: Updates

    private static func updateCheckerTests() {
        print("\n[aviso de nuevas versiones]")
        let cases: [(String, String, Bool)] = [
            ("1.1.0", "1.0.0", true), ("1.0.0", "1.0.0", false), ("1.0", "1.0.0", false),
            ("1.10.0", "1.9.2", true), ("1.0.1", "1.1", false), ("2", "1.99.99", true), ("1.2.0-beta", "1.1.9", true),
        ]
        for (a, b, newer) in cases {
            expect(UpdateChecker.isNewer(a, than: b) == newer, "\(a) \(newer ? ">" : "≯") \(b)")
        }
        let json = #"{"tag_name": "v1.2.0", "html_url": "https://github.com/LuigiP79/SleepingFX/releases/tag/v1.2.0", "name": "x", "assets": []}"#
        let release = try? UpdateChecker.parse(Data(json.utf8))
        expect(release?.version == "1.2.0" && release?.url.lastPathComponent == "v1.2.0",
               "lee la versión y la página de la respuesta de GitHub: \(release.map { "\($0.version) \($0.url)" } ?? "nada")")
        expect((try? UpdateChecker.parse(Data(#"{"message": "Not Found"}"#.utf8))) == nil, "respuesta sin versión → error")
    }

    // MARK: Languages

    private static func localizationTests() {
        print("\n[idiomas]")
        let bundle = Bundle.main
        let languages = Set(bundle.localizations).subtracting(["Base"]).sorted()
        expect(languages == ["en", "es"], "idiomas incluidos: \(languages)")
        expect(bundle.developmentLocalization == "en", "idioma base (y de reserva): \(bundle.developmentLocalization ?? "-")")
        let current = bundle.preferredLocalizations.first ?? "-"
        print("  idioma de esta ejecución: \(current)")
        if let path = bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "es"),
           let table = NSDictionary(contentsOfFile: path) as? [String: String] {
            expect(table["Quit SleepingFX"] == "Salir de SleepingFX", "tabla en español con \(table.count) textos")
            func marks(_ s: String) -> Int { s.components(separatedBy: "%@").count - 1 }
            let bad = table.filter { marks($0.key) != marks($0.value) }.map(\.key)
            expect(bad.isEmpty, "cada traducción conserva sus %@ \(bad)")
        } else {
            expect(false, "falta es.lproj/Localizable.strings")
        }
        let sample = L("Slot %@ is empty", "2")
        expect(sample == (current == "es" ? "La ranura 2 está vacía" : "Slot 2 is empty"), "texto con formato: «\(sample)»")
    }

    /// Renders the shortcuts and welcome windows off screen to PNGs, with sample shortcuts (set
    /// and removed again in this app's own settings; meant for the test copy of the app) and
    /// generic outputs.
    @MainActor
    private static func snapshotWindows(to dir: String) {
        print("\n[capturas de las ventanas]")
        guard Log.dataFolderName != "SleepingFX" else {
            // It writes and clears shortcuts: never on the real app's settings.
            expect(false, "--snapshot-ui solo se ejecuta en una copia de prueba (otro CFBundleIdentifier)")
            return
        }
        _ = NSApplication.shared
        let center = HotKeyCenter.shared
        center.set(KeyCombo(keyCode: UInt16(kVK_ANSI_E), flags: [.control, .option]), for: .toggleProcessing)
        center.set(KeyCombo(keyCode: UInt16(kVK_F13), flags: []), for: .bypassChain)
        center.set(KeyCombo(keyCode: UInt16(kVK_ANSI_1), flags: [.control, .option]), for: .bypassSlot1)
        snapshot(ShortcutsView(center: center, recorder: ShortcutRecorder()), to: dir, as: "shortcuts.png")
        for action in HotKeyAction.allCases { center.set(nil, for: action) }
        expect(center.mapping.isEmpty, "atajos de prueba retirados")

        let model = AppModel.shared
        model.useScreenshotFixture(spanish: Bundle.main.preferredLocalizations.first == "es")
        snapshot(WelcomeView(model: model, updates: .shared, done: {}), to: dir, as: "welcome.png")
        snapshot(WelcomeView(model: model, updates: .shared, stepsHeight: 300, done: {}), to: dir, as: "welcome-short.png")
    }

    @MainActor
    private static func snapshot(_ view: some View, to dir: String, as name: String) {
        let hosting = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)   // same look in the docs whatever the system theme
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        expect(FileManager.default.fileExists(atPath: url.path), "\(name) \(Int(size.width))×\(Int(size.height)) → \(url.path)")
    }

    // MARK: Plugins

    static func pluginTests(filter: String?) {
        PluginSelfTest.run(filter: filter)
    }
}
