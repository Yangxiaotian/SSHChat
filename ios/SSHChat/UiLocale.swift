import Foundation

/// In-app UI language (independent of system locale).
enum UiLocale: String, CaseIterable {
    case zh
    case en

    private static let userDefaultsKey = "ui_locale"
    private static var _current: UiLocale?

    /// Active locale for `L()` and chrome.
    static var current: UiLocale {
        get {
            if let cached = _current { return cached }
            let loaded = readStoredOrDefault()
            _current = loaded
            return loaded
        }
        set {
            _current = newValue
        }
    }

    var code: String { rawValue }

    func toggle() -> UiLocale {
        self == .zh ? .en : .zh
    }

    @discardableResult
    static func toggle() -> UiLocale {
        let next = current.toggle()
        save(next)
        return next
    }

    /// Refresh `current` from UserDefaults (safe to call at launch).
    @discardableResult
    static func load() -> UiLocale {
        let loaded = readStoredOrDefault()
        _current = loaded
        return loaded
    }

    static func save(_ locale: UiLocale) {
        UserDefaults.standard.set(locale.rawValue, forKey: userDefaultsKey)
        _current = locale
    }

    static func fromCode(_ raw: String?) -> UiLocale? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "zh", "zh-cn", "zh_cn", "chinese", "中文":
            return .zh
        case "en", "en-us", "en_us", "english", "英文":
            return .en
        default:
            return nil
        }
    }

    private static func readStoredOrDefault() -> UiLocale {
        if let raw = UserDefaults.standard.string(forKey: userDefaultsKey),
           let locale = fromCode(raw) {
            return locale
        }
        return defaultForDevice()
    }

    private static func defaultForDevice() -> UiLocale {
        let lang = Locale.current.language.languageCode?.identifier
            ?? Locale.preferredLanguages.first.map { String($0.prefix(2)).lowercased() }
            ?? "en"
        return lang.hasPrefix("zh") ? .zh : .en
    }
}
