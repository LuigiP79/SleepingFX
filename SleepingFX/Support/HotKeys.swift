import AppKit
import Carbon.HIToolbox

/// Something a global shortcut can do.
enum HotKeyAction: String, CaseIterable, Identifiable, Codable {
    case toggleProcessing
    case bypassChain
    case bypassSlot1, bypassSlot2, bypassSlot3
    case windowSlot1, windowSlot2, windowSlot3
    case rescanPlugins

    var id: String { rawValue }

    /// The chain slot (0-based) the action works on, if any.
    var slot: Int? {
        switch self {
        case .bypassSlot1, .windowSlot1: return 0
        case .bypassSlot2, .windowSlot2: return 1
        case .bypassSlot3, .windowSlot3: return 2
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .toggleProcessing: return L("Turn processing on or off")
        case .bypassChain: return L("Bypass the entire chain")
        case .bypassSlot1, .bypassSlot2, .bypassSlot3: return L("Bypass plugin %@", String((slot ?? 0) + 1))
        case .windowSlot1, .windowSlot2, .windowSlot3: return L("Show or hide the interface of plugin %@", String((slot ?? 0) + 1))
        case .rescanPlugins: return L("Rescan and reload plugins")
        }
    }
}

/// A key plus Carbon modifier flags (cmdKey, shiftKey, optionKey, controlKey).
struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        self.init(keyCode: UInt32(keyCode), modifiers: m)
    }

    private var has: (cmd: Bool, shift: Bool, option: Bool, control: Bool) {
        (modifiers & UInt32(cmdKey) != 0, modifiers & UInt32(shiftKey) != 0,
         modifiers & UInt32(optionKey) != 0, modifiers & UInt32(controlKey) != 0)
    }

    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: L("Space"), kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: L("Help"),
        kVK_ANSI_KeypadEnter: "⌤", kVK_ANSI_KeypadClear: "⌧",
    ]

    private static let keypadKeys: Set<Int> = [
        kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
        kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
        kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadDivide,
        kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals,
    ]

    var isFunctionKey: Bool { Self.functionKeys[Int(keyCode)] != nil }

    /// Why this combination cannot be used as a global shortcut, or nil if it can.
    var problem: String? {
        let m = has
        if isFunctionKey { return nil }
        if !m.cmd && !m.control {
            if m.option {
                return L("macOS does not allow global shortcuts with only ⌥ or ⌥⇧. Add ⌘ or ⌃.")
            }
            return L("Use at least ⌘ or ⌃ (or an F key alone) so it does not get in the way of typing in other apps.")
        }
        return nil
    }

    /// E.g. "⌃⌥B", "⌘⇧F5", "F13" (key names follow the current keyboard layout).
    var display: String {
        let m = has
        var s = ""
        if m.control { s += "⌃" }
        if m.option { s += "⌥" }
        if m.shift { s += "⇧" }
        if m.cmd { s += "⌘" }
        return s + keyName
    }

    var keyName: String {
        let code = Int(keyCode)
        if let name = Self.functionKeys[code] ?? Self.specialKeys[code] { return name }
        let character = Self.character(for: UInt16(keyCode)) ?? "#\(keyCode)"
        return Self.keypadKeys.contains(code) ? L("Num %@", character) : character
    }

    /// The character the key produces with no modifiers in the current layout.
    private static func character(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState,
                                        chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let string = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
            return string.isEmpty ? nil : string.uppercased()
        }
    }
}

/// 'SlFX': marks the hot keys this app registered.
private let hotKeySignature: OSType = 0x536C_4658

/// Registers the user's global shortcuts with the system (Carbon hot keys: they work while
/// other apps are in front and need no Accessibility permission).
@MainActor
final class HotKeyCenter: ObservableObject {
    static let shared = HotKeyCenter()

    /// Shortcut per action, as the user set them.
    @Published private(set) var mapping: [HotKeyAction: KeyCombo] = [:]
    /// Actions whose shortcut the system refused (usually taken by another app).
    @Published private(set) var failures: [HotKeyAction: String] = [:]

    private var onAction: ((HotKeyAction) -> Void)?
    private var handlerRef: EventHandlerRef?
    private var registered: [UInt32: (ref: EventHotKeyRef, action: HotKeyAction)] = [:]
    private var suspended = false

    private init() {}

    func start(onAction: @escaping (HotKeyAction) -> Void) {
        self.onAction = onAction
        installHandler()
        mapping = Dictionary(uniqueKeysWithValues: Settings.shared.hotKeys.compactMap { key, combo in
            HotKeyAction(rawValue: key).map { ($0, combo) }
        })
        registerAll()
    }

    /// Sets (or clears, with nil) an action's shortcut. A combination already used by another
    /// action moves to this one. Returns a note for the user, if any.
    @discardableResult
    func set(_ combo: KeyCombo?, for action: HotKeyAction) -> String? {
        var note: String?
        if let combo {
            if let other = mapping.first(where: { $0.value == combo && $0.key != action })?.key {
                mapping[other] = nil
                note = L("%@ was assigned to “%@”; it now belongs to “%@”.", combo.display, other.title, action.title)
            }
            mapping[action] = combo
            Log.info("Shortcut \(combo.display) → \(action.title)")
        } else {
            mapping[action] = nil
            Log.info("Shortcut removed: \(action.title)")
        }
        Settings.shared.hotKeys = Dictionary(uniqueKeysWithValues: mapping.map { ($0.key.rawValue, $0.value) })
        registerAll()
        if let combo, let failure = failures[action] {
            return L("%@: %@", combo.display, failure)
        }
        return note
    }

    /// While a shortcut is being recorded, pressing an existing one must record it instead
    /// of triggering it.
    func suspend() {
        guard !suspended else { return }
        suspended = true
        unregisterAll()
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        registerAll()
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard err == noErr, hotKeyID.signature == hotKeySignature else { return OSStatus(eventNotHandledErr) }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyCenter.shared.fire(id: id) }
            }
            return noErr
        }, 1, &spec, nil, &handlerRef)
        if status != noErr { Log.error("Could not install the global shortcuts (\(status))") }
    }

    private func fire(id: UInt32) {
        guard let action = registered[id]?.action else { return }
        onAction?(action)
    }

    private func unregisterAll() {
        for entry in registered.values { UnregisterEventHotKey(entry.ref) }
        registered.removeAll()
    }

    private func registerAll() {
        unregisterAll()
        guard !suspended else { return }
        var newFailures: [HotKeyAction: String] = [:]
        for (index, action) in HotKeyAction.allCases.enumerated() {
            guard let combo = mapping[action] else { continue }
            if let problem = combo.problem {
                newFailures[action] = problem
                continue
            }
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: hotKeySignature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered[id] = (ref, action)
            } else {
                newFailures[action] = status == OSStatus(eventHotKeyExistsErr)
                    ? L("another app already uses this combination.")
                    : L("the system does not accept it (error %@).", String(status))
                Log.warn("Shortcut \(combo.display) for “\(action.title)” not registered (\(status))")
            }
        }
        failures = newFailures
    }
}
