import Foundation

enum DocumentHistoryStore {
    private static let userDefaultsKey = "macDVI.lastViewedPagePerFile"
    private static let scrollFractionKey = "macDVI.lastViewedScrollFractionPerFile"
    private static let twoPageViewKey = "macDVI.twoPageViewEnabled"

    static var isTwoPageViewEnabled: Bool {
        get {
            AppSettings.shared.isTwoPageViewEnabled
        }
        set {
            AppSettings.shared.isTwoPageViewEnabled = newValue
        }
    }

    /// Key for identifying a file in persistent storage.
    /// Uses standardized file URL path (resolving symlinks if applicable).
    private static func storageKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Retrieves the 0-based page index last viewed for the given file URL.
    static func lastViewedPage(for url: URL) -> Int? {
        guard AppSettings.shared.isRememberPageEnabled else { return nil }
        let dict = UserDefaults.standard.dictionary(forKey: userDefaultsKey) as? [String: Int] ?? [:]
        return dict[storageKey(for: url)]
    }

    /// Records the 0-based page index for the given file URL.
    static func setLastViewedPage(_ pageIndex: Int, for url: URL) {
        guard AppSettings.shared.isRememberPageEnabled else { return }
        var dict = UserDefaults.standard.dictionary(forKey: userDefaultsKey) as? [String: Int] ?? [:]
        dict[storageKey(for: url)] = pageIndex
        UserDefaults.standard.set(dict, forKey: userDefaultsKey)
    }

    /// Retrieves the 0...1 scroll fraction last used for a reflowable document
    /// (Markdown), so reading positions survive reloads and reopening.
    static func lastViewedScrollFraction(for url: URL) -> Double? {
        guard AppSettings.shared.isRememberPageEnabled else { return nil }
        let dict = UserDefaults.standard.dictionary(forKey: scrollFractionKey) as? [String: Double] ?? [:]
        return dict[storageKey(for: url)]
    }

    /// Records the 0...1 scroll fraction for a reflowable document.
    static func setLastViewedScrollFraction(_ fraction: Double, for url: URL) {
        guard AppSettings.shared.isRememberPageEnabled else { return }
        guard fraction.isFinite else { return }
        var dict = UserDefaults.standard.dictionary(forKey: scrollFractionKey) as? [String: Double] ?? [:]
        dict[storageKey(for: url)] = min(max(fraction, 0), 1)
        UserDefaults.standard.set(dict, forKey: scrollFractionKey)
    }

    /// Clears all recorded reading history.
    static func clearHistory() {
        UserDefaults.standard.removeObject(forKey: userDefaultsKey)
        UserDefaults.standard.removeObject(forKey: scrollFractionKey)
    }
}
