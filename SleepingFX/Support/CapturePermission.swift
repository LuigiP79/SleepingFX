import Foundation

/// Status of the "System Audio Recording" (kTCCServiceAudioCapture) permission.
///
/// macOS has no public API to query it, so this uses the TCC SPI the same way Apple's
/// own sample apps for process taps do. If the SPI is missing, the status is `.unknown`
/// and the system prompt simply appears when the tap starts.
enum CapturePermission: Equatable {
    case authorized
    case denied
    case unknown

    private static let service = "kTCCServiceAudioCapture" as CFString

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private static let preflightFn: PreflightFn? = {
        guard let handle, let sym = dlsym(handle, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(sym, to: PreflightFn.self)
    }()

    private static let requestFn: RequestFn? = {
        guard let handle, let sym = dlsym(handle, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(sym, to: RequestFn.self)
    }()

    static var current: CapturePermission {
        guard let preflightFn else { return .unknown }
        switch preflightFn(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Shows the system prompt if the user has not decided yet. Completion runs on the main queue.
    static func request(_ completion: @escaping (Bool) -> Void) {
        guard let requestFn else {
            DispatchQueue.main.async { completion(true) }
            return
        }
        requestFn(service, nil) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}
