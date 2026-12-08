import AppKit
import AudioToolbox
import AVFoundation
import Foundation

/// Audio Unit checks for `--selftest --plugins`: real plugins rendered through the real-time
/// engine with synthetic buffers (no audio device involved).
enum PluginSelfTest {
    typealias T = SelfTest

    static func run(filter: String?) {
        _ = NSApplication.shared
        print("\n[plugins: catálogo]")
        let catalog = PluginCatalog.installedEffects()
        T.expect(catalog.count > 0, "catálogo con \(catalog.count) efectos instalados (\(PluginCatalog.grouped(catalog).count) fabricantes)")

        appleGainTest()
        chainTest()
        slotMoveTest()
        // Third-party plugins are tested only on request: --only=<part of the name>.
        guard let filter else {
            print("\n(para probar plugins de terceros: --selftest --plugins --only=<nombre>)")
            return
        }
        let targets = catalog.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        T.expect(!targets.isEmpty, "plugins que contienen «\(filter)»: \(targets.map(\.name))")
        for target in targets { thirdPartyTest(target) }
        if let a = targets.first, targets.count > 1 { swapTest(from: a, to: targets[1]) }
    }

    // MARK: Helpers

    static func peak(_ b: SelfTest.TestBuffers, buffer: Int = 0, channel: Int, from: Int = 0) -> Float {
        var m: Float = 0
        for i in from..<b.frames { m = max(m, abs(b.get(buffer: buffer, channel: channel, frame: i))) }
        return m
    }

    static func allFinite(_ b: SelfTest.TestBuffers) -> Bool {
        for ch in 0..<Int(b.layout[0]) { for i in 0..<b.frames where !b.get(buffer: 0, channel: ch, frame: i).isFinite { return false } }
        return true
    }

    /// Feeds `cycles` blocks of `frames` through the engine; returns the last output.
    @discardableResult
    static func pump(_ engine: SFXIOEngine, cycles: Int, frames: Int, signal: (Int, Int) -> Float) -> SelfTest.TestBuffers {
        var last = SelfTest.TestBuffers(layout: [6], frames: frames)
        var t = 0
        for _ in 0..<cycles {
            let input = SelfTest.TestBuffers(layout: [12, 6], frames: frames, nullBuffers: [0])
            for ch in 0..<6 { input.set(buffer: 1, channel: ch) { i in signal(ch, t + i) } }
            let output = SelfTest.TestBuffers(layout: [6], frames: frames)
            engine.processOfflineInput(input.list.unsafePointer, output: output.list.unsafeMutablePointer)
            last = output
            t += frames
        }
        return last
    }

    static func sine(_ amp: Float, _ hz: Float) -> (Int) -> Float {
        { i in amp * sinf(2 * .pi * hz * Float(i) / 48000) }
    }

    // MARK: Apple AUNBandEQ: exact, known gain

    static func appleGainTest() {
        print("\n[plugin de Apple AUNBandEQ: ganancia conocida]")
        let ref = PluginRef(type: kAudioUnitType_Effect, subtype: kAudioUnitSubType_NBandEQ,
                            manufacturer: kAudioUnitManufacturer_Apple, name: "AUNBandEQ")
        do {
            let plugin = try LoadedPlugin.instantiateSync(ref)
            plugin.au.parameterTree?.parameter(withAddress: AUParameterAddress(kAUNBandEQParam_GlobalGain))?.value = 6
            try plugin.prepare(sampleRate: 48000)
            guard let engine = SelfTest.makeTestEngine(), let render = plugin.renderBlock else {
                T.expect(false, "engine/render block"); return
            }
            _ = engine.setRenderBlock(render, maximumFrames: LoadedPlugin.maxFrames)
            let s1 = sine(0.1, 1000), s2 = sine(0.05, 440)
            let signal: (Int, Int) -> Float = { ch, i in ch == 0 ? s1(i) : ch == 1 ? s2(i) : 0.2 }
            pump(engine, cycles: 8, frames: 512, signal: signal)
            let out = pump(engine, cycles: 1, frames: 6000, signal: signal)   // > maxFrames: rendered in 2 slices
            let st = engine.readStats()
            print("       diag: errores \(st.renderErrors) último \(CoreAudioError.describe(st.lastRenderError)) pulls \(st.pullCalls) ciclos \(st.cycles)")
            let gain: Float = powf(10, 6.0 / 20)
            let pL = peak(out, channel: 0), pR = peak(out, channel: 1)
            T.expect(abs(pL - 0.1 * gain) < 0.004, String(format: "L: +6 dB aplicado (pico %.4f, esperado %.4f)", pL, 0.1 * gain))
            T.expect(abs(pR - 0.05 * gain) < 0.002, String(format: "R: +6 dB aplicado (pico %.4f, esperado %.4f)", pR, 0.05 * gain))
            T.expect(out.get(buffer: 0, channel: 2, frame: 5999) == 0.2 && out.get(buffer: 0, channel: 5, frame: 0) == 0.2,
                     "canales 3-6 pasan intactos")
            T.expect(engine.readStats().renderErrors == 0, "0 errores de render (incluye un ciclo de 6000 frames troceado)")

            engine.bypass = true
            let dry = pump(engine, cycles: 1, frames: 512, signal: signal)
            T.expect(abs(peak(dry, channel: 0) - 0.1) < 0.002, "bypass → señal seca")
            engine.bypass = false

            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            let none = pump(engine, cycles: 1, frames: 512, signal: signal)
            T.expect(abs(peak(none, channel: 0) - 0.1) < 0.002, "sin plugin → señal seca")
            plugin.unprepare()
        } catch {
            T.expect(false, "AUNBandEQ: \(error.localizedDescription)")
        }
    }

