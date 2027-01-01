import Foundation

public enum RuleStrategy: Codable, Equatable, Hashable, Sendable {
    case fixed(inputSourceID: String)
    case rememberLast
    case ignore

    private enum CodingKeys: String, CodingKey { case type, inputSourceID }
    private enum Kind: String, Codable { case fixed, rememberLast, ignore }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .fixed: self = .fixed(inputSourceID: try c.decode(String.self, forKey: .inputSourceID))
        case .rememberLast: self = .rememberLast
        case .ignore: self = .ignore
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .fixed(let id):
            try c.encode(Kind.fixed, forKey: .type)
            try c.encode(id, forKey: .inputSourceID)
        case .rememberLast: try c.encode(Kind.rememberLast, forKey: .type)
        case .ignore: try c.encode(Kind.ignore, forKey: .type)
        }
    }
}

public enum FallbackStrategy: Codable, Equatable, Hashable, Sendable {
    case keepCurrent
    case fixed(inputSourceID: String)
    case rememberLast

    private enum CodingKeys: String, CodingKey { case type, inputSourceID }
    private enum Kind: String, Codable { case keepCurrent, fixed, rememberLast }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .keepCurrent: self = .keepCurrent
        case .fixed: self = .fixed(inputSourceID: try c.decode(String.self, forKey: .inputSourceID))
        case .rememberLast: self = .rememberLast
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .keepCurrent: try c.encode(Kind.keepCurrent, forKey: .type)
        case .fixed(let id):
            try c.encode(Kind.fixed, forKey: .type)
            try c.encode(id, forKey: .inputSourceID)
        case .rememberLast: try c.encode(Kind.rememberLast, forKey: .type)
        }
    }
}

public struct AppRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public var appName: String
    public var appPath: String?
    public var strategy: RuleStrategy
    public var isEnabled: Bool

    public init(bundleIdentifier: String, appName: String, appPath: String? = nil, strategy: RuleStrategy, isEnabled: Bool = true) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.appPath = appPath
        self.strategy = strategy
        self.isEnabled = isEnabled
    }
}

public enum URLMatchMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case domain, prefix, contains
}

public struct URLRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var pattern: String
    public var matchMode: URLMatchMode
    public var strategy: RuleStrategy
    public var isEnabled: Bool

    public init(id: UUID = UUID(), pattern: String, matchMode: URLMatchMode = .domain, strategy: RuleStrategy, isEnabled: Bool = true) {
        self.id = id
        self.pattern = pattern
        self.matchMode = matchMode
        self.strategy = strategy
        self.isEnabled = isEnabled
    }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case system, en, zhHans = "zh-Hans", zhHant = "zh-Hant", ja, ko, fr, de, es, it, pt, ru

    public var id: String { rawValue }
    public static let primaryLanguages: [AppLanguage] = [.en, .zhHans, .zhHant, .ja, .ko]
    public static let moreLanguages: [AppLanguage] = [.fr, .de, .es, .it, .pt, .ru]
    public static let concreteLanguages: [AppLanguage] = primaryLanguages + moreLanguages

    public var nativeDisplayName: String {
        switch self {
        case .system: ""
        case .en: "English"
        case .zhHans: "简体中文"
        case .zhHant: "繁體中文"
        case .ja: "日本語"
        case .ko: "한국어"
        case .fr: "Français"
        case .de: "Deutsch"
        case .es: "Español"
        case .it: "Italiano"
        case .pt: "Português"
        case .ru: "Русский"
        }
    }

    public static func fromCode(_ code: String) -> AppLanguage { AppLanguage(rawValue: code) ?? .en }

    public init(from decoder: Decoder) throws {
        self = AppLanguage(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .system
    }
}

public enum MenuBarDisplayStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case dynamicBadge, minimalIcon
}

public enum NotchDisplaySide: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case left, right, both
}

public enum NotchIndicatorSize: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case compact, standard
}

public enum NotchGlowEffect: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case bottomSweep, borderFlash, both, none
}

public enum NotchHUDStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case classicWings, dynamicDrop, morphSwitcher, minimalPulse, frostedGlass

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = NotchHUDStyle(rawValue: raw) ?? (raw == "auroraGlow" ? .morphSwitcher : .classicWings)
    }
}

