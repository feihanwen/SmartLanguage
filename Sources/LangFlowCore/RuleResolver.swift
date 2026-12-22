import Foundation

public struct SwitchContext: Equatable, Sendable {
    public let bundleIdentifier: String
    public let urlString: String?
    public let isSupportedBrowser: Bool
    public let documentIdentity: DocumentIdentity?
    public let detectedDocumentInputSourceID: String?
    public let isDocumentDetectionPending: Bool

    public init(
        bundleIdentifier: String,
        urlString: String? = nil,
        isSupportedBrowser: Bool = false,
        documentIdentity: DocumentIdentity? = nil,
        detectedDocumentInputSourceID: String? = nil,
        isDocumentDetectionPending: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.urlString = urlString
        self.isSupportedBrowser = isSupportedBrowser
        self.documentIdentity = documentIdentity
        self.detectedDocumentInputSourceID = detectedDocumentInputSourceID
        self.isDocumentDetectionPending = isDocumentDetectionPending
    }
}

public enum MatchOrigin: Equatable, Sendable {
    case paused
    case urlRule(UUID)
    case appRule(String)
    case documentMemory(String)
    case documentAutoDetect(String)
    case documentBilingualKeepCurrent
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
    public static func appContextKey(bundleIdentifier: String) -> String {
        "app:\(bundleIdentifier)"
    }

    public static func urlContextKey(ruleID: UUID) -> String {
        "url:\(ruleID.uuidString)"
    }

    public static func ephemeralDomainContextKey(browserBundleID: String, host: String) -> String {
        "domain:\(browserBundleID):\(host.lowercased())"
    }

    /// Resolves the desired input source according to strict priority:
    /// Paused > Browser URL Rule (most specific) > App Rule > Ephemeral Browser Domain Memory (when rememberLast) > Global Fallback.
    public static func resolve(
        context: SwitchContext,
        config: AppConfig,
        memory: [String: String],
        isPaused: Bool
    ) -> SwitchDecision {
        let appKey = appContextKey(bundleIdentifier: context.bundleIdentifier)

        if isPaused {
            return SwitchDecision(targetInputSourceID: nil, contextKey: appKey, origin: .paused)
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
                    memory: memory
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
                memory: memory
            )
        }

        // 2. App rule
        if let appRule = config.appRules.first(where: { $0.bundleIdentifier == context.bundleIdentifier && $0.isEnabled }) {
            if isExplicitFixedOrIgnore(appRule.strategy) {
                return applyStrategy(
                    appRule.strategy,
                    contextKey: appKey,
                    origin: .appRule(appRule.bundleIdentifier),
                    memory: memory
                )
            }
            if let docDecision = resolveDocumentDecision(context: context, config: config, memory: memory) {
                return docDecision
            }
            if case .rememberLast = appRule.strategy,
               context.isSupportedBrowser,
               config.browserRulesEnabled,
               let urlString = context.urlString,
               let host = URLRuleMatcher.extractHost(from: urlString) {
                let domainKey = ephemeralDomainContextKey(browserBundleID: context.bundleIdentifier, host: host)
                return SwitchDecision(
                    targetInputSourceID: memory[domainKey],
                    contextKey: domainKey,
                    origin: .appRule(appRule.bundleIdentifier)
                )
            }
            return applyStrategy(
                appRule.strategy,
                contextKey: appKey,
                origin: .appRule(appRule.bundleIdentifier),
                memory: memory
            )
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
            return SwitchDecision(targetInputSourceID: id, contextKey: appKey, origin: .fallback)
        case .rememberLast:
            if context.isSupportedBrowser,
               config.browserRulesEnabled,
               let urlString = context.urlString,
               let host = URLRuleMatcher.extractHost(from: urlString) {
                let domainKey = ephemeralDomainContextKey(browserBundleID: context.bundleIdentifier, host: host)
                return SwitchDecision(
                    targetInputSourceID: memory[domainKey],
                    contextKey: domainKey,
                    origin: .fallback
                )
            }
            return SwitchDecision(targetInputSourceID: memory[appKey], contextKey: appKey, origin: .fallback)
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

    private static func applyStrategy(
        _ strategy: RuleStrategy,
        contextKey: String,
        origin: MatchOrigin,
        memory: [String: String]
    ) -> SwitchDecision {
        switch strategy {
        case .fixed(let id):
            return SwitchDecision(targetInputSourceID: id, contextKey: contextKey, origin: origin)
        case .rememberLast:
            return SwitchDecision(targetInputSourceID: memory[contextKey], contextKey: contextKey, origin: origin)
        case .ignore:
            return SwitchDecision(targetInputSourceID: nil, contextKey: contextKey, origin: .ignored)
        }
    }
}
