import AudioToolbox
import AVFoundation
import Foundation

/// An installed effect Audio Unit.
struct PluginInfo: Identifiable, Hashable {
    let ref: PluginRef
    let manufacturer: String
    var id: String { ref.key }
    var name: String { ref.name }
}

struct PluginGroup: Identifiable {
    let manufacturer: String
    let plugins: [PluginInfo]
    var id: String { manufacturer }
}

enum PluginCatalog {
    static let effectTypes: Set<OSType> = [kAudioUnitType_Effect, kAudioUnitType_MusicEffect]

    /// All installed effect / music-effect AUs (v2 and v3), sorted by manufacturer then name.
    static func installedEffects() -> [PluginInfo] {
        let components = AVAudioUnitComponentManager.shared().components { component, _ in
            effectTypes.contains(component.audioComponentDescription.componentType)
        }
        return components.map { c in
            let d = c.audioComponentDescription
            return PluginInfo(ref: PluginRef(type: d.componentType, subtype: d.componentSubType,
                                             manufacturer: d.componentManufacturer, name: c.name),
                              manufacturer: c.manufacturerName.isEmpty ? CA.fourCC(d.componentManufacturer) : c.manufacturerName)
        }
        .sorted {
            let m = $0.manufacturer.localizedCaseInsensitiveCompare($1.manufacturer)
            return m == .orderedSame ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending : m == .orderedAscending
        }
    }

    static func grouped(_ plugins: [PluginInfo]) -> [PluginGroup] {
        var order: [String] = []
        var byManufacturer: [String: [PluginInfo]] = [:]
        for p in plugins {
            if byManufacturer[p.manufacturer] == nil { order.append(p.manufacturer) }
            byManufacturer[p.manufacturer, default: []].append(p)
        }
        return order.map { PluginGroup(manufacturer: $0, plugins: byManufacturer[$0] ?? []) }
    }
}

struct PluginError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A hosted Audio Unit, configured for stereo Float32 at the session sample rate.
///
/// Main-thread object. The render block it hands out is called from the IO thread by
/// SFXIOEngine; it must be removed from the engine before `unprepare()` or release.
final class LoadedPlugin {
    static let maxFrames: AUAudioFrameCount = 4096

    let ref: PluginRef
    let au: AUAudioUnit
    private(set) var preparedSampleRate: Double?
    /// Prepared at least once: from then on its settings are worth keeping across `prepare`.
    private var hasSettings = false
    /// Last state written to disk (to skip identical writes).
    var lastSavedState: Data?

    private init(ref: PluginRef, au: AUAudioUnit) {
        self.ref = ref
        self.au = au
    }

    var description: AudioComponentDescription {
        AudioComponentDescription(componentType: ref.type, componentSubType: ref.subtype,
                                  componentManufacturer: ref.manufacturer, componentFlags: 0, componentFlagsMask: 0)
    }

    /// Instantiates on the main thread. AUv2 plugins (JUCE-based ones in particular) expect
    /// to be created on the thread that later drives their UI and state calls; creating them
    /// on a background thread can make them crash later.
    @MainActor
    static func instantiate(_ ref: PluginRef) async throws -> LoadedPlugin {
        let desc = AudioComponentDescription(componentType: ref.type, componentSubType: ref.subtype,
                                             componentManufacturer: ref.manufacturer, componentFlags: 0, componentFlagsMask: 0)
        guard isInstalled(ref) else {
            throw PluginError(message: L("The plugin “%@” is not installed", ref.name))
        }
        // Let the menu show "Cargando…" before the (blocking) load.
        await Task.yield()
        let au: AUAudioUnit = try await withCheckedThrowingContinuation { continuation in
            func open(_ options: AudioComponentInstantiationOptions) {
                AUAudioUnit.instantiate(with: desc, options: options) { unit, error in
                    if let unit {
                        continuation.resume(returning: unit)
                    } else if options.contains(.loadOutOfProcess) {
                        Log.warn("“\(ref.name)” does not load in a separate process (\(error?.localizedDescription ?? "?")); loading it in-process")
                        DispatchQueue.main.async { open([]) }
                    } else {
                        continuation.resume(throwing: error ?? PluginError(message: L("Could not open “%@”", ref.name)))
                    }
                }
            }
            open(loadOptions)
        }
        return LoadedPlugin(ref: ref, au: au)
    }

    /// Plugins run in macOS's own helper process (AUHostingService), shared by all the slots. It
    /// exits when its last plugin is released, and that is the only way to stop the background
    /// threads some plugins start when loaded and keep running even after being released.
    /// `LoadPluginsInProcess` goes back to loading them inside SleepingFX.
    static var loadOptions: AudioComponentInstantiationOptions {
        Settings.shared.loadPluginsInProcess ? [] : .loadOutOfProcess
    }

    static func isInstalled(_ ref: PluginRef) -> Bool {
        let desc = AudioComponentDescription(componentType: ref.type, componentSubType: ref.subtype,
                                             componentManufacturer: ref.manufacturer, componentFlags: 0, componentFlagsMask: 0)
        return AudioComponentFindNext(nil, [desc]) != nil
    }

