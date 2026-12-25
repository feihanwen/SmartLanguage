// Core data models and settings saved to config.json.
import Foundation

/// How the app chooses an input source for a specific app or website.
public enum RuleStrategy: Codable, Equatable, Hashable, Sendable {
    case fixed(inputSourceID: String)
    case rememberLast
    case ignore

    private enum CodingKeys: String, CodingKey {
        case type
        case inputSourceID
    }

    private enum StrategyType: String, Codable {
        case fixed
        case rememberLast
        case ignore
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(StrategyType.self, forKey: .type)
        switch type {
        case .fixed:
            let id = try container.decode(String.self, forKey: .inputSourceID)
            self = .fixed(inputSourceID: id)
        case .rememberLast:
            self = .rememberLast
        case .ignore:
            self = .ignore
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .fixed(let id):
            try container.encode(StrategyType.fixed, forKey: .type)
            try container.encode(id, forKey: .inputSourceID)
        case .rememberLast:
            try container.encode(StrategyType.rememberLast, forKey: .type)
        case .ignore:
            try container.encode(StrategyType.ignore, forKey: .type)
        }
    }
}

public enum FallbackStrategy: Codable, Equatable, Hashable, Sendable {
    case keepCurrent
    case fixed(inputSourceID: String)
    case rememberLast

    private enum CodingKeys: String, CodingKey {
        case type
        case inputSourceID
    }

    private enum StrategyType: String, Codable {
        case keepCurrent
        case fixed
        case rememberLast
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(StrategyType.self, forKey: .type)
        switch type {
        case .keepCurrent:
            self = .keepCurrent
        case .fixed:
            let id = try container.decode(String.self, forKey: .inputSourceID)
            self = .fixed(inputSourceID: id)
        case .rememberLast:
            self = .rememberLast
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .keepCurrent:
            try container.encode(StrategyType.keepCurrent, forKey: .type)
        case .fixed(let id):
            try container.encode(StrategyType.fixed, forKey: .type)
            try container.encode(id, forKey: .inputSourceID)
        case .rememberLast:
            try container.encode(StrategyType.rememberLast, forKey: .type)
        }
    }
}

/// Rule for a single macOS app (matched by bundle ID).
public struct AppRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public var appName: String
    public var appPath: String?
    public var strategy: RuleStrategy
    public var isEnabled: Bool

    public init(
        bundleIdentifier: String,
        appName: String,
        appPath: String? = nil,
        strategy: RuleStrategy,
        isEnabled: Bool = true
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.appPath = appPath
        self.strategy = strategy
        self.isEnabled = isEnabled
    }
}

public enum URLMatchMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case domain
    case prefix
    case contains
}

public struct URLRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var pattern: String
    public var matchMode: URLMatchMode
    public var strategy: RuleStrategy
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        pattern: String,
        matchMode: URLMatchMode = .domain,
        strategy: RuleStrategy,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.pattern = pattern
        self.matchMode = matchMode
        self.strategy = strategy
        self.isEnabled = isEnabled
    }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case system = "system"
    case en = "en"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case es = "es"
    case it = "it"
    case pt = "pt"
    case ru = "ru"

    public var id: String { rawValue }

    public static let primaryLanguages: [AppLanguage] = [.en, .zhHans, .zhHant, .ja, .ko]
    public static let moreLanguages: [AppLanguage] = [.fr, .de, .es, .it, .pt, .ru]
    public static let concreteLanguages: [AppLanguage] = primaryLanguages + moreLanguages

    public var nativeDisplayName: String {
        switch self {
        case .system: return ""
        case .en: return "English"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .fr: return "Français"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .it: return "Italiano"
        case .pt: return "Português"
        case .ru: return "Русский"
        }
    }

    public static func fromCode(_ code: String) -> AppLanguage {
        AppLanguage(rawValue: code) ?? .en
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = AppLanguage(rawValue: raw) ?? .system
    }
}

public enum MenuBarDisplayStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case dynamicBadge
    case minimalIcon
}

public enum NotchDisplaySide: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case left
    case right
    case both
}

public enum NotchIndicatorSize: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case compact
    case standard
}

public enum NotchGlowEffect: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case bottomSweep
    case borderFlash
    case both
    case none
}

