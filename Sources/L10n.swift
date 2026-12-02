// 多语言：英文为开发语言，中文翻译在 Resources/zh-Hans.lproj。界面语言跟随系统（也可在
// 系统设置 → 通用 → 语言与地区 → 应用程序 里单独给观片台指定）。

import Foundation

extension Bundle {
    /// The Lightbox.app bundle, even when the binary is run through the `lightbox` symlink
    /// (in that case Bundle.main is not the app, and localized strings would not be found).
    static let app: Bundle = {
        var size = UInt32(PATH_MAX)
        var buf = [CChar](repeating: 0, count: Int(size))
        _ = _NSGetExecutablePath(&buf, &size)
        let exe = URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath()
        let appURL = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if appURL.pathExtension == "app", let b = Bundle(url: appURL) { return b }
        return .main
    }()
}

extension Bundle {
    /// UI language picked from the user's preferences against the app's localizations.
    /// Done by hand because through the `lightbox` symlink the process has no localized main bundle,
    /// and Foundation would then fall back to English for every other bundle too.
    static let appLanguage: String =
        Bundle.preferredLocalizations(from: Bundle.app.localizations, forPreferences: Locale.preferredLanguages).first ?? "en"

    /// The .lproj of that language, used for string lookups.
    static let strings: Bundle = {
        if let p = Bundle.app.path(forResource: appLanguage, ofType: "lproj"), let b = Bundle(path: p) { return b }
        return .app
    }()
}

/// Localized string from the app bundle.
func L(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .strings)
}

/// Locale matching the UI language, for dates and place names.
let appLocale: Locale = {
    let lang = Bundle.appLanguage
    return Locale(identifier: lang == "zh-Hans" ? "zh_Hans_CN" : Locale.current.identifier)
}()
