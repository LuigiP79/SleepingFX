import Foundation

// User-visible text is written in English in the code; that text is the key into
// Resources/<language>.lproj/Localizable.strings. English is the development language, so
// any language without a translation falls back to it. Static SwiftUI labels such as
// Text("…") or Button("…") are looked up in the same table automatically.
//
// Rules (checked by Tools/check_localization.py):
// - Never interpolate inside a localized literal; use a format key: L("Processing: %@", name).
// - Pass text for %@; format numbers into a String first.

/// The translation of `key` for the app's current language.
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

/// A translated format string filled with `arguments`, e.g. `L("Slot %@ is empty", "2")`.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: L(key), arguments: arguments)
}