public enum NotchHUDStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case classicWings
    case dynamicDrop
    case morphSwitcher
    case minimalPulse
    case frostedGlass

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let direct = NotchHUDStyle(rawValue: raw) {
            self = direct
        } else if raw == "auroraGlow" {
            self = .morphSwitcher
        } else {
            self = .classicWings
        }
    }
}

public enum NotchColorPalette {
    public static func normalizeHex(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6,
              UInt32(cleaned, radix: 16) != nil else {
            return nil
        }
        return "#" + cleaned.uppercased()
    }

    public static func defaultHex(for descriptor: InputSourceDescriptor) -> String {
        let primaryLang = descriptor.languages.first?.lowercased() ?? ""
        let lowerID = descriptor.id.lowercased()

        if primaryLang.hasPrefix("zh") || lowerID.contains("scim") || lowerID.contains("tcim") || lowerID.contains("rime") || lowerID.contains("sogou") {
            return "#FF9F0A"
        }
        if primaryLang.hasPrefix("en") || lowerID.contains("keylayout.abc") || lowerID.contains("keylayout.us") {
            return "#5AC8FA"
        }
        if primaryLang.hasPrefix("ja") || lowerID.contains("kotoeri") || lowerID.contains("japanese") {
            return "#FF6B8A"
        }
        if primaryLang.hasPrefix("ko") || lowerID.contains("korean") {
            return "#30D158"
        }
        return descriptor.isIME ? "#FF9F0A" : "#BF5AF2"
    }

    public static func resolvedHex(for descriptor: InputSourceDescriptor, customColors: [String: String]) -> String {
        if let custom = customColors[descriptor.id], let normalized = normalizeHex(custom) {
            return normalized
        }
        return defaultHex(for: descriptor)
    }

    public static func secondaryHex(for descriptor: InputSourceDescriptor, customColors: [String: String]) -> String {
        if let custom = customColors[descriptor.id],
           let rgb = rgbComponents(fromHex: custom) {
            // Derive a harmonious companion gradient stop by deepening and subtly shifting chroma
            let r2 = max(0.0, min(1.0, rgb.r * 0.72 + 0.08))
            let g2 = max(0.0, min(1.0, rgb.g * 0.62 + 0.04))
            let b2 = max(0.0, min(1.0, rgb.b * 0.88 + 0.12))
            return hexString(r: r2, g: g2, b: b2)
        }
        let primaryLang = descriptor.languages.first?.lowercased() ?? ""
        let lowerID = descriptor.id.lowercased()

        if primaryLang.hasPrefix("zh") || lowerID.contains("scim") || lowerID.contains("tcim") || lowerID.contains("rime") || lowerID.contains("sogou") {
            return "#FF5E3A"
        }
        if primaryLang.hasPrefix("en") || lowerID.contains("keylayout.abc") || lowerID.contains("keylayout.us") {
            return "#0A84FF"
        }
        if primaryLang.hasPrefix("ja") || lowerID.contains("kotoeri") || lowerID.contains("japanese") {
            return "#FF375F"
        }
        if primaryLang.hasPrefix("ko") || lowerID.contains("korean") {
            return "#00C7BE"
        }
        return descriptor.isIME ? "#FF5E3A" : "#6E56CF"
    }

    public static func rgbComponents(fromHex hex: String) -> (r: Double, g: Double, b: Double)? {
        guard let normalized = normalizeHex(hex) else { return nil }
        let valueStr = String(normalized.dropFirst())
        guard let value = UInt32(valueStr, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b)
    }

