import AppKit
import SwiftUI

@main
struct SleepingFXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    init() {
        let arguments = CommandLine.arguments
        if arguments.contains("--selftest") {
            SelfTest.runAndExit(arguments: arguments)
        }
        if let command = arguments.first(where: { $0.hasPrefix("--login-item=") }) {
            LoginItem.runAndExit(String(command.dropFirst("--login-item=".count)))
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .accessibilityLabel("SleepingFX")
        }
        .menuBarExtraStyle(.menu)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.shared.start()
            UpdateChecker.shared.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
    }
}
