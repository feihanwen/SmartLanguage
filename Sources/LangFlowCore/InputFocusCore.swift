import CoreGraphics
import Foundation

public struct AXElementAttributes: Equatable, Sendable {
    public let role: String?
    public let subrole: String?
    public let roleDescription: String?
    public let isEnabled: Bool?
    public let isEditable: Bool?
    public let isValueSettable: Bool
    public let isSelectedTextSettable: Bool
    public let hasInsertionPointLineNumber: Bool
    public let hasSelectedTextRange: Bool

    public init(
        role: String? = nil,
        subrole: String? = nil,
        roleDescription: String? = nil,
        isEnabled: Bool? = nil,
        isEditable: Bool? = nil,
        isValueSettable: Bool = false,
        isSelectedTextSettable: Bool = false,
        hasInsertionPointLineNumber: Bool = false,
        hasSelectedTextRange: Bool = false
    ) {
        self.role = role
        self.subrole = subrole
        self.roleDescription = roleDescription
        self.isEnabled = isEnabled
        self.isEditable = isEditable
        self.isValueSettable = isValueSettable
        self.isSelectedTextSettable = isSelectedTextSettable
        self.hasInsertionPointLineNumber = hasInsertionPointLineNumber
        self.hasSelectedTextRange = hasSelectedTextRange
    }
}

public enum InputElementClassifier {
    private static let directInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    private static let nonInputRoles: Set<String> = [
        "AXStaticText", "AXWindow", "AXApplication", "AXMenuBar", "AXMenu", "AXMenuItem", "AXMenuButton",
        "AXButton", "AXLink", "AXImage", "AXToolbar", "AXTabGroup", "AXTab", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXOutline", "AXTable", "AXRow", "AXCell", "AXList", "AXWebArea", "AXScrollArea",
        "AXScrollBar", "AXHeading", "AXSheet", "AXDialog", "AXDrawer", "AXSlider", "AXProgressIndicator",
        "AXBusyIndicator", "AXValueIndicator", "AXIncrementor", "AXDisclosureTriangle", "AXColorWell",
        "AXSplitter", "AXTitleBar"
    ]

    private static let opaqueFallbackBlockedRoles: Set<String> = [
        "AXStaticText", "AXButton", "AXLink", "AXTitleBar", "AXToolbar", "AXTab", "AXTabGroup",
        "AXMenuBar", "AXMenu", "AXMenuItem", "AXImage", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSplitter"
    ]

    private static let opaqueFallbackAllowedRoles: Set<String> = ["AXWindow", "AXApplication", "AXUnknown", "AXClient"]

    private static let printableKeyCodes: Set<UInt16> = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,
        26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 50,
        65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 93, 94, 95
    ]

    public static func isEditableInput(_ attrs: AXElementAttributes) -> Bool {
        if attrs.isEnabled == false || attrs.subrole == "AXSecureTextField" || attrs.isEditable == false {
            return false
        }
        if attrs.subrole == "AXSearchField" { return true }
        if let role = attrs.role {
            if directInputRoles.contains(role) { return true }
            if nonInputRoles.contains(role) { return false }
        }
        if attrs.isEditable == true { return true }
        if attrs.isValueSettable && attrs.isSelectedTextSettable && attrs.hasSelectedTextRange { return true }
        return isTextInputRoleDescription(attrs.roleDescription)
    }

    public static func allowsOpaqueIBeamFallback(
        hitRole: String?,
        focusedRole: String?,
        isSupportedBrowser: Bool = false
    ) -> Bool {
        if isSupportedBrowser || focusedRole == "AXWebArea" { return false }
        if let hitRole, opaqueFallbackBlockedRoles.contains(hitRole) { return false }
        if focusedRole == "AXStaticText" || focusedRole == "AXLink" || focusedRole == "AXButton" { return false }
        guard let hitRole else { return true }
        return opaqueFallbackAllowedRoles.contains(hitRole)
    }

    private static func isTextInputRoleDescription(_ description: String?) -> Bool {
        guard let description else { return false }
        let lower = description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return lower.contains("text entry") || lower.contains("text field") || lower.contains("text area")
            || lower.contains("search text") || lower.contains("文本") || lower.contains("输入")
    }

    public static func isPrintableTypingKey(keyCode: UInt16, hasCommandControlOrOption: Bool) -> Bool {
        !hasCommandControlOrOption && printableKeyCodes.contains(keyCode)
    }

    public static func allowsKeyboardTypingTrigger(
        focusedAttrs: AXElementAttributes?,
        isSupportedBrowser: Bool
    ) -> Bool {
        if let attrs = focusedAttrs {
            if attrs.subrole == "AXSecureTextField" || attrs.isEnabled == false || attrs.isEditable == false {
                return false
            }
            if isEditableInput(attrs) { return true }
            if isSupportedBrowser { return false }
            return attrs.role == nil || attrs.role == "AXWindow" || attrs.role == "AXUnknown"
        }
        return !isSupportedBrowser
    }
}

