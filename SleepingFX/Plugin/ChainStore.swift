import Foundation

/// The whole plugin chain at one moment: plugin, bypass and full state of each slot.
struct ChainSnapshot: Codable, Equatable {
    struct Slot: Codable, Equatable {
        var plugin: PluginRef?
        var bypassed = false
        var state: Data?
    }

    var slots: [Slot]
}

/// Chain snapshots kept as one property list per name in a folder.
struct ChainStore {
    let directory: URL

    private static let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Log.dataFolderName, isDirectory: true)
    /// Presets the user saves by name.
    static let presets = ChainStore(directory: base.appendingPathComponent("Presets", isDirectory: true))
    /// The chain of each output, for "a separate chain for each output".
    static let outputs = ChainStore(directory: base.appendingPathComponent("OutputChains", isDirectory: true))

    /// A name that can be a file name: no path separators, colons or leading dots.
    static func cleanName(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "∕")
            .replacingOccurrences(of: ":", with: "∶")
        while s.hasPrefix(".") { s.removeFirst() }
        return String(s.prefix(100))
    }

    func url(for name: String) -> URL {
        directory.appendingPathComponent(Self.cleanName(name)).appendingPathExtension("plist")
    }

    /// Stored names, sorted the way the Finder sorts them.
    func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "plist" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func contains(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: name).path)
    }

    func load(_ name: String) -> ChainSnapshot? {
        guard let data = try? Data(contentsOf: url(for: name)) else { return nil }
        return try? PropertyListDecoder().decode(ChainSnapshot.self, from: data)
    }

    func save(_ snapshot: ChainSnapshot, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(snapshot).write(to: url(for: name), options: .atomic)
    }

    /// Moves the file to the Trash, so a deleted preset can still be recovered.
    func delete(_ name: String) throws {
        try FileManager.default.trashItem(at: url(for: name), resultingItemURL: nil)
    }
}

extension DeviceRef {
    /// Stable name for files about this device: model and name for interfaces that can move
    /// between USB ports, the UID otherwise.
    var storageKey: String {
        if let modelUID, !modelUID.isEmpty { return ChainStore.cleanName("\(name) (\(modelUID))") }
        return ChainStore.cleanName(uid)
    }
}
