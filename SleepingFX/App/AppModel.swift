import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// What the menu shows about the audio path.
enum EngineState: Equatable {
    case disabled
    case idle(String)
    case waitingForPermission
    case starting
    case processing
    case error(String)
}

/// Central coordinator. Lives on the main actor; Core Audio set-up and tear-down run on
/// `engineQueue` so a slow or wedged device can never freeze the menu. Every operation that
/// changes the audio path (reconcile, plugin change) is serialised through `enqueue`.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // MARK: Published state

    @Published private(set) var state: EngineState = .idle(L("Starting…"))
    @Published private(set) var defaultOutput: AudioDevice?
    @Published private(set) var sessionInfo: String?
    @Published private(set) var permission: CapturePermission = CapturePermission.current

    static let slotCount = Settings.pluginSlotCount

    /// What the menu shows about one slot of the plugin chain.
    struct SlotState: Equatable {
        var ref: PluginRef?
        /// Ready to use: running, or resting until it is needed (see `restPlugins`).
        var loaded = false
        var loading = false
        var bypassed = false
        var status: String?
    }

    @Published private(set) var pluginGroups: [PluginGroup] = []
    @Published private(set) var slots: [SlotState] = zip(Settings.shared.selectedPlugins, Settings.shared.slotBypass)
        .map { SlotState(ref: $0, bypassed: $1) }
    @Published private(set) var presetNames: [String] = ChainStore.presets.names()
    @Published private(set) var pluginLatencyMs: Double = 0
    @Published private(set) var totalLatencyMs: Double?

    @Published var enabled: Bool = Settings.shared.enabled {
        didSet {
            guard enabled != oldValue else { return }
            Settings.shared.enabled = enabled
            Log.info("Processing turned \(enabled ? "on" : "off") by the user")
            requestReconcile()
        }
    }

    @Published var bypass: Bool = Settings.shared.bypass {
        didSet {
            guard bypass != oldValue else { return }
            Settings.shared.bypass = bypass
            session?.engine?.bypass = bypass
            updateLatency()
            Log.info("Whole-chain bypass \(bypass ? "on" : "off")")
        }
    }

    /// Each processed output keeps its own chain; switching outputs swaps the chain.
    @Published var chainPerOutput: Bool = Settings.shared.chainPerOutput {
        didSet {
            guard chainPerOutput != oldValue else { return }
            Settings.shared.chainPerOutput = chainPerOutput
            // The chain loaded now belongs to the current output, if it is processed.
            chainOwner = chainPerOutput ? defaultOutput.flatMap { device in processedDevices.first { $0.matches(device) } } : nil
            Log.info("One chain per output: \(chainPerOutput ? "yes" : "no")")
        }
    }

    /// The output whose chain is loaded now (with `chainPerOutput`).
    private var chainOwner: DeviceRef? = Settings.shared.chainOwner {
        didSet { Settings.shared.chainOwner = chainOwner }
    }

    @Published private(set) var outputDevices: [AudioDevice] = []
    @Published private(set) var processedDevices: [DeviceRef] = []

    /// The output went over full scale. Nothing is done to the sound: the user only gets told.
    struct ClipEvent: Equatable {
        let date: Date
        /// Highest output sample, linear (above 1).
        let peak: Float
        /// The captured sound was already over full scale before the plugins.
        let inSource: Bool

        var peakDB: Double { 20 * log10(Double(peak)) }
    }

    /// Latest moment the output went over 0 dBFS, for the menu.
    @Published private(set) var lastClip: ClipEvent?
    /// Over 0 dBFS within the last few seconds: the menu bar icon shows it.
    @Published private(set) var clippingNow = false

    @Published var clipWarning: Bool = Settings.shared.clipWarning {
        didSet {
            guard clipWarning != oldValue else { return }
            Settings.shared.clipWarning = clipWarning
            Log.info("Clipping warning on the icon: \(clipWarning ? "yes" : "no")")
        }
    }

    /// Samples above ±1.0 are cut when the driver converts to the converter's integer format.
    /// Exactly 1.0 (a track normalized to 0 dBFS) is not reported.
    nonisolated static func clipEvent(inputPeak: Float, outputPeak: Float, at date: Date) -> ClipEvent? {
        guard outputPeak > 1, outputPeak.isFinite else { return nil }
        return ClipEvent(date: date, peak: outputPeak, inSource: inputPeak > 1)
    }

    @Published var bufferFrames: UInt32 = Settings.shared.bufferFrames {
        didSet {
            guard bufferFrames != oldValue else { return }
            Settings.shared.bufferFrames = bufferFrames
            Log.info("Buffer: \(bufferFrames) samples")
            requestReconcile()
        }
    }

    static let bufferChoices: [UInt32] = [128, 256, 512, 1024, 2048]

    @Published private(set) var launchAtLogin = false
    @Published private(set) var launchAtLoginNeedsApproval = false

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.set(enabled)
            Log.info("Open at login: \(enabled ? "yes" : "no") (status \(LoginItem.status.rawValue))")
        } catch {
            Log.error("Open at login: \(error.localizedDescription)")
        }
        launchAtLogin = LoginItem.isEnabled
        launchAtLoginNeedsApproval = LoginItem.needsApproval
        if launchAtLoginNeedsApproval { LoginItem.openSettings() }
    }

    // MARK: Private state

    private var engineQueue = DispatchQueue(label: "com.sleepingfx.engine", qos: .userInitiated)
    private var session: CaptureSession?
    private var plugins: [LoadedPlugin?] = Array(repeating: nil, count: AppModel.slotCount)
    private var pluginWindows: [PluginWindowController?] = Array(repeating: nil, count: AppModel.slotCount)
    private var lastOperation: Task<Void, Never>?
    private var reconcileQueued = false
    private var statsTimer: Timer?
    private var autosaveTimer: Timer?
    private var restItem: DispatchWorkItem?
    /// Seconds without processing before the plugins are unloaded.
    private static let restDelay: TimeInterval = 15
    private var lastRenderErrors: UInt64 = 0
    private var hostRecoveries: [Date] = []
    private var permissionRequestInFlight = false
    private var catalogObserver: NSObjectProtocol?
    /// Plugins the IO thread might still be using after a failed swap; never deallocated.
    private var leakedPlugins: [LoadedPlugin] = []

    private var systemListeners: [PropertyListener] = []
    private var deviceListeners: [PropertyListener] = []
    private var listenedDeviceID: AudioObjectID?
    private var debounceItem: DispatchWorkItem?
    private var retryItem: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []

    /// System asleep: keep everything torn down until wake.
    private var suspended = false
    /// Forces the next reconcile to rebuild even if the configuration looks unchanged.
    private var forceRebuild = false
    private var startFailures = 0
    /// Configuration whose start failed. While nothing relevant changes, notifications (our own
    /// aggregate being created and destroyed fires the device-list one) must not bypass the
    /// retry back-off; only the retry timer, a wake or a real change starts a new attempt.
    private var lastFailedConfig: SessionConfig?
    private var watchdogRebuilds: [Date] = []
    private var lastCycles: UInt64 = 0
    private var stalledChecks = 0
    private var lastMismatches: UInt64 = 0
    /// Stats periods (2 s each) the clipping icon stays up after the last clip.
    private var clipHold = 0
    private var lastClipLog: Date?

    private init() {}

    // MARK: Lifecycle

    func start() {
        Log.info("SleepingFX \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") started (pid \(getpid()))")
        statsTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.periodicStatus() }
        }
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.savePluginStates() }
        }
        DebugCommands.installIfEnabled(model: self)
        HotKeyCenter.shared.start { [weak self] action in self?.perform(action) }
        reloadCatalog()
        catalogObserver = NotificationCenter.default.addObserver(
            forName: AVAudioUnitComponentManager.registrationsChangedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadCatalog() }
        }
        refreshDevices()
        loadProcessedDevices()
        installSystemListeners()
        installWorkspaceObservers()
        // Crash-loop guard: the counter is reset on a clean quit. If the last two runs
        // ended abruptly (most likely inside a plugin), start without the plugin.
        let unclean = Settings.shared.uncleanExits
        Settings.shared.uncleanExits = unclean + 1
        for (slot, saved) in Settings.shared.selectedPlugins.enumerated() {
            guard let saved else { continue }
            if unclean >= 2 {
                slots[slot].status = L("Not loaded: SleepingFX quit unexpectedly %@ times. Use “Rescan and Reload Plugins” or choose it again.", String(unclean))
                Log.warn("Plugin “\(saved.name)” (slot \(slot + 1)) not loaded after \(unclean) unexpected quits")
            } else if LoadedPlugin.isInstalled(saved) {
                slots[slot].loaded = true   // resting: startSession loads it if there is something to process
            } else {
                slots[slot].status = L("The plugin “%@” is not installed", saved.name)
                Log.warn("Plugin “\(saved.name)” (slot \(slot + 1)) is not installed")
            }
        }
        launchAtLogin = LoginItem.isEnabled
        requestReconcile()
        showWelcomeOnFirstLaunch()
    }

    /// Once: on a first launch, or after an update from a version without it if nothing is set up yet.
    private func showWelcomeOnFirstLaunch() {
        guard !Settings.shared.welcomeShown else { return }
        Settings.shared.welcomeShown = true
        let configured = !processedDevices.isEmpty && slots.contains { $0.ref != nil }
        guard !configured else { return }
        Log.info("First launch: welcome window")
        DispatchQueue.main.async { WelcomeWindowController.show() }
    }

    /// Generic outputs and a plugin for the screenshots in the documentation (self-test only:
    /// the app is not started, so nothing is saved or processed).
    func useScreenshotFixture(spanish: Bool) {
        func device(_ id: AudioObjectID, _ name: String) -> AudioDevice {
            AudioDevice(id: id, uid: "fixture-\(id)", name: name, modelUID: nil, transportType: 0, outputChannels: 2)
        }
        outputDevices = [
            device(9001, spanish ? "Altavoces del MacBook Pro" : "MacBook Pro Speakers"),
            device(9002, spanish ? "Interfaz de audio USB" : "USB Audio Interface"),
            device(9003, spanish ? "Auriculares" : "Headphones"),
        ]
        defaultOutput = outputDevices[1]
        processedDevices = [DeviceRef(outputDevices[1])]
        permission = .authorized
        slots[0] = SlotState(ref: PluginRef(type: kAudioUnitType_Effect, subtype: kAudioUnitSubType_NBandEQ,
                                            manufacturer: kAudioUnitManufacturer_Apple, name: "AUNBandEQ"),
                             loaded: true)
    }

    /// Called on quit: save the plugin state and tear the tap down so the system's audio is
    /// unmuted before the process exits. Never waits more than 3 s on Core Audio (the tap and
    /// the private aggregate die with the process anyway).
    func shutdown() {
        savePluginStates()
        systemListeners.removeAll()
        deviceListeners.removeAll()
        let s = session
        session = nil
        var stopped = true
        if let s {
            let done = DispatchSemaphore(value: 0)
            engineQueue.async { s.stop(); done.signal() }
            if done.wait(timeout: .now() + 3) == .timedOut {
                stopped = false
                Log.error("Core Audio did not respond on quit")
            }
        }
        for window in pluginWindows { window?.tearDown() }
        if stopped { for plugin in plugins { plugin?.unprepare() } }
        Settings.shared.uncleanExits = 0
        Log.info("SleepingFX quit")
    }

    // MARK: Serialised operations

    /// Runs `operation` after every previously enqueued operation has finished.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = lastOperation
        lastOperation = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    /// Runs Core Audio work off the main thread. If it does not finish within `timeout`
    /// (a wedged driver, a device that vanished mid-call) the caller gets an error and later
    /// operations use a fresh queue; `onLate` runs if the abandoned work finishes after all
    /// (used to stop a session that started too late, so it never keeps running unowned).
    private func onEngineQueue<T>(timeout: TimeInterval = 10,
                                  onLate: ((T) -> Void)? = nil,
                                  _ work: @escaping () throws -> T) async throws -> T {
        let queue = engineQueue
        let gate = ResumeGate()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let result = Result { try work() }
                if gate.claim() {
                    continuation.resume(with: result)
                } else {
                    Log.warn("A Core Audio operation finished after it was abandoned; undoing it")
                    if case .success(let value) = result { onLate?(value) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard gate.claim() else { return }
                MainActor.assumeIsolated {
                    Log.error("Core Audio is not responding (> \(Int(timeout)) s); abandoning the operation")
                    self?.engineQueue = DispatchQueue(label: "com.sleepingfx.engine.\(UUID().uuidString)", qos: .userInitiated)
                }
                continuation.resume(throwing: EngineQueueTimeout())
            }
        }
    }

    func requestReconcile() {
        guard !reconcileQueued else { return }
        reconcileQueued = true
        enqueue { [weak self] in
            guard let self else { return }
            self.reconcileQueued = false
            await self.reconcile()
        }
    }

    /// Coalesces bursts of Core Audio notifications (a device change fires several).
    private func scheduleReconcile(_ reason: String) {
        Log.debug("change: \(reason)")
        debounceItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.requestReconcile() }
        }
        debounceItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    // MARK: Devices

    private func refreshDevices() {
        outputDevices = CA.outputDevices()
        defaultOutput = CA.defaultOutputDeviceID().flatMap(CA.device)
        if defaultOutput?.id != listenedDeviceID { listenToDefaultOutput() }
    }

    private func loadProcessedDevices() {
        if let saved = Settings.shared.processedDevices {
            processedDevices = saved
            return
        }
        // First launch: nothing is processed until the user picks an output in the menu.
        processedDevices = []
        Settings.shared.processedDevices = processedDevices
        Log.info("First launch: no processed devices yet")
    }

    func isProcessed(_ device: AudioDevice) -> Bool {
        processedDevices.contains { $0.matches(device) }
    }

    func toggleProcessed(_ device: AudioDevice) {
        if isProcessed(device) {
            processedDevices.removeAll { $0.matches(device) }
            Log.info("“\(device.name)” removed from the list")
        } else {
            processedDevices.append(DeviceRef(device))
            Log.info("“\(device.name)” added to the list")
        }
        Settings.shared.processedDevices = processedDevices
        requestReconcile()
    }

    func removeProcessed(_ ref: DeviceRef) {
        processedDevices.removeAll { $0 == ref }
        Settings.shared.processedDevices = processedDevices
        Log.info("“\(ref.name)” removed from the list")
        requestReconcile()
    }

    /// Processed devices that are not connected right now.
    var disconnectedProcessedDevices: [DeviceRef] {
        processedDevices.filter { ref in !outputDevices.contains { ref.matches($0) } }
    }

    private func installSystemListeners() {
        let system = CA.systemObject
        systemListeners = [
            PropertyListener(object: system, selector: kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReconcile("default output") }
            },
            PropertyListener(object: system, selector: kAudioHardwarePropertyDevices) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReconcile("device list") }
            },
        ]
    }

    /// Listens to the device that is currently the default output (whether or not it is
    /// processed), so sample-rate / layout changes and disconnection are noticed at once.
    private func listenToDefaultOutput() {
        deviceListeners.removeAll()
        listenedDeviceID = defaultOutput?.id
        guard let id = defaultOutput?.id else { return }
        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyScope, String)] = [
            (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, "sample rate"),
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput, "stream configuration"),
            (kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput, "stereo pair"),
            (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, "device disconnected"),
        ]
        deviceListeners = selectors.compactMap { selector, scope, reason in
            guard CA.has(id, selector, scope) else { return nil }
            return PropertyListener(object: id, selector: selector, scope: scope) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReconcile(reason) }
            }
        }
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Log.info("System going to sleep: stopping")
                    self.suspended = true
                    self.savePluginStates()
                    self.requestReconcile()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    Log.info("System woke up")
                    // Give USB audio interfaces a moment to come back.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.suspended = false
                            self.startFailures = 0
                            self.forceRebuild = true
                            self.requestReconcile()
                        }
                    }
                }
            },
        ]
    }

    // MARK: Reconcile

    private func desiredConfig() -> SessionConfig? {
        guard enabled, !suspended, let device = defaultOutput, isProcessed(device), CA.isAlive(device.id),
              let rate = CA.nominalSampleRate(device.id), rate > 0 else { return nil }
        let stereo = CA.preferredStereoChannels(device.id)
        return SessionConfig(deviceID: device.id, deviceUID: device.uid, deviceName: device.name,
                             sampleRate: rate, bufferFrames: bufferFrames,
                             outputLayout: CA.streamLayout(device.id, scope: kAudioObjectPropertyScopeOutput),
                             stereoPair: [stereo.0, stereo.1])
    }

    private func idleState() -> EngineState {
        if !enabled { return .disabled }
        if suspended { return .idle(L("Paused while the Mac sleeps")) }
        guard let device = defaultOutput else { return .idle(L("No audio output")) }
        if processedDevices.isEmpty { return .idle(L("Choose an output in “Processed Devices”")) }
        if !isProcessed(device) { return .idle(L("Not processing: %@", device.name)) }
        return .idle(L("%@ is not available", device.name))
    }

    private func reconcile() async {
        refreshDevices()
        let desired = desiredConfig()

        if let session, session.config == desired, !forceRebuild { return }
        if session == nil, let desired, desired == lastFailedConfig, !forceRebuild { return }
        if session != nil || desired != nil {
            Log.info("Reconcile: \(session.map { "\($0.config.deviceName) @\($0.config.sampleRate)" } ?? "no session") → " +
                     "\(desired.map { "\($0.deviceName) @\($0.sampleRate)" } ?? "no session")\(forceRebuild ? " (forced)" : "")")
        }
        // A real change (not the retry timer re-trying the same configuration) gets a fresh
        // retry budget.
        if desired != lastFailedConfig { startFailures = 0 }
        forceRebuild = false
        retryItem?.cancel()
        retryItem = nil

        await stopSession()
        if desired != nil { await switchChainForCurrentOutput() }

        guard let desired else {
            lastFailedConfig = nil
            state = idleState()
            // Running fine with nothing loaded: a later force quit is not a plugin crash.
            Settings.shared.uncleanExits = min(Settings.shared.uncleanExits, 1)
            scheduleRest()
            return
        }
        guard await ensureCapturePermission() else { scheduleRest(); return }
        await startSession(desired)
    }

    private func stopSession() async {
        guard let old = session else { return }
        session = nil
        sessionInfo = nil
        totalLatencyMs = nil
        do {
            try await onEngineQueue(timeout: 8) { old.stop() }
            Log.info("Session stopped (\(old.config.deviceName))")
        } catch {
            Log.error("Stop session: \(error.localizedDescription)")
        }
    }

    private func startSession(_ config: SessionConfig) async {
        state = .starting
        restItem?.cancel()
        await wakePlugins()
        let chain = prepareChain(sampleRate: config.sampleRate)
        if Settings.shared.debugDryRun {
            // Test mode: everything except creating the tap/aggregate.
            if UserDefaults.standard.bool(forKey: "DebugFailStart") {
                startFailed(config, message: L("Simulated failure"))
                return
            }
            session = CaptureSession(config: config)
            state = .processing
            sessionInfo = L("SIMULATED · %@", Self.formatRate(config.sampleRate))
            Log.info("DRY RUN: would process \(config.deviceName) at \(config.sampleRate) Hz, layout \(config.outputLayout), " +
                     "stereo \(config.stereoPair), chain \(chainDescription(chain))")
            return
        }
        let newSession = CaptureSession(config: config)
        do {
            try await onEngineQueue(timeout: 15, onLate: { newSession.stop() }) {
                try newSession.start(chain: chain)
            }
            session = newSession
            lastFailedConfig = nil
            state = .processing
            lastCycles = 0
            stalledChecks = 0
            lastMismatches = 0
            lastRenderErrors = 0
            sessionInfo = L("%@ · buffer %@", Self.formatRate(config.sampleRate), String(newSession.actualBufferFrames))
            updateLatency()
            Log.info("Processing \(config.deviceName) at \(config.sampleRate) Hz, chain \(chainDescription(chain))")
        } catch {
            // After a timeout the start may still be running on the abandoned queue; its
            // `onLate` handler stops it. Otherwise clean up whatever was half-built.
            if !(error is EngineQueueTimeout) {
                _ = try? await onEngineQueue(timeout: 8) { newSession.stop() }
            }
            startFailed(config, message: error.localizedDescription)
        }
    }

    /// Retries with back-off (1, 2, 4, 8, 16 s), then gives up until something changes.
    private func startFailed(_ config: SessionConfig, message: String) {
        startFailures += 1
        lastFailedConfig = config
        Log.error("Could not start on \(config.deviceName) (attempt \(startFailures)): \(message)")
        guard startFailures <= 5 else {
            state = .error(message)
            scheduleRest()
            return
        }
        let delay = pow(2, Double(startFailures - 1))
        state = .error(L("%@ — retrying in %@ s", message, String(Int(delay))))
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.forceRebuild = true
                self?.requestReconcile()
            }
        }
        retryItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Called every 2 s: rebuilds the session if the IOProc stopped being called or keeps
    /// receiving buffers it did not expect (the device changed under us).
    private func watchdog(_ stats: SFXEngineStats) {
        // With the tap's auto-start, the aggregate does not run until an app plays something:
        // no cycles while nothing is playing is normal (and free), not a stall.
        if stats.cycles == lastCycles, let session,
           CA.othersPlaying(on: session.captureKind == .deviceStream ? session.config.deviceID : nil) {
            stalledChecks += 1
        } else {
            stalledChecks = 0
        }
        lastCycles = stats.cycles
        let newMismatches = stats.layoutMismatches &- lastMismatches
        lastMismatches = stats.layoutMismatches
        guard stalledChecks >= 2 || newMismatches > 50 else { return }

        stalledChecks = 0
        let reason = newMismatches > 50 ? "unexpected buffer format" : "the IOProc stopped running"
        let now = Date()
        watchdogRebuilds = watchdogRebuilds.filter { now.timeIntervalSince($0) < 120 }
        guard watchdogRebuilds.count < 5 else {
            Log.error("Watchdog: \(reason); too many restarts, stopping")
            enqueue { [weak self] in
                // Destroying our aggregate notifies a device change; without this it would
                // start the same session again at once, forever.
                self?.lastFailedConfig = self?.session?.config
                await self?.stopSession()
                self?.state = .error(L("The device stopped responding"))
                self?.scheduleRest()
            }
            return
        }
        watchdogRebuilds.append(now)
        Log.warn("Watchdog: \(reason); rebuilding")
        forceRebuild = true
        requestReconcile()
    }

    // MARK: Plugin

    func reloadCatalog() {
        Task.detached(priority: .utility) {
            let plugins = PluginCatalog.installedEffects()
            let groups = PluginCatalog.grouped(plugins)
            await MainActor.run {
                AppModel.shared.pluginGroups = groups
                Log.info("Catalog: \(plugins.count) effects")
            }
        }
    }

    /// Prepares every loaded plugin for `sampleRate`. A plugin that cannot run at that rate
    /// leaves its slot empty (the rest of the chain still runs).
    private func prepareChain(sampleRate: Double) -> CaptureSession.Chain {
        var blocks: [AURenderBlock?] = []
        for slot in 0..<Self.slotCount {
            guard let plugin = plugins[slot] else { blocks.append(nil); continue }
            do {
                try plugin.prepare(sampleRate: sampleRate)
                slots[slot].status = nil
                blocks.append(plugin.renderBlock)
            } catch {
                slots[slot].status = error.localizedDescription
                Log.error(error.localizedDescription)
                blocks.append(nil)
            }
        }
        return CaptureSession.Chain(renderBlocks: blocks, slotBypass: slots.map(\.bypassed),
                                maxFrames: LoadedPlugin.maxFrames, bypassAll: bypass)
    }

    private func chainDescription(_ chain: CaptureSession.Chain) -> String {
        let parts = (0..<Self.slotCount).compactMap { slot -> String? in
            guard let plugin = plugins[slot] else { return nil }
            let ready = slot < chain.renderBlocks.count && chain.renderBlocks[slot] != nil
            return "\(slot + 1):\(plugin.ref.name)\(ready ? "" : " (not prepared)")\(slots[slot].bypassed ? " (bypass)" : "")"
        }
        return parts.isEmpty ? "empty" : parts.joined(separator: " → ") + (chain.bypassAll ? " [whole-chain bypass]" : "")
    }

    /// Choose a plugin for a slot from the menu (nil = empty the slot).
    func selectPlugin(_ info: PluginInfo?, slot: Int) {
        guard (0..<Self.slotCount).contains(slot) else { return }
        enqueue { [weak self] in
            guard let self else { return }
            if let info {
                guard info.ref != self.slots[slot].ref || !self.slots[slot].loaded else { return }
                let previous = self.plugins[slot]?.ref
                let windows = previous == nil ? [] : await self.emptyHost()
                await self.loadPlugin(info.ref, slot: slot)
                if let previous, self.plugins[slot] == nil {
                    // It could not be loaded: back to the one there was, keeping the reason visible.
                    let status = self.slots[slot].status
                    await self.loadPlugin(previous, slot: slot)
                    self.slots[slot].status = status
                }
                await self.wakePlugins()
                for other in windows where other != slot { self.openPluginWindow(slot: other) }
                // Just chosen by the user: show it. Not on launch, presets or output changes.
                if self.plugins[slot]?.ref == info.ref { self.openPluginWindow(slot: slot) }
            } else {
                let wasRunning = self.plugins[slot] != nil
                await self.unloadPlugin(slot: slot)
                self.slots[slot].ref = nil
                self.slots[slot].status = nil
                self.persistSelection()
                if wasRunning { await self.renewHost() }
                self.setSlotBypass(slot, false)   // a plugin chosen later starts active
                Log.info("Slot \(slot + 1) empty")
            }
        }
    }

    /// Re-reads the installed plugins and reloads every slot with a fresh instance (keeping
    /// its settings). Use after installing a plugin, or if one stops responding properly.
    func rescanPlugins() {
        Log.info("Rescanning and reloading plugins")
        reloadCatalog()
        Settings.shared.uncleanExits = 0
        savePluginStates()
        enqueue { [weak self] in
            guard let self else { return }
            let windows = await self.emptyHost()
            for slot in 0..<Self.slotCount {
                guard let ref = self.slots[slot].ref else { continue }
                await self.loadPlugin(ref, slot: slot)
            }
            for slot in windows { self.openPluginWindow(slot: slot) }
        }
    }

    private func persistSelection() {
        Settings.shared.selectedPlugins = slots.map(\.ref)
    }

    private func loadPlugin(_ ref: PluginRef, slot: Int) async {
        slots[slot].loading = true
        defer { slots[slot].loading = false }
        slots[slot].status = nil
        Log.info("Loading plugin “\(ref.name)” in slot \(slot + 1) (\(ref.key))")
        let new: LoadedPlugin
        do {
            new = try await LoadedPlugin.instantiate(ref)
        } catch {
            let message = L("Could not load “%@”: %@", ref.name, error.localizedDescription)
            slots[slot].status = message
            slots[slot].loaded = plugins[slot] != nil
            Log.error(message)
            return
        }
        // Before restoring: some plugins forget their settings when they are prepared.
        let rate = session?.config.sampleRate ?? defaultOutput.flatMap { CA.nominalSampleRate($0.id) } ?? 48000
        do {
            try new.prepare(sampleRate: rate)
        } catch {
            if session != nil {
                slots[slot].status = error.localizedDescription
                slots[slot].loaded = plugins[slot] != nil
                Log.error(error.localizedDescription)
                return
            }
            Log.warn(error.localizedDescription)   // startSession tries again at its own rate
        }
        if let data = PluginStateStore.load(ref, slot: slot) {
            do {
                try new.restore(stateData: data)
                Log.info("State of “\(ref.name)” restored (\(data.count) bytes)")
            } catch {
                Log.warn("Could not restore the state of “\(ref.name)”: \(error.localizedDescription)")
            }
        }

        // Hot-swap into the running engine, if any.
        var oldIsReleasable = true
        if let engine = session?.engine {
            // Atomic swap (own lock, microseconds); safe to do from the main thread.
            oldIsReleasable = engine.setRenderBlock(new.renderBlock, forSlot: UInt(slot), maximumFrames: LoadedPlugin.maxFrames)
        }

        let old = plugins[slot]
        let wasWindowOpen = pluginWindows[slot]?.window?.isVisible ?? false
        plugins[slot] = new
        slots[slot].ref = ref
        slots[slot].loaded = true
        slots[slot].status = nil
        persistSelection()
        Settings.shared.uncleanExits = min(Settings.shared.uncleanExits, 1)
        if let old { retire(old, slot: slot, releasable: oldIsReleasable) }
        updateLatency()
        Log.info("Slot \(slot + 1): “\(ref.name)”, latency \(String(format: "%.2f", new.latencySeconds * 1000)) ms")
        if wasWindowOpen { openPluginWindow(slot: slot) }
        scheduleRest()
    }

    /// With nothing to process, plugins are unloaded after `restDelay`: some keep threads busy
    /// just for being loaded. Their settings stay on disk and the menu shows them as usual.
    private func scheduleRest() {
        restItem?.cancel()
        guard session == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.enqueue { [weak self] in self?.restPlugins() } }
        }
        restItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restDelay, execute: item)
    }

    /// Runs inside `enqueue`, so no session can be starting. An open editor keeps every plugin
    /// loaded (they share the helper process); closing it schedules the rest again.
    private func restPlugins() {
        guard session == nil, !suspended, plugins.contains(where: { $0 != nil }),
              !pluginWindows.contains(where: { $0?.isInUse ?? false }) else { return }
        for slot in 0..<Self.slotCount {
            guard let plugin = plugins[slot] else { continue }
            // Without its settings on disk it could not come back as it was.
            PluginStateStore.save(plugin, slot: slot)
            guard plugin.lastSavedState != nil || plugin.au.fullState == nil else { continue }
            plugins[slot] = nil
            retire(plugin, slot: slot, releasable: true)
        }
        updateLatency()
        Log.info("Nothing to process: plugins unloaded until needed")
    }

    /// Loads the plugins that are resting.
    private func wakePlugins() async {
        for slot in 0..<Self.slotCount where slots[slot].loaded && plugins[slot] == nil {
            if let ref = slots[slot].ref { await loadPlugin(ref, slot: slot) }
        }
    }

    /// Unloads every plugin, so that their helper process exits: threads of a plugin that is gone
    /// would otherwise keep running in it. The sound passes unprocessed until they are loaded
    /// again (`wakePlugins`). Returns the slots whose window was open.
    private func emptyHost() async -> [Int] {
        guard !Settings.shared.loadPluginsInProcess, plugins.contains(where: { $0 != nil }) else { return [] }
        let windows = (0..<Self.slotCount).filter { pluginWindows[$0]?.isInUse ?? false }
        for slot in 0..<Self.slotCount {
            guard let plugin = plugins[slot] else { continue }
            let releasable = session?.engine?.setRenderBlock(nil, forSlot: UInt(slot), maximumFrames: 0) ?? true
            plugins[slot] = nil
            retire(plugin, slot: slot, releasable: releasable)
        }
        // It exits in about 0.1 s; loading sooner could reuse it.
        try? await Task.sleep(nanoseconds: 300_000_000)
        return windows
    }

    /// Moves the loaded plugins to a new helper process.
    private func renewHost() async {
        let windows = await emptyHost()
        await wakePlugins()
        for slot in windows { openPluginWindow(slot: slot) }
    }

    /// The plugins' helper process died (a plugin crashed): the sound passes unprocessed and
    /// every render fails with "instance invalidated". Loads the chain again, up to 3 times
    /// every 2 min.
    private func recoverPluginHost() {
        let now = Date()
        hostRecoveries = hostRecoveries.filter { now.timeIntervalSince($0) < 120 }
        guard hostRecoveries.count < 3 else {
            Log.error("The plugins' process keeps quitting; the chain stays unloaded")
            enqueue { [weak self] in
                guard let self else { return }
                for slot in 0..<Self.slotCount where self.plugins[slot] != nil {
                    await self.unloadPlugin(slot: slot)
                    self.slots[slot].status = L("The plugins quit unexpectedly several times. Use “Rescan and Reload Plugins” or choose another one.")
                }
            }
            return
        }
        hostRecoveries.append(now)
        Log.warn("The plugins' process quit unexpectedly; reloading the chain")
        enqueue { [weak self] in
            guard let self else { return }
            for slot in 0..<Self.slotCount {
                if let ref = self.plugins[slot]?.ref { await self.loadPlugin(ref, slot: slot) }
            }
        }
    }

    private func unloadPlugin(slot: Int) async {
        slots[slot].loaded = false
        guard let old = plugins[slot] else { return }
        plugins[slot] = nil
        var releasable = true
        if let engine = session?.engine {
            releasable = engine.setRenderBlock(nil, forSlot: UInt(slot), maximumFrames: 0)
        }
        retire(old, slot: slot, releasable: releasable)
        updateLatency()
    }

    /// Saves a plugin the engine no longer references, closes its window and releases it.
    /// If the IO thread might still be inside it (`releasable` false) it is kept alive forever.
    private func retire(_ old: LoadedPlugin, slot: Int, releasable: Bool) {
        PluginStateStore.save(old, slot: slot)
        pluginWindows[slot]?.tearDown()
        pluginWindows[slot] = nil
        if releasable {
            old.unprepare()
        } else {
            leakedPlugins.append(old)
        }
    }

    /// Moves the plugin in `from` to `to`; a plugin already in `to` goes to `from`. Each keeps
    /// its settings, bypass and window.
    func moveSlot(_ from: Int, to: Int) {
        guard from != to, (0..<Self.slotCount).contains(from), (0..<Self.slotCount).contains(to) else { return }
        enqueue { [weak self] in self?.swapSlots(from, to) }
    }

    private func swapSlots(_ a: Int, _ b: Int) {
        // States of plugins that are selected but not loaded only exist on disk: carry them over.
        func diskState(_ slot: Int) -> Data? {
            guard plugins[slot] == nil, let ref = slots[slot].ref else { return nil }
            return try? Data(contentsOf: PluginStateStore.url(for: ref, slot: slot))
        }
        let (diskA, diskB) = (diskState(a), diskState(b))
        let windowA = isPluginWindowVisible(slot: a), windowB = isPluginWindowVisible(slot: b)
        for slot in [a, b] {
            pluginWindows[slot]?.tearDown()
            pluginWindows[slot] = nil
        }
        session?.engine?.swapSlots(a, b, blocks: (plugins[a]?.renderBlock, plugins[b]?.renderBlock),
                                   bypass: (slots[a].bypassed, slots[b].bypassed), maximumFrames: LoadedPlugin.maxFrames)
        plugins.swapAt(a, b)
        slots.swapAt(a, b)
        persistSelection()
        Settings.shared.slotBypass = slots.map(\.bypassed)
        for (slot, disk) in [(a, diskB), (b, diskA)] {
            if let plugin = plugins[slot] {
                PluginStateStore.save(plugin, slot: slot, force: true)
            } else if let disk, let ref = slots[slot].ref {
                try? PluginStateStore.write(disk, for: ref, slot: slot)
            }
        }
        if windowA { openPluginWindow(slot: b) }
        if windowB { openPluginWindow(slot: a) }
        updateLatency()
        Log.info("Slots \(a + 1) and \(b + 1) swapped: \(slots.map { $0.ref?.name ?? "-" })")
    }

    // MARK: Presets

    /// The chain as it is now, with each plugin's current state.
    func currentChain() -> ChainSnapshot {
        ChainSnapshot(slots: (0..<Self.slotCount).map { slot in
            let ref = slots[slot].ref
            let state = plugins[slot]?.stateData() ?? ref.flatMap { PluginStateStore.load($0, slot: slot) }
            return ChainSnapshot.Slot(plugin: ref, bypassed: slots[slot].bypassed, state: state)
        })
    }

    func savePreset(named name: String) throws {
        try ChainStore.presets.save(currentChain(), as: name)
        presetNames = ChainStore.presets.names()
        Log.info("Preset “\(name)” saved")
    }

    func loadPreset(named name: String) {
        guard let snapshot = ChainStore.presets.load(name) else {
            Log.error("Could not read preset “\(name)”")
            return
        }
        Log.info("Loading preset “\(name)”")
        enqueue { [weak self] in await self?.applyChain(snapshot) }
    }

    func deletePreset(named name: String) {
        do {
            try ChainStore.presets.delete(name)
            Log.info("Preset “\(name)” moved to the Trash")
        } catch {
            Log.error("Could not delete preset “\(name)”: \(error.localizedDescription)")
        }
        presetNames = ChainStore.presets.names()
    }

    /// Puts `snapshot` in the chain. A slot that already has the same plugin only gets its
    /// state; the others load their plugin with the snapshot's state.
    private func applyChain(_ snapshot: ChainSnapshot) async {
        let before = plugins.compactMap { $0?.ref }
        for slot in 0..<Self.slotCount {
            let target = slot < snapshot.slots.count ? snapshot.slots[slot] : ChainSnapshot.Slot()
            if let ref = target.plugin {
                if let plugin = plugins[slot], plugin.ref == ref {
                    if let data = target.state {
                        do {
                            try plugin.restore(stateData: data)
                            PluginStateStore.save(plugin, slot: slot, force: true)
                        } catch {
                            Log.warn("State of “\(ref.name)” not applied: \(error.localizedDescription)")
                        }
                    }
                } else {
                    if let data = target.state { try? PluginStateStore.write(data, for: ref, slot: slot) }
                    await loadPlugin(ref, slot: slot)
                    if plugins[slot]?.ref != ref {
                        // Not installed or failed: leave the slot showing that plugin and why.
                        let status = slots[slot].status
                        await unloadPlugin(slot: slot)
                        slots[slot].ref = ref
                        slots[slot].status = status
                    }
                }
            } else if slots[slot].ref != nil {
                await unloadPlugin(slot: slot)
                slots[slot].ref = nil
                slots[slot].status = nil
            }
            setSlotBypass(slot, target.bypassed)
        }
        persistSelection()
        let after = plugins.compactMap { $0?.ref }
        if before.contains(where: { !after.contains($0) }) { await renewHost() }
    }

    /// With a chain per output: keeps the chain of the output we leave and loads the one of
    /// the output we arrive at (an output without one keeps the current chain).
    private func switchChainForCurrentOutput() async {
        guard chainPerOutput, let device = defaultOutput,
              let arriving = processedDevices.first(where: { $0.matches(device) }) else { return }
        if let owner = chainOwner, owner.storageKey == arriving.storageKey { return }
        if let owner = chainOwner {
            do {
                try ChainStore.outputs.save(currentChain(), as: owner.storageKey)
            } catch {
                Log.error("Could not save the chain of “\(owner.name)”: \(error.localizedDescription)")
            }
        }
        if let stored = ChainStore.outputs.load(arriving.storageKey) {
            Log.info("Chain of “\(arriving.name)”")
            await applyChain(stored)
        }
        chainOwner = arriving
    }

    func setSlotBypass(_ slot: Int, _ bypassed: Bool) {
        guard (0..<Self.slotCount).contains(slot), slots[slot].bypassed != bypassed else { return }
        slots[slot].bypassed = bypassed
        session?.engine?.setBypass(bypassed, forSlot: UInt(slot))
        Settings.shared.slotBypass = slots.map(\.bypassed)
        updateLatency()
        Log.info("Slot \(slot + 1) bypass \(bypassed ? "on" : "off")")
    }

    func openPluginWindow(slot: Int) {
        guard (0..<Self.slotCount).contains(slot) else { return }
        guard let plugin = plugins[slot] else {
            guard slots[slot].loaded else { return }
            enqueue { [weak self] in
                guard let self else { return }
                await self.wakePlugins()
                if self.plugins[slot] != nil { self.openPluginWindow(slot: slot) }
            }
            return
        }
        if pluginWindows[slot] == nil {
            let controller = PluginWindowController(plugin: plugin, slot: slot)
            controller.onClose = { [weak self, weak controller] in
                // Not inside windowWillClose: some plugins crash if asked for their state
                // while their editor is being torn down. Then free the editor: a hidden one
                // keeps drawing meters and analyzers (skipped if the window was reopened).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    MainActor.assumeIsolated {
                        self?.savePluginState(slot: slot)
                        controller?.releaseInterface()
                        self?.scheduleRest()
                    }
                }
            }
            pluginWindows[slot] = controller
        }
        pluginWindows[slot]?.present()
    }

    func isPluginWindowVisible(slot: Int) -> Bool {
        pluginWindows[slot]?.window?.isVisible ?? false
    }

    /// Closes the window if it is the one in front; otherwise opens it or brings it forward.
    func togglePluginWindow(slot: Int) {
        if let window = pluginWindows[slot]?.window, window.isVisible, NSApp.isActive, window.isKeyWindow {
            window.performClose(nil)
        } else {
            openPluginWindow(slot: slot)
        }
    }

    // MARK: Shortcuts

    func perform(_ action: HotKeyAction) {
        Log.info("Shortcut: \(action.title)")
        switch action {
        case .toggleProcessing:
            enabled.toggle()
            HUD.show(enabled ? L("Processing on") : L("Processing off"))
        case .bypassChain:
            bypass.toggle()
            HUD.show(bypass ? L("Entire chain bypassed") : L("Entire chain active"))
        case .bypassSlot1, .bypassSlot2, .bypassSlot3:
            guard let slot = action.slot else { return }
            guard let ref = slots[slot].ref else {
                HUD.show(L("Slot %@ is empty", String(slot + 1)))
                return
            }
            setSlotBypass(slot, !slots[slot].bypassed)
            HUD.show(slots[slot].bypassed ? L("%@: bypassed", ref.name) : L("%@: active", ref.name))
        case .windowSlot1, .windowSlot2, .windowSlot3:
            guard let slot = action.slot else { return }
            guard slots[slot].loaded else {
                HUD.show(L("Slot %@ is empty", String(slot + 1)))
                return
            }
            togglePluginWindow(slot: slot)
        case .rescanPlugins:
            rescanPlugins()
            HUD.show(L("Rescanning and reloading plugins…"))
        }
    }

    func savePluginState(slot: Int) {
        guard let plugin = plugins[slot] else { return }
        PluginStateStore.save(plugin, slot: slot)
    }

    func savePluginStates() {
        for slot in 0..<Self.slotCount { savePluginState(slot: slot) }
    }

    var hasAnyPlugin: Bool { slots.contains { $0.loaded } }

    /// Some plugin is in memory (they are unloaded while there is nothing to process).
    var hasRunningPlugin: Bool { plugins.contains { $0 != nil } }

    /// A loaded plugin that is actually in the signal path.
    var hasActivePlugin: Bool {
        !bypass && (0..<Self.slotCount).contains { plugins[$0] != nil && !slots[$0].bypassed }
    }

    func latencyMs(slot: Int) -> Double {
        (plugins[slot]?.latencySeconds ?? 0) * 1000
    }

    // MARK: Permission

    /// Never build a tap without permission: a tap without it records silence while
    /// muting the apps it taps. Returns true when it is safe to start now. When the user has
    /// not decided yet, shows the system prompt without blocking anything else; the answer
    /// triggers a new reconcile.
    private func ensureCapturePermission() async -> Bool {
        if Settings.shared.debugDryRun { return true }
        permission = CapturePermission.current
        switch permission {
        case .authorized:
            return true
        case .denied:
            state = .waitingForPermission
            Log.warn("Audio capture permission denied")
            return false
        case .unknown:
            state = .waitingForPermission
            askForCapturePermission()
            return false
        }
    }

    /// Shows the system prompt; the answer triggers a new reconcile.
    private func askForCapturePermission() {
        guard !permissionRequestInFlight else { return }
        permissionRequestInFlight = true
        Log.info("Requesting audio capture permission")
        CapturePermission.request { [weak self] granted in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.permissionRequestInFlight = false
                self.permission = CapturePermission.current
                Log.info("Capture permission: \(granted ? "granted" : "denied")")
                if granted { self.requestReconcile() }
            }
        }
    }

    /// From the welcome window: asks right away, even before an output is chosen.
    func requestCapturePermission() {
        refreshCapturePermission()
        switch permission {
        case .authorized: return
        case .denied: NSWorkspace.shared.open(CapturePermission.settingsURL)
        case .unknown: askForCapturePermission()
        }
    }

    func refreshCapturePermission() {
        guard !Settings.shared.debugDryRun else { return }
        let current = CapturePermission.current
        if current != permission {
            permission = current
            if current == .authorized { requestReconcile() }
        }
    }

    func requestPermissionFromMenu() {
        if CapturePermission.current == .denied {
            NSWorkspace.shared.open(CapturePermission.settingsURL)
        } else {
            requestReconcile()
        }
    }

    // MARK: Status

    /// Latency of the plugins in the signal path (bypassed ones are skipped by the engine).
    private var activeChainLatencyMs: Double {
        guard !bypass else { return 0 }
        return (0..<Self.slotCount).reduce(0) { sum, slot in
            slots[slot].bypassed ? sum : sum + latencyMs(slot: slot)
        }
    }

    private func updateLatency() {
        pluginLatencyMs = activeChainLatencyMs
        guard let session else { totalLatencyMs = nil; return }
        let rate = session.config.sampleRate
        // Tap capture (one IO cycle) + our output cycle + device output latency + plugin.
        let ioFrames = Double(2 * session.actualBufferFrames + session.outputLatencyFrames)
        totalLatencyMs = ioFrames / rate * 1000 + pluginLatencyMs
    }

    private func periodicStatus() {
        // Permission granted from System Settings (no callback for that): start right away.
        if state == .waitingForPermission, !Settings.shared.debugDryRun, CapturePermission.current == .authorized {
            permission = .authorized
            Log.info("Capture permission granted")
            requestReconcile()
        }
        if abs(activeChainLatencyMs - pluginLatencyMs) > 0.01 { updateLatency() }
        guard let engine = session?.engine else { return }
        let s = engine.readStats()
        watchdog(s)
        checkClipping(s)
        if s.renderErrors > lastRenderErrors, s.lastRenderError == kAudioComponentErr_InstanceInvalidated {
            recoverPluginHost()
        }
        lastRenderErrors = s.renderErrors
        func db(_ x: Float) -> String { x > 0 ? String(format: "%.1f", 20 * log10(x)) : "-inf" }
        Log.debug("stats: cycles \(s.cycles) frames \(s.lastFrameCount) in \(db(s.inputPeakL))/\(db(s.inputPeakR)) dB " +
                  "out \(db(s.outputPeakL))/\(db(s.outputPeakR)) dB errors \(s.renderErrors) " +
                  "(last \(s.lastRenderError)) mismatches \(s.layoutMismatches)")
    }

    func checkClipping(_ s: SFXEngineStats) {
        let now = Date()
        if let clip = Self.clipEvent(inputPeak: max(s.inputPeakL, s.inputPeakR),
                                     outputPeak: max(s.outputPeakL, s.outputPeakR), at: now) {
            lastClip = clip
            clipHold = 2
            if lastClipLog.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
                lastClipLog = now
                Log.warn(String(format: "Over 0 dBFS: output %+.1f dB, input %+.1f dB (%@)",
                                clip.peakDB, 20 * log10(Double(max(s.inputPeakL, s.inputPeakR, 1e-9))),
                                clip.inSource ? "already in the original sound" : "raised by the plugins"))
            }
        } else if clipHold > 0 {
            clipHold -= 1
        }
        let holding = clipHold > 0
        if clippingNow != holding { clippingNow = holding }
    }

    /// The menu line about the last time the output went over 0 dBFS.
    var clipLine: String? {
        guard let clip = lastClip else { return nil }
        let time = DateFormatter.localizedString(from: clip.date, dateStyle: .none, timeStyle: .medium)
        let peak = String(format: "%+.1f", clip.peakDB)
        return clip.inSource
            ? L("Over 0 dBFS at %@ (peak %@ dB), already in the original sound", time, peak)
            : L("Over 0 dBFS at %@ (peak %@ dB), raised by the plugins", time, peak)
    }

    func logFullStatus() {
        Log.info("processed: \(processedDevices.map(\.name)) | buffer \(bufferFrames)")
        Log.info("status: \(statusLine) | info: \(sessionInfo ?? "-") | default output: \(defaultOutput?.name ?? "-") " +
                 "[\(defaultOutput?.uid ?? "-")] | enabled: \(enabled) | permission: \(permission) | " +
                 "whole-chain bypass: \(bypass) | \(latencyLine) | catalog: \(pluginGroups.reduce(0) { $0 + $1.plugins.count })")
        for slot in 0..<Self.slotCount {
            let s = slots[slot]
            Log.info("slot \(slot + 1): \(s.ref?.name ?? "empty") | loaded: \(plugins[slot] != nil) | " +
                     "bypass: \(s.bypassed) | window: \(isPluginWindowVisible(slot: slot) ? "open" : "closed")" +
                     (s.status.map { " | \($0)" } ?? ""))
        }
    }

    nonisolated static func formatRate(_ rate: Double) -> String {
        rate.truncatingRemainder(dividingBy: 1000) == 0
            ? "\(Int(rate / 1000)) kHz"
            : String(format: "%.1f kHz", rate / 1000)
    }

    // MARK: Menu text

    var statusLine: String {
        switch state {
        case .disabled: return L("Disabled")
        case .idle(let why): return why
        case .waitingForPermission: return L("Audio capture permission is missing")
        case .starting: return L("Starting on %@…", defaultOutput?.name ?? "")
        case .processing: return L("Processing: %@", session?.config.deviceName ?? "")
        case .error(let message): return L("Error: %@", message)
        }
    }

    var latencyLine: String {
        let plugins = String(format: "%.1f", pluginLatencyMs)
        if let total = totalLatencyMs {
            return L("Latency: plugins %@ ms · total ≈ %@ ms", plugins, String(format: "%.0f", total))
        }
        return L("Plugin latency: %@ ms", plugins)
    }

    nonisolated static let clipSymbol = "waveform.badge.exclamationmark"

    var menuBarSymbol: String {
        switch state {
        case .processing:
            if clipWarning && clippingNow { return Self.clipSymbol }
            return hasActivePlugin ? "waveform.circle.fill" : "waveform.circle"
        case .error, .waitingForPermission: return "exclamationmark.triangle"
        default: return "waveform"
        }
    }
}

/// Thrown by `onEngineQueue` when Core Audio does not answer in time.
struct EngineQueueTimeout: LocalizedError {
    var errorDescription: String? { L("Core Audio is not responding") }
}

/// Lets exactly one of two racing parties resume a continuation.
final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