public enum NotchColorPalette {
    private static func parseHexValue(_ raw: String) -> UInt32? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6 else { return nil }
        return UInt32(cleaned, radix: 16)
    }

    public static func normalizeHex(_ raw: String) -> String? {
        parseHexValue(raw).map { String(format: "#%06X", $0) }
    }

    private static func defaultColorPair(for descriptor: InputSourceDescriptor) -> (primary: String, secondary: String) {
        let primaryLang = descriptor.languages.first?.lowercased() ?? ""
        let lowerID = descriptor.id.lowercased()
        if primaryLang.hasPrefix("zh") || lowerID.contains("scim") || lowerID.contains("tcim") || lowerID.contains("rime") || lowerID.contains("sogou") {
            return ("#FF9F0A", "#FF5E3A")
        }
        if primaryLang.hasPrefix("en") || lowerID.contains("keylayout.abc") || lowerID.contains("keylayout.us") {
            return ("#5AC8FA", "#0A84FF")
        }
        if primaryLang.hasPrefix("ja") || lowerID.contains("kotoeri") || lowerID.contains("japanese") {
            return ("#FF6B8A", "#FF375F")
        }
        if primaryLang.hasPrefix("ko") || lowerID.contains("korean") {
            return ("#30D158", "#00C7BE")
        }
        return descriptor.isIME ? ("#FF9F0A", "#FF5E3A") : ("#BF5AF2", "#6E56CF")
    }

    public static func defaultHex(for descriptor: InputSourceDescriptor) -> String { defaultColorPair(for: descriptor).primary }

    public static func resolvedHex(for descriptor: InputSourceDescriptor, customColors: [String: String]) -> String {
        customColors[descriptor.id].flatMap(normalizeHex) ?? defaultHex(for: descriptor)
    }

    public static func secondaryHex(for descriptor: InputSourceDescriptor, customColors: [String: String]) -> String {
        if let custom = customColors[descriptor.id], let rgb = rgbComponents(fromHex: custom) {
            return hexString(
                r: max(0.0, min(1.0, rgb.r * 0.72 + 0.08)),
                g: max(0.0, min(1.0, rgb.g * 0.62 + 0.04)),
                b: max(0.0, min(1.0, rgb.b * 0.88 + 0.12))
            )
        }
        return defaultColorPair(for: descriptor).secondary
    }

    public static func rgbComponents(fromHex hex: String) -> (r: Double, g: Double, b: Double)? {
        guard let v = parseHexValue(hex) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255.0, Double((v >> 8) & 0xFF) / 255.0, Double(v & 0xFF) / 255.0)
    }

    public static func hexString(r: Double, g: Double, b: Double) -> String {
        let clamp: (Double) -> Int = { max(0, min(255, Int(($0 * 255.0).rounded()))) }
        return String(format: "#%02X%02X%02X", clamp(r), clamp(g), clamp(b))
    }
}

public struct NotchHUDSettings: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    public var style: NotchHUDStyle
    public var side: NotchDisplaySide
    public var size: NotchIndicatorSize
    public var glowEffect: NotchGlowEffect
    public var customSourceColors: [String: String]
    public var isPersistent: Bool

    public init(
        isEnabled: Bool = true,
        style: NotchHUDStyle = .classicWings,
        side: NotchDisplaySide = .both,
        size: NotchIndicatorSize = .standard,
        glowEffect: NotchGlowEffect = .bottomSweep,
        customSourceColors: [String: String] = [:],
        isPersistent: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.style = style
        self.side = side
        self.size = size
        self.glowEffect = glowEffect
        self.customSourceColors = customSourceColors
        self.isPersistent = isPersistent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            style: try c.decodeIfPresent(NotchHUDStyle.self, forKey: .style) ?? .classicWings,
            side: try c.decodeIfPresent(NotchDisplaySide.self, forKey: .side) ?? .both,
            size: try c.decodeIfPresent(NotchIndicatorSize.self, forKey: .size) ?? .standard,
            glowEffect: try c.decodeIfPresent(NotchGlowEffect.self, forKey: .glowEffect) ?? .bottomSweep,
            customSourceColors: try c.decodeIfPresent([String: String].self, forKey: .customSourceColors) ?? [:],
            isPersistent: try c.decodeIfPresent(Bool.self, forKey: .isPersistent) ?? false
        )
    }
}

public enum FloatingIndicatorCorner: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case topRight, topLeft, bottomRight, bottomLeft
}

public struct FloatingIndicatorSettings: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    public var corner: FloatingIndicatorCorner
    public var opacity: Double

    public init(isEnabled: Bool = false, corner: FloatingIndicatorCorner = .topRight, opacity: Double = 0.88) {
        self.isEnabled = isEnabled
        self.corner = corner
        self.opacity = min(1.0, max(0.4, opacity))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            corner: try c.decodeIfPresent(FloatingIndicatorCorner.self, forKey: .corner) ?? .topRight,
            opacity: try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.88
        )
    }
}

