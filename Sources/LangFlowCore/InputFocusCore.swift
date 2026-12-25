// Core logic for classifying text boxes, tracking input focus, and remembering last used languages.
import CoreGraphics
import Foundation

/// Accessibility properties read from a focused UI element.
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

/// Checks whether a UI element is an editable text box and whether a key is printable.
public enum InputElementClassifier {
    private static let directInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField"
    ]

    private static let nonInputRoles: Set<String> = [
        "AXStaticText",
        "AXWindow",
        "AXApplication",
        "AXMenuBar",
        "AXMenu",
        "AXMenuItem",
        "AXMenuButton",
        "AXButton",
        "AXLink",
        "AXImage",
        "AXToolbar",
        "AXTabGroup",
        "AXTab",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXOutline",
        "AXTable",
        "AXRow",
        "AXCell",
        "AXList",
        "AXWebArea",
        "AXScrollArea",
        "AXScrollBar",
        "AXHeading",
        "AXSheet",
        "AXDialog",
        "AXDrawer",
        "AXSlider",
        "AXProgressIndicator",
        "AXBusyIndicator",
        "AXValueIndicator",
        "AXIncrementor",
        "AXDisclosureTriangle",
        "AXColorWell",
        "AXSplitter",
        "AXTitleBar"
    ]

    private static let opaqueFallbackBlockedRoles: Set<String> = [
        "AXStaticText",
        "AXButton",
        "AXLink",
        "AXTitleBar",
        "AXToolbar",
        "AXTab",
        "AXTabGroup",
        "AXMenuBar",
        "AXMenu",
        "AXMenuItem",
        "AXImage",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXSplitter"
    ]

    private static let opaqueFallbackAllowedRoles: Set<String> = [
        "AXWindow",
        "AXApplication",
        "AXUnknown",
        "AXClient"
    ]

    public static func isEditableInput(_ attrs: AXElementAttributes) -> Bool {
        if attrs.isEnabled == false {
            return false
        }

        if attrs.subrole == "AXSecureTextField" {
            return false
        }

        if attrs.isEditable == false {
            return false
        }

        if attrs.subrole == "AXSearchField" {
            return true
        }

        if let role = attrs.role {
            // AXTextArea is accepted by default unless explicitly disabled or marked isEditable == false.
            // This handles Terminal.app, WeChat, Antigravity, Gemini, and Electron/ProseMirror inputs.
            if directInputRoles.contains(role) {
                return true
            }

            if nonInputRoles.contains(role) {
                return false
            }
        }

        if attrs.isEditable == true {
            return true
        }

        if attrs.isValueSettable && attrs.isSelectedTextSettable && attrs.hasSelectedTextRange {
            return true
        }

        return isTextInputRoleDescription(attrs.roleDescription)
    }

    /// Fallback for GPU-rendered editors (e.g., Zed) that do not expose standard AXTextArea nodes.
    /// Returns true only when the cursor is an I-Beam and the hit/focused AX role is opaque/generic
    /// rather than a browser webpage or explicit non-input element.
    public static func allowsOpaqueIBeamFallback(
        hitRole: String?,
        focusedRole: String?,
        isSupportedBrowser: Bool = false
    ) -> Bool {
        if isSupportedBrowser || focusedRole == "AXWebArea" {
            return false
        }
        if let hitRole, opaqueFallbackBlockedRoles.contains(hitRole) {
            return false
        }
        if let focusedRole, focusedRole == "AXStaticText" || focusedRole == "AXLink" || focusedRole == "AXButton" {
            return false
        }
        guard let hitRole else {
            return true
        }
        return opaqueFallbackAllowedRoles.contains(hitRole)
    }

    private static func isTextInputRoleDescription(_ description: String?) -> Bool {
        guard let description else { return false }
        let lower = description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return lower.contains("text entry")
            || lower.contains("text field")
            || lower.contains("text area")
            || lower.contains("search text")
            || lower.contains("文本")
            || lower.contains("输入")
    }

    /// macOS virtual key codes for printable character keys (ANSI/ISO/JIS letters, digits, punctuation, numpad).
    /// Explicitly excludes Space (49), Return (36/76), Tab (48), Escape (53), Delete (51/117),
    /// Arrows (123...126), Home/End/PageUp/PageDown, Function keys, CapsLock, and modifiers.
    private static let printableKeyCodes: Set<UInt16> = [
        // ANSI letters & main row digits & punctuation
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9,       // A S D F H G Z X C V
        10,                                  // ISO Section (§)
        11, 12, 13, 14, 15, 16, 17,         // B Q W E R Y T
        18, 19, 20, 21, 22, 23, 24, 25,     // 1 2 3 4 6 5 = 9
        26, 27, 28, 29, 30, 31, 32, 33,     // 7 - 8 0 ] O U [
        34, 35, 37, 38, 39, 40, 41, 42,     // I P L J ' K ; \
        43, 44, 45, 46, 47, 50,             // , / N M . `
        // Numpad digits & math punctuation
        65, 67, 69, 75, 78, 81,             // . * + / - =
        82, 83, 84, 85, 86, 87, 88, 89, 91, 92, // 0..9
        // JIS Yen & Underscore
        93, 94, 95                           // ¥ _ keypad comma
    ]

    public static func isPrintableTypingKey(keyCode: UInt16, hasCommandControlOrOption: Bool) -> Bool {
        if hasCommandControlOrOption {
            return false
        }
        return printableKeyCodes.contains(keyCode)
    }

    public static func allowsKeyboardTypingTrigger(
        focusedAttrs: AXElementAttributes?,
        isSupportedBrowser: Bool
    ) -> Bool {
        if let attrs = focusedAttrs {
            if attrs.subrole == "AXSecureTextField"
                || attrs.isEnabled == false
                || attrs.isEditable == false {
                return false
            }
            if isEditableInput(attrs) {
                return true
            }
            if isSupportedBrowser {
                return false
            }
            if attrs.role == nil || attrs.role == "AXWindow" || attrs.role == "AXUnknown" {
                return true
            }
            return false
        }
        return !isSupportedBrowser
    }
}