    /// Synchronous variant for the self-test.
    static func instantiateSync(_ ref: PluginRef, options: AudioComponentInstantiationOptions = []) throws -> LoadedPlugin {
        let desc = AudioComponentDescription(componentType: ref.type, componentSubType: ref.subtype,
                                             componentManufacturer: ref.manufacturer, componentFlags: 0, componentFlagsMask: 0)
        return LoadedPlugin(ref: ref, au: try AUAudioUnit(componentDescription: desc, options: options))
    }

    /// (Re)allocates render resources for stereo in/out at `sampleRate`. Idempotent. Some
    /// plugins (Soundtoys) go back to their defaults here, so the settings are put back after.
    func prepare(sampleRate: Double) throws {
        if preparedSampleRate == sampleRate, au.renderResourcesAllocated { return }
        let settings = hasSettings ? au.fullState : nil
        unprepare()
        guard au.inputBusses.count > 0, au.outputBusses.count > 0 else {
            throw PluginError(message: L("“%@” is not an effect with an input and an output", ref.name))
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw PluginError(message: L("Invalid stereo format at %@ Hz", String(sampleRate)))
        }
        do {
            try au.inputBusses[0].setFormat(format)
            try au.outputBusses[0].setFormat(format)
            // Busses of bridged AUv2 units start disabled; a disabled input bus is never
            // pulled (render fails with kAudioUnitErr_NoConnection or yields silence).
            au.inputBusses[0].isEnabled = true
            au.outputBusses[0].isEnabled = true
        } catch {
            throw PluginError(message: L("“%@” does not accept stereo at %@ Hz (%@)", ref.name, String(Int(sampleRate)), error.localizedDescription))
        }
        au.maximumFramesToRender = Self.maxFrames
        do {
            try au.allocateRenderResources()
        } catch {
            throw PluginError(message: L("“%@” could not prepare the audio (%@)", ref.name, error.localizedDescription))
        }
        preparedSampleRate = sampleRate
        hasSettings = true
        if let settings { au.fullState = settings }
    }

    func unprepare() {
        if au.renderResourcesAllocated { au.deallocateRenderResources() }
        preparedSampleRate = nil
    }

    /// The render block, only while render resources are allocated.
    var renderBlock: AURenderBlock? {
        au.renderResourcesAllocated ? au.renderBlock : nil
    }

    var latencySeconds: Double { au.latency }

    // MARK: State

    /// The plugin's full state as a binary property list.
    func stateData() -> Data? {
        guard let state = au.fullState else { return nil }
        do {
            return try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        } catch {
            Log.warn("State of “\(ref.name)” not serializable: \(error.localizedDescription)")
            return nil
        }
    }

    /// Call it after `prepare` (see there).
    func restore(stateData data: Data) throws {
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = object as? [String: Any] else {
            throw PluginError(message: L("The saved state of “%@” has an unexpected format", ref.name))
        }
        au.fullState = dict
        lastSavedState = data
    }
}

/// Plugin states on disk, in ~/Library/Application Support/SleepingFX/PluginStates/:
/// `slot<N>-<type-subtype-manufacturer>.plist` per chain slot, plus
/// `<type-subtype-manufacturer>.plist` with the plugin's most recent state in any slot (used
/// when a plugin is put into a slot for the first time, and written by older versions).
enum PluginStateStore {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("\(Log.dataFolderName)/PluginStates", isDirectory: true)
    }()

    static func url(for ref: PluginRef, slot: Int? = nil) -> URL {
        let name = slot.map { "slot\($0 + 1)-\(ref.key)" } ?? ref.key
        return directory.appendingPathComponent(name).appendingPathExtension("plist")
    }

    /// Binary plists of equal dictionaries are not always byte-identical; compare the content.
    static func sameContent(_ a: Data, _ b: Data) -> Bool {
        if a == b { return true }
        guard let da = try? PropertyListSerialization.propertyList(from: a, options: [], format: nil) as? NSDictionary,
              let db = try? PropertyListSerialization.propertyList(from: b, options: [], format: nil) as? NSDictionary else {
            return false
        }
        return da.isEqual(db)
    }

    /// The slot's own state, else the plugin's most recent one.
    static func load(_ ref: PluginRef, slot: Int) -> Data? {
        (try? Data(contentsOf: url(for: ref, slot: slot))) ?? (try? Data(contentsOf: url(for: ref)))
    }

    /// Writes the plugin's current state if it changed since the last save (always with
    /// `force`, e.g. after the plugin moved to another slot). Returns true if written.
    @discardableResult
    static func save(_ plugin: LoadedPlugin, slot: Int, force: Bool = false) -> Bool {
        guard let data = plugin.stateData() else { return false }
        if !force, let last = plugin.lastSavedState, sameContent(last, data) { return false }
        do {
            try write(data, for: plugin.ref, slot: slot)
            plugin.lastSavedState = data
            Log.info("State of “\(plugin.ref.name)” (slot \(slot + 1)) saved (\(data.count) bytes)")
            return true
        } catch {
            Log.error("Could not save the state of “\(plugin.ref.name)”: \(error.localizedDescription)")
            return false
        }
    }

    /// Stores `data` as the state of `ref` in `slot` (and as its most recent state).
    static func write(_ data: Data, for ref: PluginRef, slot: Int) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: ref, slot: slot), options: .atomic)
        try data.write(to: url(for: ref), options: .atomic)
    }
}