    public static func hexString(r: Double, g: Double, b: Double) -> String {
        let ri = max(0, min(255, Int((r * 255.0).rounded())))
        let gi = max(0, min(255, Int((g * 255.0).rounded())))
        let bi = max(0, min(255, Int((b * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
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

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case style
        case side
        case size
        case glowEffect
        case customSourceColors
        case isPersistent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.style = try container.decodeIfPresent(NotchHUDStyle.self, forKey: .style) ?? .classicWings
        self.side = try container.decodeIfPresent(NotchDisplaySide.self, forKey: .side) ?? .both
        self.size = try container.decodeIfPresent(NotchIndicatorSize.self, forKey: .size) ?? .standard
        self.glowEffect = try container.decodeIfPresent(NotchGlowEffect.self, forKey: .glowEffect) ?? .bottomSweep
        self.customSourceColors = try container.decodeIfPresent([String: String].self, forKey: .customSourceColors) ?? [:]
        self.isPersistent = try container.decodeIfPresent(Bool.self, forKey: .isPersistent) ?? false
    }
}

public enum FloatingIndicatorCorner: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case topRight
    case topLeft
    case bottomRight
    case bottomLeft
}

public struct FloatingIndicatorSettings: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    public var corner: FloatingIndicatorCorner
    public var opacity: Double

    public init(
        isEnabled: Bool = false,
        corner: FloatingIndicatorCorner = .topRight,
        opacity: Double = 0.88
    ) {
        self.isEnabled = isEnabled
        self.corner = corner
        self.opacity = min(1.0, max(0.4, opacity))
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case corner
        case opacity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.corner = try container.decodeIfPresent(FloatingIndicatorCorner.self, forKey: .corner) ?? .topRight
        let rawOpacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.88
        self.opacity = min(1.0, max(0.4, rawOpacity))
    }
}

public struct ShortcutModifiers: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let control = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift = ShortcutModifiers(rawValue: 1 << 3)

    public var symbolString: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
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

    public static func keyName(for keyCode: UInt16) -> String {
        keyNames[keyCode] ?? "Key(\(keyCode))"
    }

    public static func format(keyCode: UInt16, modifiers: ShortcutModifiers) -> String {
        modifiers.symbolString + keyName(for: keyCode)
    }
}

public struct PeekShortcutSettings: Codable, Equatable, Hashable, Sendable {
    public static let defaultKeyCode: UInt16 = 37 // L
    public static let defaultModifiers: ShortcutModifiers = [.control, .option]

    public var isEnabled: Bool
    public var keyCode: UInt16
    public var modifiers: ShortcutModifiers

    public init(
        isEnabled: Bool = false,
        keyCode: UInt16 = PeekShortcutSettings.defaultKeyCode,
        modifiers: ShortcutModifiers = PeekShortcutSettings.defaultModifiers
    ) {
        self.isEnabled = isEnabled
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        ShortcutKeyFormatter.format(keyCode: keyCode, modifiers: modifiers)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case keyCode
        case modifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.keyCode = try container.decodeIfPresent(UInt16.self, forKey: .keyCode) ?? Self.defaultKeyCode
        self.modifiers = try container.decodeIfPresent(ShortcutModifiers.self, forKey: .modifiers) ?? Self.defaultModifiers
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
        bilingualThreshold: Double = DocumentLanguageSettings.defaultThreshold,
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
        switch kind {
        case .microsoftWord:
            return enableWord
        case .microsoftPowerPoint:
            return enablePowerPoint
        case .googleDocs, .googleSlides:
            return enableGoogleDocs
        case .googleSheets:
            return false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case perDocumentMemoryEnabled
        case autoDetectEnabled
        case bilingualThreshold
        case minEffectiveUnits
        case enableWord
        case enablePowerPoint
        case enableGoogleDocs
        case languageInputSourceOverrides
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.perDocumentMemoryEnabled = try container.decodeIfPresent(Bool.self, forKey: .perDocumentMemoryEnabled) ?? true
        self.autoDetectEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoDetectEnabled) ?? true
        let rawThreshold = try container.decodeIfPresent(Double.self, forKey: .bilingualThreshold) ?? Self.defaultThreshold
        self.bilingualThreshold = min(Self.maxThreshold, max(Self.minThreshold, rawThreshold))
        let rawMinUnits = try container.decodeIfPresent(Double.self, forKey: .minEffectiveUnits) ?? 15.0
        self.minEffectiveUnits = min(200.0, max(4.0, rawMinUnits))
        self.enableWord = try container.decodeIfPresent(Bool.self, forKey: .enableWord) ?? true
        self.enablePowerPoint = try container.decodeIfPresent(Bool.self, forKey: .enablePowerPoint) ?? true
        self.enableGoogleDocs = try container.decodeIfPresent(Bool.self, forKey: .enableGoogleDocs) ?? true
        self.languageInputSourceOverrides = try container.decodeIfPresent([String: String].self, forKey: .languageInputSourceOverrides) ?? [:]
    }
}

public enum BrowserNewTabStrategy: Codable, Equatable, Hashable, Sendable {
    case ignore
    case fixed(inputSourceID: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case inputSourceID
    }