public enum ScreenCoordinateConverter {
    /// Converts a Cocoa global point (origin at bottom-left of primary screen)
    /// into a Quartz/Accessibility global point (origin at top-left of primary screen).
    public static func cocoaToQuartz(point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }
}

public enum BrowserURLNormalizer {
    private static let ignoredPrefixes: [String] = [
        "javascript:",
        "data:",
        "blob:"
    ]

    public static func normalizeCandidateURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Reject strings with internal whitespace (e.g. search queries typed into an omnibox)
        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return nil
        }

        let lower = trimmed.lowercased()
        for prefix in ignoredPrefixes where lower.hasPrefix(prefix) {
            return nil
        }

        if let schemeRange = lower.range(of: "://") {
            let scheme = String(lower[..<schemeRange.lowerBound])
            let remainder = String(trimmed[schemeRange.upperBound...])
            guard !scheme.isEmpty, !remainder.isEmpty else { return nil }
            if scheme == "file" {
                guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
                    return nil
                }
            }
            return trimmed
        }

        if lower.hasPrefix("about:") {
            return nil
        }

        // Support bare host strings displayed by Safari's address bar (e.g. "github.com/apple/swift")
        let hostPart: String
        if let endIndex = trimmed.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            hostPart = String(trimmed[..<endIndex])
        } else {
            hostPart = trimmed
        }

        let hostLower = hostPart.lowercased()
        let hostWithoutPort: String
        if let colonIndex = hostLower.firstIndex(of: ":") {
            hostWithoutPort = String(hostLower[..<colonIndex])
        } else {
            hostWithoutPort = hostLower
        }

        guard !hostWithoutPort.isEmpty else { return nil }
        if hostWithoutPort == "localhost" || hostWithoutPort.contains(".") {
            return trimmed
        }

        return nil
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

