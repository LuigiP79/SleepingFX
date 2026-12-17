import AudioToolbox
import CoreAudio
import Foundation

/// What a running session was built for. If any of this changes, the session is rebuilt.
struct SessionConfig: Equatable {
    let deviceID: AudioObjectID
    let deviceUID: String
    let deviceName: String
    let sampleRate: Double
    let bufferFrames: UInt32
    /// Channels per output stream and the preferred stereo pair, so that a change in the
    /// device's configuration (Audio MIDI Setup) triggers a rebuild, and nothing else does.
    let outputLayout: [UInt32]
    let stereoPair: [UInt32]
}

/// One process tap + one private aggregate device (real output + tap, one clock) + the IOProc.
///
/// Not thread-safe: the owner calls start/stop from one serial queue at a time
/// (hence @unchecked Sendable).
final class CaptureSession: @unchecked Sendable {
    enum CaptureKind: String {
        case deviceStream = "only the audio sent to this device"
        case globalStereo = "global stereo"
    }

    static let aggregateUIDPrefix = "com.sleepingfx.aggregate."
    /// Largest IO cycle the engine processes; bigger cycles are passed through dry.
    static let engineCapacityFrames: UInt32 = 16384

    let config: SessionConfig
    private(set) var tapID = AudioObjectID(kAudioObjectUnknown)
    private(set) var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private(set) var engine: SFXIOEngine?
    private(set) var captureKind: CaptureKind = .deviceStream
    private(set) var actualBufferFrames: UInt32 = 0
    private(set) var outputLatencyFrames: UInt32 = 0
    private(set) var processedChannels: (Int, Int) = (0, 1)

    init(config: SessionConfig) {
        self.config = config
    }

    deinit { stop() }

    /// The plugin chain handed to a new session: one entry per slot (nil = empty slot).
    struct Chain {
        var renderBlocks: [AURenderBlock?]
        var slotBypass: [Bool]
        var maxFrames: AUAudioFrameCount
        var bypassAll: Bool
    }

    /// Builds tap + aggregate and starts audio. On failure everything created is torn down.
    func start(chain: Chain) throws {
        do {
            try startInternal(chain: chain)
        } catch {
            stop()
            throw error
        }
    }

