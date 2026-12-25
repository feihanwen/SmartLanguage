// Decides which input source should be active based on app rules, URL rules, and memory.
import Foundation

/// All information about the current app, website, and document used to make a switch decision.
public struct SwitchContext: Equatable, Sendable {
    public let bundleIdentifier: String
    public let urlString: String?
    public let isSupportedBrowser: Bool
    public let documentIdentity: DocumentIdentity?
    public let detectedDocumentInputSourceID: String?
    public let isDocumentDetectionPending: Bool
    public let detectedUIInputSourceID: String?
    public let isUIDetectionPending: Bool

    public init(
        bundleIdentifier: String,
        urlString: String? = nil,
        isSupportedBrowser: Bool = false,
        documentIdentity: DocumentIdentity? = nil,
        detectedDocumentInputSourceID: String? = nil,
        isDocumentDetectionPending: Bool = false,
        detectedUIInputSourceID: String? = nil,
        isUIDetectionPending: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.urlString = urlString
        self.isSupportedBrowser = isSupportedBrowser
        self.documentIdentity = documentIdentity
        self.detectedDocumentInputSourceID = detectedDocumentInputSourceID
        self.isDocumentDetectionPending = isDocumentDetectionPending
        self.detectedUIInputSourceID = detectedUIInputSourceID
        self.isUIDetectionPending = isUIDetectionPending
    }
}

public enum MatchOrigin: Equatable, Sendable {
    case paused
    case manualOverride(String)
    case urlRule(UUID)
    case appRule(String)
    case documentMemory(String)
    case documentAutoDetect(String)
    case documentBilingualKeepCurrent
    case uiContentAutoDetect(String)
    case browserNewTab
    case fallback
    case ignored
}

public struct SwitchDecision: Equatable, Sendable {
    public let targetInputSourceID: String?
    public let contextKey: String
    public let origin: MatchOrigin

    public init(targetInputSourceID: String?, contextKey: String, origin: MatchOrigin) {
        self.targetInputSourceID = targetInputSourceID
        self.contextKey = contextKey
        self.origin = origin
    }
}