/// Tracks clicks, focus changes, and key presses to decide when to switch input source.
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
        isInEditableInput = false
        hasConfirmedTypingInSession = false
        lastTriggeredClickID = nil
        return .noAction
    }

    public mutating func browserContextChanged(now: TimeInterval = -.infinity) -> InputFocusAction {
        if now.isFinite {
            lastContextChangeTime = now
        }
        isInEditableInput = false
        hasConfirmedTypingInSession = false
        lastTriggeredClickID = nil
        return .noAction
    }

    public mutating func resetSession() {
        isInEditableInput = false
        hasConfirmedTypingInSession = false
        lastTriggeredClickID = nil
    }

    public mutating func recordMouseClick(now: TimeInterval) {
        lastMouseClickTime = now
    }

    /// Marks real printable typing inside an already-focused input box once per session.
    /// Returns `true` only on the first confirmed typing keystroke of the active session.
    public mutating func markTypingConfirmedInActiveInput() -> Bool {
        guard isInEditableInput, !hasConfirmedTypingInSession else {
            return false
        }
        hasConfirmedTypingInSession = true
        return true
    }

    public mutating func typingKeyPressed(
        isTypingTarget: Bool,
        needsLanguageSwitch: Bool
    ) -> KeyboardTriggerAction {
        if isInEditableInput {
            return .passThrough
        }
        guard isTypingTarget else {
            return .passThrough
        }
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
        let clickedInput = hitEditableInput || (focusedEditableInput && clickInsideFocusedElement)

        if !clickedInput {
            if !focusedEditableInput {
                isInEditableInput = false
                hasConfirmedTypingInSession = false
                lastTriggeredClickID = nil
            }
            return .noAction
        }

        if lastTriggeredClickID == clickID {
            return .noAction
        }

        if isInEditableInput && isSameElementAsActive {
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
        if !isEditableInput {
            isInEditableInput = false
            hasConfirmedTypingInSession = false
            lastTriggeredClickID = nil
            return .noAction
        }

        let recentClick = (now - lastMouseClickTime) <= clickCorrelationWindow

        // If the user just clicked somewhere OUTSIDE the input box (e.g. a sidebar item, list row,
        // or reading area) and the app auto-focused an input field, do NOT switch input source.
        if recentClick && !clickLandedInElement {
            isInEditableInput = false
            hasConfirmedTypingInSession = false
            lastTriggeredClickID = nil
            return .noAction
        }

        // In browsers, never switch on webpage autofocus or tab focus restoration; only an explicit
        // click inside an input field (or the first printable keystroke) should trigger switching.
        if isSupportedBrowser && !clickLandedInElement {
            isInEditableInput = false
            hasConfirmedTypingInSession = false
            lastTriggeredClickID = nil
            return .noAction
        }

        let withinActivationGrace = (now - lastAppActivationTime) < activationGraceWindow
        let withinContextGrace = (now - lastContextChangeTime) < contextChangeGraceWindow
        if (withinActivationGrace || withinContextGrace) && !(recentClick && clickLandedInElement) {
            isInEditableInput = false
            hasConfirmedTypingInSession = false
            lastTriggeredClickID = nil
            return .noAction
        }

        if isInEditableInput && isSameElementAsActive {
            return .noAction
        }

        isInEditableInput = true
        hasConfirmedTypingInSession = false
        if recentClick {
            lastTriggeredClickID = latestClickID
        }
        return .triggerSwitch
    }
}

