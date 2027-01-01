import Foundation
import os

public enum L10n {
    private static let missingSentinel = "\u{0000}"

    private struct CacheState: @unchecked Sendable {
        var selectedLanguage: AppLanguage = .system
        var resolvedCode: String?
        var activeBundle: Bundle?
    }

    private static let state = OSAllocatedUnfairLock(initialState: CacheState())
    private static let embeddedBundleNames = ["LangFlow_LangFlowCore.bundle", "LangFlowCore_LangFlowCore.bundle"]

    private static let resourceBundle: Bundle = {
        if Bundle.main.url(forResource: "Localizable", withExtension: "strings") != nil {
            return Bundle.main
        }
        for baseURL in [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap({ $0 }) {
            for name in embeddedBundleNames {
                if let bundle = Bundle(url: baseURL.appendingPathComponent(name)) { return bundle }
            }
        }
        if Bundle.main.bundlePath.hasSuffix(".app") { return Bundle.main }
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
        if selected != .system { return selected.rawValue }
        return Bundle.preferredLocalizations(from: supportedLocalizationCodes, forPreferences: preferredLanguages).first ?? "en"
    }

    public static var currentLanguage: AppLanguage { state.withLock { $0.selectedLanguage } }

    public static func setLanguage(_ language: AppLanguage) {
        state.withLock {
            $0.selectedLanguage = language
            $0.resolvedCode = nil
            $0.activeBundle = nil
        }
    }

    public static var resolvedLanguageCode: String {
        state.withLock { s in
            if let cached = s.resolvedCode { return cached }
            let code = resolveLanguageCode(for: s.selectedLanguage)
            s.resolvedCode = code
            return code
        }
    }

    public static var currentLocale: Locale { Locale(identifier: resolvedLanguageCode) }

    private static func activeBundle() -> Bundle {
        state.withLock { s in
            if let cached = s.activeBundle { return cached }
            let code = s.resolvedCode ?? resolveLanguageCode(for: s.selectedLanguage)
            s.resolvedCode = code
            let bundle = resourceBundle.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
                ?? englishBundle
                ?? resourceBundle
            s.activeBundle = bundle
            return bundle
        }
    }

    public static func tr(_ key: String) -> String {
        let bundle = activeBundle()
        let localized = bundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
        if localized != missingSentinel { return localized }
        if let englishBundle, englishBundle !== bundle {
            let fallback = englishBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if fallback != missingSentinel { return fallback }
        }
        return key
    }

    public static func tr(_ key: String, _ args: CVarArg...) -> String {
        String(format: tr(key), locale: currentLocale, arguments: args)
    }
}