    // MARK: Chain of three AUNBandEQ (gains add up in dB)

    static func makeGainEQ(_ dB: Float) throws -> LoadedPlugin {
        let ref = PluginRef(type: kAudioUnitType_Effect, subtype: kAudioUnitSubType_NBandEQ,
                            manufacturer: kAudioUnitManufacturer_Apple, name: "AUNBandEQ \(dB) dB")
        let plugin = try LoadedPlugin.instantiateSync(ref)
        plugin.au.parameterTree?.parameter(withAddress: AUParameterAddress(kAUNBandEQParam_GlobalGain))?.value = AUValue(dB)
        try plugin.prepare(sampleRate: 48000)
        return plugin
    }

    static func chainTest() {
        print("\n[cadena de 3 plugins en serie (AUNBandEQ +6, +3, -2 dB)]")
        do {
            let gains: [Float] = [6, 3, -2]
            let plugins = try gains.map(makeGainEQ)
            guard let engine = SelfTest.makeTestEngine() else { T.expect(false, "engine"); return }
            for (slot, plugin) in plugins.enumerated() {
                _ = engine.setRenderBlock(plugin.renderBlock, forSlot: UInt(slot), maximumFrames: LoadedPlugin.maxFrames)
            }
            let s1 = sine(0.1, 1000)
            let signal: (Int, Int) -> Float = { ch, i in ch < 2 ? s1(i) : 0.2 }
            func measured(_ label: String, expectDB: Float, frames: Int = 512) {
                pump(engine, cycles: 6, frames: 512, signal: signal)
                let out = pump(engine, cycles: 1, frames: frames, signal: signal)
                let expected = 0.1 * powf(10, expectDB / 20)
                let p = peak(out, channel: 0)
                T.expect(abs(p - expected) < 0.004 && out.get(buffer: 0, channel: 4, frame: 10) == 0.2,
                         String(format: "%@ → %+.0f dB (pico %.4f, esperado %.4f)", label, expectDB, p, expected))
            }
            measured("las 3 ranuras", expectDB: 7)
            measured("las 3 ranuras, ciclo de 6000 frames troceado", expectDB: 7, frames: 6000)
            engine.setBypass(true, forSlot: 1)
            measured("ranura 2 en bypass", expectDB: 4)
            engine.setBypass(false, forSlot: 1)
            _ = engine.setRenderBlock(nil, forSlot: 0, maximumFrames: 0)
            measured("ranura 1 vacía", expectDB: 1)
            engine.bypass = true
            measured("bypass de toda la cadena", expectDB: 0)
            engine.bypass = false
            // Hot swap of the last slot while the others stay.
            let replacement = try makeGainEQ(0)
            let released = engine.setRenderBlock(replacement.renderBlock, forSlot: 2, maximumFrames: LoadedPlugin.maxFrames)
            T.expect(released, "cambio en caliente de la ranura 3: el plugin anterior se puede liberar")
            measured("ranura 3 sustituida por 0 dB", expectDB: 3)
            T.expect(engine.readStats().renderErrors == 0, "0 errores de render en toda la prueba de cadena")
            T.expect(engine.setRenderBlock(replacement.renderBlock, forSlot: 7, maximumFrames: 512) && !engine.bypass(forSlot: 7),
                     "ranura fuera de rango: se ignora sin fallar")
            for slot in 0..<UInt(SFX_PLUGIN_SLOTS) { _ = engine.setRenderBlock(nil, forSlot: slot, maximumFrames: 0) }
            measured("cadena vacía", expectDB: 0)
            (plugins + [replacement]).forEach { $0.unprepare() }
        } catch {
            T.expect(false, "cadena: \(error.localizedDescription)")
        }
    }