public struct ShortcutModifiers: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let control = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift = ShortcutModifiers(rawValue: 1 << 3)

    public var symbolString: String {
        (contains(.control) ? "⌃" : "")
            + (contains(.option) ? "⌥" : "")
            + (contains(.shift) ? "⇧" : "")
            + (contains(.command) ? "⌘" : "")
    }
}

public enum ShortcutKeyFormatter {
    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        10: "§", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
        50: "`", 51: "⌫", 53: "⎋",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        103: "F11", 109: "F10", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    public static func keyName(for keyCode: UInt16) -> String { keyNames[keyCode] ?? "Key(\(keyCode))" }
    public static func format(keyCode: UInt16, modifiers: ShortcutModifiers) -> String {
        modifiers.symbolString + keyName(for: keyCode)
    }
}

public struct PeekShortcutSettings: Codable, Equatable, Hashable, Sendable {
    public static let defaultKeyCode: UInt16 = 37
    public static let defaultModifiers: ShortcutModifiers = [.control, .option]

    public var isEnabled: Bool
    public var keyCode: UInt16
    public var modifiers: ShortcutModifiers

    public init(isEnabled: Bool = false, keyCode: UInt16 = defaultKeyCode, modifiers: ShortcutModifiers = defaultModifiers) {
        self.isEnabled = isEnabled
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String { ShortcutKeyFormatter.format(keyCode: keyCode, modifiers: modifiers) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            keyCode: try c.decodeIfPresent(UInt16.self, forKey: .keyCode) ?? Self.defaultKeyCode,
            modifiers: try c.decodeIfPresent(ShortcutModifiers.self, forKey: .modifiers) ?? Self.defaultModifiers
        )
    }
}

public struct DocumentLanguageSettings: Codable, Equatable, Hashable, Sendable {
    public static let minThreshold: Double = 0.55
    public static let maxThreshold: Double = 0.90
    public static let defaultThreshold: Double = 0.70

    public var perDocumentMemoryEnabled: Bool
    public var autoDetectEnabled: Bool
    public var bilingualThreshold: Double
    public var minEffectiveUnits: Double
    public var enableWord: Bool
    public var enablePowerPoint: Bool
    public var enableGoogleDocs: Bool
    public var languageInputSourceOverrides: [String: String]

    public init(
        perDocumentMemoryEnabled: Bool = true,
        autoDetectEnabled: Bool = true,
        bilingualThreshold: Double = defaultThreshold,
        minEffectiveUnits: Double = 15.0,
        enableWord: Bool = true,
        enablePowerPoint: Bool = true,
        enableGoogleDocs: Bool = true,
        languageInputSourceOverrides: [String: String] = [:]
    ) {
        self.perDocumentMemoryEnabled = perDocumentMemoryEnabled
        self.autoDetectEnabled = autoDetectEnabled
        self.bilingualThreshold = min(Self.maxThreshold, max(Self.minThreshold, bilingualThreshold))
        self.minEffectiveUnits = min(200.0, max(4.0, minEffectiveUnits))
        self.enableWord = enableWord
        self.enablePowerPoint = enablePowerPoint
        self.enableGoogleDocs = enableGoogleDocs
        self.languageInputSourceOverrides = languageInputSourceOverrides
    }

    public func isContentAutoDetectEnabled(for kind: DocumentKind) -> Bool {
        guard autoDetectEnabled, kind.supportsContentAutoDetection else { return false }
        return switch kind {
        case .microsoftWord: enableWord
        case .microsoftPowerPoint: enablePowerPoint
        case .googleDocs, .googleSlides: enableGoogleDocs
        case .googleSheets: false
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            perDocumentMemoryEnabled: try c.decodeIfPresent(Bool.self, forKey: .perDocumentMemoryEnabled) ?? true,
            autoDetectEnabled: try c.decodeIfPresent(Bool.self, forKey: .autoDetectEnabled) ?? true,
            bilingualThreshold: try c.decodeIfPresent(Double.self, forKey: .bilingualThreshold) ?? Self.defaultThreshold,
            minEffectiveUnits: try c.decodeIfPresent(Double.self, forKey: .minEffectiveUnits) ?? 15.0,
            enableWord: try c.decodeIfPresent(Bool.self, forKey: .enableWord) ?? true,
            enablePowerPoint: try c.decodeIfPresent(Bool.self, forKey: .enablePowerPoint) ?? true,
            enableGoogleDocs: try c.decodeIfPresent(Bool.self, forKey: .enableGoogleDocs) ?? true,
            languageInputSourceOverrides: try c.decodeIfPresent([String: String].self, forKey: .languageInputSourceOverrides) ?? [:]
        )
    }
}

