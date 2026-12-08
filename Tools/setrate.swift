// Sets or prints a device's nominal sample rate. Usage: setrate "<device name>" [rate]
import CoreAudio
import Foundation
var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
var size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
let wanted = CommandLine.arguments[1]
for id in ids {
    var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var name: CFString? = nil
    var s = UInt32(MemoryLayout<CFString?>.size)
    AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &s, &name)
    guard (name as String?) == wanted else { continue }
    var rateAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    if CommandLine.arguments.count > 2, var rate = Float64(CommandLine.arguments[2]) {
        let st = AudioObjectSetPropertyData(id, &rateAddr, 0, nil, 8, &rate)
        print("set \(wanted) → \(rate): \(st)")
    }
    var rate: Float64 = 0; var rs = UInt32(8)
    AudioObjectGetPropertyData(id, &rateAddr, 0, nil, &rs, &rate)
    print("\(wanted): \(rate) Hz")
}