/// Remembers the last used input source per app, website, or document with a size limit.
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
    /// Session-only manual overrides that take precedence over `.fixed` preset rules until the app exits
    /// or the user edits/removes the rule. Never persisted to disk.
    public private(set) var manualOverrides: [String: String] = [:]
    public private(set) var currentContextKey: String = ""
    public private(set) var hasInputInteractionInVisit: Bool = false
    public private(set) var hasManualSwitchInVisit: Bool = false
    public private(set) var isDirty: Bool = false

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
        }
        evictIfNeeded(&appEntries, maxCount: self.maxAppEntries)
        evictIfNeeded(&documentEntries, maxCount: self.maxDocumentEntries)
    }

    public static func isEphemeralDomainKey(_ key: String) -> Bool {
        key.hasPrefix("domain:")
    }

    public static func isDocumentKey(_ key: String) -> Bool {
        key.hasPrefix("doc:")
    }

    public static func isEphemeralDocumentKey(_ key: String) -> Bool {
        key.hasPrefix("doc-ephemeral:")
    }

    public static func isNewTabKey(_ key: String) -> Bool {
        key.hasPrefix("newtab:")
    }

    public func inputSourceID(for key: String) -> String? {
        if Self.isEphemeralDomainKey(key) {
            return domainEntries[key]?.inputSourceID
        }
        if Self.isEphemeralDocumentKey(key) {
            return ephemeralDocumentEntries[key]?.inputSourceID
        }
        if Self.isDocumentKey(key) {
            return documentEntries[key]?.inputSourceID
        }
        return appEntries[key]?.inputSourceID
    }

    public var lookupDictionary: [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(
            appEntries.count + domainEntries.count + documentEntries.count + ephemeralDocumentEntries.count
        )
        for (key, entry) in appEntries {
            result[key] = entry.inputSourceID
        }
        for (key, entry) in domainEntries {
            result[key] = entry.inputSourceID
        }
        for (key, entry) in documentEntries {
            result[key] = entry.inputSourceID
        }
        for (key, entry) in ephemeralDocumentEntries {
            result[key] = entry.inputSourceID
        }
        return result
    }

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
        if !effectiveSourceID.isEmpty {
            setValue(effectiveSourceID, forKey: currentContextKey)
        }
    }

    public mutating func leaveCurrentContext(currentSourceID: String?) {
        defer {
            hasInputInteractionInVisit = false
            hasManualSwitchInVisit = false
        }
        guard !currentContextKey.isEmpty,
              hasInputInteractionInVisit || hasManualSwitchInVisit,
              let currentSourceID,
              !currentSourceID.isEmpty else {
            return
        }
        if hasManualSwitchInVisit {
            manualOverrides[currentContextKey] = currentSourceID
        }
        setValue(currentSourceID, forKey: currentContextKey)
    }

    public mutating func clearManualOverride(forKey key: String) {
        manualOverrides.removeValue(forKey: key)
    }

    public mutating func clearNewTabManualOverride(browserBundleID: String) {
        manualOverrides.removeValue(forKey: RuleResolver.newTabContextKey(browserBundleID: browserBundleID))
    }

    public mutating func clearManualOverrides(forBundleID bundleID: String) {
        let appKey = RuleResolver.appContextKey(bundleIdentifier: bundleID)
        let domainPrefix = "domain:\(bundleID):"
        let newTabKey = RuleResolver.newTabContextKey(browserBundleID: bundleID)
        manualOverrides.removeValue(forKey: appKey)
        manualOverrides.removeValue(forKey: newTabKey)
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
        let newTabKey = RuleResolver.newTabContextKey(browserBundleID: browserBundleID)
        domainEntries = domainEntries.filter { !$0.key.hasPrefix(prefix) }
        manualOverrides.removeValue(forKey: newTabKey)
        manualOverrides = manualOverrides.filter { !$0.key.hasPrefix(prefix) }
    }

    public mutating func pruneBrowserDomains(browserBundleID: String, activeHosts: Set<String>) {
        let normalizedHosts = Set(activeHosts.map { $0.lowercased() })
        let prefix = "domain:\(browserBundleID):"
        domainEntries = domainEntries.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let host = String(key.dropFirst(prefix.count))
            return normalizedHosts.contains(host)
        }
        manualOverrides = manualOverrides.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let host = String(key.dropFirst(prefix.count))
            return normalizedHosts.contains(host)
        }
    }

    public func hasEphemeralDomains(for browserBundleID: String) -> Bool {
        let prefix = "domain:\(browserBundleID):"
        return domainEntries.keys.contains { $0.hasPrefix(prefix) }
    }

    public mutating func clearEphemeralDocuments(appTag: String) {
        let prefix = "doc-ephemeral:\(appTag):"
        ephemeralDocumentEntries = ephemeralDocumentEntries.filter { !$0.key.hasPrefix(prefix) }
    }

    public mutating func removeMemory(forKey key: String) {
        manualOverrides.removeValue(forKey: key)
        if Self.isEphemeralDomainKey(key) {
            domainEntries.removeValue(forKey: key)
        } else if Self.isEphemeralDocumentKey(key) {
            ephemeralDocumentEntries.removeValue(forKey: key)
        } else if Self.isDocumentKey(key) {
            if documentEntries.removeValue(forKey: key) != nil {
                isDirty = true
            }
        } else {
            if appEntries.removeValue(forKey: key) != nil {
                isDirty = true
            }
        }
    }

    public func exportPersistedAppMemory() -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(appEntries.count + documentEntries.count)
        for (key, entry) in appEntries {
            result[key] = entry.inputSourceID
        }
        for (key, entry) in documentEntries {
            result[key] = entry.inputSourceID
        }
        return result
    }

    public mutating func markPersisted() {
        isDirty = false
    }

    private mutating func setValue(_ sourceID: String, forKey key: String) {
        // New-tab contexts are never stored in long-lived or ephemeral memory; only manualOverrides may hold them temporarily.
        guard !Self.isNewTabKey(key) else { return }
        accessCounter &+= 1
        if Self.isEphemeralDomainKey(key) {
            domainEntries[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: accessCounter)
            evictIfNeeded(&domainEntries, maxCount: maxEphemeralDomainEntries)
        } else if Self.isEphemeralDocumentKey(key) {
            ephemeralDocumentEntries[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: accessCounter)
            evictIfNeeded(&ephemeralDocumentEntries, maxCount: maxEphemeralDocumentEntries)
        } else if Self.isDocumentKey(key) {
            let previous = documentEntries[key]?.inputSourceID
            documentEntries[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: accessCounter)
            let evicted = evictIfNeeded(&documentEntries, maxCount: maxDocumentEntries)
            if previous != sourceID || evicted {
                isDirty = true
            }
        } else {
            let previous = appEntries[key]?.inputSourceID
            appEntries[key] = MemoryEntry(inputSourceID: sourceID, lastUsedOrder: accessCounter)
            let evicted = evictIfNeeded(&appEntries, maxCount: maxAppEntries)
            if previous != sourceID || evicted {
                isDirty = true
            }
        }
    }

    @discardableResult
    private func evictIfNeeded(_ dict: inout [String: MemoryEntry], maxCount: Int) -> Bool {
        guard dict.count > maxCount else { return false }
        let sorted = dict.sorted { $0.value.lastUsedOrder < $1.value.lastUsedOrder }
        let overflow = dict.count - maxCount
        for idx in 0..<overflow {
            dict.removeValue(forKey: sorted[idx].key)
        }
        return true
    }
}