public enum BrowserNewTabStrategy: Codable, Equatable, Hashable, Sendable {
    case ignore
    case fixed(inputSourceID: String)

    private enum CodingKeys: String, CodingKey { case type, inputSourceID }
    private enum Kind: String, Codable { case ignore, fixed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .ignore: self = .ignore
        case .fixed: self = .fixed(inputSourceID: try c.decode(String.self, forKey: .inputSourceID))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ignore: try c.encode(Kind.ignore, forKey: .type)
        case .fixed(let id):
            try c.encode(Kind.fixed, forKey: .type)
            try c.encode(id, forKey: .inputSourceID)
        }
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public static let currentVersion = 2

    public var version: Int
    public var appLanguage: AppLanguage
    public var appRules: [AppRule]
    public var urlRules: [URLRule]
    public var fallbackStrategy: FallbackStrategy
    public var browserRulesEnabled: Bool
    public var browserNewTabStrategy: BrowserNewTabStrategy
    public var uiContentAutoDetectEnabled: Bool
    public var hasCompletedOnboarding: Bool
    public var cjkWorkaroundEnabled: Bool
    public var menuBarStyle: MenuBarDisplayStyle
    public var typingKeyTriggerEnabled: Bool
    public var hideSystemCursorIndicator: Bool
    public var hideNativeMenuBarInputIndicator: Bool
    public var notchHUD: NotchHUDSettings
    public var floatingIndicator: FloatingIndicatorSettings
    public var peekShortcut: PeekShortcutSettings
    public var documentLanguage: DocumentLanguageSettings

    public init(
        version: Int = AppConfig.currentVersion,
        appLanguage: AppLanguage = .system,
        appRules: [AppRule] = [],
        urlRules: [URLRule] = [],
        fallbackStrategy: FallbackStrategy = .rememberLast,
        browserRulesEnabled: Bool = true,
        browserNewTabStrategy: BrowserNewTabStrategy = .ignore,
        uiContentAutoDetectEnabled: Bool = true,
        hasCompletedOnboarding: Bool = false,
        cjkWorkaroundEnabled: Bool = true,
        menuBarStyle: MenuBarDisplayStyle = .minimalIcon,
        typingKeyTriggerEnabled: Bool = true,
        hideSystemCursorIndicator: Bool = true,
        hideNativeMenuBarInputIndicator: Bool = false,
        notchHUD: NotchHUDSettings = NotchHUDSettings(),
        floatingIndicator: FloatingIndicatorSettings = FloatingIndicatorSettings(),
        peekShortcut: PeekShortcutSettings = PeekShortcutSettings(),
        documentLanguage: DocumentLanguageSettings = DocumentLanguageSettings()
    ) {
        self.version = version
        self.appLanguage = appLanguage
        self.appRules = appRules
        self.urlRules = urlRules
        self.fallbackStrategy = fallbackStrategy
        self.browserRulesEnabled = browserRulesEnabled
        self.browserNewTabStrategy = browserNewTabStrategy
        self.uiContentAutoDetectEnabled = uiContentAutoDetectEnabled
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.cjkWorkaroundEnabled = cjkWorkaroundEnabled
        self.menuBarStyle = menuBarStyle
        self.typingKeyTriggerEnabled = typingKeyTriggerEnabled
        self.hideSystemCursorIndicator = hideSystemCursorIndicator
        self.hideNativeMenuBarInputIndicator = hideNativeMenuBarInputIndicator
        self.notchHUD = notchHUD
        self.floatingIndicator = floatingIndicator
        self.peekShortcut = peekShortcut
        self.documentLanguage = documentLanguage
    }