    private enum StrategyType: String, Codable {
        case ignore
        case fixed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(StrategyType.self, forKey: .type)
        switch type {
        case .ignore:
            self = .ignore
        case .fixed:
            let id = try container.decode(String.self, forKey: .inputSourceID)
            self = .fixed(inputSourceID: id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ignore:
            try container.encode(StrategyType.ignore, forKey: .type)
        case .fixed(let id):
            try container.encode(StrategyType.fixed, forKey: .type)
            try container.encode(id, forKey: .inputSourceID)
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

    private enum CodingKeys: String, CodingKey {
        case version
        case appLanguage
        case appRules
        case urlRules
        case fallbackStrategy
        case browserRulesEnabled
        case browserNewTabStrategy
        case uiContentAutoDetectEnabled
        case hasCompletedOnboarding
        case cjkWorkaroundEnabled
        case menuBarStyle
        case typingKeyTriggerEnabled
        case hideSystemCursorIndicator
        case hideNativeMenuBarInputIndicator
        case notchHUD
        case floatingIndicator
        case peekShortcut
        case documentLanguage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.appLanguage = try container.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        self.appRules = try container.decodeIfPresent([AppRule].self, forKey: .appRules) ?? []
        self.urlRules = try container.decodeIfPresent([URLRule].self, forKey: .urlRules) ?? []
        self.fallbackStrategy = try container.decodeIfPresent(FallbackStrategy.self, forKey: .fallbackStrategy) ?? .rememberLast
        self.browserRulesEnabled = try container.decodeIfPresent(Bool.self, forKey: .browserRulesEnabled) ?? true
        self.browserNewTabStrategy = try container.decodeIfPresent(BrowserNewTabStrategy.self, forKey: .browserNewTabStrategy) ?? .ignore
        self.uiContentAutoDetectEnabled = try container.decodeIfPresent(Bool.self, forKey: .uiContentAutoDetectEnabled) ?? true
        // Existing config.json files missing this key belong to upgrading users, so skip automatic onboarding.
        self.hasCompletedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true
        self.cjkWorkaroundEnabled = try container.decodeIfPresent(Bool.self, forKey: .cjkWorkaroundEnabled) ?? true
        self.menuBarStyle = try container.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .minimalIcon
        self.typingKeyTriggerEnabled = try container.decodeIfPresent(Bool.self, forKey: .typingKeyTriggerEnabled) ?? true
        self.notchHUD = try container.decodeIfPresent(NotchHUDSettings.self, forKey: .notchHUD) ?? NotchHUDSettings()
        if decodedVersion < 2 {
            let legacyHide = try container.decodeIfPresent(Bool.self, forKey: .hideSystemCursorIndicator) ?? false
            self.hideSystemCursorIndicator = self.notchHUD.isEnabled ? true : legacyHide
            self.version = AppConfig.currentVersion
        } else {
            self.hideSystemCursorIndicator = try container.decodeIfPresent(Bool.self, forKey: .hideSystemCursorIndicator) ?? true
            self.version = decodedVersion
        }
        self.hideNativeMenuBarInputIndicator = try container.decodeIfPresent(Bool.self, forKey: .hideNativeMenuBarInputIndicator) ?? false
        self.floatingIndicator = try container.decodeIfPresent(FloatingIndicatorSettings.self, forKey: .floatingIndicator) ?? FloatingIndicatorSettings()
        self.peekShortcut = try container.decodeIfPresent(PeekShortcutSettings.self, forKey: .peekShortcut) ?? PeekShortcutSettings()
        self.documentLanguage = try container.decodeIfPresent(DocumentLanguageSettings.self, forKey: .documentLanguage) ?? DocumentLanguageSettings()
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
        self.shortBadge = shortBadge ?? BadgeFormatter.shortBadge(
            id: id,
            localizedName: localizedName,
            languages: languages
        )
    }

    public var isIME: Bool {
        isInputMode || sourceType.contains("InputMethod")
    }
}

public enum BrowserScriptKind: String, Sendable {
    case safari
    case chromium
}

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
        switch scriptKind {
        case .safari:
            return """
            tell application id "\(bundleIdentifier)"
                if (count of windows) > 0 then
                    try
                        return URL of current tab of front window
                    end try
                end if
            end tell
            return ""
            """
        case .chromium:
            return """
            tell application id "\(bundleIdentifier)"
                if (count of windows) > 0 then
                    try
                        return URL of active tab of front window
                    end try
                end if
            end tell
            return ""
            """
        }
    }
}
