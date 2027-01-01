import CoreGraphics
import Foundation
import LangFlowCore
import Testing

@Suite("URLRuleMatcher")
struct URLRuleMatcherTests {
    @Test("Extracts clean host")
    func extractHost() {
        #expect(URLRuleMatcher.extractHost(from: "https://www.github.com/apple/swift") == "github.com")
        #expect(URLRuleMatcher.extractHost(from: "https://gist.github.com/abc?tab=1") == "gist.github.com")
        #expect(URLRuleMatcher.extractHost(from: "http://localhost:3000/home") == "localhost")
        #expect(URLRuleMatcher.extractHost(from: "docs.google.com/spreadsheets") == "docs.google.com")
        #expect(URLRuleMatcher.extractHost(from: "") == nil)
        #expect(URLRuleMatcher.extractHost(from: "   ") == nil)
    }

    @Test("Matches domain and subdomains without superstring false positives")
    func domainAndSubdomainMatching() {
        let github = URLRule(pattern: "github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en"))
        let rules = [github]

        #expect(URLRuleMatcher.match(urlString: "https://github.com/user/repo", rules: rules)?.id == github.id)
        #expect(URLRuleMatcher.match(urlString: "https://gist.github.com/123", rules: rules)?.id == github.id)
        #expect(URLRuleMatcher.match(urlString: "HTTPS://WWW.GITHUB.COM/", rules: rules)?.id == github.id)
        #expect(URLRuleMatcher.match(urlString: "https://mygithub.com/test", rules: rules) == nil)
    }

    @Test("Prioritizes most specific domain and path")
    func domainNormalizationAndPathSpecificity() {
        let parent = URLRule(pattern: "google.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en"))
        let sheets = URLRule(pattern: "https://docs.google.com/spreadsheets/", matchMode: .domain, strategy: .fixed(inputSourceID: "zh"))
        let docs = URLRule(pattern: "docs.google.com", matchMode: .domain, strategy: .fixed(inputSourceID: "ja"))
        let rules = [parent, sheets, docs]

        #expect(URLRuleMatcher.match(urlString: "https://docs.google.com/spreadsheets/d/123", rules: rules)?.id == sheets.id)
        #expect(URLRuleMatcher.match(urlString: "https://docs.google.com/document/d/456", rules: rules)?.id == docs.id)
        #expect(URLRuleMatcher.match(urlString: "https://www.google.com/search?q=swift", rules: rules)?.id == parent.id)
    }

    @Test("Supports prefix, contains, and skips disabled rules")
    func prefixContainsAndDisabledRules() {
        let disabled = URLRule(pattern: "zhihu.com", matchMode: .domain, strategy: .fixed(inputSourceID: "zh"), isEnabled: false)
        let prefix = URLRule(pattern: "https://internal.corp/zh", matchMode: .prefix, strategy: .fixed(inputSourceID: "zh"))
        let contains = URLRule(pattern: "zhihu", matchMode: .contains, strategy: .fixed(inputSourceID: "zh"))
        let rules = [disabled, prefix, contains]

        #expect(URLRuleMatcher.match(urlString: "https://internal.corp/zh/docs", rules: rules)?.id == prefix.id)
        #expect(URLRuleMatcher.match(urlString: "https://www.zhihu.com/question/1", rules: rules)?.id == contains.id)
    }
}

@Suite("RuleResolver")
struct RuleResolverTests {
    @Test("Paused overrides all rules")
    func pausedOverridesEverything() {
        let config = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.apple.Terminal", appName: "Terminal", strategy: .fixed(inputSourceID: "en"))],
            urlRules: [URLRule(pattern: "github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en"))],
            fallbackStrategy: .fixed(inputSourceID: "zh")
        )
        let ctx = SwitchContext(bundleIdentifier: "com.apple.Terminal", urlString: "https://github.com", isSupportedBrowser: true)
        let decision = RuleResolver.resolve(context: ctx, config: config, memory: [:], isPaused: true)

        #expect(decision.targetInputSourceID == nil)
        #expect(decision.origin == .paused)
    }

    @Test("URL rule overrides app rule and miss falls back to app rule")
    func browserURLOverridesAppRuleAndMissFallsBackToAppRule() {
        let zhRule = URLRule(pattern: "zhihu.com", matchMode: .domain, strategy: .fixed(inputSourceID: "zh"))
        let config = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.google.Chrome", appName: "Chrome", strategy: .fixed(inputSourceID: "en"))],
            urlRules: [zhRule],
            fallbackStrategy: .keepCurrent,
            browserRulesEnabled: true
        )

        let zhCtx = SwitchContext(bundleIdentifier: "com.google.Chrome", urlString: "https://www.zhihu.com", isSupportedBrowser: true)
        let zhDecision = RuleResolver.resolve(context: zhCtx, config: config, memory: [:], isPaused: false)
        #expect(zhDecision.targetInputSourceID == "zh")
        #expect(zhDecision.origin == .urlRule(zhRule.id))

        let otherCtx = SwitchContext(bundleIdentifier: "com.google.Chrome", urlString: "https://example.com", isSupportedBrowser: true)
        let otherDecision = RuleResolver.resolve(context: otherCtx, config: config, memory: [:], isPaused: false)
        #expect(otherDecision.targetInputSourceID == "en")
        #expect(otherDecision.origin == .appRule("com.google.Chrome"))
    }

    @Test("Applies keepCurrent, fixed, and rememberLast fallbacks")
    func fallbackStrategies() {
        let ctx = SwitchContext(bundleIdentifier: "com.unknown.app")

        let keep = RuleResolver.resolve(context: ctx, config: AppConfig(fallbackStrategy: .keepCurrent), memory: [:], isPaused: false)
        #expect(keep.targetInputSourceID == nil)
        #expect(keep.origin == .fallback)

        let fixed = RuleResolver.resolve(context: ctx, config: AppConfig(fallbackStrategy: .fixed(inputSourceID: "en")), memory: [:], isPaused: false)
        #expect(fixed.targetInputSourceID == "en")

        var memory: [String: String] = [:]
        let rememberEmpty = RuleResolver.resolve(context: ctx, config: AppConfig(fallbackStrategy: .rememberLast), memory: memory, isPaused: false)
        #expect(rememberEmpty.targetInputSourceID == nil)

        RuleResolver.recordManualSelection(inputSourceID: "fr", contextKey: rememberEmpty.contextKey, memory: &memory)
        let rememberHit = RuleResolver.resolve(context: ctx, config: AppConfig(fallbackStrategy: .rememberLast), memory: memory, isPaused: false)
        #expect(rememberHit.targetInputSourceID == "fr")
    }

    @Test("Respects ignore strategy")
    func ignoreStrategy() {
        let config = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.game.app", appName: "Game", strategy: .ignore)],
            fallbackStrategy: .fixed(inputSourceID: "en")
        )
        let decision = RuleResolver.resolve(context: SwitchContext(bundleIdentifier: "com.game.app"), config: config, memory: [:], isPaused: false)
        #expect(decision.targetInputSourceID == nil)
        #expect(decision.origin == .ignored)
    }
}

@Suite("BadgeFormatter")
struct BadgeFormatterTests {
    @Test("Formats badges for all major macOS languages and scripts")
    func allMajorMacOSLanguages() {
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.ABC", localizedName: "ABC", languages: ["en"]) == "EN")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.SCIM.ITABC", localizedName: "Pinyin - Simplified", languages: ["zh-Hans"]) == "中")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.TCIM.Zhuyin", localizedName: "Zhuyin", languages: ["zh-Hant"]) == "繁")
        #expect(BadgeFormatter.shortBadge(id: "im.rime.inputmethod.Squirrel.Rime", localizedName: "鼠须管", languages: ["zh-Hans"]) == "鼠")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", localizedName: "Hiragana", languages: ["ja"]) == "あ")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese.Katakana", localizedName: "Katakana", languages: ["ja"]) == "ア")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.Korean.2SetKorean", localizedName: "2-Set Korean", languages: ["ko"]) == "한")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.French", localizedName: "French", languages: ["fr"]) == "FR")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.German", localizedName: "German", languages: ["de"]) == "DE")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.Spanish", localizedName: "Spanish", languages: ["es"]) == "ES")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.Russian", localizedName: "Russian", languages: ["ru"]) == "RU")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.Arabic", localizedName: "Arabic", languages: ["ar"]) == "AR")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.Hebrew", localizedName: "Hebrew", languages: ["he"]) == "HE")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.Thai", localizedName: "Thai", languages: ["th"]) == "TH")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.inputmethod.VietnameseIM.VietnameseSimpleTelex", localizedName: "Simple Telex", languages: ["vi"]) == "VI")
        #expect(BadgeFormatter.shortBadge(id: "com.apple.keylayout.Devanagari", localizedName: "Devanagari", languages: ["hi"]) == "HI")
        #expect(BadgeFormatter.shortBadge(id: "com.custom.layout", localizedName: "Custom", languages: []) == "CU")
    }
}

@Suite("RuleStore")
struct RuleStoreTests {
    @Test("Round-trips JSON config and recovers from corrupt files")
    func saveLoadRoundTripAndCorruptRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = RuleStore(configURL: configURL)

        #expect(store.load() == .default)

        let custom = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.microsoft.VSCode", appName: "VS Code", strategy: .fixed(inputSourceID: "com.apple.keylayout.ABC"))],
            urlRules: [URLRule(pattern: "github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "com.apple.keylayout.ABC"))],
            fallbackStrategy: .rememberLast,
            browserRulesEnabled: true,
            cjkWorkaroundEnabled: false,
            menuBarStyle: .minimalIcon
        )
        #expect(store.save(custom))
        #expect(store.load() == custom)

        try Data("not valid json {{{".utf8).write(to: configURL)
        #expect(store.load() == .default)
    }

