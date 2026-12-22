import Foundation

public enum L10n {
    private static let resourceBundle: Bundle = {
        // 1. Check main app bundle Resources (when packaged as LangFlow.app with .lproj folders)
        if Bundle.main.url(forResource: "Localizable", withExtension: "strings") != nil {
            return Bundle.main
        }

        // 2. Check embedded SwiftPM resource bundle inside Contents/Resources/
        if let resourceURL = Bundle.main.resourceURL {
            for name in ["LangFlow_LangFlowCore.bundle", "LangFlowCore_LangFlowCore.bundle"] {
                if let embedded = Bundle(url: resourceURL.appendingPathComponent(name)) {
                    return embedded
                }
            }
        }

        // 3. Check sibling bundle next to executable (for swift run / swift test)
        let executableDir = Bundle.main.bundleURL
        for name in ["LangFlow_LangFlowCore.bundle", "LangFlowCore_LangFlowCore.bundle"] {
            if let sibling = Bundle(url: executableDir.appendingPathComponent(name)) {
                return sibling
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

    public static func tr(_ key: String) -> String {
        NSLocalizedString(key, tableName: "Localizable", bundle: resourceBundle, value: key, comment: "")
    }

    public static func tr(_ key: String, _ args: CVarArg...) -> String {
        let format = tr(key)
        return String(format: format, locale: Locale.current, arguments: args)
    }
}