    public static let `default` = AppConfig()

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        let notch = try c.decodeIfPresent(NotchHUDSettings.self, forKey: .notchHUD) ?? NotchHUDSettings()
        let hideCursor: Bool
        let finalVersion: Int
        if decodedVersion < 2 {
            let legacyHide = try c.decodeIfPresent(Bool.self, forKey: .hideSystemCursorIndicator) ?? false
            hideCursor = notch.isEnabled ? true : legacyHide
            finalVersion = Self.currentVersion
        } else {
            hideCursor = try c.decodeIfPresent(Bool.self, forKey: .hideSystemCursorIndicator) ?? true
            finalVersion = decodedVersion
        }
        self.init(
            version: finalVersion,
            appLanguage: try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system,
            appRules: try c.decodeIfPresent([AppRule].self, forKey: .appRules) ?? [],
            urlRules: try c.decodeIfPresent([URLRule].self, forKey: .urlRules) ?? [],
            fallbackStrategy: try c.decodeIfPresent(FallbackStrategy.self, forKey: .fallbackStrategy) ?? .rememberLast,
            browserRulesEnabled: try c.decodeIfPresent(Bool.self, forKey: .browserRulesEnabled) ?? true,
            browserNewTabStrategy: try c.decodeIfPresent(BrowserNewTabStrategy.self, forKey: .browserNewTabStrategy) ?? .ignore,
            uiContentAutoDetectEnabled: try c.decodeIfPresent(Bool.self, forKey: .uiContentAutoDetectEnabled) ?? true,
            hasCompletedOnboarding: try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true,
            cjkWorkaroundEnabled: try c.decodeIfPresent(Bool.self, forKey: .cjkWorkaroundEnabled) ?? true,
            menuBarStyle: try c.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .minimalIcon,
            typingKeyTriggerEnabled: try c.decodeIfPresent(Bool.self, forKey: .typingKeyTriggerEnabled) ?? true,
            hideSystemCursorIndicator: hideCursor,
            hideNativeMenuBarInputIndicator: try c.decodeIfPresent(Bool.self, forKey: .hideNativeMenuBarInputIndicator) ?? false,
            notchHUD: notch,
            floatingIndicator: try c.decodeIfPresent(FloatingIndicatorSettings.self, forKey: .floatingIndicator) ?? FloatingIndicatorSettings(),
            peekShortcut: try c.decodeIfPresent(PeekShortcutSettings.self, forKey: .peekShortcut) ?? PeekShortcutSettings(),
            documentLanguage: try c.decodeIfPresent(DocumentLanguageSettings.self, forKey: .documentLanguage) ?? DocumentLanguageSettings()
        )
    }
}

public struct InputSourceDescriptor: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let localizedName: String
    public let shortBadge: String
    public let languages: [String]
    public let isInputMode: Bool
    public let sourceType: String

    public init(
        id: String,
        localizedName: String,
        shortBadge: String? = nil,
        languages: [String] = [],
        isInputMode: Bool = false,
        sourceType: String = ""
    ) {
        self.id = id
        self.localizedName = localizedName
        self.languages = languages
        self.isInputMode = isInputMode
        self.sourceType = sourceType
        self.shortBadge = shortBadge ?? BadgeFormatter.shortBadge(id: id, localizedName: localizedName, languages: languages)
    }

    public var isIME: Bool { isInputMode || sourceType.contains("InputMethod") }
}

public enum BrowserScriptKind: String, Sendable { case safari, chromium }

public struct SupportedBrowser: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let displayName: String
    public let scriptKind: BrowserScriptKind

    public init(bundleIdentifier: String, displayName: String, scriptKind: BrowserScriptKind) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.scriptKind = scriptKind
    }

    public static let all: [SupportedBrowser] = [
        SupportedBrowser(bundleIdentifier: "com.apple.Safari", displayName: "Safari", scriptKind: .safari),
        SupportedBrowser(bundleIdentifier: "com.google.Chrome", displayName: "Google Chrome", scriptKind: .chromium),
        SupportedBrowser(bundleIdentifier: "com.microsoft.edgemac", displayName: "Microsoft Edge", scriptKind: .chromium),
        SupportedBrowser(bundleIdentifier: "company.thebrowser.Browser", displayName: "Arc", scriptKind: .chromium),
        SupportedBrowser(bundleIdentifier: "com.brave.Browser", displayName: "Brave", scriptKind: .chromium),
        SupportedBrowser(bundleIdentifier: "com.vivaldi.Vivaldi", displayName: "Vivaldi", scriptKind: .chromium),
        SupportedBrowser(bundleIdentifier: "org.chromium.Chromium", displayName: "Chromium", scriptKind: .chromium),
        SupportedBrowser(bundleIdentifier: "com.operasoftware.Opera", displayName: "Opera", scriptKind: .chromium)
    ]

    public static func match(bundleIdentifier: String) -> SupportedBrowser? {
        all.first { $0.bundleIdentifier == bundleIdentifier }
    }

    public var appleScriptSource: String {
        let tabRef = (scriptKind == .safari) ? "current tab" : "active tab"
        return """
        tell application id "\(bundleIdentifier)"
            if (count of windows) > 0 then
                try
                    return URL of \(tabRef) of front window
                end try
            end if
        end tell
        return ""
        """
    }
}
