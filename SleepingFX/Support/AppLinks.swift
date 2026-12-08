import Foundation

/// Web pages the app links to.
enum AppLinks {
    static let repository = URL(string: "https://github.com/LuigiP79/SleepingFX")!
    static let newIssue = URL(string: "https://github.com/LuigiP79/SleepingFX/issues/new/choose")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/LuigiP79/SleepingFX/releases/latest")!

    /// The tutorial in the README of the app's current language.
    static var tutorial: URL {
        if Bundle.main.preferredLocalizations.first == "es" {
            return URL(string: "https://github.com/LuigiP79/SleepingFX/blob/main/README.es.md#tutorial-de-cero-a-escuchar-con-tus-plugins")!
        }
        return URL(string: "https://github.com/LuigiP79/SleepingFX#tutorial-from-zero-to-listening-through-your-plugins")!
    }
}
