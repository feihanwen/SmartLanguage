import Foundation
import LangFlowCore
import Testing

private struct GuardrailDetectionEntry: TimestampedDetectionEntry, Equatable, Sendable {
    let value: String
    let timestamp: Date
}

@Suite("Guardrail: BoundedContextMemory LRU & Dirty Flag")
struct GuardrailBoundedContextMemoryTests {
    @Test("Independent LRU caps refresh recency across all four buckets")
    func independentLRUCapsAndRecencyRefresh() {
        var memory = BoundedContextMemory(
            maxAppEntries: 2,
            maxEphemeralDomainEntries: 2,
            maxDocumentEntries: 2,
            maxEphemeralDocumentEntries: 2
        )

        // App bucket: touch app:1 so app:2 becomes oldest and gets evicted
        memory.enterContext("app:1")
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext("app:2")
        memory.confirmInputInteraction(effectiveSourceID: "zh")
        memory.enterContext("app:1")
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext("app:3")
        memory.confirmInputInteraction(effectiveSourceID: "ja")

        #expect(memory.appEntries.count == 2)
        #expect(memory.inputSourceID(for: "app:1") == "en")
        #expect(memory.inputSourceID(for: "app:2") == nil)
        #expect(memory.inputSourceID(for: "app:3") == "ja")

        // Domain bucket: refresh d1 before inserting d3
        let d1 = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "one.com")
        let d2 = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "two.com")
        let d3 = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "three.com")
        memory.enterContext(d1)
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext(d2)
        memory.confirmInputInteraction(effectiveSourceID: "zh")
        memory.enterContext(d1)
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext(d3)
        memory.confirmInputInteraction(effectiveSourceID: "ko")

        #expect(memory.domainEntries.count == 2)
        #expect(memory.inputSourceID(for: d1) == "en")
        #expect(memory.inputSourceID(for: d2) == nil)
        #expect(memory.inputSourceID(for: d3) == "ko")

        // Document bucket: refresh doc:1 before inserting doc:3
        let doc1 = "doc:word:file:///a.docx"
        let doc2 = "doc:word:file:///b.docx"
        let doc3 = "doc:word:file:///c.docx"
        memory.enterContext(doc1)
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext(doc2)
        memory.confirmInputInteraction(effectiveSourceID: "zh")
        memory.enterContext(doc1)
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext(doc3)
        memory.confirmInputInteraction(effectiveSourceID: "fr")

        #expect(memory.documentEntries.count == 2)
        #expect(memory.inputSourceID(for: doc1) == "en")
        #expect(memory.inputSourceID(for: doc2) == nil)
        #expect(memory.inputSourceID(for: doc3) == "fr")

        // Ephemeral document bucket: refresh e1 before inserting e3
        let e1 = "doc-ephemeral:word:1:document1"
        let e2 = "doc-ephemeral:word:1:document2"
        let e3 = "doc-ephemeral:word:1:document3"
        memory.enterContext(e1)
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext(e2)
        memory.confirmInputInteraction(effectiveSourceID: "zh")
        memory.enterContext(e1)
        memory.confirmInputInteraction(effectiveSourceID: "en")
        memory.enterContext(e3)
        memory.confirmInputInteraction(effectiveSourceID: "ja")

        #expect(memory.ephemeralDocumentEntries.count == 2)
        #expect(memory.inputSourceID(for: e1) == "en")
        #expect(memory.inputSourceID(for: e2) == nil)
        #expect(memory.inputSourceID(for: e3) == "ja")

        // Lookup dictionary matches every bucket entry exactly
        let lookup = memory.lookupDictionary
        let allExpectedKeys = ["app:1", "app:3", d1, d3, doc1, doc3, e1, e3]
        #expect(lookup.count == allExpectedKeys.count)
        for key in allExpectedKeys {
            #expect(lookup[key] == memory.inputSourceID(for: key))
        }
    }

    @Test("isDirty stays false for idempotent writes and ephemeral/newtab keys")
    func dirtyFlagAndExportIsolation() {
        var memory = BoundedContextMemory(
            persistedAppEntries: [
                "app:com.apple.Notes": "zh",
                "doc:google:document:PERSISTED1": "en"
            ],
            maxAppEntries: 10,
            maxEphemeralDomainEntries: 10,
            maxDocumentEntries: 10,
            maxEphemeralDocumentEntries: 10
        )
        #expect(!memory.isDirty)

        // Writing same value to existing app:/doc: keys without eviction does NOT dirty memory
        memory.enterContext("app:com.apple.Notes")
        memory.confirmInputInteraction(effectiveSourceID: "zh")
        #expect(!memory.isDirty)

        memory.enterContext("doc:google:document:PERSISTED1")
        memory.confirmInputInteraction(effectiveSourceID: "en")
        #expect(!memory.isDirty)

        // Ephemeral domain, ephemeral document, and newtab never dirty and never export
        let domainKey = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "example.com")
        let ephDocKey = "doc-ephemeral:word:99:document1"
        let newTabKey = RuleResolver.newTabContextKey(browserBundleID: "com.google.Chrome")

        memory.enterContext(domainKey)
        memory.recordManualSwitch(sourceID: "ja")
        memory.enterContext(ephDocKey)
        memory.recordManualSwitch(sourceID: "ko")
        memory.enterContext(newTabKey)
        memory.recordManualSwitch(sourceID: "fr")

        #expect(!memory.isDirty)
        let exported = memory.exportPersistedAppMemory()
        #expect(exported.count == 2)
        #expect(exported["app:com.apple.Notes"] == "zh")
        #expect(exported["doc:google:document:PERSISTED1"] == "en")
        #expect(exported[domainKey] == nil)
        #expect(exported[ephDocKey] == nil)
        #expect(exported[newTabKey] == nil)

        // Changing a persisted key DOES mark isDirty
        memory.enterContext("app:com.apple.Notes")
        memory.recordManualSwitch(sourceID: "en")
        #expect(memory.isDirty)
        memory.markPersisted()
        #expect(!memory.isDirty)
    }
}

