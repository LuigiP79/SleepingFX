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
        print("\n[plugins: catalog]")
        let catalog = PluginCatalog.installedEffects()
        T.expect(catalog.count > 0, "catalog with \(catalog.count) installed effects (\(PluginCatalog.grouped(catalog).count) manufacturers)")

        appleGainTest()
        chainTest()
        slotMoveTest()
        silenceTest()
        // Third-party plugins are tested only on request: --only=<part of the name>.
        guard let filter else {
            print("\n(to test third-party plugins: --selftest --plugins --only=<name>)")
            return
        }
        let targets = catalog.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        T.expect(!targets.isEmpty, "plugins containing “\(filter)”: \(targets.map(\.name))")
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
        print("\n[Apple plugin AUNBandEQ: known gain]")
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
            print("       diag: errors \(st.renderErrors) last \(CoreAudioError.describe(st.lastRenderError)) pulls \(st.pullCalls) cycles \(st.cycles)")
            let gain: Float = powf(10, 6.0 / 20)
            let pL = peak(out, channel: 0), pR = peak(out, channel: 1)
            T.expect(abs(pL - 0.1 * gain) < 0.004, String(format: "L: +6 dB applied (peak %.4f, expected %.4f)", pL, 0.1 * gain))
            T.expect(abs(pR - 0.05 * gain) < 0.002, String(format: "R: +6 dB applied (peak %.4f, expected %.4f)", pR, 0.05 * gain))
            T.expect(out.get(buffer: 0, channel: 2, frame: 5999) == 0.2 && out.get(buffer: 0, channel: 5, frame: 0) == 0.2,
                     "channels 3-6 pass through untouched")
            T.expect(engine.readStats().renderErrors == 0, "0 render errors (includes a chunked 6000-frame cycle)")

            engine.bypass = true
            let dry = pump(engine, cycles: 1, frames: 512, signal: signal)
            T.expect(abs(peak(dry, channel: 0) - 0.1) < 0.002, "bypass → dry signal")
            engine.bypass = false

            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            let none = pump(engine, cycles: 1, frames: 512, signal: signal)
            T.expect(abs(peak(none, channel: 0) - 0.1) < 0.002, "no plugin → dry signal")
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
        print("\n[chain of 3 plugins in series (AUNBandEQ +6, +3, -2 dB)]")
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
                         String(format: "%@ → %+.0f dB (peak %.4f, expected %.4f)", label, expectDB, p, expected))
            }
            measured("all 3 slots", expectDB: 7)
            measured("all 3 slots, chunked 6000-frame cycle", expectDB: 7, frames: 6000)
            engine.setBypass(true, forSlot: 1)
            measured("slot 2 bypassed", expectDB: 4)
            engine.setBypass(false, forSlot: 1)
            _ = engine.setRenderBlock(nil, forSlot: 0, maximumFrames: 0)
            measured("slot 1 empty", expectDB: 1)
            engine.bypass = true
            measured("whole-chain bypass", expectDB: 0)
            engine.bypass = false
            // Hot swap of the last slot while the others stay.
            let replacement = try makeGainEQ(0)
            let released = engine.setRenderBlock(replacement.renderBlock, forSlot: 2, maximumFrames: LoadedPlugin.maxFrames)
            T.expect(released, "hot swap of slot 3: the previous plugin can be released")
            measured("slot 3 replaced with 0 dB", expectDB: 3)
            T.expect(engine.readStats().renderErrors == 0, "0 render errors in the whole chain test")
            T.expect(engine.setRenderBlock(replacement.renderBlock, forSlot: 7, maximumFrames: 512) && !engine.bypass(forSlot: 7),
                     "out-of-range slot: ignored without failing")
            for slot in 0..<UInt(SFX_PLUGIN_SLOTS) { _ = engine.setRenderBlock(nil, forSlot: slot, maximumFrames: 0) }
            measured("empty chain", expectDB: 0)
            (plugins + [replacement]).forEach { $0.unprepare() }
        } catch {
            T.expect(false, "chain: \(error.localizedDescription)")
        }
    }

    static func slotMoveTest() {
        print("\n[moving a plugin between slots (AUNBandEQ +6 and -2 dB)]")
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
            T.expect(engine.bypass(forSlot: 0) && !engine.bypass(forSlot: 2), "bypass travels with each plugin")
            T.expect(abs(gainDB() - 6) < 0.3, String(format: "after the move it sounds +6 dB (%.2f): none duplicated", gainDB()))
            engine.setBypass(false, forSlot: 0)
            T.expect(abs(gainDB() - 4) < 0.3, String(format: "both active: +4 dB (%.2f)", gainDB()))
            engine.swapSlots(0, 1, blocks: (b.renderBlock, nil), bypass: (false, false), maximumFrames: LoadedPlugin.maxFrames)
            T.expect(abs(gainDB() - 4) < 0.3, String(format: "to an empty slot: still +4 dB (%.2f)", gainDB()))
            T.expect(engine.readStats().renderErrors == 0, "0 render errors")
            for slot in 0..<UInt(SFX_PLUGIN_SLOTS) { _ = engine.setRenderBlock(nil, forSlot: slot, maximumFrames: 0) }
            [a, b].forEach { $0.unprepare() }
        } catch {
            T.expect(false, "move: \(error.localizedDescription)")
        }
    }

    static func silenceTest() {
        print("\n[silence: the chain stops rendering, and wakes up (AUDelay)]")
        do {
            let ref = PluginRef(type: kAudioUnitType_Effect, subtype: kAudioUnitSubType_Delay,
                                manufacturer: kAudioUnitManufacturer_Apple, name: "AUDelay")
            let plugin = try LoadedPlugin.instantiateSync(ref)
            plugin.au.parameterTree?.parameter(withAddress: AUParameterAddress(kDelayParam_DelayTime))?.value = 0.5
            try plugin.prepare(sampleRate: 48000)
            guard let engine = SelfTest.makeTestEngine() else { T.expect(false, "engine"); return }
            _ = engine.setRenderBlock(plugin.renderBlock, maximumFrames: LoadedPlugin.maxFrames)
            engine.idleAfterFrames = 48000   // 1 s, longer than the 0.5 s between echoes
            let s = sine(0.1, 1000)
            func pulls() -> UInt64 { engine.readStats().pullCalls }
            pump(engine, cycles: 10, frames: 480) { ch, i in ch < 2 ? s(i) : 0 }
            pump(engine, cycles: 40, frames: 480) { _, _ in 0 }
            let echo = pump(engine, cycles: 5, frames: 480) { _, _ in 0 }   // 0.5 s after the sound
            T.expect(peak(echo, channel: 0) > 0.001, "the echo still plays after the sound stops")
            pump(engine, cycles: 6000, frames: 480) { _, _ in 0 }            // 60 s
            let before = pulls()
            pump(engine, cycles: 100, frames: 480) { _, _ in 0 }
            T.expect(pulls() == before, "after the tail has died away the plugin is not called")
            let woken = pump(engine, cycles: 1, frames: 480) { ch, i in ch < 2 ? s(i) : 0 }
            T.expect(pulls() > before && peak(woken, channel: 0) > 0.01, "sound again: rendered from the first block")
            engine.idleAfterFrames = 0
            pump(engine, cycles: 6000, frames: 480) { _, _ in 0 }
            let always = pulls()
            pump(engine, cycles: 10, frames: 480) { _, _ in 0 }
            T.expect(pulls() > always, "idleAfterFrames 0: always rendered")
            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            plugin.unprepare()
        } catch {
            T.expect(false, "silence: \(error.localizedDescription)")
        }
    }

    // MARK: Third-party plugin

    static func thirdPartyTest(_ info: PluginInfo) {
        print("\n[plugin: \(info.manufacturer) / \(info.name)]")
        let started = Date()
        let plugin: LoadedPlugin
        do {
            plugin = try LoadedPlugin.instantiateSync(info.ref, options: LoadedPlugin.loadOptions)   // as the app does
        } catch {
            T.expect(false, "instantiate: \(error.localizedDescription)")
            return
        }
        T.expect(true, String(format: "instantiated in %.2f s (%@)", Date().timeIntervalSince(started), String(describing: type(of: plugin.au))))

        do {
            try plugin.prepare(sampleRate: 48000)
            T.expect(true, "Float32 stereo at 48 kHz accepted, maxFrames \(plugin.au.maximumFramesToRender)")
        } catch {
            T.expect(false, "prepare: \(error.localizedDescription)")
            return
        }
        T.expect(true, String(format: "plugin latency: %.2f ms", plugin.latencySeconds * 1000))

        guard let engine = SelfTest.makeTestEngine(), let render = plugin.renderBlock else { T.expect(false, "engine"); return }
        _ = engine.setRenderBlock(render, maximumFrames: LoadedPlugin.maxFrames)
        let s = sine(0.1, 1000)
        let out = pump(engine, cycles: 60, frames: 512, signal: { ch, i in ch < 2 ? s(i) : 0.2 })
        let stats = engine.readStats()
        print("       diag: errors \(stats.renderErrors) last \(CoreAudioError.describe(stats.lastRenderError)) pulls \(stats.pullCalls) cycles \(stats.cycles)")
        let pL = peak(out, channel: 0), pR = peak(out, channel: 1)
        T.expect(stats.renderErrors == 0, "60 render cycles without errors")
        T.expect(allFinite(out), "output without NaN/Inf")
        T.expect(pL > 0.001 && pR > 0.001, String(format: "signal at the output (peaks %.4f / %.4f with input 0.1)", pL, pR))
        T.expect(out.get(buffer: 0, channel: 3, frame: 100) == 0.2, "channels 3-6 untouched")

        // Sample-rate change: deallocate → reformat → allocate.
        _ = engine.setRenderBlock(nil, maximumFrames: 0)
        do {
            try plugin.prepare(sampleRate: 44100)
            _ = engine.setRenderBlock(plugin.renderBlock, maximumFrames: LoadedPlugin.maxFrames)
            pump(engine, cycles: 10, frames: 512, signal: { ch, i in ch < 2 ? s(i) : 0 })
            T.expect(engine.readStats().renderErrors == 0, "switch to 44.1 kHz and render without errors")
            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            try plugin.prepare(sampleRate: 96000)
            T.expect(true, "switch to 96 kHz accepted")
        } catch {
            T.expect(false, "sample rate change: \(error.localizedDescription)")
        }

        stateRoundTrip(plugin)
        viewControllerTest(plugin)
        plugin.unprepare()
    }

    static func stateRoundTrip(_ plugin: LoadedPlugin) {
        guard let parameter = plugin.au.parameterTree?.allParameters.first(where: {
            $0.flags.contains(.flag_IsWritable) && $0.maxValue > $0.minValue && $0.unit != .boolean && $0.unit != .indexed
        }) else {
            T.expect(plugin.stateData() != nil, "fullState serializable (no continuous parameters to compare)")
            return
        }
        let target = parameter.minValue + 0.37 * (parameter.maxValue - parameter.minValue)
        parameter.value = target
        let readBack = parameter.value
        guard let data = plugin.stateData() else { T.expect(false, "fullState serializable"); return }
        T.expect(true, "fullState serialized to a binary plist (\(data.count) bytes)")
        do {
            let copy = try LoadedPlugin.instantiateSync(plugin.ref, options: LoadedPlugin.loadOptions)
            // By name if the address is unknown: Soundtoys' addresses differ in every instance.
            func value() -> AUValue {
                let tree = copy.au.parameterTree
                return (tree?.parameter(withAddress: parameter.address)
                    ?? tree?.allParameters.first { $0.displayName == parameter.displayName })?.value ?? .nan
            }
            try copy.prepare(sampleRate: 48000)   // Soundtoys have no parameters until prepared
            defer { copy.unprepare() }
            let fresh = value()
            try copy.restore(stateData: data)
            let after = value()
            T.expect(abs(after - readBack) <= max(abs(readBack) * 0.001, 0.001),
                     "restore state in another instance: “\(parameter.displayName)” \(fresh) → \(after) (saved \(readBack))")
            try copy.prepare(sampleRate: 44100)
            T.expect(abs(value() - readBack) <= max(abs(readBack) * 0.001, 0.001),
                     "settings survive a sample rate change (\(value()))")
        } catch {
            T.expect(false, "restore state: \(error.localizedDescription)")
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
            T.expect(size.width > 10 && size.height > 10, "plugin interface available (\(Int(size.width))×\(Int(size.height)))")
        case .some(.none):
            T.expect(false, "the plugin returned no interface")
        case .none:
            T.expect(false, "requestViewController did not respond within 15 s")
        }
    }

    // MARK: Hot swap while "running"

    static func swapTest(from a: PluginInfo, to b: PluginInfo) {
        print("\n[hot plugin swap: \(a.name) → \(b.name)]")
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
            T.expect(engine.readStats().renderErrors == 0 && allFinite(out), "swap without errors and valid output")
            _ = engine.setRenderBlock(nil, maximumFrames: 0)
            pb.unprepare()
        } catch {
            T.expect(false, "swap: \(error.localizedDescription)")
        }
    }
}
