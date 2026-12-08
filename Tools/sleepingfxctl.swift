// Sends a debug command to a running SleepingFX (only honoured when DebugCommands = YES).
// Build: swiftc -O Tools/sleepingfxctl.swift -o build/sleepingfxctl
// Usage: sleepingfxctl status | enable | disable | select:<name or type-subtype-manu> | select-none |
//        open-ui | close-ui | bypass-on | bypass-off | save | reconcile | snapshot:<dir> | quit
import Foundation

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write("usage: sleepingfxctl <command>\n".data(using: .utf8)!)
    exit(2)
}
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("com.sleepingfx.SleepingFX.debug-command"),
    object: CommandLine.arguments[1], userInfo: nil, deliverImmediately: true)