@Suite("Guardrail: RuleResolver Priority Matrix & URLRuleMatcher Edge Cases")
struct GuardrailRuleResolverAndURLTests {
    @Test("Full priority chain matches strict specification order")
    func fullPriorityMatrix() {
        let browserID = "com.google.Chrome"
        let url = "https://docs.google.com/document/d/PRIORITY_DOC_1234/edit"
        let urlRule = URLRule(pattern: "docs.google.com", matchMode: .domain, strategy: .fixed(inputSourceID: "url-fixed"))
        let urlRememberRule = URLRule(pattern: "docs.google.com", matchMode: .domain, strategy: .rememberLast)
        let doc = DocumentURLParser.parse(urlString: url, browserBundleID: browserID, windowTitle: "Priority Doc")!
        let urlKey = RuleResolver.urlContextKey(ruleID: urlRule.id)
        let appKey = RuleResolver.appContextKey(bundleIdentifier: browserID)

        let baseConfig = AppConfig(
            appRules: [AppRule(bundleIdentifier: browserID, appName: "Chrome", strategy: .fixed(inputSourceID: "app-fixed"))],
            urlRules: [urlRule],
            fallbackStrategy: .fixed(inputSourceID: "fallback-fixed"),
            browserRulesEnabled: true,
            browserNewTabStrategy: .fixed(inputSourceID: "newtab-fixed"),
            uiContentAutoDetectEnabled: true
        )

        let fullContext = SwitchContext(
            bundleIdentifier: browserID,
            urlString: url,
            isSupportedBrowser: true,
            documentIdentity: doc,
            detectedDocumentInputSourceID: "doc-detect",
            detectedUIInputSourceID: "ui-detect"
        )
        let fullMemory: [String: String] = [
            doc.contextKey: "doc-mem",
            urlKey: "url-mem",
            appKey: "app-mem"
        ]
        let fullOverrides: [String: String] = [
            urlKey: "url-override",
            appKey: "app-override"
        ]

        // 1. Paused wins over everything
        let paused = RuleResolver.resolve(context: fullContext, config: baseConfig, memory: fullMemory, manualOverrides: fullOverrides, isPaused: true)
        #expect(paused.origin == .paused)
        #expect(paused.targetInputSourceID == nil)

        // 2. Browser new tab wins over app rule and fallback
        let newTabCtx = SwitchContext(bundleIdentifier: browserID, urlString: "chrome://newtab", isSupportedBrowser: true)
        let newTab = RuleResolver.resolve(context: newTabCtx, config: baseConfig, memory: fullMemory, isPaused: false)
        #expect(newTab.origin == .browserNewTab)
        #expect(newTab.targetInputSourceID == "newtab-fixed")

        // 3. Explicit ignore wins over manual overrides and detection
        let ignoreAppConfig = AppConfig(
            appRules: [AppRule(bundleIdentifier: browserID, appName: "Chrome", strategy: .ignore)],
            urlRules: [],
            fallbackStrategy: .fixed(inputSourceID: "fallback-fixed"),
            browserRulesEnabled: true,
            browserNewTabStrategy: .fixed(inputSourceID: "newtab-fixed")
        )
        let ignoredNewTab = RuleResolver.resolve(context: newTabCtx, config: ignoreAppConfig, memory: fullMemory, manualOverrides: fullOverrides, isPaused: false)
        #expect(ignoredNewTab.origin == .ignored)
        #expect(ignoredNewTab.targetInputSourceID == nil)

        // 4. Session manual override wins over fixed URL rule
        let urlOverrideDecision = RuleResolver.resolve(context: fullContext, config: baseConfig, memory: fullMemory, manualOverrides: fullOverrides, isPaused: false)
        #expect(urlOverrideDecision.origin == .manualOverride(urlKey))
        #expect(urlOverrideDecision.targetInputSourceID == "url-override")

        // 5. Fixed URL rule wins over fixed App rule and document memory/detection
        let urlFixedDecision = RuleResolver.resolve(context: fullContext, config: baseConfig, memory: fullMemory, manualOverrides: [:], isPaused: false)
        #expect(urlFixedDecision.origin == .urlRule(urlRule.id))
        #expect(urlFixedDecision.targetInputSourceID == "url-fixed")

        // 6. Fixed App rule wins when no URL rule matches
        let nonDocURLCtx = SwitchContext(bundleIdentifier: browserID, urlString: "https://example.org", isSupportedBrowser: true, detectedUIInputSourceID: "ui-detect")
        let appFixedDecision = RuleResolver.resolve(context: nonDocURLCtx, config: baseConfig, memory: fullMemory, manualOverrides: [:], isPaused: false)
        #expect(appFixedDecision.origin == .appRule(browserID))
        #expect(appFixedDecision.targetInputSourceID == "app-fixed")

        // 7. When URL rule is rememberLast: document memory > document auto-detect > rememberLast memory > UI detect
        let rememberConfig = AppConfig(
            appRules: [],
            urlRules: [urlRememberRule],
            fallbackStrategy: .fixed(inputSourceID: "fallback-fixed"),
            browserRulesEnabled: true,
            uiContentAutoDetectEnabled: true
        )
        let docMemDecision = RuleResolver.resolve(context: fullContext, config: rememberConfig, memory: fullMemory, isPaused: false)
        #expect(docMemDecision.origin == .documentMemory(doc.contextKey))
        #expect(docMemDecision.targetInputSourceID == "doc-mem")

        let docDetectDecision = RuleResolver.resolve(context: fullContext, config: rememberConfig, memory: [:], isPaused: false)
        #expect(docDetectDecision.origin == .documentAutoDetect(doc.contextKey))
        #expect(docDetectDecision.targetInputSourceID == "doc-detect")

        let noDocCtx = SwitchContext(
            bundleIdentifier: browserID,
            urlString: "https://docs.google.com/document/u/0/",
            isSupportedBrowser: true,
            documentIdentity: nil,
            detectedUIInputSourceID: "ui-detect"
        )
        let rememberKey = RuleResolver.urlContextKey(ruleID: urlRememberRule.id)
        let userMemDecision = RuleResolver.resolve(context: noDocCtx, config: rememberConfig, memory: [rememberKey: "user-mem"], isPaused: false)
        #expect(userMemDecision.origin == .urlRule(urlRememberRule.id))
        #expect(userMemDecision.targetInputSourceID == "user-mem")

        let uiDetectDecision = RuleResolver.resolve(context: noDocCtx, config: rememberConfig, memory: [:], isPaused: false)
        #expect(uiDetectDecision.origin == .uiContentAutoDetect(rememberKey))
        #expect(uiDetectDecision.targetInputSourceID == "ui-detect")

        // 8. Global fallback when nothing else matches
        let unknownCtx = SwitchContext(bundleIdentifier: "com.example.Unknown")
        let fallbackDecision = RuleResolver.resolve(context: unknownCtx, config: rememberConfig, memory: [:], isPaused: false)
        #expect(fallbackDecision.origin == .fallback)
        #expect(fallbackDecision.targetInputSourceID == "fallback-fixed")
    }

