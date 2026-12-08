// Sends a debug command to a running SleepingFX (only honoured when DebugCommands = YES).
// Build: swiftc -O Tools/sleepingfxctl.swift -o build/sleepingfxctl
// Usage: sleepingfxctl [-b <bundle id>] <command>
//   -b sends to another copy of the app (default com.sleepingfx.SleepingFX).
//   Commands are listed in SleepingFX/Support/DebugCommands.swift, e.g. status, select-slot:1:AUDelay,
//   move-slot:1:3, save-preset:<name>, load-preset:<name>, snapshot:<dir>, quit.
import Foundation

var arguments = Array(CommandLine.arguments.dropFirst())
var bundleID = "com.sleepingfx.SleepingFX"
if arguments.count >= 2, arguments[0] == "-b" {
    bundleID = arguments[1]
    arguments.removeFirst(2)
}
guard let command = arguments.first else {
    FileHandle.standardError.write("usage: sleepingfxctl [-b <bundle id>] <command>\n".data(using: .utf8)!)
    exit(2)
}
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("\(bundleID).debug-command"), object: command, userInfo: nil, deliverImmediately: true)