public enum ScreenCoordinateConverter {
    public static func cocoaToQuartz(point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }
}

public enum BrowserURLNormalizer {
    private static let ignoredPrefixes = ["javascript:", "data:", "blob:"]

    public static func normalizeCandidateURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        let lower = trimmed.lowercased()
        if ignoredPrefixes.contains(where: lower.hasPrefix) { return nil }
        if let schemeRange = lower.range(of: "://") {
            let scheme = lower[..<schemeRange.lowerBound]
            let remainder = trimmed[schemeRange.upperBound...]
            guard !scheme.isEmpty, !remainder.isEmpty else { return nil }
            if scheme == "file" {
                guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else { return nil }
            }
            return trimmed
        }
        if lower.hasPrefix("about:") { return nil }
        let endIdx = trimmed.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? trimmed.endIndex
        var host = trimmed[..<endIdx].lowercased()
        if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        guard !host.isEmpty, host == "localhost" || host.contains(".") else { return nil }
        return trimmed
    }
}

public enum InputFocusAction: Equatable, Sendable {
    case noAction
    case triggerSwitch
}

public enum KeyboardTriggerAction: Equatable, Sendable {
    case passThrough
    case markSessionWithoutSwitch
    case interceptAndSwitch
}

public struct InputFocusStateMachine: Equatable, Sendable {
    public let activationGraceWindow: TimeInterval
    public let contextChangeGraceWindow: TimeInterval
    public let clickCorrelationWindow: TimeInterval

    public private(set) var activeBundleID: String?
    public private(set) var lastAppActivationTime: TimeInterval
    public private(set) var lastContextChangeTime: TimeInterval
    public private(set) var lastMouseClickTime: TimeInterval
    public private(set) var isInEditableInput: Bool
    public private(set) var hasConfirmedTypingInSession: Bool
    public private(set) var lastTriggeredClickID: UInt64?

    public init(
        activationGraceWindow: TimeInterval = 0.45,
        contextChangeGraceWindow: TimeInterval = 1.2,
        clickCorrelationWindow: TimeInterval = 0.35
    ) {
        self.activationGraceWindow = activationGraceWindow
        self.contextChangeGraceWindow = contextChangeGraceWindow
        self.clickCorrelationWindow = clickCorrelationWindow
        self.activeBundleID = nil
        self.lastAppActivationTime = -.infinity
        self.lastContextChangeTime = -.infinity
        self.lastMouseClickTime = -.infinity
        self.isInEditableInput = false
        self.hasConfirmedTypingInSession = false
        self.lastTriggeredClickID = nil
    }

    public mutating func appActivated(bundleID: String, now: TimeInterval) -> InputFocusAction {
        activeBundleID = bundleID
        lastAppActivationTime = now
        resetSession()
        return .noAction
    }

    public mutating func browserContextChanged(now: TimeInterval = -.infinity) -> InputFocusAction {
        if now.isFinite { lastContextChangeTime = now }
        resetSession()
        return .noAction
    }

    public mutating func resetSession() {
        isInEditableInput = false
        hasConfirmedTypingInSession = false
        lastTriggeredClickID = nil
    }

    public mutating func recordMouseClick(now: TimeInterval) { lastMouseClickTime = now }