    @Test("URLRuleMatcher handles wildcards, ports, case, path boundaries, and specificity scoring")
    func urlMatcherEdgeCases() {
        let wildcard = URLRule(pattern: "*.github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en"))
        let localhostRule = URLRule(pattern: "localhost:8080", matchMode: .domain, strategy: .fixed(inputSourceID: "zh"))
        let docsPath = URLRule(pattern: "docs.google.com/document", matchMode: .domain, strategy: .fixed(inputSourceID: "ja"))
        let prefixWithScheme = URLRule(pattern: "https://example.com/app", matchMode: .prefix, strategy: .fixed(inputSourceID: "fr"))
        let prefixNoScheme = URLRule(pattern: "example.com/app", matchMode: .prefix, strategy: .fixed(inputSourceID: "de"))
        let containsRule = URLRule(pattern: "example.com", matchMode: .contains, strategy: .fixed(inputSourceID: "es"))
        let emptyRule = URLRule(pattern: "   ", matchMode: .domain, strategy: .fixed(inputSourceID: "it"))
        let disabledRule = URLRule(pattern: "DOCS.GOOGLE.COM/DOCUMENT", matchMode: .domain, strategy: .fixed(inputSourceID: "ru"), isEnabled: false)

        let rules = [emptyRule, disabledRule, containsRule, prefixWithScheme, docsPath, localhostRule, wildcard]

