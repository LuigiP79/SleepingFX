import AppKit
import SwiftUI

/// First-launch guide: the three things SleepingFX needs before it does anything.
/// Also opened from Help ▸ Welcome Guide…
struct WelcomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: UpdateChecker
    /// Fixed height for the steps when they do not fit on the screen (they scroll); nil = all of them.
    var stepsHeight: CGFloat?
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            steps
            HStack {
                Link("Read the Tutorial", destination: AppLinks.tutorial)
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .padding(.top, stepsHeight == nil ? 0 : 12)
        }
        .frame(width: 580)
        // One surface in light and dark mode: the form draws only its boxes.
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshCapturePermission()
        }
    }

    @ViewBuilder
    private var steps: some View {
        let form = Form {
                outputsSection
                permissionSection
                pluginSection
                Section {
                    Toggle("Open at Login", isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }))
                    Toggle("Check for Updates Automatically", isOn: $updates.automatic)
                } footer: {
                    Text("Once a day SleepingFX asks GitHub whether there is a newer version. The request carries no data other than the app’s version.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        if let stepsHeight {
            form.frame(height: stepsHeight)
        } else {
            form.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "SleepingFX")
                    .font(.title2.weight(.semibold))
                Text("Runs the sound of your Mac through your Audio Unit plugins, only on the outputs you choose.")
                Text("It lives in the menu bar, under the waveform icon. Three steps and it is ready:")
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 20)
    }

    private var outputsSection: some View {
        Section {
            ForEach(model.outputDevices) { device in
                Toggle(deviceLabel(device), isOn: Binding(
                    get: { model.isProcessed(device) },
                    set: { _ in model.toggleProcessed(device) }))
            }
        } header: {
            Text("1. Choose the outputs to process")
        } footer: {
            Text("Sound sent to the other outputs is left untouched. You can change this later in “Processed Devices”.")
                .foregroundStyle(.secondary)
        }
    }

    private func deviceLabel(_ device: AudioDevice) -> String {
        device.id == model.defaultOutput?.id ? L("%@  (current output)", device.name) : device.name
    }

    private var permissionSection: some View {
        Section {
            LabeledContent("Permission") {
                switch model.permission {
                case .authorized:
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .denied:
                    Button("Open System Settings…") { model.requestCapturePermission() }
                case .unknown:
                    Button("Allow…") { model.requestCapturePermission() }
                }
            }
        } header: {
            Text("2. Allow audio capture")
        } footer: {
            Text("macOS asks for this permission because SleepingFX has to capture the sound to process it. The sound is never saved or sent anywhere.")
                .foregroundStyle(.secondary)
        }
    }

    private var pluginSection: some View {
        Section {
            LabeledContent(L("Slot %@", "1")) {
                HStack(spacing: 8) {
                    if model.slots[0].loaded {
                        Button("Open Interface…") { model.openPluginWindow(slot: 0) }
                    }
                    pluginMenu
                }
            }
            if let status = model.slots[0].status {
                Text(status)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("3. Choose a plugin")
        } footer: {
            Text("Up to three plugins can be chained. Their interfaces, presets and the other options are in the menu bar.")
                .foregroundStyle(.secondary)
        }
    }

    private var pluginMenu: some View {
        Menu(model.slots[0].ref?.name ?? L("Choose a Plugin")) {
            Button("Empty (No Plugin)") { model.selectPlugin(nil, slot: 0) }
            Divider()
            if model.pluginGroups.isEmpty {
                Text("Searching for plugins…")
            }
            ForEach(model.pluginGroups) { group in
                Menu(group.manufacturer) {
                    ForEach(group.plugins) { info in
                        Button(info.name) { model.selectPlugin(info, slot: 0) }
                    }
                }
            }
        }
        .fixedSize()
    }
}

/// The welcome window, shown once on the first launch and from Help ▸ Welcome Guide…
@MainActor
final class WelcomeWindowController: NSWindowController {
    private static var shared: WelcomeWindowController?

    static func show() {
        let controller = shared ?? WelcomeWindowController()
        shared = controller
        AppModel.shared.refreshCapturePermission()
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private init() {
        // With many outputs (virtual devices, bridges…) the steps may not fit on a small screen.
        let done: () -> Void = { WelcomeWindowController.shared?.close() }
        let full = NSHostingView(rootView: WelcomeView(model: .shared, updates: .shared, done: done)).fittingSize.height
        let available = (NSScreen.main?.visibleFrame.height ?? 800) - 80
        var stepsHeight: CGFloat?
        if full > available {
            let chrome = NSHostingView(rootView: WelcomeView(model: .shared, updates: .shared, stepsHeight: 0, done: done))
                .fittingSize.height
            stepsHeight = max(240, available - chrome)
        }
        let hosting = NSHostingController(rootView: WelcomeView(
            model: .shared, updates: .shared, stepsHeight: stepsHeight, done: done))
        let window = NSWindow(contentViewController: hosting)
        window.title = L("Welcome to SleepingFX")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone]
        super.init(window: window)
        if !window.setFrameUsingName("SleepingFXWelcomeWindow") { window.center() }
        window.setFrameAutosaveName("SleepingFXWelcomeWindow")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The standard About panel, with a line about the app and its links.
@MainActor
enum AboutPanel {
    static func show() {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center,
        ]
        let credits = NSMutableAttributedString(
            string: L("Runs the sound of your Mac through your Audio Unit plugins, only on the outputs you choose.") + "\n\n",
            attributes: body)
        var link = body
        link[.link] = AppLinks.repository
        credits.append(NSAttributedString(string: "github.com/LuigiP79/SleepingFX", attributes: link))
        credits.append(NSAttributedString(string: "\n" + L("Free software under the MIT License."), attributes: body))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
