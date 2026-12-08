import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Captures the next key combination typed in the shortcuts window.
@MainActor
final class ShortcutRecorder: ObservableObject {
    /// The action whose shortcut is being recorded.
    @Published private(set) var recording: HotKeyAction?
    /// Last message for the user (a refused combination, a shortcut that moved).
    @Published var message: String?

    private var monitor: Any?

    func start(_ action: HotKeyAction) {
        stop()
        message = nil
        recording = action
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        HotKeyCenter.shared.resume()
    }

    private func handle(_ event: NSEvent) {
        guard let action = recording else { return }
        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.isEmpty && code == kVK_Escape {
            stop()
            return
        }
        if flags.isEmpty && (code == kVK_Delete || code == kVK_ForwardDelete) {
            stop()
            HotKeyCenter.shared.set(nil, for: action)
            return
        }
        let combo = KeyCombo(keyCode: event.keyCode, flags: flags)
        if let problem = combo.problem {
            message = "\(combo.display): \(problem)"
            return   // keep listening
        }
        stop()
        message = HotKeyCenter.shared.set(combo, for: action)
    }
}

struct ShortcutsView: View {
    @ObservedObject var center: HotKeyCenter
    @ObservedObject var recorder: ShortcutRecorder
    @State private var showHUD = Settings.shared.hotKeyHUD

    var body: some View {
        Form {
            Section {
                ForEach(HotKeyAction.allCases) { action in
                    row(action)
                }
            } footer: {
                Text("Haz clic en un atajo y pulsa la combinación nueva. Esc cancela; ⌫ lo borra. "
                     + "Los atajos funcionan aunque SleepingFX no esté en primer plano, así que usa ⌘ o ⌃ "
                     + "(o una tecla F sola) para no pisar los de otras apps.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Mostrar un aviso en pantalla al usar un atajo", isOn: $showHUD)
                    .onChange(of: showHUD) { _, newValue in Settings.shared.hotKeyHUD = newValue }
            }
            if let message = recorder.message {
                Text(message)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ action: HotKeyAction) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                Button {
                    if recorder.recording == action { recorder.stop() } else { recorder.start(action) }
                } label: {
                    Text(label(for: action))
                        .frame(minWidth: 140)
                }
                Button {
                    recorder.stop()
                    center.set(nil, for: action)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Quitar el atajo")
                .disabled(center.mapping[action] == nil)
                .opacity(center.mapping[action] == nil ? 0 : 1)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                if let failure = center.failures[action] {
                    Text("No disponible: \(failure)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func label(for action: HotKeyAction) -> String {
        if recorder.recording == action { return "Pulsa la combinación…" }
        return center.mapping[action]?.display ?? "Grabar atajo"
    }
}

/// The "Atajos de teclado" window, opened from the menu.
@MainActor
final class ShortcutsWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: ShortcutsWindowController?
    private let recorder: ShortcutRecorder

    static func show() {
        let controller = shared ?? ShortcutsWindowController()
        shared = controller
        controller.present()
    }

    private init() {
        let recorder = ShortcutRecorder()
        self.recorder = recorder
        let hosting = NSHostingController(rootView: ShortcutsView(center: .shared, recorder: recorder))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Atajos de teclado"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone]
        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName("SleepingFXShortcutsWindow") { window.center() }
        window.setFrameAutosaveName("SleepingFXShortcutsWindow")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        recorder.stop()
        recorder.message = nil
    }
}