        // Wildcard matches apex and subdomains with uppercase scheme/host and port
        #expect(URLRuleMatcher.match(urlString: "HTTPS://GITHUB.COM:443/apple/swift", rules: rules)?.id == wildcard.id)
        #expect(URLRuleMatcher.match(urlString: "https://api.github.com/repos", rules: rules)?.id == wildcard.id)
        #expect(URLRuleMatcher.match(urlString: "https://mygithub.com/repos", rules: rules) == nil)

        // Port normalization on localhost & regular hosts
        #expect(URLRuleMatcher.match(urlString: "http://localhost:8080/dashboard", rules: rules)?.id == localhostRule.id)
        #expect(URLRuleMatcher.extractHost(from: "HTTPS://EXAMPLE.COM:443/path") == "example.com")

        // Path boundary safety: /document must NOT match /document2
        #expect(URLRuleMatcher.match(urlString: "https://docs.google.com/document", rules: rules)?.id == docsPath.id)
        #expect(URLRuleMatcher.match(urlString: "https://docs.google.com/document/d/123", rules: rules)?.id == docsPath.id)
        #expect(URLRuleMatcher.match(urlString: "https://docs.google.com/document2/d/123", rules: rules) == nil)

        // Prefix beats contains; scheme-stripped prefix also matches
        #expect(URLRuleMatcher.match(urlString: "https://example.com/app/settings", rules: rules)?.id == prefixWithScheme.id)
        #expect(URLRuleMatcher.match(urlString: "http://example.com/app/settings", rules: [containsRule, prefixNoScheme])?.id == prefixNoScheme.id)
        #expect(URLRuleMatcher.match(urlString: "https://example.com/other", rules: rules)?.id == containsRule.id)
    }
}

