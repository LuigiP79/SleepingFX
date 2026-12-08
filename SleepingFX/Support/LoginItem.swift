import Foundation
import ServiceManagement

/// "Open at login" through SMAppService (shows up in System Settings › General › Login Items).
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var isEnabled: Bool { status == .enabled }
    static var needsApproval: Bool { status == .requiresApproval }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Command line: `SleepingFX --login-item=on|off|status` (for install scripts).
    static func runAndExit(_ command: String) -> Never {
        do {
            switch command {
            case "on": try set(true)
            case "off": try set(false)
            case "status": break
            default:
                print(L("usage: --login-item=on|off|status"))
                exit(2)
            }
        } catch {
            print(L("error: %@", error.localizedDescription))
            exit(1)
        }
        let names: [SMAppService.Status: String] = [.enabled: L("enabled"), .notRegistered: L("not registered"),
                                                    .requiresApproval: L("requires approval"), .notFound: L("not found")]
        print(L("open at login: %@", names[status] ?? L("unknown")))
        exit(0)
    }
}
