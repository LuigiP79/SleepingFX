import AppKit

/// Small dialogs for chain presets.
@MainActor
enum PresetPrompt {
    /// Asks for a name and saves the current chain under it (asking before replacing one).
    static func saveCurrentChain(model: AppModel) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("Save Preset")
        alert.informativeText = L("Name for the current plugin chain:")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = L("For example: Music, Movies, Late night")
        alert.accessoryView = field
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = ChainStore.cleanName(field.stringValue)
        guard !name.isEmpty else { return }
        if ChainStore.presets.contains(name), !confirmReplace(name) { return }
        do {
            try model.savePreset(named: name)
        } catch {
            let failure = NSAlert(error: error)
            failure.messageText = L("Could not save the preset “%@”", name)
            failure.runModal()
        }
    }

    private static func confirmReplace(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Replace the preset “%@”?", name)
        alert.informativeText = L("It will be saved with the plugin chain as it is now.")
        alert.addButton(withTitle: L("Replace"))
        alert.addButton(withTitle: L("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