    private func startInternal(chain: Chain) throws {
        // Our own process must be excluded from the tap, otherwise our output would be
        // re-captured (feedback). Refuse to run if we cannot identify ourselves.
        let ownProcess = CA.processObject(for: getpid())
        guard ownProcess != kAudioObjectUnknown else {
            throw CoreAudioError(status: kAudioHardwareUnknownPropertyError, operation: L("Identify SleepingFX in Core Audio"))
        }

        // 1) Process tap. Prefer a tap of only what is sent to this device's first stream, so
        //    audio that apps send to other devices is left alone. Fall back to a global tap.
        let (tap, kind, tapUUID) = try createTap(excluding: ownProcess)
        tapID = tap
        captureKind = kind

        var tapFormat = try CA.get(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
        Log.info("Tap \(tapID) created (\(kind.rawValue)); format: \(Self.describe(&tapFormat))")
        guard tapFormat.mFormatID == kAudioFormatLinearPCM,
              tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              tapFormat.mBitsPerChannel == 32 else {
            throw CoreAudioError(status: kAudioDeviceUnsupportedFormatError, operation: L("Unsupported capture format"))
        }

        // 2) Private aggregate: the real output device (clock master) + the tap as input.
        let aggregateUID = Self.aggregateUIDPrefix + UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SleepingFX",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: config.deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: config.deviceUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUUID.uuidString,
                 kAudioSubTapDriftCompensationKey: true],
            ],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate), L("Create the aggregate device"))
        aggregateID = aggregate

        // The aggregate's streams can take a moment to appear.
        var inputLayout: [UInt32] = []
        var outputLayout: [UInt32] = []
        for attempt in 0..<40 {
            inputLayout = CA.streamLayout(aggregateID, scope: kAudioObjectPropertyScopeInput)
            outputLayout = CA.streamLayout(aggregateID, scope: kAudioObjectPropertyScopeOutput)
            if !inputLayout.isEmpty && !outputLayout.isEmpty { break }
            if attempt == 39 { break }
            usleep(25_000)
        }
        guard !inputLayout.isEmpty, !outputLayout.isEmpty else {
            throw CoreAudioError(status: kAudioHardwareNotRunningError,
                                 operation: L("The aggregate device has no inputs or outputs (in %@, out %@)", "\(inputLayout)", "\(outputLayout)"))
        }

        // Sample rate: the aggregate follows its clock device; make sure it matches.
        if let rate = CA.nominalSampleRate(aggregateID), abs(rate - config.sampleRate) > 0.5 {
            Log.warn("Aggregate at \(rate) Hz, device at \(config.sampleRate) Hz; adjusting")
            try? CA.set(aggregateID, kAudioDevicePropertyNominalSampleRate, value: Float64(config.sampleRate))
        }

        // Buffer size (per-client request; the HAL may clamp it).
        if let range = try? CA.get(aggregateID, kAudioDevicePropertyBufferFrameSizeRange, initial: AudioValueRange()) {
            let wanted = min(max(Double(config.bufferFrames), range.mMinimum), range.mMaximum)
            try? CA.set(aggregateID, kAudioDevicePropertyBufferFrameSize, value: UInt32(wanted))
        }
        actualBufferFrames = (try? CA.get(aggregateID, kAudioDevicePropertyBufferFrameSize, initial: UInt32(0))) ?? config.bufferFrames
        outputLatencyFrames = CA.outputLatencyFrames(config.deviceID)

        // 3) Channel routing. The aggregate lists the real device's own input streams
        //    first (if it has any), then the tap's stream(s).
        let deviceInputBuffers = CA.streamLayout(config.deviceID, scope: kAudioObjectPropertyScopeInput).count
        let routing = try Self.makeRouting(kind: kind,
                                           inputLayout: inputLayout,
                                           deviceInputBufferCount: deviceInputBuffers,
                                           tapChannels: Int(tapFormat.mChannelsPerFrame),
                                           outputLayout: outputLayout,
                                           preferredStereo: CA.preferredStereoChannels(config.deviceID))
        processedChannels = (routing.outL, routing.outR)
        Log.info("Aggregate \(aggregateID): in \(inputLayout) (tap from buffer \(routing.firstInputBuffer)) " +
                 "out \(outputLayout), buffer \(actualBufferFrames), stereo pair \(routing.outL + 1)-\(routing.outR + 1), " +
                 "plugin input \(routing.inL)/\(routing.inR)")

        guard let engine = SFXIOEngine(device: aggregateID,
                                       inputLayout: inputLayout.map { NSNumber(value: $0) },
                                       firstInputBuffer: UInt(routing.firstInputBuffer),
                                       outputLayout: outputLayout.map { NSNumber(value: $0) },
                                       passthroughMap: routing.map.map { NSNumber(value: $0) },
                                       inputL: routing.inL, inputR: routing.inR,
                                       outputL: routing.outL, outputR: routing.outR,
                                       capacityFrames: Self.engineCapacityFrames) else {
            throw CoreAudioError(status: kAudioHardwareIllegalOperationError, operation: L("Initialize the audio engine"))
        }
        engine.bypass = chain.bypassAll
        // 30 s without anything audible: longer than the gaps of any reasonable delay.
        engine.idleAfterFrames = UInt64(config.sampleRate * 30)
        for slot in 0..<Int(SFX_PLUGIN_SLOTS) {
            engine.setBypass(slot < chain.slotBypass.count && chain.slotBypass[slot], forSlot: UInt(slot))
            if slot < chain.renderBlocks.count, let block = chain.renderBlocks[slot] {
                _ = engine.setRenderBlock(block, forSlot: UInt(slot), maximumFrames: chain.maxFrames)
            }
        }
        self.engine = engine
        try check(engine.start(), L("Start the IOProc"))
    }

    struct Routing: Equatable {
        var firstInputBuffer: Int
        var map: [Int]          // output channel -> tap channel, -1 = silence
        var inL: Int, inR: Int  // tap channels fed to the plugin
        var outL: Int, outR: Int
    }

    /// Pure routing decision, kept separate so it can be self-tested without hardware.
    static func makeRouting(kind: CaptureKind, inputLayout: [UInt32], deviceInputBufferCount: Int,
                            tapChannels: Int, outputLayout: [UInt32],
                            preferredStereo: (UInt32, UInt32)) throws -> Routing {
        // Locate the tap's buffers: normally right after the device's own input buffers.
        var first = deviceInputBufferCount
        func channels(from index: Int) -> Int { index < inputLayout.count ? Int(inputLayout[index...].reduce(0, +)) : 0 }
        if first >= inputLayout.count || channels(from: first) != tapChannels {
            // Unexpected layout: fall back to the last buffer if it has the tap's channel count.
            if let last = inputLayout.last, Int(last) == tapChannels {
                first = inputLayout.count - 1
            } else {
                throw CoreAudioError(status: kAudioHardwareBadStreamError,
                                     operation: L("Find the capture in the aggregate device (inputs %@, capture %@ ch)", "\(inputLayout)", String(tapChannels)))
            }
        }
        let inTotal = channels(from: first)
        let outTotal = Int(outputLayout.reduce(0, +))
        guard inTotal > 0, outTotal > 0 else {
            throw CoreAudioError(status: kAudioHardwareBadStreamError, operation: L("Aggregate device without channels"))
        }

        var outL = Int(preferredStereo.0) - 1
        var outR = Int(preferredStereo.1) - 1
        if outL < 0 || outR < 0 || outL >= outTotal || outR >= outTotal { outL = 0; outR = min(1, outTotal - 1) }

        var map = [Int](repeating: -1, count: outTotal)
        var inL = -1, inR = -1
        switch kind {
        case .deviceStream where inTotal >= 2 && inTotal <= outTotal:
            // The tap carries the device's stream channel-for-channel.
            for c in 0..<inTotal { map[c] = c }
            if outL < inTotal && outR < inTotal {
                inL = outL; inR = outR
            } else {
                inL = 0; inR = 1; outL = 0; outR = 1
            }
        default:
            // Stereo (or mono) mix: route it to the preferred stereo pair.
            map[outL] = 0
            if outR != outL { map[outR] = inTotal > 1 ? 1 : 0 }
            inL = 0
            inR = inTotal > 1 ? 1 : -1
        }
        return Routing(firstInputBuffer: first, map: map, inL: inL, inR: inR, outL: outL, outR: outR)
    }

    private func createTap(excluding ownProcess: AudioObjectID) throws -> (AudioObjectID, CaptureKind, UUID) {
        func make(_ kind: CaptureKind) -> (OSStatus, AudioObjectID, UUID) {
            let desc: CATapDescription
            switch kind {
            case .deviceStream:
                desc = CATapDescription(excludingProcesses: [ownProcess], deviceUID: config.deviceUID, stream: 0)
            case .globalStereo:
                desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcess])
            }
            let uuid = UUID()
            desc.uuid = uuid
            desc.name = "SleepingFX"
            desc.isPrivate = true
            desc.muteBehavior = .mutedWhenTapped
            var tap = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(desc, &tap)
            return (status, tap, uuid)
        }

        let (status, tap, uuid) = make(.deviceStream)
        if status == noErr, tap != kAudioObjectUnknown { return (tap, .deviceStream, uuid) }
        Log.warn("Per-device tap unavailable (\(CoreAudioError.describe(status))); using a global stereo tap")
        let (status2, tap2, uuid2) = make(.globalStereo)
        try check(status2, L("Create the capture"))
        return (tap2, .globalStereo, uuid2)
    }

    /// Tears everything down. Safe to call repeatedly and after a failed start.
    func stop() {
        if let engine {
            engine.stop()
            for slot in 0..<UInt(SFX_PLUGIN_SLOTS) { _ = engine.setRenderBlock(nil, forSlot: slot, maximumFrames: 0) }
            self.engine = nil
        }
        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr { Log.warn("Destroy aggregate \(aggregateID): \(CoreAudioError.describe(status))") }
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(tapID)
            if status != noErr { Log.warn("Destroy tap \(tapID): \(CoreAudioError.describe(status))") }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }


    static func describe(_ asbd: inout AudioStreamBasicDescription) -> String {
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        return "\(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) ch, \(asbd.mBitsPerChannel)-bit " +
            "\(isFloat ? "float" : "int"), \(interleaved ? "interleaved" : "non-interleaved")"
    }
}