    public mutating func markTypingConfirmedInActiveInput() -> Bool {
        guard isInEditableInput, !hasConfirmedTypingInSession else { return false }
        hasConfirmedTypingInSession = true
        return true
    }

    public mutating func typingKeyPressed(
        isTypingTarget: Bool,
        needsLanguageSwitch: Bool
    ) -> KeyboardTriggerAction {
        guard !isInEditableInput, isTypingTarget else { return .passThrough }
        isInEditableInput = true
        hasConfirmedTypingInSession = true
        return needsLanguageSwitch ? .interceptAndSwitch : .markSessionWithoutSwitch
    }

    public mutating func mouseClicked(
        clickID: UInt64,
        now: TimeInterval,
        hitEditableInput: Bool,
        focusedEditableInput: Bool,
        clickInsideFocusedElement: Bool,
        isSameElementAsActive: Bool
    ) -> InputFocusAction {
        lastMouseClickTime = now
        guard hitEditableInput || (focusedEditableInput && clickInsideFocusedElement) else {
            if !focusedEditableInput { resetSession() }
            return .noAction
        }
        if lastTriggeredClickID == clickID || (isInEditableInput && isSameElementAsActive) {
            return .noAction
        }
        isInEditableInput = true
        hasConfirmedTypingInSession = false
        lastTriggeredClickID = clickID
        return .triggerSwitch
    }

    public mutating func axFocusChanged(
        now: TimeInterval,
        isEditableInput: Bool,
        isSameElementAsActive: Bool,
        clickLandedInElement: Bool,
        latestClickID: UInt64?,
        isSupportedBrowser: Bool = false
    ) -> InputFocusAction {
        guard isEditableInput else {
            resetSession()
            return .noAction
        }
        let recentClick = (now - lastMouseClickTime) <= clickCorrelationWindow
        if (recentClick && !clickLandedInElement) || (isSupportedBrowser && !clickLandedInElement) {
            resetSession()
            return .noAction
        }
        let inGrace = (now - lastAppActivationTime) < activationGraceWindow
            || (now - lastContextChangeTime) < contextChangeGraceWindow
        if inGrace && !(recentClick && clickLandedInElement) {
            resetSession()
            return .noAction
        }
        if isInEditableInput && isSameElementAsActive { return .noAction }
        isInEditableInput = true
        hasConfirmedTypingInSession = false
        if recentClick { lastTriggeredClickID = latestClickID }
        return .triggerSwitch
    }
}

public struct BoundedContextMemory: Equatable, Sendable {
    public struct MemoryEntry: Equatable, Sendable {
        public var inputSourceID: String
        public var lastUsedOrder: UInt64

        public init(inputSourceID: String, lastUsedOrder: UInt64) {
            self.inputSourceID = inputSourceID
            self.lastUsedOrder = lastUsedOrder
        }
    }

    public let maxAppEntries: Int
    public let maxEphemeralDomainEntries: Int
    public let maxDocumentEntries: Int
    public let maxEphemeralDocumentEntries: Int

    public private(set) var appEntries: [String: MemoryEntry] = [:]
    public private(set) var domainEntries: [String: MemoryEntry] = [:]
    public private(set) var documentEntries: [String: MemoryEntry] = [:]
    public private(set) var ephemeralDocumentEntries: [String: MemoryEntry] = [:]
    public private(set) var manualOverrides: [String: String] = [:]
    public private(set) var currentContextKey: String = ""
    public private(set) var hasInputInteractionInVisit: Bool = false
    public private(set) var hasManualSwitchInVisit: Bool = false
    public private(set) var isDirty: Bool = false

    private var flatLookup: [String: String] = [:]
    private var accessCounter: UInt64 = 0