    static func slotMoveTest() {
        print("\n[mover un plugin de ranura (AUNBandEQ +6 y -2 dB)]")
        do {
            let a = try makeGainEQ(6), b = try makeGainEQ(-2)
            guard let engine = SelfTest.makeTestEngine() else { T.expect(false, "engine"); return }
            _ = engine.setRenderBlock(a.renderBlock, forSlot: 0, maximumFrames: LoadedPlugin.maxFrames)
            _ = engine.setRenderBlock(b.renderBlock, forSlot: 2, maximumFrames: LoadedPlugin.maxFrames)
            engine.setBypass(true, forSlot: 2)
            let s1 = sine(0.1, 1000)
            func gainDB() -> Float {
                pump(engine, cycles: 6, frames: 512) { ch, i in ch < 2 ? s1(i) : 0.2 }
                let out = pump(engine, cycles: 1, frames: 512) { ch, i in ch < 2 ? s1(i) : 0.2 }
                return 20 * log10f(peak(out, channel: 0) / 0.1)
            }
            engine.swapSlots(0, 2, blocks: (a.renderBlock, b.renderBlock), bypass: (false, true),
                             maximumFrames: LoadedPlugin.maxFrames)
            T.expect(engine.bypass(forSlot: 0) && !engine.bypass(forSlot: 2), "el bypass viaja con cada plugin")
            T.expect(abs(gainDB() - 6) < 0.3, String(format: "tras el cambio suena +6 dB (%.2f): ninguno duplicado", gainDB()))
            engine.setBypass(false, forSlot: 0)
            T.expect(abs(gainDB() - 4) < 0.3, String(format: "los dos activos: +4 dB (%.2f)", gainDB()))
            engine.swapSlots(0, 1, blocks: (b.renderBlock, nil), bypass: (false, false), maximumFrames: LoadedPlugin.maxFrames)
            T.expect(abs(gainDB() - 4) < 0.3, String(format: "a una ranura vacía: sigue +4 dB (%.2f)", gainDB()))
            T.expect(engine.readStats().renderErrors == 0, "0 errores de render")
            for slot in 0..<UInt(SFX_PLUGIN_SLOTS) { _ = engine.setRenderBlock(nil, forSlot: slot, maximumFrames: 0) }
            [a, b].forEach { $0.unprepare() }
        } catch {
            T.expect(false, "mover: \(error.localizedDescription)")
        }
    }

    // MARK: Third-party plugin

    static func thirdPartyTest(_ info: PluginInfo) {
        print("\n[plugin: \(info.manufacturer) / \(info.name)]")
        let started = Date()
        let plugin: LoadedPlugin
        do {
            plugin = try LoadedPlugin.instantiateSync(info.ref)
        } catch {
            T.expect(false, "instanciar: \(error.localizedDescription)")
            return
        }
        T.expect(true, String(format: "instanciado en %.2f s (%@)", Date().timeIntervalSince(started), String(describing: type(of: plugin.au))))

        do {
            try plugin.prepare(sampleRate: 48000)
            T.expect(true, "estéreo Float32 a 48 kHz aceptado, maxFrames \(plugin.au.maximumFramesToRender)")
        } catch {
            T.expect(false, "preparar: \(error.localizedDescription)")
            return
        }
        T.expect(true, String(format: "latencia del plugin: %.2f ms", plugin.latencySeconds * 1000))

        guard let engine = SelfTest.makeTestEngine(), let render = plugin.renderBlock else { T.expect(false, "engine"); return }
        _ = engine.setRenderBlock(render, maximumFrames: LoadedPlugin.maxFrames)
        let s = sine(0.1, 1000)
        let out = pump(engine, cycles: 60, frames: 512, signal: { ch, i in ch < 2 ? s(i) : 0.2 })
        let stats = engine.readStats()
        print("       diag: errores \(stats.renderErrors) último \(CoreAudioError.describe(stats.lastRenderError)) pulls \(stats.pullCalls) ciclos \(stats.cycles)")
        let pL = peak(out, channel: 0), pR = peak(out, channel: 1)
        T.expect(stats.renderErrors == 0, "60 ciclos de render sin errores")
        T.expect(allFinite(out), "salida sin NaN/Inf")
        T.expect(pL > 0.001 && pR > 0.001, String(format: "hay señal a la salida (picos %.4f / %.4f con entrada 0.1)", pL, pR))
        T.expect(out.get(buffer: 0, channel: 3, frame: 100) == 0.2, "canales 3-6 intactos")

        // Sample-rate change: deallocate → reformat → allocate.
        _ = engine.setRenderBlock(nil, maximumFrames: 0)
        do {
            try plugin.prepare(sampleRate: 44100)
            _ = engine.setRenderBlock(plugin.renderBlock, maximumFrames: LoadedPlugin.maxFrames)
            pump(engine, cycles: 10, frames: 512, signal: { ch, i in ch < 2 ? s(i) : 0 })
            T.expect(engine.readStats().renderErrors == 0, "cambio a 44,1 kHz y render sin errores")
            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            try plugin.prepare(sampleRate: 96000)
            T.expect(true, "cambio a 96 kHz aceptado")
        } catch {
            T.expect(false, "cambio de sample rate: \(error.localizedDescription)")
        }

        stateRoundTrip(plugin)
        viewControllerTest(plugin)
        plugin.unprepare()
    }