    @Test("Decodes legacy config JSON containing removed hudSettings key")
    func decodesLegacyConfigWithHUDSettings() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let legacyJSON = """
        {
          "version": 1,
          "appRules": [
            {
              "bundleIdentifier": "com.apple.Terminal",
              "appName": "Terminal",
              "isEnabled": true,
              "strategy": {
                "type": "fixed",
                "inputSourceID": "com.apple.keylayout.ABC"
              }
            }
          ],
          "urlRules": [],
          "fallbackStrategy": { "type": "keepCurrent" },
          "browserRulesEnabled": true,
          "cjkWorkaroundEnabled": true,
          "menuBarStyle": "dynamicBadge",
          "hudSettings": {
            "duration": 0.8,
            "isEnabled": true,
            "showFullName": true
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: configURL)
        let loaded = RuleStore(configURL: configURL).load()
        #expect(loaded.appRules.count == 1)
        #expect(loaded.appRules[0].bundleIdentifier == "com.apple.Terminal")
        #expect(loaded.menuBarStyle == .dynamicBadge)
        #expect(loaded.browserRulesEnabled == true)
        #expect(loaded.fallbackStrategy == .keepCurrent)
        #expect(loaded.typingKeyTriggerEnabled == true)
        #expect(loaded.hideSystemCursorIndicator == true)
        #expect(loaded.version == AppConfig.currentVersion)
        #expect(loaded.notchHUD == NotchHUDSettings())
    }

    @Test("Default fallback strategy is rememberLast and memory.json round-trips with corrupt recovery")
    func defaultFallbackAndMemoryStoreRoundTrip() throws {
        #expect(AppConfig.default.fallbackStrategy == .rememberLast)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = RuleStore(configURL: configURL)
        #expect(store.loadMemory().isEmpty)

        let sampleMemory: [String: String] = [
            "app:com.apple.Notes": "com.apple.inputmethod.SCIM.ITABC",
            "app:com.apple.Terminal": "com.apple.keylayout.ABC"
        ]
        #expect(store.saveMemory(sampleMemory))
        #expect(store.loadMemory() == sampleMemory)

        try Data("broken-memory {{{".utf8).write(to: store.memoryURL)
        #expect(store.loadMemory().isEmpty)
    }

    @Test("Decodes config JSON with custom NotchHUDSettings")
    func decodesNotchHUDSettings() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = RuleStore(configURL: configURL)
        let custom = AppConfig(
            fallbackStrategy: .rememberLast,
            typingKeyTriggerEnabled: false,
            hideSystemCursorIndicator: false,
            notchHUD: NotchHUDSettings(
                isEnabled: true,
                side: .right,
                size: .compact,
                glowEffect: .both,
                customSourceColors: ["com.apple.keylayout.ABC": "#12ABEF"]
            )
        )
        #expect(store.save(custom))
        let loaded = store.load()
        #expect(loaded == custom)
    }

    @Test("NotchColorPalette defaults, custom overrides, and hex normalization")
    func notchColorPaletteTests() {
        let zh = InputSourceDescriptor(id: "com.apple.inputmethod.SCIM.ITABC", localizedName: "Pinyin", languages: ["zh-Hans"], isInputMode: true)
        let en = InputSourceDescriptor(id: "com.apple.keylayout.ABC", localizedName: "ABC", languages: ["en"])
        let ja = InputSourceDescriptor(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", localizedName: "Hiragana", languages: ["ja"], isInputMode: true)

        #expect(NotchColorPalette.defaultHex(for: zh) == "#FF9F0A")
        #expect(NotchColorPalette.defaultHex(for: en) == "#5AC8FA")
        #expect(NotchColorPalette.defaultHex(for: ja) == "#FF6B8A")
        #expect(NotchColorPalette.normalizeHex("ff00aa") == "#FF00AA")
        #expect(NotchColorPalette.normalizeHex("#123456") == "#123456")
        #expect(NotchColorPalette.normalizeHex("invalid") == nil)
        #expect(NotchColorPalette.resolvedHex(for: en, customColors: [en.id: "00ff88"]) == "#00FF88")
        #expect(NotchColorPalette.resolvedHex(for: zh, customColors: [zh.id: "bad"]) == "#FF9F0A")
        #expect(NotchColorPalette.hexString(r: 1.0, g: 0.0, b: 0.5) == "#FF0080")
    }
}

@Suite("InputElementClassifier")
struct InputElementClassifierTests {
    @Test("Accepts standard single-line and combo input fields")
    func acceptsDirectInputFields() {
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextField")))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXSearchField")))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXComboBox")))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextField", subrole: "AXSearchField")))
    }

    @Test("Accepts AXTextArea by default while rejecting explicitly disabled or read-only text areas")
    func textAreaClassification() {
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea", isEditable: true)))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea", isValueSettable: true)))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea", isSelectedTextSettable: true)))
        // Terminal.app / WeChat / Electron style: minimal attributes exposed
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea", hasInsertionPointLineNumber: true)))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea")))
        // Explicitly read-only or disabled must still be rejected
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea", isEditable: false, isValueSettable: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextArea", isEnabled: false)))
    }

    @Test("Rejects password fields, disabled inputs, and non-input controls")
    func rejectsPasswordsDisabledAndStaticElements() {
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextField", subrole: "AXSecureTextField")))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXTextField", isEnabled: false)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXStaticText", isEditable: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXButton")))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXWindow")))
    }

    @Test("Handles contenteditable generic containers and text-input role descriptions")
    func contentEditableContainers() {
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup", isEditable: true)))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup", isValueSettable: true, isSelectedTextSettable: true, hasSelectedTextRange: true)))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup", roleDescription: "text entry area")))
        #expect(InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup", roleDescription: "文本框")))
        // Chrome/Blink false-positive regression: read-only AXGroup with AXValue settable + AXSelectedTextRange but AXSelectedText NOT settable
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup", isValueSettable: true, hasSelectedTextRange: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXList", isEditable: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXList", isValueSettable: true, isSelectedTextSettable: true, hasSelectedTextRange: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXWebArea", isEditable: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXWebArea", isValueSettable: true, isSelectedTextSettable: true, hasSelectedTextRange: true)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup", isEditable: false)))
        #expect(!InputElementClassifier.isEditableInput(AXElementAttributes(role: "AXGroup")))
    }

    @Test("I-Beam fallback allows opaque editor surfaces and blocks browsers, webpages, and non-input controls")
    func iBeamFallbackRules() {
        #expect(InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: nil, focusedRole: nil))
        #expect(InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXWindow", focusedRole: "AXWindow"))
        #expect(InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXUnknown", focusedRole: nil))
        // Browsers and web areas must never use I-Beam fallback (prevents USACO / article reading false triggers)
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXWindow", focusedRole: "AXWindow", isSupportedBrowser: true))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXGroup", focusedRole: "AXGroup", isSupportedBrowser: true))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: nil, focusedRole: "AXWebArea"))
        // Generic containers like AXGroup are no longer eligible even outside browsers
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXGroup", focusedRole: "AXGroup"))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXStaticText", focusedRole: "AXWebArea"))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXButton", focusedRole: nil))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXTitleBar", focusedRole: nil))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXToolbar", focusedRole: nil))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXTab", focusedRole: nil))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXLink", focusedRole: nil))
        #expect(!InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: "AXGroup", focusedRole: "AXStaticText"))
    }
}

@Suite("InputFocusStateMachine")
struct InputFocusStateMachineTests {
    @Test("App activation alone never switches input source")
    func appActivationDoesNotSwitch() {
        var sm = InputFocusStateMachine()
        #expect(sm.appActivated(bundleID: "com.google.antigravity", now: 10.0) == .noAction)
    }

    @Test("Cmd+Tab focus restoration within grace window is suppressed")
    func cmdTabRestorationSuppressed() {
        var sm = InputFocusStateMachine()
        #expect(sm.appActivated(bundleID: "com.google.antigravity", now: 10.0) == .noAction)
        #expect(sm.axFocusChanged(
            now: 10.10,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        ) == .noAction)
    }

    @Test("Clicking inactive app title bar does not switch")
    func titleBarClickDoesNotSwitch() {
        var sm = InputFocusStateMachine()
        sm.recordMouseClick(now: 10.00)
        #expect(sm.appActivated(bundleID: "com.google.GeminiMacOS", now: 10.02) == .noAction)
        #expect(sm.axFocusChanged(
            now: 10.08,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: 1
        ) == .noAction)
        #expect(sm.mouseClicked(
            clickID: 1,
            now: 10.09,
            hitEditableInput: false,
            focusedEditableInput: true,
            clickInsideFocusedElement: false,
            isSameElementAsActive: false
        ) == .noAction)
    }

    @Test("Direct click into inactive app input triggers once without duplicate")
    func directClickIntoInactiveAppTriggersOnce() {
        var sm = InputFocusStateMachine()
        sm.recordMouseClick(now: 20.00)
        #expect(sm.appActivated(bundleID: "com.google.antigravity", now: 20.01) == .noAction)

        // AX focus arrives first inside grace window with click confirmed inside element
        #expect(sm.axFocusChanged(
            now: 20.04,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: true,
            latestClickID: 5
        ) == .triggerSwitch)

        // Mouse settle check for same clickID must not trigger a second switch
        #expect(sm.mouseClicked(
            clickID: 5,
            now: 20.07,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: true
        ) == .noAction)
    }

    @Test("Repeated clicks in same input preserve manual switch until blur and re-focus")
    func sameElementRespectsManualSwitchUntilRefocus() {
        var sm = InputFocusStateMachine()
        #expect(sm.appActivated(bundleID: "com.google.antigravity", now: 10.0) == .noAction)

        // First click inside already-focused input box triggers switch
        #expect(sm.mouseClicked(
            clickID: 1,
            now: 11.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: false
        ) == .triggerSwitch)

        // Subsequent click in the same input box must NOT override manual language switch
        #expect(sm.mouseClicked(
            clickID: 2,
            now: 14.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: true
        ) == .noAction)

        // Blur (click non-input / leave focus)
        #expect(sm.axFocusChanged(
            now: 15.0,
            isEditableInput: false,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: 3
        ) == .noAction)

        // Re-focus triggers again
        #expect(sm.mouseClicked(
            clickID: 4,
            now: 16.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: false
        ) == .triggerSwitch)
    }

    @Test("Keyboard focus shortcut after grace window triggers switch")
    func keyboardShortcutFocusTriggers() {
        var sm = InputFocusStateMachine()
        #expect(sm.appActivated(bundleID: "com.google.Chrome", now: 30.0) == .noAction)
        #expect(sm.axFocusChanged(
            now: 31.0,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        ) == .triggerSwitch)
    }

    @Test("Browser context change resets session without switching until next input focus")
    func browserContextChangeResetsSession() {
        var sm = InputFocusStateMachine()
        #expect(sm.appActivated(bundleID: "com.google.Chrome", now: 10.0) == .noAction)
        #expect(sm.mouseClicked(
            clickID: 1,
            now: 11.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: false
        ) == .triggerSwitch)

        #expect(sm.browserContextChanged() == .noAction)

        #expect(sm.mouseClicked(
            clickID: 2,
            now: 12.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: true
        ) == .triggerSwitch)
    }
}

@Suite("ScreenCoordinateConverter & BrowserURLNormalizer")
struct CoordinateAndURLNormalizerTests {
    @Test("Converts Cocoa global coordinates to Quartz across multi-monitor layouts")
    func cocoaToQuartzConversion() {
        // Single display (1440x900)
        #expect(ScreenCoordinateConverter.cocoaToQuartz(point: CGPoint(x: 200, y: 700), primaryScreenHeight: 900) == CGPoint(x: 200, y: 200))
        // Secondary display placed above primary (Cocoa y > 900 -> negative Quartz y)
        #expect(ScreenCoordinateConverter.cocoaToQuartz(point: CGPoint(x: 300, y: 1200), primaryScreenHeight: 900) == CGPoint(x: 300, y: -300))
        // Secondary display placed to the right and below primary (Cocoa y < 0 -> Quartz y > 900)
        #expect(ScreenCoordinateConverter.cocoaToQuartz(point: CGPoint(x: 1900, y: -150), primaryScreenHeight: 900) == CGPoint(x: 1900, y: 1050))
    }

    @Test("Normalizes valid URLs and bare hosts while rejecting search text and empty strings")
    func urlNormalization() {
        #expect(BrowserURLNormalizer.normalizeCandidateURL("https://github.com/apple/swift") == "https://github.com/apple/swift")
        #expect(BrowserURLNormalizer.normalizeCandidateURL("  github.com/apple/swift  ") == "github.com/apple/swift")
        #expect(BrowserURLNormalizer.normalizeCandidateURL("localhost:3000/dashboard") == "localhost:3000/dashboard")
        #expect(BrowserURLNormalizer.normalizeCandidateURL("hello world") == nil)
        #expect(BrowserURLNormalizer.normalizeCandidateURL("   ") == nil)
        #expect(BrowserURLNormalizer.normalizeCandidateURL("about:blank") == nil)
        #expect(BrowserURLNormalizer.normalizeCandidateURL("javascript:void(0)") == nil)
        #expect(BrowserURLNormalizer.normalizeCandidateURL("file:///Users/test/index.html") == nil)
    }
}

@Suite("KeyboardTrigger & EphemeralDomainMemory")
struct KeyboardTriggerAndMemoryTests {
    @Test("Classifies printable typing keys vs shortcuts and navigation keys")
    func printableTypingKeyClassification() {
        // Letters, digits, punctuation (with or without Shift)
        #expect(InputElementClassifier.isPrintableTypingKey(keyCode: 0, hasCommandControlOrOption: false))   // A
        #expect(InputElementClassifier.isPrintableTypingKey(keyCode: 45, hasCommandControlOrOption: false))  // N
        #expect(InputElementClassifier.isPrintableTypingKey(keyCode: 18, hasCommandControlOrOption: false))  // 1
        #expect(InputElementClassifier.isPrintableTypingKey(keyCode: 43, hasCommandControlOrOption: false))  // ,
        #expect(InputElementClassifier.isPrintableTypingKey(keyCode: 82, hasCommandControlOrOption: false))  // Numpad 0

        // Shortcuts with Cmd / Ctrl / Opt must pass through
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 8, hasCommandControlOrOption: true))   // Cmd+C
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 13, hasCommandControlOrOption: true))  // Cmd+W

        // Navigation, whitespace, control, function keys must pass through
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 49, hasCommandControlOrOption: false)) // Space
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 36, hasCommandControlOrOption: false)) // Return
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 48, hasCommandControlOrOption: false)) // Tab
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 53, hasCommandControlOrOption: false)) // Esc
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 51, hasCommandControlOrOption: false)) // Delete
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 123, hasCommandControlOrOption: false)) // Left arrow
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 126, hasCommandControlOrOption: false)) // Up arrow
        #expect(!InputElementClassifier.isPrintableTypingKey(keyCode: 122, hasCommandControlOrOption: false)) // F1
    }

    @Test("Allows keyboard trigger on editable inputs and opaque non-browser canvases while blocking passwords and webpage reading")
    func keyboardTypingTargetRules() {
        #expect(InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXTextArea"), isSupportedBrowser: false))
        #expect(InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXTextField"), isSupportedBrowser: true))
        #expect(InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXGroup", isEditable: true), isSupportedBrowser: true))

        // Passwords & disabled/read-only blocked everywhere
        #expect(!InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXTextField", subrole: "AXSecureTextField"), isSupportedBrowser: false))
        #expect(!InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXTextArea", isEditable: false), isSupportedBrowser: false))
        #expect(!InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXTextArea", isEnabled: false), isSupportedBrowser: true))

        // Webpage reading (YouTube / Vimium shortcuts) blocked
        #expect(!InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXWebArea"), isSupportedBrowser: true))
        #expect(!InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXStaticText"), isSupportedBrowser: true))
        #expect(!InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: nil, isSupportedBrowser: true))

        // Non-browser opaque GPU canvas allowed (e.g. Zed / Ghostty)
        #expect(InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXWindow"), isSupportedBrowser: false))
        #expect(InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: AXElementAttributes(role: "AXUnknown"), isSupportedBrowser: false))
        #expect(InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: nil, isSupportedBrowser: false))
    }

    @Test("State machine handles first-keystroke trigger, same-language fast path, and respects mid-typing manual switch")
    func typingKeyStateMachineFlow() {
        var sm = InputFocusStateMachine()
        #expect(sm.appActivated(bundleID: "com.tencent.xinWeChat", now: 1.0) == .noAction)

        // First printable key when language differs -> interceptAndSwitch
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .interceptAndSwitch)
        // Follow-up keys -> passThrough
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .passThrough)

        // New app activation where language already matches -> markSessionWithoutSwitch (0ms)
        #expect(sm.appActivated(bundleID: "com.apple.Terminal", now: 5.0) == .noAction)
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: false) == .markSessionWithoutSwitch)
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .passThrough)

        // After clicking an input box, typing passes through without double triggering
        #expect(sm.appActivated(bundleID: "com.apple.Notes", now: 9.0) == .noAction)
        #expect(sm.mouseClicked(
            clickID: 1,
            now: 9.5,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: false
        ) == .triggerSwitch)
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .passThrough)

        // Browser tab change resets session so next direct typing triggers again
        #expect(sm.browserContextChanged() == .noAction)
        #expect(sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true) == .interceptAndSwitch)
    }

    @Test("BoundedContextMemory prevents read-only pollution, enforces LRU caps, and prunes closed browser domains")
    func boundedMemoryAntiPollutionAndPruning() {
        var mem = BoundedContextMemory(maxAppEntries: 3, maxEphemeralDomainEntries: 2)

        // 1. Typing without manual switch records on leave
        mem.enterContext("app:com.apple.Notes")
        mem.confirmInputInteraction(effectiveSourceID: "zh")
        mem.leaveCurrentContext(currentSourceID: "zh")
        #expect(mem.inputSourceID(for: "app:com.apple.Notes") == "zh")
        #expect(mem.isDirty)
        mem.markPersisted()

        // 2. Read-only visit must NOT overwrite existing memory
        mem.enterContext("app:com.apple.Notes")
        mem.leaveCurrentContext(currentSourceID: "en")
        #expect(mem.inputSourceID(for: "app:com.apple.Notes") == "zh")
        #expect(!mem.isDirty)

        // 3. Manual switch immediately updates memory
        mem.enterContext("app:com.apple.Notes")
        mem.recordManualSwitch(sourceID: "fr")
        #expect(mem.inputSourceID(for: "app:com.apple.Notes") == "fr")

        // 4. App LRU cap (max 3) evicts least recently used
        mem.enterContext("app:a"); mem.recordManualSwitch(sourceID: "en")
        mem.enterContext("app:b"); mem.recordManualSwitch(sourceID: "en")
        mem.enterContext("app:c"); mem.recordManualSwitch(sourceID: "en")
        #expect(mem.appEntries.count == 3)
        #expect(mem.inputSourceID(for: "app:com.apple.Notes") == nil)

        // 5. Ephemeral domain LRU cap (max 2) & excluded from persisted export
        let k1 = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "a.com")
        let k2 = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "b.com")
        let k3 = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "c.com")
        mem.enterContext(k1); mem.recordManualSwitch(sourceID: "zh")
        mem.enterContext(k2); mem.recordManualSwitch(sourceID: "en")
        mem.enterContext(k3); mem.recordManualSwitch(sourceID: "ja")
        #expect(mem.domainEntries.count == 2)
        #expect(mem.inputSourceID(for: k1) == nil)
        #expect(mem.inputSourceID(for: k2) == "en")
        #expect(mem.inputSourceID(for: k3) == "ja")
        #expect(mem.exportPersistedAppMemory().keys.allSatisfy { !$0.hasPrefix("domain:") })

        // 6. Prune closed domains keeps only still-open hosts
        mem.pruneBrowserDomains(browserBundleID: "com.google.Chrome", activeHosts: ["b.com"])
        #expect(mem.inputSourceID(for: k2) == "en")
        #expect(mem.inputSourceID(for: k3) == nil)

        // 7. Browser termination clears all domains for that browser
        mem.clearBrowserDomains(browserBundleID: "com.google.Chrome")
        #expect(!mem.hasEphemeralDomains(for: "com.google.Chrome"))
    }

    @Test("RuleResolver respects priority with ephemeral domain memory")
    func ruleResolverEphemeralDomainPriority() {
        let explicitURL = URLRule(pattern: "github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en"))
        let chromeKey = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "zhihu.com")
        let memory = [chromeKey: "zh"]

        // Fallback rememberLast -> uses ephemeral domain memory when no URL/app rule
        let defaultConfig = AppConfig(urlRules: [explicitURL], fallbackStrategy: .rememberLast, browserRulesEnabled: true)
        let zhihuCtx = SwitchContext(bundleIdentifier: "com.google.Chrome", urlString: "https://www.zhihu.com/question/1", isSupportedBrowser: true)
        let zhihuDecision = RuleResolver.resolve(context: zhihuCtx, config: defaultConfig, memory: memory, isPaused: false)
        #expect(zhihuDecision.contextKey == chromeKey)
        #expect(zhihuDecision.targetInputSourceID == "zh")

        // Explicit URL rule still overrides ephemeral domain memory
        let ghCtx = SwitchContext(bundleIdentifier: "com.google.Chrome", urlString: "https://github.com/apple/swift", isSupportedBrowser: true)
        let ghDecision = RuleResolver.resolve(context: ghCtx, config: defaultConfig, memory: memory, isPaused: false)
        #expect(ghDecision.targetInputSourceID == "en")
        #expect(ghDecision.origin == .urlRule(explicitURL.id))

        // Explicit fixed app rule overrides ephemeral domain memory for unconfigured sites
        let fixedChromeConfig = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.google.Chrome", appName: "Chrome", strategy: .fixed(inputSourceID: "en"))],
            urlRules: [explicitURL],
            fallbackStrategy: .rememberLast,
            browserRulesEnabled: true
        )
        let fixedDecision = RuleResolver.resolve(context: zhihuCtx, config: fixedChromeConfig, memory: memory, isPaused: false)
        #expect(fixedDecision.targetInputSourceID == "en")
        #expect(fixedDecision.origin == .appRule("com.google.Chrome"))
    }
}

@Suite("InputSourceSwitchPolicy")
struct InputSourceSwitchPolicyTests {
    @Test("Flush bounce only triggers for IME -> different IME transitions")
    func flushBouncePolicy() {
        // 2-language: ABC (layout) -> Pinyin (IME): NO bounce
        #expect(!InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: false,
            targetIsIME: true,
            useIMEWorkaround: true,
            hasFlushLayout: true,
            targetIsFlushLayout: false
        ))

        // 3-language: Spanish - ISO (layout) -> Pinyin (IME): NO bounce!
        #expect(!InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: false,
            targetIsIME: true,
            useIMEWorkaround: true,
            hasFlushLayout: true,
            targetIsFlushLayout: false
        ))

        // Layout -> Layout (Spanish -> ABC): NO bounce
        #expect(!InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: false,
            targetIsIME: false,
            useIMEWorkaround: true,
            hasFlushLayout: true,
            targetIsFlushLayout: true
        ))

        // IME -> Layout (Pinyin -> Spanish / ABC): NO bounce
        #expect(!InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: true,
            targetIsIME: false,
            useIMEWorkaround: true,
            hasFlushLayout: true,
            targetIsFlushLayout: false
        ))

        // IME -> different IME (Pinyin -> Hiragana) with workaround enabled: bounce
        #expect(InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: true,
            targetIsIME: true,
            useIMEWorkaround: true,
            hasFlushLayout: true,
            targetIsFlushLayout: false
        ))

        // IME -> different IME with workaround disabled: NO bounce
        #expect(!InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: true,
            targetIsIME: true,
            useIMEWorkaround: false,
            hasFlushLayout: true,
            targetIsFlushLayout: false
        ))

        // IME -> different IME without flush layout: NO bounce
        #expect(!InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: true,
            targetIsIME: true,
            useIMEWorkaround: true,
            hasFlushLayout: false,
            targetIsFlushLayout: false
        ))
    }

    @Test("Programmatic switch classification checks both suppression window and target ID")
    func programmaticClassification() {
        let now = Date(timeIntervalSince1970: 1000)
        let activeWindow = now.addingTimeInterval(0.20)
        let expiredWindow = now.addingTimeInterval(-0.05)

        // Exact expected target inside suppression window -> programmatic
        #expect(InputSourceSwitchPolicy.isProgrammaticChange(
            currentID: "com.apple.inputmethod.SCIM.ITABC",
            expectedTargetID: "com.apple.inputmethod.SCIM.ITABC",
            now: now,
            suppressionUntil: activeWindow
        ))

        // Different source inside suppression window (manual switch!) -> NOT programmatic
        #expect(!InputSourceSwitchPolicy.isProgrammaticChange(
            currentID: "com.apple.keylayout.Spanish-ISO",
            expectedTargetID: "com.apple.inputmethod.SCIM.ITABC",
            now: now,
            suppressionUntil: activeWindow
        ))

        // Matching target after suppression window expired -> NOT programmatic
        #expect(!InputSourceSwitchPolicy.isProgrammaticChange(
            currentID: "com.apple.inputmethod.SCIM.ITABC",
            expectedTargetID: "com.apple.inputmethod.SCIM.ITABC",
            now: now,
            suppressionUntil: expiredWindow
        ))

        // Nil expected target -> NOT programmatic
        #expect(!InputSourceSwitchPolicy.isProgrammaticChange(
            currentID: "com.apple.keylayout.ABC",
            expectedTargetID: nil,
            now: now,
            suppressionUntil: activeWindow
        ))
    }
}

@Suite("OptionA & B1/B2/B3 Models and Clamping")
struct OptionAAndEnhancementsTests {
    @Test("AppConfig defaults follow Option A with B1/B2/B3 opt-in off")
    func defaultConfigValues() {
        let def = AppConfig.default
        #expect(def.version == 2)
        #expect(def.hideSystemCursorIndicator == true)
        #expect(def.menuBarStyle == .minimalIcon)
        #expect(def.hideNativeMenuBarInputIndicator == false)
        #expect(def.notchHUD.isPersistent == false)
        #expect(def.floatingIndicator.isEnabled == false)
        #expect(def.floatingIndicator.corner == .topRight)
        #expect(def.peekShortcut.isEnabled == false)
        #expect(def.peekShortcut.keyCode == PeekShortcutSettings.defaultKeyCode)
        #expect(def.peekShortcut.modifiers == [.control, .option])
        #expect(def.peekShortcut.displayString == "⌃⌥L")
    }

    @Test("Round-trips B1/B2/B3 and hideNativeMenuBarInputIndicator with backwards-compatible legacy decode")
    func roundTripAndLegacyDecode() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = RuleStore(configURL: configURL)

        let custom = AppConfig(
            menuBarStyle: .dynamicBadge,
            hideNativeMenuBarInputIndicator: true,
            notchHUD: NotchHUDSettings(isEnabled: true, side: .left, size: .compact, glowEffect: .borderFlash, customSourceColors: [:], isPersistent: true),
            floatingIndicator: FloatingIndicatorSettings(isEnabled: true, corner: .bottomLeft, opacity: 0.72),
            peekShortcut: PeekShortcutSettings(isEnabled: true, keyCode: 40, modifiers: [.command, .shift])
        )
        #expect(store.save(custom))
        let loaded = store.load()
        #expect(loaded == custom)
        #expect(loaded.peekShortcut.displayString == "⇧⌘K")

        // Opacity clamping
        let clampedLow = FloatingIndicatorSettings(isEnabled: true, corner: .topLeft, opacity: 0.1)
        let clampedHigh = FloatingIndicatorSettings(isEnabled: true, corner: .topRight, opacity: 1.5)
        #expect(clampedLow.opacity == 0.4)
        #expect(clampedHigh.opacity == 1.0)

        // Legacy JSON lacking all newly added keys
        let legacyJSON = """
        {
          "version": 1,
          "appRules": [],
          "urlRules": [],
          "fallbackStrategy": { "type": "rememberLast" },
          "browserRulesEnabled": true,
          "cjkWorkaroundEnabled": true
        }
        """
        try Data(legacyJSON.utf8).write(to: configURL)
        let legacyLoaded = store.load()
        #expect(legacyLoaded.menuBarStyle == .minimalIcon)
        #expect(legacyLoaded.hideNativeMenuBarInputIndicator == false)
        #expect(legacyLoaded.notchHUD.isPersistent == false)
        #expect(legacyLoaded.floatingIndicator.isEnabled == false)
        #expect(legacyLoaded.peekShortcut.isEnabled == false)
    }

    @Test("Migrates v1 hideSystemCursorIndicator to v2 based on Notch HUD state while preserving v2 overrides")
    func migratesCursorIndicatorV1ToV2() throws {
        let decoder = JSONDecoder()

        let v1NotchOn = """
        {
          "version": 1,
          "hideSystemCursorIndicator": false,
          "notchHUD": { "isEnabled": true }
        }
        """
        let migratedOn = try decoder.decode(AppConfig.self, from: Data(v1NotchOn.utf8))
        #expect(migratedOn.version == 2)
        #expect(migratedOn.hideSystemCursorIndicator == true)

        let v1NotchOff = """
        {
          "version": 1,
          "hideSystemCursorIndicator": false,
          "notchHUD": { "isEnabled": false }
        }
        """
        let migratedOff = try decoder.decode(AppConfig.self, from: Data(v1NotchOff.utf8))
        #expect(migratedOff.version == 2)
        #expect(migratedOff.hideSystemCursorIndicator == false)

        let v2ExplicitOff = """
        {
          "version": 2,
          "hideSystemCursorIndicator": false,
          "notchHUD": { "isEnabled": true }
        }
        """
        let keptOff = try decoder.decode(AppConfig.self, from: Data(v2ExplicitOff.utf8))
        #expect(keptOff.version == 2)
        #expect(keptOff.hideSystemCursorIndicator == false)
    }

    @Test("NotchAnchorClamper prevents extreme overlays from crushing wing space")
    func notchAnchorClamping() {
        // Screen 0..1440, notch base 620..820
        let normal = NotchAnchorClamper.clampOverlayExpansion(
            screenMinX: 0,
            screenMaxX: 1440,
            baseMinX: 620,
            baseMaxX: 820,
            candidateMinX: 590,
            candidateMaxX: 850
        )
        #expect(normal.minX == 590)
        #expect(normal.maxX == 850)

        // Extreme full-width overlay candidate 0..1440 -> clamped to max 18% of 1440 = 259.2 per side
        let extreme = NotchAnchorClamper.clampOverlayExpansion(
            screenMinX: 0,
            screenMaxX: 1440,
            baseMinX: 620,
            baseMaxX: 820,
            candidateMinX: 0,
            candidateMaxX: 1440
        )
        #expect(extreme.minX >= 620 - 1440 * 0.18 - 0.001)
        #expect(extreme.maxX <= 820 + 1440 * 0.18 + 0.001)
        #expect(extreme.minX >= 12 + 90)
        #expect(extreme.maxX <= 1440 - 12 - 90)

        // Narrow screen ensuring minWingSpace (90pt) is preserved
        let narrow = NotchAnchorClamper.clampOverlayExpansion(
            screenMinX: 0,
            screenMaxX: 600,
            baseMinX: 220,
            baseMaxX: 380,
            candidateMinX: 0,
            candidateMaxX: 600,
            safetyMargin: 12,
            minWingSpace: 90,
            maxExpansionFraction: 0.50
        )
        #expect(narrow.minX >= 102)
        #expect(narrow.maxX <= 498)

        // Candidate inside notch never shrinks the hardware notch bounds
        let inside = NotchAnchorClamper.clampOverlayExpansion(
            screenMinX: 0,
            screenMaxX: 1440,
            baseMinX: 620,
            baseMaxX: 820,
            candidateMinX: 650,
            candidateMaxX: 790
        )
        #expect(inside.minX == 620)
        #expect(inside.maxX == 820)
    }

    @Test("ShortcutKeyFormatter orders modifiers according to macOS convention")
    func shortcutKeyFormatting() {
        #expect(ShortcutKeyFormatter.format(keyCode: 37, modifiers: [.command, .shift, .option, .control]) == "⌃⌥⇧⌘L")
        #expect(ShortcutKeyFormatter.format(keyCode: 49, modifiers: [.control, .option]) == "⌃⌥Space")
        #expect(ShortcutKeyFormatter.format(keyCode: 122, modifiers: [.command]) == "⌘F1")
        #expect(ShortcutKeyFormatter.format(keyCode: 200, modifiers: [.option]) == "⌥Key(200)")
    }
}

@Suite("DocumentContext")
struct DocumentContextTests {
    @Test("Parses Google Docs, Slides, and Sheets URLs including multi-account /u/N/ paths")
    func googleDocURLParsing() {
        let docA = DocumentURLParser.parse(
            urlString: "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit?tab=t.0#heading=h.123",
            browserBundleID: "com.google.Chrome",
            windowTitle: "中文对照资料 - Google Docs - Google Chrome"
        )
        #expect(docA?.kind == .googleDocs)
        #expect(docA?.contextKey == "doc:google:document:1AbCdEfGhIjKlMnOpQrStUvWxYz")
        #expect(docA?.displayName == "中文对照资料")
        #expect(docA?.isEphemeral == false)
        #expect(docA?.rawDocumentID == "1AbCdEfGhIjKlMnOpQrStUvWxYz")

        // Same doc under /u/2/ and different query params produces identical contextKey
        let docASame = DocumentURLParser.parse(
            urlString: "https://docs.google.com/document/u/2/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/view?usp=sharing",
            browserBundleID: "com.apple.Safari",
            windowTitle: "中文对照资料 - Google 文档"
        )
        #expect(docASame?.contextKey == docA?.contextKey)
        #expect(docASame?.displayName == "中文对照资料")

        // Slides & Sheets
        let slide = DocumentURLParser.parse(
            urlString: "https://docs.google.com/presentation/d/9XyZ1234567890_ab/edit#slide=id.p",
            browserBundleID: "com.google.Chrome",
            windowTitle: "Q4 Review - Google Slides"
        )
        #expect(slide?.kind == .googleSlides)
        #expect(slide?.kind.supportsContentAutoDetection == true)
        #expect(slide?.contextKey == "doc:google:presentation:9XyZ1234567890_ab")
        #expect(slide?.displayName == "Q4 Review")

        let sheet = DocumentURLParser.parse(
            urlString: "https://docs.google.com/spreadsheets/u/0/d/7SheetID_abcdef123/edit#gid=0",
            browserBundleID: "com.google.Chrome",
            windowTitle: "Budget - Google Sheets"
        )
        #expect(sheet?.kind == .googleSheets)
        #expect(sheet?.kind.supportsContentAutoDetection == false)
        #expect(sheet?.contextKey == "doc:google:spreadsheets:7SheetID_abcdef123")
    }

    @Test("Rejects Google Docs homepages and non-document URLs")
    func googleDocURLRejection() {
        #expect(DocumentURLParser.parse(urlString: "https://docs.google.com/document/u/0/", browserBundleID: "com.google.Chrome") == nil)
        #expect(DocumentURLParser.parse(urlString: "https://docs.google.com/document/create", browserBundleID: "com.google.Chrome") == nil)
        #expect(DocumentURLParser.parse(urlString: "https://github.com/apple/swift", browserBundleID: "com.google.Chrome") == nil)
        #expect(DocumentURLParser.parse(urlString: "https://drive.google.com/drive/my-drive", browserBundleID: "com.google.Chrome") == nil)
    }

    @Test("Parses native Word and PowerPoint documents and ignores dialogs/sheets")
    func nativeDocumentParsing() {
        let savedWord = NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Word",
            axDocument: "file:///Users/alice/Documents/My%20Essay.docx",
            windowTitle: "My Essay.docx - Saved to my Mac - Microsoft Word",
            windowSubrole: "AXStandardWindow",
            pid: 1234
        )
        #expect(savedWord?.kind == .microsoftWord)
        #expect(savedWord?.isEphemeral == false)
        #expect(savedWord?.contextKey == "doc:word:file:///users/alice/documents/my essay.docx")
        #expect(savedWord?.displayName == "My Essay.docx")

        let cloudPPT = NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Powerpoint",
            axDocument: "https://d.docs.live.net/abc123/Deck.pptx?web=1",
            windowTitle: "Deck.pptx - PowerPoint",
            windowSubrole: "AXStandardWindow",
            pid: 5678
        )
        #expect(cloudPPT?.kind == .microsoftPowerPoint)
        #expect(cloudPPT?.isEphemeral == false)
        #expect(cloudPPT?.contextKey == "doc:ppt:https://d.docs.live.net/abc123/deck.pptx")

        let unsavedDoc = NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Word",
            axDocument: nil,
            windowTitle: "文稿1",
            windowSubrole: "AXStandardWindow",
            pid: 1234
        )
        #expect(unsavedDoc?.isEphemeral == true)
        #expect(unsavedDoc?.contextKey == "doc-ephemeral:word:1234:文稿1")

        let unsavedEN = NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Powerpoint",
            axDocument: nil,
            windowTitle: "Presentation2",
            windowSubrole: "AXStandardWindow",
            pid: 5678
        )
        #expect(unsavedEN?.isEphemeral == true)
        #expect(unsavedEN?.contextKey == "doc-ephemeral:ppt:5678:presentation2")

        // Dialogs & sheets must be rejected
        #expect(NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Word",
            axDocument: nil,
            windowTitle: "Save As",
            windowSubrole: "AXSheet",
            pid: 1234
        ) == nil)
        #expect(NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Powerpoint",
            axDocument: nil,
            windowTitle: "Print",
            windowSubrole: "AXDialog",
            pid: 5678
        ) == nil)
        // Unsupported app ignored
        #expect(NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.apple.TextEdit",
            axDocument: "file:///tmp/notes.txt",
            windowTitle: "notes.txt",
            windowSubrole: "AXStandardWindow",
            pid: 999
        ) == nil)
    }
}

@Suite("DocumentLanguageAnalyzer")
struct DocumentLanguageAnalyzerTests {
    @Test("Detects dominant Chinese text containing English technical acronyms")
    func chineseWithAcronyms() {
        let sample = """
        这是一个关于人工智能与机器学习的系统设计文档，主要介绍我们在后端 API 接口、数据库索引优化以及 CDN 缓存策略方面的最新进展。团队计划在下个季度完成全部模块的上线与性能压测。
        """
        let outcome = DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.70)
        guard case .detected(let code, let ratio, _) = outcome else {
            Issue.record("Expected detected zh, got \(outcome)")
            return
        }
        #expect(code == "zh")
        #expect(ratio >= 0.80)
    }

    @Test("Detects dominant English text")
    func englishEssay() {
        let sample = """
        This research paper examines the long-term economic impacts of renewable energy adoption across metropolitan regions in North America and Europe. Our empirical findings suggest that targeted infrastructure investments substantially accelerate grid decarbonization.
        """
        let outcome = DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.70)
        guard case .detected(let code, let ratio, _) = outcome else {
            Issue.record("Expected detected en, got \(outcome)")
            return
        }
        #expect(code == "en")
        #expect(ratio >= 0.90)
    }

    @Test("Classifies balanced Chinese-English bilingual text as ambiguous using normalized weights")
    func balancedBilingualNoSwitch() {
        let sample = """
        人工智能正在深刻改变现代软件开发流程。
        Artificial intelligence is transforming modern software development workflows.
        """
        let outcome = DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.70)
        guard case .bilingualAmbiguous(let breakdown) = outcome else {
            Issue.record("Expected bilingualAmbiguous, got \(outcome)")
            return
        }
        let zhRatio = breakdown["zh"] ?? 0
        let enRatio = breakdown["en"] ?? 0
        #expect(zhRatio > 0.35 && zhRatio < 0.65)
        #expect(enRatio > 0.35 && enRatio < 0.65)
    }

    @Test("Respects custom bilingual threshold boundaries")
    func customThresholdBoundary() {
        // ~72% Chinese (46 chars) vs ~28% English (10 words * 1.8 = 18 units) -> 46/64 = 71.9%
        let sample = """
        我们在本季度完成了核心架构升级、自动化测试覆盖率提升以及多语言用户界面优化，整体系统稳定性显著提高。
        Overall system performance and reliability improved significantly during this quarter.
        """
        let at65 = DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.65)
        if case .detected(let code, let ratio, _) = at65 {
            #expect(code == "zh")
            #expect(ratio > 0.65 && ratio < 0.85)
        } else {
            Issue.record("Expected detected zh at 0.65 threshold, got \(at65)")
        }

        let at85 = DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.85)
        guard case .bilingualAmbiguous = at85 else {
            Issue.record("Expected bilingualAmbiguous at 0.85 threshold, got \(at85)")
            return
        }
    }

    @Test("Distinguishes Japanese from Chinese")
    func japaneseDetection() {
        let sample = "これは日本語のドキュメントです。新しい機能について詳しく説明します。週末にチームでテストを実施する予定です。"
        let outcome = DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.70)
        guard case .detected(let code, _, _) = outcome else {
            Issue.record("Expected detected ja, got \(outcome)")
            return
        }
        #expect(code == "ja")
    }

    @Test("Detects Latin languages like Spanish and French via NaturalLanguage")
    func latinLanguageDetection() {
        let spanish = "Este documento presenta un análisis detallado de las estrategias de desarrollo sostenible y la implementación de nuevas tecnologías en el mercado internacional durante los próximos años."
        let esOutcome = DocumentLanguageAnalyzer.analyze(text: spanish, threshold: 0.70)
        guard case .detected(let esCode, _, _) = esOutcome else {
            Issue.record("Expected detected es, got \(esOutcome)")
            return
        }
        #expect(esCode == "es")

        let french = "Ce document présente une analyse approfondie des stratégies de développement durable et de la mise en œuvre de nouvelles technologies dans le marché européen au cours des prochaines années."
        let frOutcome = DocumentLanguageAnalyzer.analyze(text: french, threshold: 0.70)
        guard case .detected(let frCode, _, _) = frOutcome else {
            Issue.record("Expected detected fr, got \(frOutcome)")
            return
        }
        #expect(frCode == "fr")
    }

    @Test("Handles insufficient text and title-only fallback mode")
    func insufficientAndTitleOnly() {
        #expect(DocumentLanguageAnalyzer.analyze(text: "   12345  https://example.com ", threshold: 0.70) == .insufficientText)
        #expect(DocumentLanguageAnalyzer.analyze(text: "中文对照资料", threshold: 0.70, minUnits: 15.0, isTitleOnly: false) == .insufficientText)

        let titleOutcome = DocumentLanguageAnalyzer.analyze(text: "中文对照资料", threshold: 0.70, minUnits: 15.0, isTitleOnly: true)
        guard case .detected(let code, _, _) = titleOutcome else {
            Issue.record("Expected detected zh in titleOnly mode, got \(titleOutcome)")
            return
        }
        #expect(code == "zh")
    }

    @Test("LanguageInputSourceMapper prefers overrides and sensible defaults")
    func inputSourceMapping() {
        let sources = [
            InputSourceDescriptor(id: "com.apple.keylayout.ABC", localizedName: "ABC", languages: ["en"], isInputMode: false, sourceType: "TISTypeKeyboardLayout"),
            InputSourceDescriptor(id: "com.apple.inputmethod.SCIM.ITABC", localizedName: "简体拼音", languages: ["zh-Hans"], isInputMode: true, sourceType: "TISTypeKeyboardInputMode"),
            InputSourceDescriptor(id: "com.sogou.inputmethod.sogou.pinyin", localizedName: "搜狗拼音", languages: ["zh-Hans"], isInputMode: true, sourceType: "TISTypeKeyboardInputMode")
        ]

        #expect(LanguageInputSourceMapper.resolveInputSourceID(forLanguageCode: "en", availableSources: sources) == "com.apple.keylayout.ABC")
        #expect(LanguageInputSourceMapper.resolveInputSourceID(forLanguageCode: "zh", availableSources: sources) == "com.apple.inputmethod.SCIM.ITABC")
        #expect(LanguageInputSourceMapper.resolveInputSourceID(
            forLanguageCode: "zh",
            availableSources: sources,
            overrides: ["zh": "com.sogou.inputmethod.sogou.pinyin"]
        ) == "com.sogou.inputmethod.sogou.pinyin")
    }
}

@Suite("DocumentRuleAndMemory")
struct DocumentRuleAndMemoryTests {
    @Test("First open auto-detects, manual switch locks document memory, and two Google Docs remain independent")
    func perDocumentMemoryAndAutoDetectPrecedence() {
        let config = AppConfig(fallbackStrategy: .rememberLast, browserRulesEnabled: true)
        let zhDoc = DocumentURLParser.parse(
            urlString: "https://docs.google.com/document/d/ZH_DOC_12345678/edit",
            browserBundleID: "com.google.Chrome",
            windowTitle: "中文对照资料 - Google Docs"
        )!
        let enDoc = DocumentURLParser.parse(
            urlString: "https://docs.google.com/document/d/EN_DOC_87654321/edit",
            browserBundleID: "com.google.Chrome",
            windowTitle: "Homework Essay - Google Docs"
        )!

        var memory = BoundedContextMemory()

        // First open of zhDoc with auto-detection -> switches to zh
        let firstZh = RuleResolver.resolve(
            context: SwitchContext(
                bundleIdentifier: "com.google.Chrome",
                urlString: "https://docs.google.com/document/d/ZH_DOC_12345678/edit",
                isSupportedBrowser: true,
                documentIdentity: zhDoc,
                detectedDocumentInputSourceID: "zh"
            ),
            config: config,
            memory: memory.lookupDictionary,
            isPaused: false
        )
        #expect(firstZh.targetInputSourceID == "zh")
        #expect(firstZh.origin == .documentAutoDetect(zhDoc.contextKey))
        memory.enterContext(firstZh.contextKey)
        memory.confirmInputInteraction(effectiveSourceID: "zh")

        // First open of enDoc -> switches to en; user manually switches to zh for a note
        let firstEn = RuleResolver.resolve(
            context: SwitchContext(
                bundleIdentifier: "com.google.Chrome",
                urlString: "https://docs.google.com/document/d/EN_DOC_87654321/edit",
                isSupportedBrowser: true,
                documentIdentity: enDoc,
                detectedDocumentInputSourceID: "en"
            ),
            config: config,
            memory: memory.lookupDictionary,
            isPaused: false
        )
        #expect(firstEn.targetInputSourceID == "en")
        #expect(firstEn.origin == .documentAutoDetect(enDoc.contextKey))
        memory.enterContext(firstEn.contextKey)
        memory.recordManualSwitch(sourceID: "zh")

        // Returning to enDoc restores manual exit language (zh) instead of auto-detected en
        let returnEn = RuleResolver.resolve(
            context: SwitchContext(
                bundleIdentifier: "com.google.Chrome",
                urlString: "https://docs.google.com/document/d/EN_DOC_87654321/edit",
                isSupportedBrowser: true,
                documentIdentity: enDoc,
                detectedDocumentInputSourceID: "en"
            ),
            config: config,
            memory: memory.lookupDictionary,
            isPaused: false
        )
        #expect(returnEn.targetInputSourceID == "zh")
        #expect(returnEn.origin == .documentMemory(enDoc.contextKey))

        // zhDoc memory stays completely independent
        #expect(memory.inputSourceID(for: zhDoc.contextKey) == "zh")
        #expect(memory.inputSourceID(for: enDoc.contextKey) == "zh")
    }

    @Test("Explicit fixed/ignore app and URL rules override document auto-detection")
    func explicitRulesOverrideAutoDetect() {
        let wordDoc = NativeDocumentIdentityParser.parse(
            bundleIdentifier: "com.microsoft.Word",
            axDocument: "file:///tmp/test.docx",
            windowTitle: "test.docx",
            windowSubrole: "AXStandardWindow",
            pid: 100
        )!
        let config = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.microsoft.Word", appName: "Word", strategy: .fixed(inputSourceID: "en"))],
            urlRules: [URLRule(pattern: "docs.google.com", matchMode: .domain, strategy: .ignore)]
        )
        let wordDecision = RuleResolver.resolve(
            context: SwitchContext(
                bundleIdentifier: "com.microsoft.Word",
                documentIdentity: wordDoc,
                detectedDocumentInputSourceID: "zh"
            ),
            config: config,
            memory: [:],
            isPaused: false
        )
        #expect(wordDecision.targetInputSourceID == "en")
        #expect(wordDecision.origin == .appRule("com.microsoft.Word"))

        let gDoc = DocumentURLParser.parse(
            urlString: "https://docs.google.com/document/d/ABCDEFGH12345678/edit",
            browserBundleID: "com.google.Chrome"
        )!
        let gDecision = RuleResolver.resolve(
            context: SwitchContext(
                bundleIdentifier: "com.google.Chrome",
                urlString: "https://docs.google.com/document/d/ABCDEFGH12345678/edit",
                isSupportedBrowser: true,
                documentIdentity: gDoc,
                detectedDocumentInputSourceID: "zh"
            ),
            config: config,
            memory: [:],
            isPaused: false
        )
        #expect(gDecision.targetInputSourceID == nil)
        #expect(gDecision.origin == .ignored)
    }

    @Test("Persists doc: entries, keeps doc-ephemeral: in RAM, and clears on app quit")
    func boundedMemoryDocumentPersistence() {
        var memory = BoundedContextMemory(persistedAppEntries: [
            "app:com.apple.Terminal": "en",
            "doc:google:document:PERSISTED12345": "zh",
            "doc-ephemeral:word:999:document1": "ja",
            "domain:com.google.Chrome:example.com": "fr"
        ])
        #expect(memory.inputSourceID(for: "app:com.apple.Terminal") == "en")
        #expect(memory.inputSourceID(for: "doc:google:document:PERSISTED12345") == "zh")
        #expect(memory.inputSourceID(for: "doc-ephemeral:word:999:document1") == nil)
        #expect(memory.inputSourceID(for: "domain:com.google.Chrome:example.com") == nil)

        memory.enterContext("doc-ephemeral:word:42:文稿1")
        memory.recordManualSwitch(sourceID: "zh")
        #expect(memory.inputSourceID(for: "doc-ephemeral:word:42:文稿1") == "zh")

        let exported = memory.exportPersistedAppMemory()
        #expect(exported["doc:google:document:PERSISTED12345"] == "zh")
        #expect(exported["app:com.apple.Terminal"] == "en")
        #expect(exported["doc-ephemeral:word:42:文稿1"] == nil)

        memory.clearEphemeralDocuments(appTag: "word")
        #expect(memory.inputSourceID(for: "doc-ephemeral:word:42:文稿1") == nil)

        memory.removeMemory(forKey: "doc:google:document:PERSISTED12345")
        #expect(memory.inputSourceID(for: "doc:google:document:PERSISTED12345") == nil)
        #expect(memory.isDirty == true)
    }

    @Test("Decodes legacy AppConfig JSON without documentLanguage field using defaults")
    func legacyConfigBackwardsCompatibility() throws {
        let legacyJSON = """
        {
          "version": 1,
          "appRules": [],
          "urlRules": [],
          "fallbackStrategy": { "type": "rememberLast" },
          "browserRulesEnabled": true
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        #expect(decoded.documentLanguage.perDocumentMemoryEnabled == true)
        #expect(decoded.documentLanguage.autoDetectEnabled == true)
        #expect(decoded.documentLanguage.bilingualThreshold == 0.70)
        #expect(decoded.documentLanguage.enableWord == true)
        #expect(decoded.documentLanguage.enablePowerPoint == true)
        #expect(decoded.documentLanguage.enableGoogleDocs == true)
    }
}