    public init(
        persistedAppEntries: [String: String] = [:],
        maxAppEntries: Int = 100,
        maxEphemeralDomainEntries: Int = 32,
        maxDocumentEntries: Int = 150,
        maxEphemeralDocumentEntries: Int = 40
    ) {
        self.maxAppEntries = max(1, maxAppEntries)
        self.maxEphemeralDomainEntries = max(1, maxEphemeralDomainEntries)
        self.maxDocumentEntries = max(1, maxDocumentEntries)
        self.maxEphemeralDocumentEntries = max(1, maxEphemeralDocumentEntries)

        for key in persistedAppEntries.keys.sorted() {
            guard let sourceID = persistedAppEntries[key], !key.isEmpty, !sourceID.isEmpty else { continue }
            if Self.isEphemeralDomainKey(key) || Self.isEphemeralDocumentKey(key) || Self.isNewTabKey(key) {
                continue
            }
            accessCounter &+= 1
            if Self.isDocumentKey(key) {
                documentEntries[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: accessCounter)
            } else {
                appEntries[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: accessCounter)
            }
            flatLookup[key] = sourceID
        }
        Self.evictIfNeeded(&appEntries, maxCount: self.maxAppEntries, flat: &flatLookup)
        Self.evictIfNeeded(&documentEntries, maxCount: self.maxDocumentEntries, flat: &flatLookup)
    }

    public static func isEphemeralDomainKey(_ key: String) -> Bool { key.hasPrefix("domain:") }
    public static func isDocumentKey(_ key: String) -> Bool { key.hasPrefix("doc:") }
    public static func isEphemeralDocumentKey(_ key: String) -> Bool { key.hasPrefix("doc-ephemeral:") }
    public static func isNewTabKey(_ key: String) -> Bool { key.hasPrefix("newtab:") }

    public func inputSourceID(for key: String) -> String? { flatLookup[key] }
    public var lookupDictionary: [String: String] { flatLookup }

    public mutating func enterContext(_ key: String) {
        currentContextKey = key
        hasInputInteractionInVisit = false
        hasManualSwitchInVisit = false
    }

    public mutating func recordManualSwitch(sourceID: String) {
        guard !currentContextKey.isEmpty, !sourceID.isEmpty else { return }
        hasManualSwitchInVisit = true
        manualOverrides[currentContextKey] = sourceID
        setValue(sourceID, forKey: currentContextKey)
    }

    public mutating func confirmInputInteraction(effectiveSourceID: String) {
        guard !currentContextKey.isEmpty else { return }
        hasInputInteractionInVisit = true
        if !effectiveSourceID.isEmpty { setValue(effectiveSourceID, forKey: currentContextKey) }
    }

    public mutating func leaveCurrentContext(currentSourceID: String?) {
        defer {
            hasInputInteractionInVisit = false
            hasManualSwitchInVisit = false
        }
        guard !currentContextKey.isEmpty,
              hasInputInteractionInVisit || hasManualSwitchInVisit,
              let currentSourceID, !currentSourceID.isEmpty else { return }
        if hasManualSwitchInVisit { manualOverrides[currentContextKey] = currentSourceID }
        setValue(currentSourceID, forKey: currentContextKey)
    }

    public mutating func clearManualOverride(forKey key: String) { manualOverrides.removeValue(forKey: key) }

    public mutating func clearNewTabManualOverride(browserBundleID: String) {
        manualOverrides.removeValue(forKey: RuleResolver.newTabContextKey(browserBundleID: browserBundleID))
    }

    public mutating func clearManualOverrides(forBundleID bundleID: String) {
        let domainPrefix = "domain:\(bundleID):"
        manualOverrides.removeValue(forKey: RuleResolver.appContextKey(bundleIdentifier: bundleID))
        manualOverrides.removeValue(forKey: RuleResolver.newTabContextKey(browserBundleID: bundleID))
        manualOverrides = manualOverrides.filter { !$0.key.hasPrefix(domainPrefix) }
    }

    public mutating func clearAllURLManualOverrides() {
        manualOverrides = manualOverrides.filter { !$0.key.hasPrefix("url:") }
    }

    public mutating func clearAllNewTabManualOverrides() {
        manualOverrides = manualOverrides.filter { !$0.key.hasPrefix("newtab:") }
    }

    public mutating func clearBrowserDomains(browserBundleID: String) {
        let prefix = "domain:\(browserBundleID):"
        for key in Array(domainEntries.keys) where key.hasPrefix(prefix) {
            domainEntries.removeValue(forKey: key)
            flatLookup.removeValue(forKey: key)
        }
        manualOverrides.removeValue(forKey: RuleResolver.newTabContextKey(browserBundleID: browserBundleID))
        manualOverrides = manualOverrides.filter { !$0.key.hasPrefix(prefix) }
    }