@Suite("Guardrail: Zero-Interference Focus State Machine & Key Classifier")
struct GuardrailFocusAndKeyClassifierTests {
    @Test("Outside click preserves focused session when focusedEditableInput is true, resets otherwise")
    func outsideClickBehavior() {
        var sm = InputFocusStateMachine()
        _ = sm.appActivated(bundleID: "com.apple.Notes", now: 1.0)
        #expect(sm.mouseClicked(
            clickID: 1,
            now: 2.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: false
        ) == .triggerSwitch)
        #expect(sm.isInEditableInput)

        // Click outside while focus remains in editable element preserves session
        #expect(sm.mouseClicked(
            clickID: 2,
            now: 2.5,
            hitEditableInput: false,
            focusedEditableInput: true,
            clickInsideFocusedElement: false,
            isSameElementAsActive: false
        ) == .noAction)
        #expect(sm.isInEditableInput)

        // Click outside when focus is NOT editable resets session
        #expect(sm.mouseClicked(
            clickID: 3,
            now: 3.0,
            hitEditableInput: false,
            focusedEditableInput: false,
            clickInsideFocusedElement: false,
            isSameElementAsActive: false
        ) == .noAction)
        #expect(!sm.isInEditableInput)
        #expect(!sm.hasConfirmedTypingInSession)
    }

    @Test("Grace window boundaries for activation (0.45s) and context change (1.2s)")
    func graceWindowBoundaries() {
        var sm = InputFocusStateMachine()
        _ = sm.appActivated(bundleID: "com.apple.Notes", now: 10.0)

        // Inside activationGraceWindow (0.45s)
        #expect(sm.axFocusChanged(
            now: 10.44,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        ) == .noAction)

        // Outside activationGraceWindow (avoid exact decimal 10.45 - 10.0 == 0.4499999999999993 in IEEE 754)
        #expect(sm.axFocusChanged(
            now: 10.46,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        ) == .triggerSwitch)

        // Inside contextChangeGraceWindow (1.2s)
        _ = sm.browserContextChanged(now: 20.0)
        #expect(sm.axFocusChanged(
            now: 21.19,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        ) == .noAction)

        // Outside contextChangeGraceWindow (avoid exact decimal 21.20 - 20.0 == 1.1999999999999993 in IEEE 754)
        #expect(sm.axFocusChanged(
            now: 21.21,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        ) == .triggerSwitch)
    }

    @Test("typingKeyPressed covers passThrough, markSessionWithoutSwitch, and interceptAndSwitch")
    func typingKeyPressedTransitions() {
        var sm = InputFocusStateMachine()
        #expect(sm.typingKeyPressed(isTypingTarget: false, needsLanguageSwitch: true) == .passThrough)
        #expect(!sm.isInEditableInput)
        #expect(!sm.hasConfirmedTypingInSession)

        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: false) == .markSessionWithoutSwitch)
        #expect(sm.isInEditableInput)
        #expect(sm.hasConfirmedTypingInSession)
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .passThrough)

        sm.resetSession()
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .interceptAndSwitch)
        #expect(sm.isInEditableInput)
        #expect(sm.hasConfirmedTypingInSession)
    }

    @Test("Comprehensive printable vs non-printable key code classification")
    func keyCodeMatrix() {
        let nonPrintableCodes: [UInt16] = [
            49, // Space
            36, // Return
            76, // Numpad Enter
            48, // Tab
            53, // Escape
            51, // Delete
            117, // Forward Delete
            123, 124, 125, 126, // Arrows
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 // F1..F12
        ]
        for code in nonPrintableCodes {
            #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: code, hasCommandControlOrOption: false), "Key code \(code) should be non-printable")
        }

        let printableCodes: [UInt16] = [
            0, 11, 8, 2, 14, 45, 46, // Letters
            18, 19, 29,              // Digits
            43, 47, 44, 50,          // Punctuation
            65, 67, 69, 75, 78, 82, 91, 92 // Numpad
        ]
        for code in printableCodes {
            #expect(InputElementClassifier.isPrintableTypingKey(keyCode: code, hasCommandControlOrOption: false), "Key code \(code) should be printable")
            #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: code, hasCommandControlOrOption: true), "Modified key code \(code) must pass through")
        }
    }
}

