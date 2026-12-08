import Foundation
import os

/// Logging to the unified log (subsystem com.sleepingfx.SleepingFX) and to
/// ~/Library/Logs/SleepingFX/SleepingFX.log, which is easy to attach to a bug report.
enum Log {
    private static let logger = Logger(subsystem: "com.sleepingfx.SleepingFX", category: "app")
    private static let queue = DispatchQueue(label: "com.sleepingfx.log", qos: .utility)
    private static let maxFileSize: UInt64 = 2 * 1024 * 1024

    /// "SleepingFX" for the real app. A test copy with another bundle identifier (used for automated
    /// checks while the real app keeps running) gets its own log and data folders.
    static let dataFolderName: String = {
        let id = Bundle.main.bundleIdentifier ?? "com.sleepingfx.SleepingFX"
        return id == "com.sleepingfx.SleepingFX" ? "SleepingFX" : id
    }()

    static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/\(Log.dataFolderName)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("SleepingFX.log")
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func info(_ message: String) { write("INFO", message); logger.info("\(message, privacy: .public)") }
    static func warn(_ message: String) { write("WARN", message); logger.warning("\(message, privacy: .public)") }
    static func error(_ message: String) { write("ERROR", message); logger.error("\(message, privacy: .public)") }
    static func debug(_ message: String) {
        guard Settings.shared.debugLogging else { return }
        write("DEBUG", message)
        logger.debug("\(message, privacy: .public)")
    }

    private static func write(_ level: String, _ message: String) {
        let now = Date()
        queue.async {
            let line = "\(formatter.string(from: now)) [\(level)] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? UInt64, size > maxFileSize {
                let old = fileURL.deletingPathExtension().appendingPathExtension("1.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: fileURL, to: old)
            }
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(atPath: fileURL.path, contents: data)
                return
            }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }
    }
}
