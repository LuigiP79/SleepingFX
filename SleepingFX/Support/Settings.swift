import Foundation

/// A device in the "processed devices" list. Matches by exact UID, or by model UID + name
/// so the same interface is still recognised when it is plugged into another USB port
/// (USB device UIDs include the port location).
struct DeviceRef: Codable, Hashable, Identifiable {
    var uid: String
    var name: String
    var modelUID: String?

    var id: String { uid }

    init(uid: String, name: String, modelUID: String?) {
        self.uid = uid
        self.name = name
        self.modelUID = modelUID
    }

    init(_ device: AudioDevice) {
        self.init(uid: device.uid, name: device.name, modelUID: device.modelUID)
    }

    func matches(_ device: AudioDevice) -> Bool {
        if device.uid == uid { return true }
        if let modelUID, !modelUID.isEmpty, device.modelUID == modelUID, device.name == name { return true }
        return false
    }
}

/// Identifies an Audio Unit component.
struct PluginRef: Codable, Hashable {
    var type: UInt32
    var subtype: UInt32
    var manufacturer: UInt32
    var name: String

    var key: String {
        "\(CA.fourCC(type))-\(CA.fourCC(subtype))-\(CA.fourCC(manufacturer))"
            .map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
            .reduce(into: "") { $0.append($1) }
    }
}

