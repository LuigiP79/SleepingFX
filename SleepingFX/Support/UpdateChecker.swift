import AppKit
import Foundation

/// Looks for a newer release on GitHub: once a day if automatic checks are on, or when asked.
/// The only network request the app makes; it sends nothing but the app's version.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    struct Release: Equatable {
        let version: String
        let url: URL
    }

    /// A release newer than this app, if one has been found.
    @Published private(set) var available: Release?

    @Published var automatic: Bool = Settings.shared.checkUpdates {
        didSet {
            guard automatic != oldValue else { return }
            Settings.shared.checkUpdates = automatic
            Log.info("Buscar actualizaciones automáticamente: \(automatic ? "sí" : "no")")
            if automatic { checkIfDue() }
        }
    }

    private var timer: Timer?
    private var checking = false

    static var currentVersion: String {
        UserDefaults.standard.string(forKey: "DebugPretendVersion")
            ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    private init() {
        if let known = Settings.shared.knownRelease, Self.isNewer(known.version, than: Self.currentVersion) {
            available = known
        }
    }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard automatic else { return }
        if let last = Settings.shared.lastUpdateCheck, Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task { await check(manual: false) }
    }

    /// Checks now and always tells the result.
    func checkNow() {
        Task { await check(manual: true) }
    }

    func check(manual: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let latest = try await Self.fetchLatest()
            Settings.shared.lastUpdateCheck = Date()
            Settings.shared.knownRelease = latest
            let newer = Self.isNewer(latest.version, than: Self.currentVersion)
            available = newer ? latest : nil
            Log.info("Actualizaciones: última \(latest.version), instalada \(Self.currentVersion)")
            if manual { newer ? offer(latest) : tellUpToDate() }
        } catch {
            Log.warn("No se pudo buscar actualizaciones: \(error.localizedDescription)")
            if manual { tellFailure(error) }
        }
    }

    func openDownloadPage() {
        if let available { NSWorkspace.shared.open(available.url) }
    }

    // MARK: Dialogs

    private func offer(_ release: Release) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("SleepingFX %@ is available", release.version)
        alert.informativeText = L("You have version %@. Download the new version from GitHub and replace the app in Applications.",
                                  Self.currentVersion)
        alert.addButton(withTitle: L("Download"))
        alert.addButton(withTitle: L("Later"))
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.url) }
    }

    private func tellUpToDate() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("SleepingFX is up to date")
        alert.informativeText = L("Version %@ is the latest one.", Self.currentVersion)
        alert.runModal()
    }

    private func tellFailure(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("Could not check for updates")
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: GitHub

    nonisolated static func fetchLatest() async throws -> Release {
        var request = URLRequest(url: AppLinks.latestReleaseAPI, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SleepingFX/\(await currentVersion)", forHTTPHeaderField: "User-Agent")
        // Ephemeral: no cookies or cache written to disk.
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw PluginError(message: L("GitHub answered with code %@", String(http.statusCode)))
        }
        return try parse(data)
    }

    /// Reads the version and page of a release from GitHub's JSON.
    nonisolated static func parse(_ data: Data) throws -> Release {
        struct Payload: Decodable {
            let tag_name: String
            let html_url: URL
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
        return Release(version: version, url: payload.html_url)
    }

    /// Compares dotted version numbers: 1.10.0 is newer than 1.9.2.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let (x, y) = (parts(a), parts(b))
        for i in 0..<max(x.count, y.count) {
            let (p, q) = (i < x.count ? x[i] : 0, i < y.count ? y[i] : 0)
            if p != q { return p > q }
        }
        return false
    }
}
