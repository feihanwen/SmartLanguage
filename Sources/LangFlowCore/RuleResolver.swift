import Foundation
import os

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

public enum RuleResolver {
    public static let defaultIgnoredBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.WindowManager",
        "com.apple.loginwindow", "com.apple.ScreenSaver.Engine"
    ]

    private struct AppRuleCacheEntry: Sendable {
        let snapshot: [AppRule]
        let baseAddr: UInt
        let count: Int
        let enabledByBundleID: [String: AppRule]
    }

    private static let maxCachedAppIndexes = 8
    private static let appRuleCache = OSAllocatedUnfairLock<[AppRuleCacheEntry]>(initialState: [])

    private static func enabledAppRule(for bundleID: String, in rules: [AppRule]) -> AppRule? {
        guard !rules.isEmpty else { return nil }
        let identity = rules.withContiguousStorageIfAvailable { buf -> (UInt, Int) in
            (buf.baseAddress.map { UInt(bitPattern: $0) } ?? 0, buf.count)
        } ?? (0, rules.count)

        guard identity.0 != 0 else {
            return rules.first { $0.bundleIdentifier == bundleID && $0.isEnabled }
        }

        if let hit = appRuleCache.withLock({ entries -> [String: AppRule]? in
            for i in 0..<entries.count {
                if entries[i].baseAddr == identity.0 && entries[i].count == identity.1 {
                    let entry = entries[i]
                    if i != 0 {
                        entries.remove(at: i)
                        entries.insert(entry, at: 0)
                    }
                    return entry.enabledByBundleID
                }
            }
            return nil
        }) {
            return hit[bundleID]
        }

        var map: [String: AppRule] = [:]
        map.reserveCapacity(rules.count)
        for rule in rules where rule.isEnabled {
            if map[rule.bundleIdentifier] == nil {
                map[rule.bundleIdentifier] = rule
            }
        }
        let enabledMap = map
        appRuleCache.withLock { entries in
            for i in 0..<entries.count {
                if entries[i].baseAddr == identity.0 && entries[i].count == identity.1 {
                    return
                }
            }
            entries.insert(AppRuleCacheEntry(snapshot: rules, baseAddr: identity.0, count: identity.1, enabledByBundleID: enabledMap), at: 0)
            if entries.count > maxCachedAppIndexes {
                entries.removeLast(entries.count - maxCachedAppIndexes)
            }
        }
        return enabledMap[bundleID]
    }

    @inline(__always) public static func appContextKey(bundleIdentifier: String) -> String { "app:\(bundleIdentifier)" }
    @inline(__always) public static func urlContextKey(ruleID: UUID) -> String { "url:\(ruleID.uuidString)" }
    @inline(__always) public static func ephemeralDomainContextKey(browserBundleID: String, host: String) -> String {
        "domain:\(browserBundleID):\(host.lowercased())"
    }
    @inline(__always) public static func newTabContextKey(browserBundleID: String) -> String { "newtab:\(browserBundleID)" }

    public static func resolve(
        context: SwitchContext,
        config: AppConfig,
        memory: [String: String],
        manualOverrides: [String: String] = [:],
        isPaused: Bool
    ) -> SwitchDecision {
        if isPaused {
            return SwitchDecision(targetInputSourceID: nil, contextKey: appContextKey(bundleIdentifier: context.bundleIdentifier), origin: .paused)
        }

        if context.isSupportedBrowser, config.browserRulesEnabled, URLRuleMatcher.isBrowserNewTabURL(context.urlString) {
            if let appRule = enabledAppRule(for: context.bundleIdentifier, in: config.appRules),
               case .ignore = appRule.strategy {
                return SwitchDecision(targetInputSourceID: nil, contextKey: appContextKey(bundleIdentifier: context.bundleIdentifier), origin: .ignored)
            }
            switch config.browserNewTabStrategy {
            case .ignore:
                return SwitchDecision(targetInputSourceID: nil, contextKey: "", origin: .ignored)
            case .fixed(let id):
                return resolveFixed(id: id, contextKey: newTabContextKey(browserBundleID: context.bundleIdentifier), origin: .browserNewTab, manualOverrides: manualOverrides)
            }
        }

        if context.isSupportedBrowser, config.browserRulesEnabled,
           let urlString = context.urlString, !urlString.isEmpty,
           let matchedURLRule = URLRuleMatcher.match(urlString: urlString, rules: config.urlRules) {
            let key = urlContextKey(ruleID: matchedURLRule.id)
            let origin = MatchOrigin.urlRule(matchedURLRule.id)
            switch matchedURLRule.strategy {
            case .fixed(let id):
                return resolveFixed(id: id, contextKey: key, origin: origin, manualOverrides: manualOverrides)
            case .ignore:
                return SwitchDecision(targetInputSourceID: nil, contextKey: key, origin: .ignored)
            case .rememberLast:
                if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
                    return docDecision
                }
                return resolveRememberLast(contextKey: key, origin: origin, memory: memory, detectedUIInputSourceID: context.detectedUIInputSourceID, allowUIDetection: config.uiContentAutoDetectEnabled)
            }
        }

        let appKey = appContextKey(bundleIdentifier: context.bundleIdentifier)
        if let appRule = enabledAppRule(for: context.bundleIdentifier, in: config.appRules) {
            let origin = MatchOrigin.appRule(appRule.bundleIdentifier)
            switch appRule.strategy {
            case .fixed(let id):
                return resolveFixed(id: id, contextKey: appKey, origin: origin, manualOverrides: manualOverrides)
            case .ignore:
                return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .ignored)
            case .rememberLast:
                if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
                    return docDecision
                }
                return resolveRememberLastForContext(context: context, config: config, fallbackKey: appKey, origin: origin, memory: memory)
            }
        }

        if defaultIgnoredBundleIDs.contains(context.bundleIdentifier) {
            return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .ignored)
        }

        if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
            return docDecision
        }

        switch config.fallbackStrategy {
        case .keepCurrent:
            return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .fallback)
        case .fixed(let id):
            return resolveFixed(id: id, contextKey: appKey, origin: .fallback, manualOverrides: manualOverrides)
        case .rememberLast:
            return resolveRememberLastForContext(context: context, config: config, fallbackKey: appKey, origin: .fallback, memory: memory)
        }
    }

    public static func recordManualSelection(
        inputSourceID: String,
        contextKey: String,
        memory: inout [String: String]
    ) {
        guard !contextKey.isEmpty, !inputSourceID.isEmpty else { return }
        memory[contextKey] = inputSourceID
    }

    private static func resolveFixed(
        id: String,
        contextKey: String,
        origin: MatchOrigin,
        manualOverrides: [String: String]
    ) -> SwitchDecision {
        if let overrideID = manualOverrides[contextKey] {
            return SwitchDecision(targetInputSourceID: overrideID, contextKey: contextKey, origin: .manualOverride(contextKey))
        }
        return SwitchDecision(targetInputSourceID: id, contextKey: contextKey, origin: origin)
    }

    private static func resolveRememberLastForContext(
        context: SwitchContext,
        config: AppConfig,
        fallbackKey: String,
        origin: MatchOrigin,
        memory: [String: String]
    ) -> SwitchDecision {
        var resolvedKey = fallbackKey
        if context.isSupportedBrowser, config.browserRulesEnabled, let urlString = context.urlString {
            if URLRuleMatcher.isInternalBrowserURL(urlString) {
                return SwitchDecision(targetInputSourceID: nil, contextKey: "", origin: .ignored)
            }
            if let host = URLRuleMatcher.extractHost(from: urlString) {
                resolvedKey = ephemeralDomainContextKey(browserBundleID: context.bundleIdentifier, host: host)
            }
        }
        return resolveRememberLast(
            contextKey: resolvedKey,
            origin: origin,
            memory: memory,
            detectedUIInputSourceID: context.detectedUIInputSourceID,
            allowUIDetection: config.uiContentAutoDetectEnabled
        )
    }

    private static func resolveDocumentDecision(
        context: SwitchContext,
        config: AppConfig,
        memory: [String: String]
    ) -> SwitchDecision? {
        guard let docIdentity = context.documentIdentity else { return nil }
        let docSettings = config.documentLanguage
        let autoDetectAllowed = docSettings.isContentAutoDetectEnabled(for: docIdentity.kind)
        guard docSettings.perDocumentMemoryEnabled || autoDetectAllowed else { return nil }

        let docKey = docIdentity.contextKey
        if docSettings.perDocumentMemoryEnabled, let remembered = memory[docKey] {
            return SwitchDecision(targetInputSourceID: remembered, contextKey: docKey, origin: .documentMemory(docKey))
        }
        if autoDetectAllowed, let detectedID = context.detectedDocumentInputSourceID {
            return SwitchDecision(targetInputSourceID: detectedID, contextKey: docKey, origin: .documentAutoDetect(docKey))
        }
        return SwitchDecision(targetInputSourceID: nil, contextKey: docKey, origin: .documentBilingualKeepCurrent)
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
            return SwitchDecision(targetInputSourceID: detectedUI, contextKey: contextKey, origin: .uiContentAutoDetect(contextKey))
        }
        return SwitchDecision(targetInputSourceID: nil, contextKey: contextKey, origin: origin)
    }
}