    public mutating func pruneBrowserDomains(browserBundleID: String, activeHosts: Set<String>) {
        let normalizedHosts = Set(activeHosts.map { $0.lowercased() })
        let prefix = "domain:\(browserBundleID):"
        let shouldDrop: (String) -> Bool = { key in
            key.hasPrefix(prefix) && !normalizedHosts.contains(String(key.dropFirst(prefix.count)))
        }
        for key in Array(domainEntries.keys) where shouldDrop(key) {
            domainEntries.removeValue(forKey: key)
            flatLookup.removeValue(forKey: key)
        }
        manualOverrides = manualOverrides.filter { !shouldDrop($0.key) }
    }

    public func hasEphemeralDomains(for browserBundleID: String) -> Bool {
        let prefix = "domain:\(browserBundleID):"
        return domainEntries.keys.contains { $0.hasPrefix(prefix) }
    }

    public mutating func clearEphemeralDocuments(appTag: String) {
        let prefix = "doc-ephemeral:\(appTag):"
        for key in Array(ephemeralDocumentEntries.keys) where key.hasPrefix(prefix) {
            ephemeralDocumentEntries.removeValue(forKey: key)
            flatLookup.removeValue(forKey: key)
        }
    }

    public mutating func removeMemory(forKey key: String) {
        manualOverrides.removeValue(forKey: key)
        flatLookup.removeValue(forKey: key)
        if Self.isEphemeralDomainKey(key) {
            domainEntries.removeValue(forKey: key)
        } else if Self.isEphemeralDocumentKey(key) {
            ephemeralDocumentEntries.removeValue(forKey: key)
        } else if Self.isDocumentKey(key) {
            if documentEntries.removeValue(forKey: key) != nil { isDirty = true }
        } else if appEntries.removeValue(forKey: key) != nil {
            isDirty = true
        }
    }

    public func exportPersistedAppMemory() -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(appEntries.count + documentEntries.count)
        for (k, v) in appEntries { result[k] = v.inputSourceID }
        for (k, v) in documentEntries { result[k] = v.inputSourceID }
        return result
    }

    public mutating func markPersisted() { isDirty = false }

    private mutating func setValue(_ sourceID: String, forKey key: String) {
        guard !Self.isNewTabKey(key) else { return }
        if Self.isEphemeralDomainKey(key) {
            _ = Self.upsert(sourceID, forKey: key, in: &domainEntries, maxCount: maxEphemeralDomainEntries, counter: &accessCounter, flat: &flatLookup)
        } else if Self.isEphemeralDocumentKey(key) {
            _ = Self.upsert(sourceID, forKey: key, in: &ephemeralDocumentEntries, maxCount: maxEphemeralDocumentEntries, counter: &accessCounter, flat: &flatLookup)
        } else if Self.isDocumentKey(key) {
            if Self.upsert(sourceID, forKey: key, in: &documentEntries, maxCount: maxDocumentEntries, counter: &accessCounter, flat: &flatLookup) {
                isDirty = true
            }
        } else if Self.upsert(sourceID, forKey: key, in: &appEntries, maxCount: maxAppEntries, counter: &accessCounter, flat: &flatLookup) {
            isDirty = true
        }
    }

    private static func upsert(
        _ sourceID: String,
        forKey key: String,
        in dict: inout [String: MemoryEntry],
        maxCount: Int,
        counter: inout UInt64,
        flat: inout [String: String]
    ) -> Bool {
        counter &+= 1
        let previous = dict[key]?.inputSourceID
        dict[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: counter)
        flat[key] = sourceID
        let evicted = evictIfNeeded(&dict, maxCount: maxCount, flat: &flat)
        return previous != sourceID || evicted
    }

    @discardableResult
    private static func evictIfNeeded(
        _ dict: inout [String: MemoryEntry],
        maxCount: Int,
        flat: inout [String: String]
    ) -> Bool {
        guard dict.count > maxCount else { return false }
        let sorted = dict.sorted { $0.value.lastUsedOrder < $1.value.lastUsedOrder }
        for entry in sorted.prefix(dict.count - maxCount) {
            dict.removeValue(forKey: entry.key)
            flat.removeValue(forKey: entry.key)
        }
        return true
    }
}