public enum InputSourceSwitchPolicy {
    /// Only bounce through an ASCII flush layout when switching from one IME to a different IME.
    /// Switching from any non-IME keyboard layout (ABC, Spanish - ISO, French, etc.) to an IME
    /// must never perform an intermediate ASCII flush bounce.
    public static func shouldUseIMEFlushBounce(
        previousIsIME: Bool,
        targetIsIME: Bool,
        useIMEWorkaround: Bool,
        hasFlushLayout: Bool,
        targetIsFlushLayout: Bool
    ) -> Bool {
        useIMEWorkaround && previousIsIME && targetIsIME && hasFlushLayout && !targetIsFlushLayout
    }

    /// Distinguishes genuine programmatic transitions from manual switches occurring
    /// inside the suppression window by requiring the active source ID to match the expected target.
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
    /// Clamps third-party status-window expansion around a hardware notch so extreme overlays
    /// can never crush usable left/right wing space to zero.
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
        let screenWidth = max(0, screenMaxX - screenMinX)
        let maxDelta = screenWidth * max(0, maxExpansionFraction)

        let rawLeftAvail = max(0, baseMinX - (screenMinX + safetyMargin))
        let rawRightAvail = max(0, (screenMaxX - safetyMargin) - baseMaxX)
        let effectiveMinLeft = min(max(0, minWingSpace), rawLeftAvail)
        let effectiveMinRight = min(max(0, minWingSpace), rawRightAvail)

        let minAllowedLeftEdge = max(screenMinX + safetyMargin + effectiveMinLeft, baseMinX - maxDelta)
        let maxAllowedRightEdge = min(screenMaxX - safetyMargin - effectiveMinRight, baseMaxX + maxDelta)

        let clampedMinX = max(minAllowedLeftEdge, min(baseMinX, candidateMinX))
        let clampedMaxX = min(maxAllowedRightEdge, max(baseMaxX, candidateMaxX))
        return (clampedMinX, clampedMaxX)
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
        maxTimeoutsInWindow: Int = 3,
        cooldownSeconds: TimeInterval = 60,
        backoffDelays: [TimeInterval] = [0.5, 2.0]
    ) {
        self.windowSeconds = windowSeconds
        self.maxTimeoutsInWindow = max(1, maxTimeoutsInWindow)
        self.cooldownSeconds = max(0, cooldownSeconds)
        self.backoffDelays = backoffDelays.isEmpty ? [0.5] : backoffDelays
    }

    public mutating func recordTimeout(now: TimeInterval) -> EventTapTimeoutAction {
        recentTimeouts.removeAll { now - $0 > windowSeconds }
        recentTimeouts.append(now)

        if recentTimeouts.count >= maxTimeoutsInWindow {
            circuitOpenUntil = now + cooldownSeconds
            recentTimeouts.removeAll()
            return .tripCircuit(cooldownSeconds: cooldownSeconds)
        }

        let delay = backoffDelays[min(recentTimeouts.count - 1, backoffDelays.count - 1)]
        return .reenableAfter(delaySeconds: delay)
    }

    public func isCircuitOpen(now: TimeInterval) -> Bool {
        now < circuitOpenUntil
    }

    public mutating func reset() {
        recentTimeouts.removeAll()
        circuitOpenUntil = -.infinity
    }
}