/// User settings persisted in UserDefaults.
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let enabled = "Enabled"
        static let processedDevices = "ProcessedDevices"
        static let selectedPlugin = "SelectedPlugin"          // single-plugin versions (migrated)
        static let selectedPlugins = "SelectedPlugins"
        static let slotBypass = "SlotBypass"
        static let hotKeys = "HotKeys"
        static let hotKeyHUD = "HotKeyHUD"
        static let clipWarning = "ClipWarning"
        static let bypass = "PluginBypass"
        static let bufferFrames = "BufferFrames"
        static let debugLogging = "DebugLogging"
        static let debugCommands = "DebugCommands"
        static let debugDryRun = "DebugDryRun"
        static let loadPluginsInProcess = "LoadPluginsInProcess"
        static let uncleanExits = "UncleanExits"
        static let chainPerOutput = "ChainPerOutput"
        static let chainOwner = "ChainOwner"
        static let welcomeShown = "WelcomeShown"
        static let checkUpdates = "CheckUpdates"
        static let lastUpdateCheck = "LastUpdateCheck"
        static let knownReleaseVersion = "KnownReleaseVersion"
        static let knownReleaseURL = "KnownReleaseURL"
    }

    var enabled: Bool {
        get { defaults.object(forKey: Key.enabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }

    var bypass: Bool {
        get { defaults.bool(forKey: Key.bypass) }
        set { defaults.set(newValue, forKey: Key.bypass) }
    }

    var bufferFrames: UInt32 {
        get {
            let v = defaults.integer(forKey: Key.bufferFrames)
            return v > 0 ? UInt32(v) : 512
        }
        set { defaults.set(Int(newValue), forKey: Key.bufferFrames) }
    }

    var debugLogging: Bool { defaults.bool(forKey: Key.debugLogging) }
    var debugCommands: Bool { defaults.bool(forKey: Key.debugCommands) }
    /// Test mode: run all the logic but never create a tap (no permission needed).
    var debugDryRun: Bool { defaults.bool(forKey: Key.debugDryRun) }

    /// Load plugins inside the app instead of in macOS's helper process (compatibility escape
    /// hatch; no menu item).
    var loadPluginsInProcess: Bool { defaults.bool(forKey: Key.loadPluginsInProcess) }

    /// Consecutive launches that ended without a clean quit (crash / force quit).
    var uncleanExits: Int {
        get { defaults.integer(forKey: Key.uncleanExits) }
        set { defaults.set(newValue, forKey: Key.uncleanExits) }
    }

    /// nil until first launch has seeded it.
    var processedDevices: [DeviceRef]? {
        get {
            guard let data = defaults.data(forKey: Key.processedDevices) else { return nil }
            return try? JSONDecoder().decode([DeviceRef].self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.processedDevices)
            } else {
                defaults.removeObject(forKey: Key.processedDevices)
            }
        }
    }

    static let pluginSlotCount = Int(SFX_PLUGIN_SLOTS)

    /// Pads or trims to exactly `pluginSlotCount` entries.
    static func slotArray<T>(_ list: [T], filler: T) -> [T] {
        Array((list + Array(repeating: filler, count: pluginSlotCount)).prefix(pluginSlotCount))
    }

    /// The plugin chosen for each slot (nil = empty). Migrates the single-plugin setting.
    var selectedPlugins: [PluginRef?] {
        get {
            if let data = defaults.data(forKey: Key.selectedPlugins),
               let list = try? JSONDecoder().decode([PluginRef?].self, from: data) {
                return Self.slotArray(list, filler: nil)
            }
            let legacy = defaults.data(forKey: Key.selectedPlugin).flatMap { try? JSONDecoder().decode(PluginRef.self, from: $0) }
            return Self.slotArray([legacy], filler: nil)
        }
        set {
            if let data = try? JSONEncoder().encode(Self.slotArray(newValue, filler: nil)) {
                defaults.set(data, forKey: Key.selectedPlugins)
                defaults.removeObject(forKey: Key.selectedPlugin)
            }
        }
    }

    var slotBypass: [Bool] {
        get { Self.slotArray(defaults.array(forKey: Key.slotBypass) as? [Bool] ?? [], filler: false) }
        set { defaults.set(Self.slotArray(newValue, filler: false), forKey: Key.slotBypass) }
    }

    /// Global shortcuts, keyed by `HotKeyAction.rawValue`.
    var hotKeys: [String: KeyCombo] {
        get {
            guard let data = defaults.data(forKey: Key.hotKeys) else { return [:] }
            return (try? JSONDecoder().decode([String: KeyCombo].self, from: data)) ?? [:]
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Key.hotKeys) }
        }
    }

    /// Each processed output keeps its own chain.
    var chainPerOutput: Bool {
        get { defaults.bool(forKey: Key.chainPerOutput) }
        set { defaults.set(newValue, forKey: Key.chainPerOutput) }
    }

    /// The output whose chain is loaded now (with `chainPerOutput`).
    var chainOwner: DeviceRef? {
        get { defaults.data(forKey: Key.chainOwner).flatMap { try? JSONDecoder().decode(DeviceRef.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.chainOwner)
            } else {
                defaults.removeObject(forKey: Key.chainOwner)
            }
        }
    }

    /// The welcome window has been seen (or the app was already set up).
    var welcomeShown: Bool {
        get { defaults.bool(forKey: Key.welcomeShown) }
        set { defaults.set(newValue, forKey: Key.welcomeShown) }
    }

    /// Look for new versions once a day.
    var checkUpdates: Bool {
        get { defaults.object(forKey: Key.checkUpdates) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.checkUpdates) }
    }

    var lastUpdateCheck: Date? {
        get { defaults.object(forKey: Key.lastUpdateCheck) as? Date }
        set { defaults.set(newValue, forKey: Key.lastUpdateCheck) }
    }

    /// The latest release seen on GitHub.
    var knownRelease: UpdateChecker.Release? {
        get {
            guard let version = defaults.string(forKey: Key.knownReleaseVersion),
                  let url = defaults.url(forKey: Key.knownReleaseURL) else { return nil }
            return UpdateChecker.Release(version: version, url: url)
        }
        set {
            defaults.set(newValue?.version, forKey: Key.knownReleaseVersion)
            defaults.set(newValue?.url, forKey: Key.knownReleaseURL)
        }
    }

    /// Show a short on-screen notice when a shortcut is used.
    var hotKeyHUD: Bool {
        get { defaults.object(forKey: Key.hotKeyHUD) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.hotKeyHUD) }
    }

    /// Change the menu bar icon while the output goes over 0 dBFS.
    var clipWarning: Bool {
        get { defaults.object(forKey: Key.clipWarning) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.clipWarning) }
    }
}