@Suite("Guardrail: Persistence & Legacy Compatibility")
struct GuardrailPersistenceTests {
    @Test("Round-trips AppConfig across all 5 NotchHUDStyle cases and ignores unknown keys")
    func fullConfigRoundTripAndUnknownKeys() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = RuleStore(configURL: configURL)

        for style in NotchHUDStyle.allCases {
            let config = AppConfig(
                version: AppConfig.currentVersion,
                appLanguage: .zhHans,
                appRules: [
                    AppRule(bundleIdentifier: "com.apple.Terminal", appName: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", strategy: .fixed(inputSourceID: "com.apple.keylayout.ABC"), isEnabled: true)
                ],
                urlRules: [
                    URLRule(pattern: "github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "com.apple.keylayout.ABC"), isEnabled: true)
                ],
                fallbackStrategy: .rememberLast,
                browserRulesEnabled: true,
                browserNewTabStrategy: .fixed(inputSourceID: "com.apple.keylayout.ABC"),
                uiContentAutoDetectEnabled: true,
                hasCompletedOnboarding: true,
                cjkWorkaroundEnabled: true,
                menuBarStyle: .dynamicBadge,
                typingKeyTriggerEnabled: true,
                hideSystemCursorIndicator: true,
                hideNativeMenuBarInputIndicator: true,
                notchHUD: NotchHUDSettings(
                    isEnabled: true,
                    style: style,
                    side: .both,
                    size: .standard,
                    glowEffect: .bottomSweep,
                    customSourceColors: ["com.apple.keylayout.ABC": "#5AC8FA"],
                    isPersistent: true
                ),
                floatingIndicator: FloatingIndicatorSettings(isEnabled: true, corner: .bottomRight, opacity: 0.75),
                peekShortcut: PeekShortcutSettings(isEnabled: true, keyCode: 37, modifiers: [.control, .option]),
                documentLanguage: DocumentLanguageSettings(
                    perDocumentMemoryEnabled: true,
                    autoDetectEnabled: true,
                    bilingualThreshold: 0.72,
                    minEffectiveUnits: 20.0,
                    enableWord: true,
                    enablePowerPoint: false,
                    enableGoogleDocs: true,
                    languageInputSourceOverrides: ["zh": "com.apple.inputmethod.SCIM.ITABC"]
                )
            )
            #expect(store.save(config))
            #expect(store.load() == config)
        }

        // Unknown JSON fields do not break decoding
        let futureJSON = """
        {
          "version": 2,
          "futureExperimentalFlag": true,
          "futureNestedObject": { "a": 1, "b": "two" },
          "appRules": [],
          "urlRules": []
        }
        """
        try Data(futureJSON.utf8).write(to: configURL)
        #expect(store.load().version == 2)

        // Empty (0-byte) config.json and memory.json fall back safely
        try Data().write(to: configURL)
        try Data().write(to: store.memoryURL)
        #expect(store.load() == .default)
        #expect(store.loadMemory().isEmpty)
    }
}

@Suite("Guardrail: DetectionCacheStorage Concurrency & Eviction")
struct GuardrailDetectionCacheStorageTests {
    @MainActor
    @Test("Multiple concurrent waiters receive completion result or nil on cancellation/invalidation")
    func multipleConcurrentWaiters() async {
        let storage = DetectionCacheStorage<GuardrailDetectionEntry>(maxEntries: 16)

        // 1. Completion wakes all 3 waiters with the result
        let keyComplete = "doc:multi:complete"
        let token1 = storage.allocateToken()
        storage.startTask(for: keyComplete, token: token1, task: Task {})
        let w1 = Task { @MainActor in await storage.awaitIfInFlight(for: keyComplete, timeoutMs: 2000) }
        let w2 = Task { @MainActor in await storage.awaitIfInFlight(for: keyComplete, timeoutMs: 2000) }
        let w3 = Task { @MainActor in await storage.awaitIfInFlight(for: keyComplete, timeoutMs: 2000) }
        try? await Task.sleep(for: .milliseconds(20))

        let entry = GuardrailDetectionEntry(value: "done", timestamp: Date())
        #expect(storage.complete(for: keyComplete, token: token1, result: entry))
        #expect(await w1.value == entry)
        #expect(await w2.value == entry)
        #expect(await w3.value == entry)

        // 2. Cancellation/invalidation wakes target waiters with nil while leaving another key untouched
        let keyCancel = "doc:multi:cancel"
        let keyOther = "doc:multi:other"
        let tokenCancel = storage.allocateToken()
        let tokenOther = storage.allocateToken()
        storage.startTask(for: keyCancel, token: tokenCancel, task: Task {})
        storage.startTask(for: keyOther, token: tokenOther, task: Task {})

        let c1 = Task { @MainActor in await storage.awaitIfInFlight(for: keyCancel, timeoutMs: 2000) }
        let c2 = Task { @MainActor in await storage.awaitIfInFlight(for: keyCancel, timeoutMs: 2000) }
        let otherWaiter = Task { @MainActor in await storage.awaitIfInFlight(for: keyOther, timeoutMs: 2000) }
        try? await Task.sleep(for: .milliseconds(20))

        storage.finishCancelled(for: keyCancel, token: tokenCancel)
        #expect(await c1.value == nil)
        #expect(await c2.value == nil)
        #expect(storage.isInFlight(for: keyOther))

        // Invalidating an in-flight key wakes its waiter with nil too
        let keyInvalidate = "doc:multi:invalidate"
        let tokenInv = storage.allocateToken()
        storage.startTask(for: keyInvalidate, token: tokenInv, task: Task {})
        let invWaiter = Task { @MainActor in await storage.awaitIfInFlight(for: keyInvalidate, timeoutMs: 2000) }
        try? await Task.sleep(for: .milliseconds(20))
        storage.invalidate(for: keyInvalidate)
        #expect(await invWaiter.value == nil)
        #expect(storage.isInFlight(for: keyOther))

        let otherEntry = GuardrailDetectionEntry(value: "still-ok", timestamp: Date())
        #expect(storage.complete(for: keyOther, token: tokenOther, result: otherEntry))
        #expect(await otherWaiter.value == otherEntry)
    }