@Suite("UIContentAutoDetect & FinderDefaultIgnore & NotchStyles")
struct UIContentAndNotchTests {
    @Test("RememberLast uses first-open UI detection when unremembered, user memory overrides it, and empty page stays nil")
    func rememberLastUIDetectionPriority() {
        let config = AppConfig(fallbackStrategy: .rememberLast, browserRulesEnabled: true)
        let domainKey = RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "zhihu.com")

        // 1. First open with UI-detected Chinese, no user memory -> switches to detected Chinese
        let detectedCtx = SwitchContext(
            bundleIdentifier: "com.google.Chrome",
            urlString: "https://www.zhihu.com/question/1",
            isSupportedBrowser: true,
            detectedUIInputSourceID: "zh"
        )
        let detectedDecision = RuleResolver.resolve(context: detectedCtx, config: config, memory: [:], isPaused: false)
        #expect(detectedDecision.contextKey == domainKey)
        #expect(detectedDecision.targetInputSourceID == "zh")
        #expect(detectedDecision.origin == .uiContentAutoDetect(domainKey))

        // 2. Empty / textless page (detectedUIInputSourceID == nil), no user memory -> keeps current (nil)
        let emptyCtx = SwitchContext(
            bundleIdentifier: "com.google.Chrome",
            urlString: "https://blank.example.com",
            isSupportedBrowser: true,
            detectedUIInputSourceID: nil
        )
        let emptyDecision = RuleResolver.resolve(context: emptyCtx, config: config, memory: [:], isPaused: false)
        #expect(emptyDecision.targetInputSourceID == nil)
        #expect(emptyDecision.origin == .fallback)

