import CoreAudio
import Foundation

struct CoreAudioError: LocalizedError {
    let status: OSStatus
    let operation: String

    var errorDescription: String? { L("%@ failed (%@)", operation, CoreAudioError.describe(status)) }

    static func describe(_ status: OSStatus) -> String {
        let n = UInt32(bitPattern: status)
        let bytes = [UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'\(String(bytes: bytes, encoding: .ascii) ?? "")' \(status)"
        }
        return "\(status)"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    if status != noErr { throw CoreAudioError(status: status, operation: operation()) }
}

/// An output-capable audio device as seen at one moment.
struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let modelUID: String?
    let transportType: UInt32
    let outputChannels: Int
}

/// Thin, typed wrappers over the AudioObject property API.
enum CA {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var addr = address(selector, scope)
        return AudioObjectHasProperty(object, &addr)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       initial: T) throws -> T {
        var addr = address(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try check(withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }, L("Read property %@ of %@", fourCC(selector), String(object)))
        return value
    }

    static func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       value: T) throws {
        var addr = address(selector, scope)
        var v = value
        let size = UInt32(MemoryLayout<T>.size)
        try check(withUnsafeMutablePointer(to: &v) {
            AudioObjectSetPropertyData(object, &addr, 0, nil, size, $0)
        }, L("Write property %@ of %@", fourCC(selector), String(object)))
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var addr = address(selector, scope)
        guard AudioObjectHasProperty(object, &addr) else { return nil }
        var value: CFString? = nil
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    static func array<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         of _: T.Type) throws -> [T] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size), L("Size of %@", fourCC(selector)))
        let count = Int(size) / MemoryLayout<T>.stride
        if count == 0 { return [] }
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { buffer.deallocate() }
        try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer), L("Read %@", fourCC(selector)))
        return Array(UnsafeBufferPointer(start: buffer, count: Int(size) / MemoryLayout<T>.stride))
    }

    static func fourCC(_ v: UInt32) -> String {
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) { return String(bytes: bytes, encoding: .ascii) ?? "\(v)" }
        return "\(v)"
    }

    // MARK: System

    static func defaultOutputDeviceID() -> AudioObjectID? {
        let id = (try? get(systemObject, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(kAudioObjectUnknown)))
            ?? AudioObjectID(kAudioObjectUnknown)
        return id == kAudioObjectUnknown ? nil : id
    }

    static func allDeviceIDs() -> [AudioObjectID] {
        (try? array(systemObject, kAudioHardwarePropertyDevices, of: AudioObjectID.self)) ?? []
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID: CFString = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(systemObject, &addr, UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
        }
        return (status == noErr && device != kAudioObjectUnknown) ? device : nil
    }

    /// The HAL process object for a PID (kAudioObjectUnknown if CoreAudio doesn't know it yet).
    static func processObject(for pid: pid_t) -> AudioObjectID {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &addr, UInt32(MemoryLayout<pid_t>.size), &p, &size, &object)
        return status == noErr ? object : AudioObjectID(kAudioObjectUnknown)
    }

    /// Whether an app other than SleepingFX has audio running on `device` (nil = on any device).
    static func othersPlaying(on device: AudioObjectID?) -> Bool {
        let own = processObject(for: getpid())
        let processes = (try? array(systemObject, kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)) ?? []
        return processes.contains { process in
            guard process != own,
                  (try? get(process, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0 != 0 else { return false }
            guard let device else { return true }
            let devices = (try? array(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput, of: AudioObjectID.self)) ?? []
            return devices.contains(device)
        }
    }

    // MARK: Devices

    /// Channels per buffer of a device's stream configuration in the given scope.
    static func streamLayout(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [UInt32] {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { $0.mNumberChannels }
    }

    static func device(_ id: AudioObjectID) -> AudioDevice? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let name = string(id, kAudioObjectPropertyName) ?? uid
        let outputs = streamLayout(id, scope: kAudioObjectPropertyScopeOutput).reduce(0) { $0 + Int($1) }
        let transport = (try? get(id, kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
        return AudioDevice(id: id, uid: uid, name: name,
                           modelUID: string(id, kAudioDevicePropertyModelUID),
                           transportType: transport, outputChannels: outputs)
    }

    /// Devices that can play audio, excluding SleepingFX's own private aggregates.
    static func outputDevices() -> [AudioDevice] {
        allDeviceIDs().compactMap(device).filter {
            $0.outputChannels > 0 && !$0.uid.hasPrefix(CaptureSession.aggregateUIDPrefix)
        }
    }

    static func nominalSampleRate(_ device: AudioObjectID) -> Double? {
        try? get(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
    }

    static func isAlive(_ device: AudioObjectID) -> Bool {
        ((try? get(device, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))) ?? 0) != 0
    }

    /// 1-based channel numbers the device prefers for stereo output.
    static func preferredStereoChannels(_ device: AudioObjectID) -> (UInt32, UInt32) {
        var addr = address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput)
        var pair: (UInt32, UInt32) = (1, 2)
        var size = UInt32(MemoryLayout<(UInt32, UInt32)>.size)
        let status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &pair)
        if status != noErr || pair.0 == 0 || pair.1 == 0 { return (1, 2) }
        return pair
    }

    /// Output-side latency of a device in frames (device latency + safety offset + first stream latency).
    static func outputLatencyFrames(_ device: AudioObjectID) -> UInt32 {
        let scope = kAudioObjectPropertyScopeOutput
        let lat = (try? get(device, kAudioDevicePropertyLatency, scope, initial: UInt32(0))) ?? 0
        let safety = (try? get(device, kAudioDevicePropertySafetyOffset, scope, initial: UInt32(0))) ?? 0
        var streamLat: UInt32 = 0
        if let streams = try? array(device, kAudioDevicePropertyStreams, scope, of: AudioObjectID.self), let first = streams.first {
            streamLat = (try? get(first, kAudioStreamPropertyLatency, initial: UInt32(0))) ?? 0
        }
        return lat + safety + streamLat
    }
}

/// Keeps a property listener registered for its own lifetime. The handler runs on `queue`.
final class PropertyListener {
    private let object: AudioObjectID
    private var addr: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private var registered = false

    init(object: AudioObjectID, selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         queue: DispatchQueue = .main, handler: @escaping () -> Void) {
        self.object = object
        self.addr = CA.address(selector, scope)
        self.queue = queue
        self.block = { _, _ in handler() }
        let status = AudioObjectAddPropertyListenerBlock(object, &addr, queue, block)
        registered = status == noErr
        if !registered {
            Log.warn("Could not add listener \(CA.fourCC(selector)) on \(object): \(CoreAudioError.describe(status))")
        }
    }

    func invalidate() {
        guard registered else { return }
        registered = false
        AudioObjectRemovePropertyListenerBlock(object, &addr, queue, block)
    }

    deinit { invalidate() }
}