    @MainActor
    @Test("Evicts strictly the oldest entries when maxEntries is exceeded")
    func evictsOldestEntries() {
        let storage = DetectionCacheStorage<GuardrailDetectionEntry>(maxEntries: 16)
        let base = Date(timeIntervalSince1970: 1_000_000)

        for i in 0..<20 {
            let key = "doc:evict:\(i)"
            let token = storage.allocateToken()
            storage.startTask(for: key, token: token, task: Task {})
            let entry = GuardrailDetectionEntry(value: "v\(i)", timestamp: base.addingTimeInterval(Double(i)))
            #expect(storage.complete(for: key, token: token, result: entry))
        }

        #expect(storage.entries.count == 16)
        for i in 0..<4 {
            #expect(storage.cachedResult(for: "doc:evict:\(i)") == nil)
        }
        for i in 4..<20 {
            #expect(storage.cachedResult(for: "doc:evict:\(i)")?.value == "v\(i)")
        }
    }
}

@Suite("Guardrail: DocumentLanguageAnalyzer, BadgeFormatter & NotchColorPalette Edge Cases")
struct GuardrailAnalyzerAndFormattingTests {
    @Test("Strips URL/email noise, detects ko/ru/th/he scripts, and clamps thresholds")
    func analyzerScriptsNoiseAndClamping() {
        // Noise stripped so dominant Chinese is still recognized
        let noisyChinese = "请查看文档 https://example.com/very/long/path/with/english/tokens 和邮箱 support@example.org 12345。我们正在进行系统性能优化和内存占用评估测试。"
        if case .detected(let code, _, _) = DocumentLanguageAnalyzer.analyze(text: noisyChinese) {
            #expect(code == "zh")
        } else {
            Issue.record("Expected zh after stripping URL/email noise")
        }

        let korean = "안녕하세요. 오늘은 새로운 소프트웨어 아키텍처와 성능 최적화 계획에 대해 자세히 설명하겠습니다."
        if case .detected(let code, _, _) = DocumentLanguageAnalyzer.analyze(text: korean) {
            #expect(code == "ko")
        } else {
            Issue.record("Expected ko detection")
        }

        let russian = "Привет мир, это тестовый документ для проверки автоматического определения языка текста в приложении."
        if case .detected(let code, _, _) = DocumentLanguageAnalyzer.analyze(text: russian) {
            #expect(code == "ru")
        } else {
            Issue.record("Expected ru detection")
        }

        let thai = "สวัสดีครับ นี่คือเอกสารทดสอบสำหรับการตรวจจับภาษาอัตโนมัติในระบบปฏิบัติการ"
        if case .detected(let code, _, _) = DocumentLanguageAnalyzer.analyze(text: thai) {
            #expect(code == "th")
        } else {
            Issue.record("Expected th detection")
        }

        let hebrew = "שלום עולם זהו מסמך בדיקה לזיהוי שפה אוטומטי במערכת ההפעלה החדשה שלנו"
        if case .detected(let code, _, _) = DocumentLanguageAnalyzer.analyze(text: hebrew) {
            #expect(code == "he")
        } else {
            Issue.record("Expected he detection")
        }

        // Threshold clamping: ~58% EN vs ~42% ZH -> with threshold 0.10 (clamped to 0.55) it detects;
        // with threshold 0.99 (clamped to 0.90) it returns bilingualAmbiguous.
        let slightlyEnHeavy = "我们今天讨论核心架构设计。\nToday we discuss core architecture design performance reliability and optimization workflows."
        if case .detected(let lowCode, let ratio, _) = DocumentLanguageAnalyzer.analyze(text: slightlyEnHeavy, threshold: 0.10) {
            #expect(ratio >= 0.55)
            #expect(lowCode == "en" || lowCode == "zh")
        } else {
            Issue.record("Expected clamped 0.55 threshold to detect dominant language")
        }
        if case .bilingualAmbiguous = DocumentLanguageAnalyzer.analyze(text: slightlyEnHeavy, threshold: 0.99) {
            // Expected
        } else {
            Issue.record("Expected clamped 0.90 threshold to treat mixed text as bilingualAmbiguous")
        }
    }

