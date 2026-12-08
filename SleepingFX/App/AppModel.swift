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

    @Published private(set) var state: EngineState = .idle("Arrancando…")
    @Published private(set) var defaultOutput: AudioDevice?
    @Published private(set) var sessionInfo: String?
    @Published private(set) var permission: CapturePermission = CapturePermission.current

    static let slotCount = Settings.pluginSlotCount

    /// What the menu shows about one slot of the plugin chain.
    struct SlotState: Equatable {
        var ref: PluginRef?
        var loaded = false
        var loading = false
        var bypassed = false
        var status: String?
    }

    @Published private(set) var pluginGroups: [PluginGroup] = []
    @Published private(set) var slots: [SlotState] = zip(Settings.shared.selectedPlugins, Settings.shared.slotBypass)
        .map { SlotState(ref: $0, bypassed: $1) }
    @Published private(set) var pluginLatencyMs: Double = 0
    @Published private(set) var totalLatencyMs: Double?

    @Published var enabled: Bool = Settings.shared.enabled {
        didSet {
            guard enabled != oldValue else { return }
            Settings.shared.enabled = enabled
            Log.info("Procesamiento \(enabled ? "activado" : "desactivado") por el usuario")
            requestReconcile()
        }
    }

    @Published var bypass: Bool = Settings.shared.bypass {
        didSet {
            guard bypass != oldValue else { return }
            Settings.shared.bypass = bypass
            session?.engine?.bypass = bypass
            updateLatency()
            Log.info("Bypass de toda la cadena \(bypass ? "activado" : "desactivado")")
        }
    }

    @Published private(set) var outputDevices: [AudioDevice] = []
    @Published private(set) var processedDevices: [DeviceRef] = []

    @Published var bufferFrames: UInt32 = Settings.shared.bufferFrames {
        didSet {
            guard bufferFrames != oldValue else { return }
            Settings.shared.bufferFrames = bufferFrames
            Log.info("Buffer: \(bufferFrames) muestras")
            requestReconcile()
        }
    }

    static let bufferChoices: [UInt32] = [128, 256, 512, 1024, 2048]

    @Published private(set) var launchAtLogin = false
    @Published private(set) var launchAtLoginNeedsApproval = false

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.set(enabled)
            Log.info("Abrir al iniciar sesión: \(enabled ? "sí" : "no") (estado \(LoginItem.status.rawValue))")
        } catch {
            Log.error("Abrir al iniciar sesión: \(error.localizedDescription)")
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

    private init() {}

    // MARK: Lifecycle

    func start() {
        Log.info("SleepingFX \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") arrancado (pid \(getpid()))")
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
                slots[slot].status = "No se cargó: SleepingFX se cerró inesperadamente \(unclean) veces. Usa «Reescanear y recargar plugins» o elígelo de nuevo."
                Log.warn("Plugin «\(saved.name)» (ranura \(slot + 1)) no cargado tras \(unclean) cierres inesperados")
            } else {
                enqueue { [weak self] in await self?.loadPlugin(saved, slot: slot) }
            }
        }
        launchAtLogin = LoginItem.isEnabled
        requestReconcile()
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
                Log.error("Core Audio no respondió al cerrar")
            }
        }
        for window in pluginWindows { window?.tearDown() }
        if stopped { for plugin in plugins { plugin?.unprepare() } }
        Settings.shared.uncleanExits = 0
        Log.info("SleepingFX cerrado")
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
                    Log.warn("Una operación de Core Audio terminó después de abandonarla; deshaciéndola")
                    if case .success(let value) = result { onLate?(value) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard gate.claim() else { return }
                MainActor.assumeIsolated {
                    Log.error("Core Audio no responde (> \(Int(timeout)) s); se abandona la operación")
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
        Log.debug("cambio: \(reason)")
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
        // First launch: start with the iD14 (from the live device if it is connected,
        // which also records its model UID so another USB port still matches).
        if let live = outputDevices.first(where: { $0.name.localizedCaseInsensitiveContains(Settings.seedDeviceNameFragment) }) {
            processedDevices = [DeviceRef(live)]
        } else {
            processedDevices = [Settings.seedDevice]
        }
        Settings.shared.processedDevices = processedDevices
        Log.info("Lista inicial de dispositivos procesados: \(processedDevices.map(\.name))")
    }

    func isProcessed(_ device: AudioDevice) -> Bool {
        processedDevices.contains { $0.matches(device) }
    }

    func toggleProcessed(_ device: AudioDevice) {
        if isProcessed(device) {
            processedDevices.removeAll { $0.matches(device) }
            Log.info("«\(device.name)» quitado de la lista")
        } else {
            processedDevices.append(DeviceRef(device))
            Log.info("«\(device.name)» añadido a la lista")
        }
        Settings.shared.processedDevices = processedDevices
        requestReconcile()
    }

    func removeProcessed(_ ref: DeviceRef) {
        processedDevices.removeAll { $0 == ref }
        Settings.shared.processedDevices = processedDevices
        Log.info("«\(ref.name)» quitado de la lista")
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
                MainActor.assumeIsolated { self?.scheduleReconcile("salida por defecto") }
            },
            PropertyListener(object: system, selector: kAudioHardwarePropertyDevices) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReconcile("lista de dispositivos") }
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
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput, "configuración de streams"),
            (kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput, "par estéreo"),
            (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, "dispositivo desconectado"),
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
                    Log.info("El sistema va a dormir: deteniendo")
                    self.suspended = true
                    self.savePluginStates()
                    self.requestReconcile()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    Log.info("El sistema ha despertado")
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
        if suspended { return .idle("En reposo") }
        guard let device = defaultOutput else { return .idle("Sin salida de audio") }
        if !isProcessed(device) { return .idle("Sin procesar: \(device.name)") }
        return .idle("\(device.name) no está disponible")
    }

    private func reconcile() async {
        refreshDevices()
        let desired = desiredConfig()

        if let session, session.config == desired, !forceRebuild { return }
        if session == nil, let desired, desired == lastFailedConfig, !forceRebuild { return }
        if session != nil || desired != nil {
            Log.info("Reconciliar: \(session.map { "\($0.config.deviceName) @\($0.config.sampleRate)" } ?? "sin sesión") → " +
                     "\(desired.map { "\($0.deviceName) @\($0.sampleRate)" } ?? "sin sesión")\(forceRebuild ? " (forzado)" : "")")
        }
        // A real change (not the retry timer re-trying the same configuration) gets a fresh
        // retry budget.
        if desired != lastFailedConfig { startFailures = 0 }
        forceRebuild = false
        retryItem?.cancel()
        retryItem = nil

        await stopSession()

        guard let desired else {
            lastFailedConfig = nil
            state = idleState()
            return
        }
        guard await ensureCapturePermission() else { return }
        await startSession(desired)
    }

    private func stopSession() async {
        guard let old = session else { return }
        session = nil
        sessionInfo = nil
        totalLatencyMs = nil
        do {
            try await onEngineQueue(timeout: 8) { old.stop() }
            Log.info("Sesión detenida (\(old.config.deviceName))")
        } catch {
            Log.error("Detener la sesión: \(error.localizedDescription)")
        }
    }

    private func startSession(_ config: SessionConfig) async {
        state = .starting
        let chain = prepareChain(sampleRate: config.sampleRate)
        if Settings.shared.debugDryRun {
            // Test mode: everything except creating the tap/aggregate.
            if UserDefaults.standard.bool(forKey: "DebugFailStart") {
                startFailed(config, message: "fallo simulado")
                return
            }
            session = CaptureSession(config: config)
            state = .processing
            sessionInfo = "SIMULADO · \(Self.formatRate(config.sampleRate))"
            Log.info("SIMULADO: procesaría \(config.deviceName) a \(config.sampleRate) Hz, layout \(config.outputLayout), " +
                     "estéreo \(config.stereoPair), cadena \(chainDescription(chain))")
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
            sessionInfo = "\(Self.formatRate(config.sampleRate)) · buffer \(newSession.actualBufferFrames)"
            updateLatency()
            Log.info("Procesando \(config.deviceName) a \(config.sampleRate) Hz, cadena \(chainDescription(chain))")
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
        Log.error("No se pudo arrancar en \(config.deviceName) (intento \(startFailures)): \(message)")
        guard startFailures <= 5 else {
            state = .error(message)
            return
        }
        let delay = pow(2, Double(startFailures - 1))
        state = .error("\(message) — reintentando en \(Int(delay)) s")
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
        if stats.cycles == lastCycles { stalledChecks += 1 } else { stalledChecks = 0 }
        lastCycles = stats.cycles
        let newMismatches = stats.layoutMismatches &- lastMismatches
        lastMismatches = stats.layoutMismatches
        guard stalledChecks >= 2 || newMismatches > 50 else { return }

        stalledChecks = 0
        let reason = newMismatches > 50 ? "formato de buffers inesperado" : "el IOProc dejó de ejecutarse"
        let now = Date()
        watchdogRebuilds = watchdogRebuilds.filter { now.timeIntervalSince($0) < 120 }
        guard watchdogRebuilds.count < 5 else {
            Log.error("Watchdog: \(reason); demasiados reinicios, se detiene")
            enqueue { [weak self] in
                await self?.stopSession()
                self?.state = .error("El dispositivo dejó de responder")
            }
            return
        }
        watchdogRebuilds.append(now)
        Log.warn("Watchdog: \(reason); reconstruyendo")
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
                Log.info("Catálogo: \(plugins.count) efectos")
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
            return "\(slot + 1):\(plugin.ref.name)\(ready ? "" : " (sin preparar)")\(slots[slot].bypassed ? " (bypass)" : "")"
        }
        return parts.isEmpty ? "vacía" : parts.joined(separator: " → ") + (chain.bypassAll ? " [bypass total]" : "")
    }

    /// Choose a plugin for a slot from the menu (nil = empty the slot).
    func selectPlugin(_ info: PluginInfo?, slot: Int) {
        guard (0..<Self.slotCount).contains(slot) else { return }
        enqueue { [weak self] in
            guard let self else { return }
            if let info {
                guard info.ref != self.plugins[slot]?.ref else { return }
                await self.loadPlugin(info.ref, slot: slot)
            } else {
                await self.unloadPlugin(slot: slot)
                self.slots[slot].ref = nil
                self.slots[slot].status = nil
                self.persistSelection()
                self.setSlotBypass(slot, false)   // a plugin chosen later starts active
                Log.info("Ranura \(slot + 1) vacía")
            }
        }
    }

    /// Re-reads the installed plugins and reloads every slot with a fresh instance (keeping
    /// its settings). Use after installing a plugin, or if one stops responding properly.
    func rescanPlugins() {
        Log.info("Reescaneando y recargando plugins")
        reloadCatalog()
        Settings.shared.uncleanExits = 0
        savePluginStates()
        enqueue { [weak self] in
            guard let self else { return }
            for slot in 0..<Self.slotCount {
                guard let ref = self.slots[slot].ref else { continue }
                await self.loadPlugin(ref, slot: slot)
            }
        }
    }

    private func persistSelection() {
        Settings.shared.selectedPlugins = slots.map(\.ref)
    }

    private func loadPlugin(_ ref: PluginRef, slot: Int) async {
        slots[slot].loading = true
        defer { slots[slot].loading = false }
        slots[slot].status = nil
        Log.info("Cargando plugin «\(ref.name)» en la ranura \(slot + 1) (\(ref.key))")
        let new: LoadedPlugin
        do {
            new = try await LoadedPlugin.instantiate(ref)
        } catch {
            let message = "No se pudo cargar «\(ref.name)»: \(error.localizedDescription)"
            slots[slot].status = message
            Log.error(message)
            return
        }
        if let data = PluginStateStore.load(ref, slot: slot) {
            do {
                try new.restore(stateData: data)
                Log.info("Estado de «\(ref.name)» restaurado (\(data.count) bytes)")
            } catch {
                Log.warn("No se pudo restaurar el estado de «\(ref.name)»: \(error.localizedDescription)")
            }
        }

        // Hot-swap into the running engine, if any.
        var oldIsReleasable = true
        if let session, let engine = session.engine {
            do {
                try new.prepare(sampleRate: session.config.sampleRate)
            } catch {
                slots[slot].status = error.localizedDescription
                Log.error(error.localizedDescription)
                return
            }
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
        Log.info("Ranura \(slot + 1): «\(ref.name)», latencia \(String(format: "%.2f", new.latencySeconds * 1000)) ms")
        if wasWindowOpen { openPluginWindow(slot: slot) }
    }

    private func unloadPlugin(slot: Int) async {
        guard let old = plugins[slot] else { return }
        plugins[slot] = nil
        slots[slot].loaded = false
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

    func setSlotBypass(_ slot: Int, _ bypassed: Bool) {
        guard (0..<Self.slotCount).contains(slot), slots[slot].bypassed != bypassed else { return }
        slots[slot].bypassed = bypassed
        session?.engine?.setBypass(bypassed, forSlot: UInt(slot))
        Settings.shared.slotBypass = slots.map(\.bypassed)
        updateLatency()
        Log.info("Bypass de la ranura \(slot + 1) \(bypassed ? "activado" : "desactivado")")
    }

    func openPluginWindow(slot: Int) {
        guard (0..<Self.slotCount).contains(slot), let plugin = plugins[slot] else { return }
        if pluginWindows[slot] == nil {
            let controller = PluginWindowController(plugin: plugin, slot: slot)
            controller.onClose = { [weak self] in
                // Not inside windowWillClose: some plugins crash if asked for their state
                // while their editor is being torn down.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    MainActor.assumeIsolated { self?.savePluginState(slot: slot) }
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
        Log.info("Atajo: \(action.title)")
        switch action {
        case .toggleProcessing:
            enabled.toggle()
            HUD.show(enabled ? "Procesamiento activado" : "Procesamiento desactivado")
        case .bypassChain:
            bypass.toggle()
            HUD.show(bypass ? "Bypass de toda la cadena: activado" : "Bypass de toda la cadena: desactivado")
        case .bypassSlot1, .bypassSlot2, .bypassSlot3:
            guard let slot = action.slot else { return }
            guard let ref = slots[slot].ref else {
                HUD.show("La ranura \(slot + 1) está vacía")
                return
            }
            setSlotBypass(slot, !slots[slot].bypassed)
            HUD.show("\(ref.name): \(slots[slot].bypassed ? "en bypass" : "activo")")
        case .windowSlot1, .windowSlot2, .windowSlot3:
            guard let slot = action.slot else { return }
            guard plugins[slot] != nil else {
                HUD.show("La ranura \(slot + 1) está vacía")
                return
            }
            togglePluginWindow(slot: slot)
        case .rescanPlugins:
            rescanPlugins()
            HUD.show("Reescaneando y recargando plugins…")
        }
    }

    func savePluginState(slot: Int) {
        guard let plugin = plugins[slot] else { return }
        PluginStateStore.save(plugin, slot: slot)
    }

    func savePluginStates() {
        for slot in 0..<Self.slotCount { savePluginState(slot: slot) }
    }

    var hasAnyPlugin: Bool { plugins.contains { $0 != nil } }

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
            Log.warn("Permiso de captura de audio denegado")
            return false
        case .unknown:
            state = .waitingForPermission
            guard !permissionRequestInFlight else { return false }
            permissionRequestInFlight = true
            Log.info("Solicitando permiso de captura de audio")
            CapturePermission.request { [weak self] granted in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.permissionRequestInFlight = false
                    self.permission = CapturePermission.current
                    Log.info("Permiso de captura: \(granted ? "concedido" : "denegado")")
                    if granted { self.requestReconcile() }
                }
            }
            return false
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
            Log.info("Permiso de captura concedido")
            requestReconcile()
        }
        if abs(activeChainLatencyMs - pluginLatencyMs) > 0.01 { updateLatency() }
        guard let engine = session?.engine else { return }
        let s = engine.readStats()
        watchdog(s)
        func db(_ x: Float) -> String { x > 0 ? String(format: "%.1f", 20 * log10(x)) : "-inf" }
        Log.debug("stats: ciclos \(s.cycles) frames \(s.lastFrameCount) in \(db(s.inputPeakL))/\(db(s.inputPeakR)) dB " +
                  "out \(db(s.outputPeakL))/\(db(s.outputPeakR)) dB errores \(s.renderErrors) " +
                  "(último \(s.lastRenderError)) desajustes \(s.layoutMismatches)")
    }

    func logFullStatus() {
        Log.info("procesados: \(processedDevices.map(\.name)) | buffer \(bufferFrames)")
        Log.info("estado: \(statusLine) | info: \(sessionInfo ?? "-") | salida por defecto: \(defaultOutput?.name ?? "-") " +
                 "[\(defaultOutput?.uid ?? "-")] | activado: \(enabled) | permiso: \(permission) | " +
                 "bypass total: \(bypass) | \(latencyLine) | catálogo: \(pluginGroups.reduce(0) { $0 + $1.plugins.count })")
        for slot in 0..<Self.slotCount {
            let s = slots[slot]
            Log.info("ranura \(slot + 1): \(s.ref?.name ?? "vacía") | cargado: \(plugins[slot] != nil) | " +
                     "bypass: \(s.bypassed) | ventana: \(isPluginWindowVisible(slot: slot) ? "abierta" : "cerrada")" +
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
        case .disabled: return "Desactivado"
        case .idle(let why): return why
        case .waitingForPermission: return "Falta el permiso de captura de audio"
        case .starting: return "Arrancando en \(defaultOutput?.name ?? "")…"
        case .processing: return "Procesando: \(session?.config.deviceName ?? "")"
        case .error(let message): return "Error: \(message)"
        }
    }

    var latencyLine: String {
        let plugins = String(format: "%.1f", pluginLatencyMs)
        if let total = totalLatencyMs {
            return "Latencia: plugins \(plugins) ms · total ≈ \(String(format: "%.0f", total)) ms"
        }
        return "Latencia de los plugins: \(plugins) ms"
    }

    var menuBarSymbol: String {
        switch state {
        case .processing: return hasActivePlugin ? "waveform.circle.fill" : "waveform.circle"
        case .error, .waitingForPermission: return "exclamationmark.triangle"
        default: return "waveform"
        }
    }
}

/// Thrown by `onEngineQueue` when Core Audio does not answer in time.
struct EngineQueueTimeout: LocalizedError {
    var errorDescription: String? { "Core Audio no responde" }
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