    static func stateRoundTrip(_ plugin: LoadedPlugin) {
        guard let parameter = plugin.au.parameterTree?.allParameters.first(where: {
            $0.flags.contains(.flag_IsWritable) && $0.maxValue > $0.minValue && $0.unit != .boolean && $0.unit != .indexed
        }) else {
            T.expect(plugin.stateData() != nil, "fullState serializable (sin parámetros continuos para comparar)")
            return
        }
        let target = parameter.minValue + 0.37 * (parameter.maxValue - parameter.minValue)
        parameter.value = target
        let readBack = parameter.value
        guard let data = plugin.stateData() else { T.expect(false, "fullState serializable"); return }
        T.expect(true, "fullState serializado a plist binario (\(data.count) bytes)")
        do {
            let copy = try LoadedPlugin.instantiateSync(plugin.ref)
            let before = copy.au.parameterTree?.parameter(withAddress: parameter.address)?.value ?? .nan
            try copy.restore(stateData: data)
            let after = copy.au.parameterTree?.parameter(withAddress: parameter.address)?.value ?? .nan
            T.expect(abs(after - readBack) <= max(abs(readBack) * 0.001, 0.001),
                     "restaurar estado en otra instancia: «\(parameter.displayName)» \(before) → \(after) (guardado \(readBack))")
        } catch {
            T.expect(false, "restaurar estado: \(error.localizedDescription)")
        }
    }

    static func viewControllerTest(_ plugin: LoadedPlugin) {
        var result: NSViewController??
        plugin.au.requestViewController { result = .some($0) }
        let deadline = Date().addingTimeInterval(15)
        while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        switch result {
        case .some(.some(let vc)):
            let size = vc.preferredContentSize.width > 10 ? vc.preferredContentSize : vc.view.frame.size
            T.expect(size.width > 10 && size.height > 10, "interfaz del plugin disponible (\(Int(size.width))×\(Int(size.height)))")
        case .some(.none):
            T.expect(false, "el plugin no devolvió interfaz")
        case .none:
            T.expect(false, "requestViewController no respondió en 15 s")
        }
    }

    // MARK: Hot swap while "running"

    static func swapTest(from a: PluginInfo, to b: PluginInfo) {
        print("\n[cambio de plugin en caliente: \(a.name) → \(b.name)]")
        do {
            let pa = try LoadedPlugin.instantiateSync(a.ref)
            let pb = try LoadedPlugin.instantiateSync(b.ref)
            try pa.prepare(sampleRate: 48000)
            try pb.prepare(sampleRate: 48000)
            guard let engine = SelfTest.makeTestEngine() else { return }
            _ = engine.setRenderBlock(pa.renderBlock, maximumFrames: LoadedPlugin.maxFrames)
            let s = sine(0.1, 1000)
            pump(engine, cycles: 10, frames: 512, signal: { _, i in s(i) })
            _ = engine.setRenderBlock(pb.renderBlock, maximumFrames: LoadedPlugin.maxFrames)
            pa.unprepare()   // safe: engine no longer references A
            let out = pump(engine, cycles: 20, frames: 512, signal: { _, i in s(i) })
            T.expect(engine.readStats().renderErrors == 0 && allFinite(out), "intercambio sin errores y salida válida")
            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            pb.unprepare()
        } catch {
            T.expect(false, "swap: \(error.localizedDescription)")
        }
    }
}