    @Test("BadgeFormatter handles third-party Chinese IMEs and Traditional Chinese")
    func badgeFormatterChineseIMEs() {
        #expect(BadgeFormatter.shortBadge(id: "com.sogou.inputmethod.sogou.pinyin", localizedName: "搜狗拼音", languages: []) == "中")
        #expect(BadgeFormatter.shortBadge(id: "com.tencent.inputmethod.wetype.pinyin", localizedName: "微信输入法", languages: []) == "中")
        #expect(BadgeFormatter.shortBadge(id: "com.baidu.inputmethod.BaiduIM.pinyin", localizedName: "百度输入法", languages: []) == "中")
        #expect(BadgeFormatter.shortBadge(id: "com.tencent.inputmethod.QQInput.pinyin", localizedName: "QQ拼音", languages: []) == "中")
        #expect(BadgeFormatter.shortBadge(id: "im.rime.inputmethod.Squirrel.Rime", localizedName: "鼠须管", languages: ["zh-Hans"]) == "鼠")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.TCIM.Zhuyin", localizedName: "注音", languages: ["zh-Hant"]) == "繁")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.TCIM.Cangjie", localizedName: "倉頡", languages: []) == "繁")
    }

    @Test("NotchColorPalette clamps RGB and derives valid secondary color for custom hex")
    func notchColorPaletteClampingAndSecondary() {
        #expect(NotchColorPalette.hexString(r: -0.5, g: 0.5, b: 1.8) == "#0080FF")
        let en = InputSourceDescriptor(id: "com.apple.keylayout.ABC", localizedName: "ABC", languages: ["en"])
        let secondary = NotchColorPalette.secondaryHex(for: en, customColors: [en.id: "#FFFFFF"])
        #expect(NotchColorPalette.normalizeHex(secondary) == secondary)
        if let rgb = NotchColorPalette.rgbComponents(fromHex: secondary) {
            #expect(rgb.r >= 0 && rgb.r <= 1)
            #expect(rgb.g >= 0 && rgb.g <= 1)
            #expect(rgb.b >= 0 && rgb.b <= 1)
        } else {
            Issue.record("Expected valid RGB components for derived secondary hex \(secondary)")
        }
    }
}