        // 3. Once user types or manually switches, memory overrides first-open UI detection
        let memDecision = RuleResolver.resolve(context: detectedCtx, config: config, memory: [domainKey: "en"], isPaused: false)
        #expect(memDecision.targetInputSourceID == "en")
        #expect(memDecision.origin == .fallback)

        // 4. AppRule(.rememberLast) and URLRule(.rememberLast) also respect UI detection when unremembered
        let urlRule = URLRule(pattern: "notes.example.com", matchMode: .domain, strategy: .rememberLast)
        let customConfig = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.apple.Notes", appName: "Notes", strategy: .rememberLast)],
            urlRules: [urlRule],
            fallbackStrategy: .keepCurrent
        )
        let appCtx = SwitchContext(bundleIdentifier: "com.apple.Notes", detectedUIInputSourceID: "zh")
        let appDecision = RuleResolver.resolve(context: appCtx, config: customConfig, memory: [:], isPaused: false)
        #expect(appDecision.targetInputSourceID == "zh")
        #expect(appDecision.origin == .uiContentAutoDetect("app:com.apple.Notes"))

        let urlCtx = SwitchContext(
            bundleIdentifier: "com.google.Chrome",
            urlString: "https://notes.example.com/1",
            isSupportedBrowser: true,
            detectedUIInputSourceID: "ja"
        )
        let urlDecision = RuleResolver.resolve(context: urlCtx, config: customConfig, memory: [:], isPaused: false)
        #expect(urlDecision.targetInputSourceID == "ja")
        #expect(urlDecision.origin == .uiContentAutoDetect(RuleResolver.urlContextKey(ruleID: urlRule.id)))
    }

    @Test("Finder and system shells are ignored by default unless user sets an explicit AppRule")
    func finderAndSystemShellsDefaultIgnore() {
        let defaultConfig = AppConfig(fallbackStrategy: .rememberLast)
        let finderCtx = SwitchContext(bundleIdentifier: "com.apple.finder", detectedUIInputSourceID: "zh")
        let finderDecision = RuleResolver.resolve(
            context: finderCtx,
            config: defaultConfig,
            memory: ["app:com.apple.finder": "en"],
            isPaused: false
        )
        #expect(finderDecision.targetInputSourceID == nil)
        #expect(finderDecision.origin == .ignored)

        let dockDecision = RuleResolver.resolve(
            context: SwitchContext(bundleIdentifier: "com.apple.dock", detectedUIInputSourceID: "en"),
            config: defaultConfig,
            memory: [:],
            isPaused: false
        )
        #expect(dockDecision.targetInputSourceID == nil)
        #expect(dockDecision.origin == .ignored)

        // Explicit user AppRule still overrides default ignore
        let explicitFinderConfig = AppConfig(
            appRules: [AppRule(bundleIdentifier: "com.apple.finder", appName: "Finder", strategy: .fixed(inputSourceID: "en"))],
            fallbackStrategy: .rememberLast
        )
        let explicitDecision = RuleResolver.resolve(context: finderCtx, config: explicitFinderConfig, memory: [:], isPaused: false)
        #expect(explicitDecision.targetInputSourceID == "en")
        #expect(explicitDecision.origin == .appRule("com.apple.finder"))
    }

    @Test("InputFocusStateMachine confirms real typing once per focused session and resets on blur or context change")
    func typingConfirmationAfterFocusClick() {
        var sm = InputFocusStateMachine()
        _ = sm.appActivated(bundleID: "com.apple.Notes", now: 1.0)
        #expect(!sm.hasConfirmedTypingInSession)

        // Click into editable input -> focuses without confirming typing
        let action = sm.mouseClicked(
            clickID: 1,
            now: 2.0,
            hitEditableInput: true,
            focusedEditableInput: true,
            clickInsideFocusedElement: true,
            isSameElementAsActive: false
        )
        #expect(action == .triggerSwitch)
        #expect(sm.isInEditableInput)
        #expect(!sm.hasConfirmedTypingInSession)

        // First real keystroke confirms typing once; subsequent keystrokes return false
        #expect(sm.markTypingConfirmedInActiveInput() == true)
        #expect(sm.hasConfirmedTypingInSession)
        #expect(sm.markTypingConfirmedInActiveInput() == false)

        // Blur resets confirmation flag
        _ = sm.axFocusChanged(
            now: 3.0,
            isEditableInput: false,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil
        )
        #expect(!sm.isInEditableInput)
        #expect(!sm.hasConfirmedTypingInSession)
    }

    @Test("NotchHUDSettings round-trips new style field, migrates legacy auroraGlow, and defaults unknown values")
    func notchHUDStylePersistenceAndDualToneColors() throws {
        let settings = NotchHUDSettings(
            isEnabled: true,
            style: .dynamicDrop,
            side: .both,
            size: .standard,
            glowEffect: .bottomSweep,
            isPersistent: false
        )
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(NotchHUDSettings.self, from: data)
        #expect(decoded == settings)

        let morphSettings = NotchHUDSettings(
            isEnabled: true,
            style: .morphSwitcher,
            side: .both,
            size: .standard,
            glowEffect: .bottomSweep,
            isPersistent: false
        )
        let morphData = try JSONEncoder().encode(morphSettings)
        let morphDecoded = try JSONDecoder().decode(NotchHUDSettings.self, from: morphData)
        #expect(morphDecoded == morphSettings)

        let legacyJSON = """
        {
          "isEnabled": true,
          "side": "left",
          "size": "compact",
          "glowEffect": "borderFlash"
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(NotchHUDSettings.self, from: legacyJSON)
        #expect(legacyDecoded.style == .classicWings)
        #expect(legacyDecoded.side == .left)

        let auroraJSON = """
        {
          "isEnabled": true,
          "style": "auroraGlow",
          "side": "both",
          "size": "standard"
        }
        """.data(using: .utf8)!
        let auroraDecoded = try JSONDecoder().decode(NotchHUDSettings.self, from: auroraJSON)
        #expect(auroraDecoded.style == .morphSwitcher)

        let unknownJSON = """
        {
          "isEnabled": true,
          "style": "someFutureRemovedStyle"
        }
        """.data(using: .utf8)!
        let unknownDecoded = try JSONDecoder().decode(NotchHUDSettings.self, from: unknownJSON)
        #expect(unknownDecoded.style == .classicWings)

        let zh = InputSourceDescriptor(id: "com.apple.inputmethod.SCIM.ITABC", localizedName: "Pinyin", languages: ["zh-Hans"], isInputMode: true)
        let en = InputSourceDescriptor(id: "com.apple.keylayout.ABC", localizedName: "ABC", languages: ["en"])
        #expect(NotchColorPalette.secondaryHex(for: zh, customColors: [:]) == "#FF5E3A")
        #expect(NotchColorPalette.secondaryHex(for: en, customColors: [:]) == "#0A84FF")
        #expect(NotchColorPalette.normalizeHex(NotchColorPalette.secondaryHex(for: en, customColors: [en.id: "#33AAFF"])) != nil)
    }
}

@Suite("ManualOverridePriority & ZeroInterferenceFocusGuards")
struct ManualOverrideAndFocusGuardTests {
    @Test("Session manual override beats fixed AppRule, URLRule, and fallback until cleared")
    func manualOverrideBeatsFixedPresets() {
        let ghRule = URLRule(pattern: "github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en"))
        let config = AppConfig(
            appRules: [
                AppRule(bundleIdentifier: "com.microsoft.VSCode", appName: "VS Code", strategy: .fixed(inputSourceID: "en")),
                AppRule(bundleIdentifier: "com.apple.finder", appName: "Finder", strategy: .ignore)
            ],
            urlRules: [ghRule],
            fallbackStrategy: .fixed(inputSourceID: "en"),
            browserRulesEnabled: true
        )

        var mem = BoundedContextMemory()

        // 1. Fixed AppRule overridden by session manual switch
        let vscodeKey = RuleResolver.appContextKey(bundleIdentifier: "com.microsoft.VSCode")
        mem.enterContext(vscodeKey)
        mem.recordManualSwitch(sourceID: "zh")
        mem.leaveCurrentContext(currentSourceID: "zh")

        let vscodeCtx = SwitchContext(bundleIdentifier: "com.microsoft.VSCode")
        let vscodeDecision = RuleResolver.resolve(
            context: vscodeCtx,
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(vscodeDecision.targetInputSourceID == "zh")
        #expect(vscodeDecision.origin == .manualOverride(vscodeKey))

        // Leaving after read-only visit must NOT clear or alter manual override
        mem.enterContext(vscodeKey)
        mem.leaveCurrentContext(currentSourceID: "ja")
        #expect(mem.manualOverrides[vscodeKey] == "zh")

        // Clearing overrides on app termination reverts to fixed preset
        mem.clearManualOverrides(forBundleID: "com.microsoft.VSCode")
        let vscodeReverted = RuleResolver.resolve(
            context: vscodeCtx,
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(vscodeReverted.targetInputSourceID == "en")
        #expect(vscodeReverted.origin == .appRule("com.microsoft.VSCode"))

        // 2. Fixed URLRule overridden by session manual switch
        let urlKey = RuleResolver.urlContextKey(ruleID: ghRule.id)
        mem.enterContext(urlKey)
        mem.recordManualSwitch(sourceID: "zh")
        let ghCtx = SwitchContext(
            bundleIdentifier: "com.google.Chrome",
            urlString: "https://github.com/apple/swift",
            isSupportedBrowser: true
        )
        let ghDecision = RuleResolver.resolve(
            context: ghCtx,
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(ghDecision.targetInputSourceID == "zh")
        #expect(ghDecision.origin == .manualOverride(urlKey))

        // Updating/removing rule clears override
        mem.clearManualOverride(forKey: urlKey)
        let ghReverted = RuleResolver.resolve(
            context: ghCtx,
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(ghReverted.targetInputSourceID == "en")
        #expect(ghReverted.origin == .urlRule(ghRule.id))

        // 3. Fixed fallback overridden by session manual switch
        let unknownKey = RuleResolver.appContextKey(bundleIdentifier: "com.example.App")
        mem.enterContext(unknownKey)
        mem.recordManualSwitch(sourceID: "fr")
        let fallbackDecision = RuleResolver.resolve(
            context: SwitchContext(bundleIdentifier: "com.example.App"),
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(fallbackDecision.targetInputSourceID == "fr")
        #expect(fallbackDecision.origin == .manualOverride(unknownKey))

        // 4. Ignore rule still beats manualOverrides (e.g. Finder)
        let finderKey = RuleResolver.appContextKey(bundleIdentifier: "com.apple.finder")
        let ignoredDecision = RuleResolver.resolve(
            context: SwitchContext(bundleIdentifier: "com.apple.finder"),
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: [finderKey: "zh"],
            isPaused: false
        )
        #expect(ignoredDecision.targetInputSourceID == nil)
        #expect(ignoredDecision.origin == .ignored)

        // 5. Manual overrides are session-only and never exported to persisted memory.json
        #expect(mem.manualOverrides.keys.contains(unknownKey))
        let persisted = mem.exportPersistedAppMemory()
        mem.clearManualOverrides(forBundleID: "com.example.App")
        #expect(mem.manualOverrides[unknownKey] == nil)
        #expect(persisted[unknownKey] == "fr")
    }

    @Test("BoundedContextMemory only updates manualOverrides when a manual switch happened in the visit")
    func manualOverrideTracksFinalLeavingSourceOnlyOnManualSwitch() {
        var mem = BoundedContextMemory()
        let key = "app:com.example.Editor"

        // Read-only visit must NOT create manual override
        mem.enterContext(key)
        mem.leaveCurrentContext(currentSourceID: "zh")
        #expect(mem.manualOverrides[key] == nil)

        // Typing confirmation without manual switch must NOT create manual override
        mem.enterContext(key)
        mem.confirmInputInteraction(effectiveSourceID: "zh")
        mem.leaveCurrentContext(currentSourceID: "zh")
        #expect(mem.manualOverrides[key] == nil)

        // Manual switch records immediately and updates to final leaving language if switched again
        mem.enterContext(key)
        mem.recordManualSwitch(sourceID: "zh")
        #expect(mem.manualOverrides[key] == "zh")
        mem.recordManualSwitch(sourceID: "ja")
        mem.leaveCurrentContext(currentSourceID: "ja")
        #expect(mem.manualOverrides[key] == "ja")
    }

    @Test("InputFocusStateMachine blocks non-input clicks, browser autofocus, and context-change focus restores")
    func strictZeroInterferenceFocusGuards() {
        var sm = InputFocusStateMachine()

        // 1. Clicking a sidebar/content item outside the input box suppresses auto-focus even AFTER activationGraceWindow
        _ = sm.appActivated(bundleID: "com.tencent.xinWeChat", now: 1.0)
        sm.recordMouseClick(now: 10.0)
        #expect(sm.axFocusChanged(
            now: 10.10,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: 1,
            isSupportedBrowser: false
        ) == .noAction)

        // 2. In browsers, unclicked axFocusChanged (webpage autofocus / tab restore) ALWAYS returns .noAction
        _ = sm.appActivated(bundleID: "com.google.Chrome", now: 20.0)
        #expect(sm.axFocusChanged(
            now: 25.0,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil,
            isSupportedBrowser: true
        ) == .noAction)

        // Explicit click inside a browser input field DOES trigger switch
        sm.recordMouseClick(now: 26.0)
        #expect(sm.axFocusChanged(
            now: 26.05,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: true,
            latestClickID: 2,
            isSupportedBrowser: true
        ) == .triggerSwitch)

        // 3. Non-browser context change enforces contextChangeGraceWindow (1.2s) against focus restoration
        _ = sm.appActivated(bundleID: "com.microsoft.Word", now: 40.0)
        _ = sm.browserContextChanged(now: 45.0)
        #expect(sm.axFocusChanged(
            now: 45.5,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil,
            isSupportedBrowser: false
        ) == .noAction)
        // After contextChangeGraceWindow with no recent click (e.g. keyboard focus shortcut), triggers normally
        #expect(sm.axFocusChanged(
            now: 46.5,
            isEditableInput: true,
            isSameElementAsActive: false,
            clickLandedInElement: false,
            latestClickID: nil,
            isSupportedBrowser: false
        ) == .triggerSwitch)
    }
}

@Suite("Localization")
struct LocalizationTests {
    static let lock = NSLock()
    @Test("Primary, more, and concrete language lists match specification")
    func languageGroups() {
        #expect(AppLanguage.primaryLanguages == [.en, .zhHans, .zhHant, .ja, .ko])
        #expect(AppLanguage.moreLanguages == [.fr, .de, .es, .it, .pt, .ru])
        #expect(AppLanguage.concreteLanguages.count == 11)
        #expect(Set(AppLanguage.concreteLanguages).count == 11)
        #expect(L10n.supportedLocalizationCodes.first == "en")
    }

    @Test("Auto-detects first language from system preference list")
    func resolvesSystemLanguages() {
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["zh-CN"]) == "zh-Hans")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["zh-Hans-CN"]) == "zh-Hans")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["zh-HK"]) == "zh-Hant")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["zh-TW"]) == "zh-Hant")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["ja-JP"]) == "ja")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["ko-KR"]) == "ko")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["fr-CA"]) == "fr")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["de-AT"]) == "de")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["es-419"]) == "es")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["it-CH"]) == "it")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["pt-BR"]) == "pt")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["ru-RU"]) == "ru")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["sv-SE"]) == "en")
        #expect(L10n.resolveLanguageCode(for: .system, preferredLanguages: ["sv-SE", "de-DE"]) == "de")
        #expect(L10n.resolveLanguageCode(for: .fr, preferredLanguages: ["zh-CN"]) == "fr")
    }

    @Test("Loads real localized strings for all 11 languages")
    func loadsAllElevenBundles() {
        LocalizationTests.lock.lock()
        defer { LocalizationTests.lock.unlock() }
        let previous = L10n.currentLanguage
        defer { L10n.setLanguage(previous) }

        let expectedTitles: [AppLanguage: String] = [
            .en: "SmartLanguage Settings",
            .zhHans: "SmartLanguage 设置",
            .zhHant: "SmartLanguage 設定",
            .ja: "SmartLanguage 設定",
            .ko: "SmartLanguage 설정",
            .fr: "Réglages SmartLanguage",
            .de: "SmartLanguage-Einstellungen",
            .es: "Ajustes de SmartLanguage",
            .it: "Impostazioni SmartLanguage",
            .pt: "Ajustes do SmartLanguage",
            .ru: "Настройки SmartLanguage"
        ]

        for lang in AppLanguage.concreteLanguages {
            L10n.setLanguage(lang)
            #expect(L10n.resolvedLanguageCode == lang.rawValue)
            #expect(L10n.tr("settings.window_title") == expectedTitles[lang])
            #expect(L10n.tr("general.language_more") != "general.language_more")
            #expect(L10n.tr("diag.ignored") != "diag.ignored")
        }
    }

    @Test("Persists appLanguage in AppConfig and handles legacy or unknown values")
    func appConfigLanguageCodable() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = RuleStore(configURL: configURL)

        #expect(AppConfig.default.appLanguage == .system)

        let custom = AppConfig(appLanguage: .fr)
        #expect(store.save(custom))
        #expect(store.load().appLanguage == .fr)

        // Legacy config without appLanguage defaults to .system
        try Data(#"{"version": 2, "appRules": [], "urlRules": []}"#.utf8).write(to: configURL)
        #expect(store.load().appLanguage == .system)

        // Unknown appLanguage falls back to .system
        try Data(#"{"version": 2, "appLanguage": "xx-ZZ", "appRules": [], "urlRules": []}"#.utf8).write(to: configURL)
        #expect(store.load().appLanguage == .system)
    }
}

@Suite("Browser New Tab & Onboarding Defaults")
struct BrowserNewTabAndOnboardingTests {
    @Test("Identifies browser new-tab and internal URLs accurately")
    func detectsNewTabAndInternalURLs() {
        let newTabSamples: [String?] = [
            nil,
            "",
            "   ",
            "about:blank",
            "about:newtab",
            "about:home",
            "about:startpage",
            "chrome://newtab",
            "chrome://newtab/",
            "chrome://new-tab-page",
            "chrome://new-tab-page-third-party/",
            "chrome://newtab?foo=bar",
            "edge://newtab/",
            "brave://newtab",
            "vivaldi://newtab",
            "chrome://vivaldi-webui/startpage/",
            "opera://startpage",
            "arc://newtab",
            "favorites://",
            "topsites://"
        ]
        for sample in newTabSamples {
            #expect(URLRuleMatcher.isBrowserNewTabURL(sample), "Expected new-tab match for \(String(describing: sample))")
        }

        let normalWebSamples = [
            "https://google.com",
            "https://www.github.com/newtab",
            "https://example.com/about:blank",
            "https://zhihu.com/question/123"
        ]
        for sample in normalWebSamples {
            #expect(!URLRuleMatcher.isBrowserNewTabURL(sample), "Did not expect new-tab match for \(sample)")
            #expect(!URLRuleMatcher.isInternalBrowserURL(sample))
        }

        #expect(URLRuleMatcher.isInternalBrowserURL("chrome://settings/languages"))
        #expect(URLRuleMatcher.isInternalBrowserURL("edge://extensions"))
        #expect(URLRuleMatcher.isInternalBrowserURL("about:preferences"))
    }

    @Test("Default new-tab strategy does not intervene, read memory, or auto-detect UI language")
    func newTabIgnorePolicy() {
        let chromeID = "com.google.Chrome"
        let config = AppConfig(
            fallbackStrategy: .rememberLast,
            browserRulesEnabled: true,
            browserNewTabStrategy: .ignore,
            uiContentAutoDetectEnabled: true
        )
        let memory = [
            RuleResolver.appContextKey(bundleIdentifier: chromeID): "zh",
            RuleResolver.ephemeralDomainContextKey(browserBundleID: chromeID, host: "newtab"): "zh"
        ]

        let newTabCtx = SwitchContext(
            bundleIdentifier: chromeID,
            urlString: "chrome://newtab/",
            isSupportedBrowser: true,
            detectedUIInputSourceID: "en"
        )
        let decision = RuleResolver.resolve(context: newTabCtx, config: config, memory: memory, isPaused: false)
        #expect(decision.targetInputSourceID == nil)
        #expect(decision.contextKey.isEmpty)
        #expect(decision.origin == .ignored)

        let emptySafariCtx = SwitchContext(
            bundleIdentifier: "com.apple.Safari",
            urlString: nil,
            isSupportedBrowser: true,
            detectedUIInputSourceID: "en"
        )
        let safariDecision = RuleResolver.resolve(
            context: emptySafariCtx,
            config: config,
            memory: [RuleResolver.appContextKey(bundleIdentifier: "com.apple.Safari"): "zh"],
            isPaused: false
        )
        #expect(safariDecision.targetInputSourceID == nil)
        #expect(safariDecision.origin == .ignored)
    }

    @Test("Fixed new-tab strategy switches, supports temporary manual override, and resets on clear")
    func newTabFixedPolicyAndOverride() {
        let chromeID = "com.google.Chrome"
        let config = AppConfig(
            fallbackStrategy: .rememberLast,
            browserRulesEnabled: true,
            browserNewTabStrategy: .fixed(inputSourceID: "en")
        )
        let ntKey = RuleResolver.newTabContextKey(browserBundleID: chromeID)
        let ctx = SwitchContext(bundleIdentifier: chromeID, urlString: "chrome://newtab/", isSupportedBrowser: true)

        let baseDecision = RuleResolver.resolve(context: ctx, config: config, memory: [:], isPaused: false)
        #expect(baseDecision.targetInputSourceID == "en")
        #expect(baseDecision.contextKey == ntKey)
        #expect(baseDecision.origin == .browserNewTab)

        var mem = BoundedContextMemory()
        mem.enterContext(ntKey)
        mem.recordManualSwitch(sourceID: "zh")
        #expect(mem.inputSourceID(for: ntKey) == nil)
        #expect(mem.exportPersistedAppMemory()[ntKey] == nil)

        let overridden = RuleResolver.resolve(
            context: ctx,
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(overridden.targetInputSourceID == "zh")
        #expect(overridden.origin == .manualOverride(ntKey))

        mem.clearNewTabManualOverride(browserBundleID: chromeID)
        let resetDecision = RuleResolver.resolve(
            context: ctx,
            config: config,
            memory: mem.lookupDictionary,
            manualOverrides: mem.manualOverrides,
            isPaused: false
        )
        #expect(resetDecision.targetInputSourceID == "en")
        #expect(resetDecision.origin == .browserNewTab)
    }

    @Test("Real webpage memory still restores after navigating away from a new tab")
    func realWebpageMemoryRestores() {
        let chromeID = "com.google.Chrome"
        let config = AppConfig(
            fallbackStrategy: .rememberLast,
            browserRulesEnabled: true,
            browserNewTabStrategy: .ignore
        )
        var mem = BoundedContextMemory()
        let zhihuKey = RuleResolver.ephemeralDomainContextKey(browserBundleID: chromeID, host: "zhihu.com")
        mem.enterContext(zhihuKey)
        mem.confirmInputInteraction(effectiveSourceID: "zh")

        let zhihuCtx = SwitchContext(
            bundleIdentifier: chromeID,
            urlString: "https://www.zhihu.com/question/42",
            isSupportedBrowser: true
        )
        let decision = RuleResolver.resolve(context: zhihuCtx, config: config, memory: mem.lookupDictionary, isPaused: false)
        #expect(decision.targetInputSourceID == "zh")
        #expect(decision.contextKey == zhihuKey)

        let internalCtx = SwitchContext(
            bundleIdentifier: chromeID,
            urlString: "chrome://settings/languages",
            isSupportedBrowser: true
        )
        let internalDecision = RuleResolver.resolve(context: internalCtx, config: config, memory: mem.lookupDictionary, isPaused: false)
        #expect(internalDecision.targetInputSourceID == nil)
        #expect(internalDecision.contextKey.isEmpty)
        #expect(internalDecision.origin == .ignored)
    }

    @Test("Disabling uiContentAutoDetectEnabled suppresses first-open UI detection")
    func uiAutoDetectToggle() {
        let config = AppConfig(
            fallbackStrategy: .rememberLast,
            browserRulesEnabled: true,
            uiContentAutoDetectEnabled: false
        )
        let ctx = SwitchContext(
            bundleIdentifier: "com.google.Chrome",
            urlString: "https://example.com",
            isSupportedBrowser: true,
            detectedUIInputSourceID: "zh"
        )
        let decision = RuleResolver.resolve(context: ctx, config: config, memory: [:], isPaused: false)
        #expect(decision.targetInputSourceID == nil)
        #expect(decision.origin == .fallback)
    }

    @Test("AppConfig defaults and backward-compatible decoding for upgrading users")
    func configDefaultsAndLegacyDecoding() throws {
        // Fresh user config (no file on disk)
        let fresh = AppConfig.default
        #expect(fresh.browserNewTabStrategy == .ignore)
        #expect(fresh.uiContentAutoDetectEnabled == true)
        #expect(fresh.hasCompletedOnboarding == false)

        // Legacy config.json missing the new keys should skip onboarding automatically
        let legacyJSON = #"{"version": 2, "appRules": [], "urlRules": []}"#
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.browserNewTabStrategy == .ignore)
        #expect(decoded.uiContentAutoDetectEnabled == true)
        #expect(decoded.hasCompletedOnboarding == true)

        // Round-trip fixed new-tab strategy
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = RuleStore(configURL: tempDir.appendingPathComponent("config.json"))
        #expect(!store.hasExistingConfig)

        let custom = AppConfig(
            browserNewTabStrategy: .fixed(inputSourceID: "com.apple.keylayout.ABC"),
            uiContentAutoDetectEnabled: false,
            hasCompletedOnboarding: true
        )
        #expect(store.save(custom))
        #expect(store.hasExistingConfig)
        let reloaded = store.load()
        #expect(reloaded.browserNewTabStrategy == .fixed(inputSourceID: "com.apple.keylayout.ABC"))
        #expect(reloaded.uiContentAutoDetectEnabled == false)
        #expect(reloaded.hasCompletedOnboarding == true)
    }

    @Test("New localization keys exist across all 11 languages")
    func newLocalizationKeysPresent() {
        LocalizationTests.lock.lock()
        defer { LocalizationTests.lock.unlock() }
        let previous = L10n.currentLanguage
        defer { L10n.setLanguage(previous) }

        let keys = [
            "general.browser_new_tab_label",
            "general.browser_new_tab_ignore",
            "general.browser_new_tab_fixed",
            "general.ui_auto_detect_toggle",
            "onboarding.window_title",
            "onboarding.finish"
        ]
        for lang in AppLanguage.concreteLanguages {
            L10n.setLanguage(lang)
            for key in keys {
                #expect(L10n.tr(key) != key, "Missing localization key \(key) for \(lang.rawValue)")
            }
        }
    }
}

@Suite("EventTapCircuitBreaker")
struct EventTapCircuitBreakerTests {
    @Test("Escalates backoff on first and second timeouts, trips on third within window")
    func escalatesAndTrips() {
        var breaker = EventTapCircuitBreaker(
            windowSeconds: 30,
            maxTimeoutsInWindow: 3,
            cooldownSeconds: 60,
            backoffDelays: [0.5, 2.0]
        )

        #expect(!breaker.isCircuitOpen(now: 100))

        let first = breaker.recordTimeout(now: 100)
        #expect(first == .reenableAfter(delaySeconds: 0.5))
        #expect(!breaker.isCircuitOpen(now: 100))

        let second = breaker.recordTimeout(now: 110)
        #expect(second == .reenableAfter(delaySeconds: 2.0))
        #expect(!breaker.isCircuitOpen(now: 110))

        let third = breaker.recordTimeout(now: 120)
        #expect(third == .tripCircuit(cooldownSeconds: 60))
        #expect(breaker.isCircuitOpen(now: 120))
        #expect(breaker.isCircuitOpen(now: 179.9))
        #expect(!breaker.isCircuitOpen(now: 180))
    }

    @Test("Timeouts outside rolling window expire and do not trip circuit")
    func rollingWindowExpiration() {
        var breaker = EventTapCircuitBreaker(
            windowSeconds: 30,
            maxTimeoutsInWindow: 3,
            cooldownSeconds: 60,
            backoffDelays: [0.5, 2.0]
        )

        #expect(breaker.recordTimeout(now: 10) == .reenableAfter(delaySeconds: 0.5))
        #expect(breaker.recordTimeout(now: 20) == .reenableAfter(delaySeconds: 2.0))
        // After 35s from t=10, t=10 is expired so t=45 is only the 2nd timeout in window
        #expect(breaker.recordTimeout(now: 45) == .reenableAfter(delaySeconds: 2.0))
        #expect(!breaker.isCircuitOpen(now: 45))
        // After another 35s, t=20 and t=45 are expired
        #expect(breaker.recordTimeout(now: 80) == .reenableAfter(delaySeconds: 0.5))
        #expect(!breaker.isCircuitOpen(now: 80))
    }

    @Test("Reset closes an open circuit and clears timeout history")
    func resetClearsState() {
        var breaker = EventTapCircuitBreaker(
            windowSeconds: 30,
            maxTimeoutsInWindow: 3,
            cooldownSeconds: 60,
            backoffDelays: [0.5, 2.0]
        )

        _ = breaker.recordTimeout(now: 10)
        _ = breaker.recordTimeout(now: 15)
        #expect(breaker.recordTimeout(now: 20) == .tripCircuit(cooldownSeconds: 60))
        #expect(breaker.isCircuitOpen(now: 25))

        breaker.reset()
        #expect(!breaker.isCircuitOpen(now: 25))
        #expect(breaker.recordTimeout(now: 26) == .reenableAfter(delaySeconds: 0.5))
    }

    @Test("Default circuit breaker backs off 5s on first timeout and trips on second timeout in window")
    func tighterDefaultCircuitBreaker() {
        var breaker = EventTapCircuitBreaker()
        #expect(breaker.recordTimeout(now: 100) == .reenableAfter(delaySeconds: 5.0))
        #expect(!breaker.isCircuitOpen(now: 100))
        #expect(breaker.recordTimeout(now: 112) == .tripCircuit(cooldownSeconds: 60))
        #expect(breaker.isCircuitOpen(now: 112))
        #expect(!breaker.isCircuitOpen(now: 172))
    }
}

private struct TestDetectionEntry: TimestampedDetectionEntry, Equatable, Sendable {
    let value: String
    let timestamp: Date
}

@Suite("DetectionCacheStorage")
struct DetectionCacheStorageTests {
    @MainActor
    @Test("Expired timeout from earlier waiter does not prematurely wake a newer waiter for the same key")
    func isolatedWaiterTimeout() async {
        let storage = DetectionCacheStorage<TestDetectionEntry>(maxEntries: 16)
        let key = "doc:test:1"

        // Task 1 & Waiter A (short 50ms timeout, finishes early at ~15ms)
        let token1 = storage.allocateToken()
        storage.startTask(for: key, token: token1, task: Task {})
        let waiterA = Task { @MainActor in
            await storage.awaitIfInFlight(for: key, timeoutMs: 50)
        }
        try? await Task.sleep(for: .milliseconds(15))
        let first = TestDetectionEntry(value: "first", timestamp: Date())
        #expect(storage.complete(for: key, token: token1, result: first))
        #expect(await waiterA.value == first)

        // Immediately start Task 2 & Waiter B (400ms timeout, finishes at ~120ms, past Waiter A's 50ms timer)
        let token2 = storage.allocateToken()
        storage.startTask(for: key, token: token2, task: Task {})
        let waiterB = Task { @MainActor in
            await storage.awaitIfInFlight(for: key, timeoutMs: 400)
        }
        try? await Task.sleep(for: .milliseconds(120))
        let second = TestDetectionEntry(value: "second", timestamp: Date())
        #expect(storage.complete(for: key, token: token2, result: second))
        #expect(await waiterB.value == second)
    }

    @MainActor
    @Test("Superseded task cancellation does not clear newer in-flight task and invalidateAll resumes pending waiters")
    func tokenOwnershipAndDeinitCleanup() async {
        let storage = DetectionCacheStorage<TestDetectionEntry>(maxEntries: 16)
        let key = "ui:test:1"

        let token1 = storage.allocateToken()
        storage.startTask(for: key, token: token1, task: Task {})
        storage.cancelInFlight(for: key)

        let token2 = storage.allocateToken()
        storage.startTask(for: key, token: token2, task: Task {})

        let stale = TestDetectionEntry(value: "stale", timestamp: Date())
        storage.finishCancelled(for: key, token: token1)
        #expect(!storage.complete(for: key, token: token1, result: stale))
        #expect(storage.isInFlight(for: key))
        #expect(storage.cachedResult(for: key) == nil)

        let fresh = TestDetectionEntry(value: "fresh", timestamp: Date())
        #expect(storage.complete(for: key, token: token2, result: fresh))
        #expect(!storage.isInFlight(for: key))
        #expect(storage.cachedResult(for: key) == fresh)

        // Waiter attached before invalidateAll() is woken immediately with nil and dictionary stays clean
        let pToken = storage.allocateToken()
        storage.startTask(for: "pending", token: pToken, task: Task {})
        let pendingWaiter = Task { @MainActor in
            await storage.awaitIfInFlight(for: "pending", timeoutMs: 5000)
        }
        try? await Task.sleep(for: .milliseconds(20))
        storage.invalidateAll()
        #expect(await pendingWaiter.value == nil)
        #expect(!storage.isInFlight(for: "pending"))
    }
}
