// Loads translated UI strings for the selected app language.
import Foundation

/// Simple localization helper with English fallback when a key is missing.
public enum L10n {
    private static let missingSentinel = "\u{0000}"

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var selectedLanguage: AppLanguage = .system
        var cachedResolvedCode: String?
        var cachedActiveBundle: Bundle?
    }

    private static let state = State()

    private static let embeddedBundleNames = [
        "LangFlow_LangFlowCore.bundle",
        "LangFlowCore_LangFlowCore.bundle"
    ]

    private static let resourceBundle: Bundle = {
        // 1. Check main app bundle Resources (when packaged as LangFlow.app with .lproj folders)
        if Bundle.main.url(forResource: "Localizable", withExtension: "strings") != nil {
            return Bundle.main
        }

        // 2. Check embedded SwiftPM resource bundle inside Contents/Resources/ or next to executable
        for baseURL in [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap({ $0 }) {
            for name in embeddedBundleNames {
                if let bundle = Bundle(url: baseURL.appendingPathComponent(name)) {
                    return bundle
                }
            }
        }

        // 4. Never invoke SwiftPM's generated Bundle.module inside a packaged .app bundle
        //    (it calls fatalError if relocated or renamed).
        if Bundle.main.bundlePath.hasSuffix(".app") {
            return Bundle.main
        }

        // 5. Safe fallback to SwiftPM Bundle.module (for swift test runner outside .app)
        return Bundle.module
    }()

    private static let englishBundle: Bundle? = {
        resourceBundle.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
    }()

    public static let supportedLocalizationCodes: [String] = AppLanguage.concreteLanguages.map(\.rawValue)

    public static func resolveLanguageCode(
        for selected: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        if selected != .system {
            return selected.rawValue
        }
        return Bundle.preferredLocalizations(
            from: supportedLocalizationCodes,
            forPreferences: preferredLanguages
        ).first ?? "en"
    }

    public static var currentLanguage: AppLanguage {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.selectedLanguage
    }

    public static func setLanguage(_ language: AppLanguage) {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.selectedLanguage = language
        state.cachedResolvedCode = nil
        state.cachedActiveBundle = nil
    }

    public static var resolvedLanguageCode: String {
        state.lock.lock()
        defer { state.lock.unlock() }
        return resolvedLanguageCodeLocked()
    }

    public static var currentLocale: Locale {
        Locale(identifier: resolvedLanguageCode)
    }

    private static func resolvedLanguageCodeLocked() -> String {
        if let cached = state.cachedResolvedCode {
            return cached
        }
        let code = resolveLanguageCode(for: state.selectedLanguage)
        state.cachedResolvedCode = code
        return code
    }

    private static func activeBundle() -> Bundle {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let cached = state.cachedActiveBundle {
            return cached
        }
        let code = resolvedLanguageCodeLocked()

        let bundle = resourceBundle.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
            ?? englishBundle
            ?? resourceBundle
        state.cachedActiveBundle = bundle
        return bundle
    }

    /// Looks up a translated string by key.
    public static func tr(_ key: String) -> String {
        let bundle = activeBundle()
        let localized = bundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
        if localized != missingSentinel {
            return localized
        }
        if let englishBundle, englishBundle !== bundle {
            let fallback = englishBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if fallback != missingSentinel {
                return fallback
            }
        }
        return key
    }

    public static func tr(_ key: String, _ args: CVarArg...) -> String {
        String(format: tr(key), locale: currentLocale, arguments: args)
    }
}