/// Pure rule engine that picks the target input source in strict priority order.
public enum RuleResolver {
    /// macOS system shell apps that should never auto-switch or record language memory
    /// unless the user explicitly configures an AppRule for them.
    public static let defaultIgnoredBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.WindowManager",
        "com.apple.loginwindow",
        "com.apple.ScreenSaver.Engine"
    ]

    public static func appContextKey(bundleIdentifier: String) -> String {
        "app:\(bundleIdentifier)"
    }

    public static func urlContextKey(ruleID: UUID) -> String {
        "url:\(ruleID.uuidString)"
    }

    public static func ephemeralDomainContextKey(browserBundleID: String, host: String) -> String {
        "domain:\(browserBundleID):\(host.lowercased())"
    }

    public static func newTabContextKey(browserBundleID: String) -> String {
        "newtab:\(browserBundleID)"
    }

    /// Resolves the desired input source according to strict priority:
    /// Paused > Browser New Tab > Explicit/Default Ignore > Session Manual Override > Fixed Preset (URL > App) >
    /// Document Memory/Detection > RememberLast User Memory > First-open UI Content Detection > Global Fallback.
    public static func resolve(
        context: SwitchContext,
        config: AppConfig,
        memory: [String: String],
        manualOverrides: [String: String] = [:],
        isPaused: Bool
    ) -> SwitchDecision {
        let appKey = appContextKey(bundleIdentifier: context.bundleIdentifier)

        if isPaused {
            return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .paused)
        }

        // 0. Browser New Tab policy (empty URL, about:blank, chrome://newtab, etc.)
        if context.isSupportedBrowser,
           config.browserRulesEnabled,
           URLRuleMatcher.isBrowserNewTabURL(context.urlString) {
            if let appRule = config.appRules.first(where: { $0.bundleIdentifier == context.bundleIdentifier && $0.isEnabled }),
               case .ignore = appRule.strategy {
                return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .ignored)
            }
            switch config.browserNewTabStrategy {
            case .ignore:
                return SwitchDecision(targetInputSourceID: nil, contextKey: "", origin: .ignored)
            case .fixed(let id):
                let ntKey = newTabContextKey(browserBundleID: context.bundleIdentifier)
                if let overrideID = manualOverrides[ntKey] {
                    return SwitchDecision(targetInputSourceID: overrideID, contextKey: ntKey, origin: .manualOverride(ntKey))
                }
                return SwitchDecision(targetInputSourceID: id, contextKey: ntKey, origin: .browserNewTab)
            }
        }

        // 1. Browser URL rule (when enabled and URL is present)
        if context.isSupportedBrowser,
           config.browserRulesEnabled,
           let urlString = context.urlString,
           !urlString.isEmpty,
           let matchedURLRule = URLRuleMatcher.match(urlString: urlString, rules: config.urlRules) {
            if isExplicitFixedOrIgnore(matchedURLRule.strategy) {
                let key = urlContextKey(ruleID: matchedURLRule.id)
                return applyStrategy(
                    matchedURLRule.strategy,
                    contextKey: key,
                    origin: .urlRule(matchedURLRule.id),
                    memory: memory,
                    manualOverrides: manualOverrides,
                    allowUIDetection: config.uiContentAutoDetectEnabled
                )
            }
            if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
                return docDecision
            }
            let key = urlContextKey(ruleID: matchedURLRule.id)
            return applyStrategy(
                matchedURLRule.strategy,
                contextKey: key,
                origin: .urlRule(matchedURLRule.id),
                memory: memory,
                manualOverrides: manualOverrides,
                detectedUIInputSourceID: context.detectedUIInputSourceID,
                allowUIDetection: config.uiContentAutoDetectEnabled
            )
        }

        // 2. App rule
        if let appRule = config.appRules.first(where: { $0.bundleIdentifier == context.bundleIdentifier && $0.isEnabled }) {
            if isExplicitFixedOrIgnore(appRule.strategy) {
                return applyStrategy(
                    appRule.strategy,
                    contextKey: appKey,
                    origin: .appRule(appRule.bundleIdentifier),
                    memory: memory,
                    manualOverrides: manualOverrides,
                    detectedUIInputSourceID: nil,
                    allowUIDetection: false
                )
            }
            if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
                return docDecision
            }
            if case .rememberLast = appRule.strategy,
               context.isSupportedBrowser,
               config.browserRulesEnabled,
               let urlString = context.urlString {
                if URLRuleMatcher.isInternalBrowserURL(urlString) {
                    return SwitchDecision(targetInputSourceID: nil, contextKey: "", origin: .ignored)
                }
                if let host = URLRuleMatcher.extractHost(from: urlString) {
                    let domainKey = ephemeralDomainContextKey(browserBundleID: context.bundleIdentifier, host: host)
                    return resolveRememberLast(
                        contextKey: domainKey,
                        origin: .appRule(appRule.bundleIdentifier),
                        memory: memory,
                        detectedUIInputSourceID: context.detectedUIInputSourceID,
                        allowUIDetection: config.uiContentAutoDetectEnabled
                    )
                }
            }
            return applyStrategy(
                appRule.strategy,
                contextKey: appKey,
                origin: .appRule(appRule.bundleIdentifier),
                memory: memory,
                manualOverrides: manualOverrides,
                detectedUIInputSourceID: context.detectedUIInputSourceID,
                allowUIDetection: config.uiContentAutoDetectEnabled
            )
        }

        // 2.2 Default-ignored system shell apps (Finder, Dock, Control Center, etc.)
        if defaultIgnoredBundleIDs.contains(context.bundleIdentifier) {
            return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .ignored)
        }

        // 2.5 Document-level memory & content auto-detection (Word, PowerPoint, Google Docs/Slides/Sheets)
        if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
            return docDecision
        }

        // 3. Fallback for unconfigured apps
        switch config.fallbackStrategy {
        case .keepCurrent:
            return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .fallback)
        case .fixed(let id):
            if let overrideID = manualOverrides[appKey] {
                return SwitchDecision(targetInputSourceID: overrideID, contextKey: appKey, origin: .manualOverride(appKey))
            }
            return SwitchDecision(targetInputSourceID: id, contextKey: appKey, origin: .fallback)
        case .rememberLast:
            if context.isSupportedBrowser,
               config.browserRulesEnabled,
               let urlString = context.urlString {
                if URLRuleMatcher.isInternalBrowserURL(urlString) {
                    return SwitchDecision(targetInputSourceID: nil, contextKey: "", origin: .ignored)
                }
                if let host = URLRuleMatcher.extractHost(from: urlString) {
                    let domainKey = ephemeralDomainContextKey(browserBundleID: context.bundleIdentifier, host: host)
                    return resolveRememberLast(
                        contextKey: domainKey,
                        origin: .fallback,
                        memory: memory,
                        detectedUIInputSourceID: context.detectedUIInputSourceID,
                        allowUIDetection: config.uiContentAutoDetectEnabled
                    )
                }
            }
            return resolveRememberLast(
                contextKey: appKey,
                origin: .fallback,
                memory: memory,
                detectedUIInputSourceID: context.detectedUIInputSourceID,
                allowUIDetection: config.uiContentAutoDetectEnabled
            )
        }
    }

    /// Records a user's manual input source selection for the active context key.
    public static func recordManualSelection(
        inputSourceID: String,
        contextKey: String,
        memory: inout [String: String]
    ) {
        guard !contextKey.isEmpty, !inputSourceID.isEmpty else { return }
        memory[contextKey] = inputSourceID
    }

    private static func isExplicitFixedOrIgnore(_ strategy: RuleStrategy) -> Bool {
        switch strategy {
        case .fixed, .ignore:
            return true
        case .rememberLast:
            return false
        }
    }

    private static func resolveDocumentDecision(
        context: SwitchContext,
        config: AppConfig,
        memory: [String: String]
    ) -> SwitchDecision? {
        guard let docIdentity = context.documentIdentity else {
            return nil
        }
        let docSettings = config.documentLanguage
        let autoDetectAllowed = docSettings.isContentAutoDetectEnabled(for: docIdentity.kind)
        guard docSettings.perDocumentMemoryEnabled || autoDetectAllowed else {
            return nil
        }

        let docKey = docIdentity.contextKey

        if docSettings.perDocumentMemoryEnabled, let remembered = memory[docKey] {
            return SwitchDecision(
                targetInputSourceID: remembered,
                contextKey: docKey,
                origin: .documentMemory(docKey)
            )
        }

        if autoDetectAllowed, let detectedID = context.detectedDocumentInputSourceID {
            return SwitchDecision(
                targetInputSourceID: detectedID,
                contextKey: docKey,
                origin: .documentAutoDetect(docKey)
            )
        }

        return SwitchDecision(
            targetInputSourceID: nil,
            contextKey: docKey,
            origin: .documentBilingualKeepCurrent
        )
    }

    private static func resolveRememberLast(
        contextKey: String,
        origin: MatchOrigin,
        memory: [String: String],
        detectedUIInputSourceID: String?,
        allowUIDetection: Bool
    ) -> SwitchDecision {
        if let remembered = memory[contextKey] {
            return SwitchDecision(targetInputSourceID: remembered, contextKey: contextKey, origin: origin)
        }
        if allowUIDetection, let detectedUI = detectedUIInputSourceID {
            return SwitchDecision(
                targetInputSourceID: detectedUI,
                contextKey: contextKey,
                origin: .uiContentAutoDetect(contextKey)
            )
        }
        return SwitchDecision(targetInputSourceID: nil, contextKey: contextKey, origin: origin)
    }

    private static func applyStrategy(
        _ strategy: RuleStrategy,
        contextKey: String,
        origin: MatchOrigin,
        memory: [String: String],
        manualOverrides: [String: String] = [:],
        detectedUIInputSourceID: String? = nil,
        allowUIDetection: Bool
    ) -> SwitchDecision {
        switch strategy {
        case .fixed(let id):
            if let overrideID = manualOverrides[contextKey] {
                return SwitchDecision(targetInputSourceID: overrideID, contextKey: contextKey, origin: .manualOverride(contextKey))
            }
            return SwitchDecision(targetInputSourceID: id, contextKey: contextKey, origin: origin)
        case .rememberLast:
            return resolveRememberLast(
                contextKey: contextKey,
                origin: origin,
                memory: memory,
                detectedUIInputSourceID: detectedUIInputSourceID,
                allowUIDetection: allowUIDetection
            )
        case .ignore:
            return SwitchDecision(targetInputSourceID: nil, contextKey: contextKey, origin: .ignored)
        }
    }
}