public enum InputSourceSwitchPolicy {
    public static func shouldUseIMEFlushBounce(
        previousIsIME: Bool,
        targetIsIME: Bool,
        useIMEWorkaround: Bool,
        hasFlushLayout: Bool,
        targetIsFlushLayout: Bool
    ) -> Bool {
        useIMEWorkaround && previousIsIME && targetIsIME && hasFlushLayout && !targetIsFlushLayout
    }

    public static func isProgrammaticChange(
        currentID: String,
        expectedTargetID: String?,
        now: Date,
        suppressionUntil: Date
    ) -> Bool {
        now <= suppressionUntil && expectedTargetID != nil && expectedTargetID == currentID
    }
}

public enum NotchAnchorClamper {
    public static func clampOverlayExpansion(
        screenMinX: CGFloat,
        screenMaxX: CGFloat,
        baseMinX: CGFloat,
        baseMaxX: CGFloat,
        candidateMinX: CGFloat,
        candidateMaxX: CGFloat,
        safetyMargin: CGFloat = 12,
        minWingSpace: CGFloat = 90,
        maxExpansionFraction: CGFloat = 0.18
    ) -> (minX: CGFloat, maxX: CGFloat) {
        let maxDelta = max(0, screenMaxX - screenMinX) * max(0, maxExpansionFraction)
        let effMinLeft = min(max(0, minWingSpace), max(0, baseMinX - (screenMinX + safetyMargin)))
        let effMinRight = min(max(0, minWingSpace), max(0, (screenMaxX - safetyMargin) - baseMaxX))
        let minAllowedLeft = max(screenMinX + safetyMargin + effMinLeft, baseMinX - maxDelta)
        let maxAllowedRight = min(screenMaxX - safetyMargin - effMinRight, baseMaxX + maxDelta)
        return (max(minAllowedLeft, min(baseMinX, candidateMinX)), min(maxAllowedRight, max(baseMaxX, candidateMaxX)))
    }
}

public enum EventTapTimeoutAction: Equatable, Sendable {
    case reenableAfter(delaySeconds: TimeInterval)
    case tripCircuit(cooldownSeconds: TimeInterval)
}

public struct EventTapCircuitBreaker: Equatable, Sendable {
    public let windowSeconds: TimeInterval
    public let maxTimeoutsInWindow: Int
    public let cooldownSeconds: TimeInterval
    public let backoffDelays: [TimeInterval]

    private var recentTimeouts: [TimeInterval] = []
    public private(set) var circuitOpenUntil: TimeInterval = -.infinity

    public init(
        windowSeconds: TimeInterval = 30,
        maxTimeoutsInWindow: Int = 2,
        cooldownSeconds: TimeInterval = 60,
        backoffDelays: [TimeInterval] = [5.0]
    ) {
        self.windowSeconds = windowSeconds
        self.maxTimeoutsInWindow = max(1, maxTimeoutsInWindow)
        self.cooldownSeconds = max(0, cooldownSeconds)
        self.backoffDelays = backoffDelays.isEmpty ? [5.0] : backoffDelays
    }

    public mutating func recordTimeout(now: TimeInterval) -> EventTapTimeoutAction {
        recentTimeouts.removeAll { now - $0 > windowSeconds }
        recentTimeouts.append(now)
        if recentTimeouts.count >= maxTimeoutsInWindow {
            circuitOpenUntil = now + cooldownSeconds
            recentTimeouts.removeAll()
            return .tripCircuit(cooldownSeconds: cooldownSeconds)
        }
        return .reenableAfter(delaySeconds: backoffDelays[min(recentTimeouts.count - 1, backoffDelays.count - 1)])
    }

    public func isCircuitOpen(now: TimeInterval) -> Bool { now < circuitOpenUntil }

    public mutating func reset() {
        recentTimeouts.removeAll()
        circuitOpenUntil = -.infinity
    }
}
