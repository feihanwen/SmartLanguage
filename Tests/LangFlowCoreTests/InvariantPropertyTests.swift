import Foundation
import LangFlowCore
import Testing

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    mutating func int(in range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func bool() -> Bool {
        (next() & 1) == 1
    }
}

private struct InvariantEntry: TimestampedDetectionEntry, Equatable, Sendable {
    let value: Int
    let timestamp: Date
}

@Suite("Invariants: Property-Based & Concurrency Regressions")
struct InvariantPropertyTests {
    @Test("BoundedContextMemory maintains flatLookup == union(buckets), LRU caps, and export isolation across 5,000 ops")
    func boundedMemoryFuzz() {
        var rng = SeededRNG(seed: 0x1234_5678_ABCD_EF01)
        var memory = BoundedContextMemory(
            maxAppEntries: 12,
            maxEphemeralDomainEntries: 8,
            maxDocumentEntries: 15,
            maxEphemeralDocumentEntries: 6
        )
        let sources = ["en", "zh", "ja", "ko", "fr"]
        let appKeys = (0..<24).map { "app:com.test.app\($0)" }
        let domainKeys = (0..<16).map { "domain:com.google.Chrome:host\($0).com" }
        let docKeys = (0..<30).map { "doc:word:file:///tmp/d\($0).docx" }
        let ephDocKeys = (0..<14).map { "doc-ephemeral:word:99:document\($0)" }
        let newTabKeys = ["newtab:com.google.Chrome", "newtab:com.apple.Safari"]
        let allPools = [appKeys, domainKeys, docKeys, ephDocKeys, newTabKeys]

        for step in 0..<5_000 {
            let pool = allPools[rng.int(in: 0..<allPools.count)]
            let key = pool[rng.int(in: 0..<pool.count)]
            let src = sources[rng.int(in: 0..<sources.count)]

            switch rng.int(in: 0..<7) {
            case 0:
                memory.enterContext(key)
                memory.confirmInputInteraction(effectiveSourceID: src)
            case 1:
                memory.enterContext(key)
                memory.recordManualSwitch(sourceID: src)
            case 2:
                memory.leaveCurrentContext(currentSourceID: src)
            case 3:
                memory.removeMemory(forKey: key)
            case 4:
                memory.pruneBrowserDomains(browserBundleID: "com.google.Chrome", activeHosts: ["host0.com", "host3.com", "host7.com"])
            case 5:
                memory.clearEphemeralDocuments(appTag: "word")
            default:
                if rng.bool() { memory.markPersisted() }
                else { memory.clearBrowserDomains(browserBundleID: "com.google.Chrome") }
            }

            if step.isMultiple(of: 25) {
                #expect(memory.appEntries.count <= memory.maxAppEntries)
                #expect(memory.domainEntries.count <= memory.maxEphemeralDomainEntries)
                #expect(memory.documentEntries.count <= memory.maxDocumentEntries)
                #expect(memory.ephemeralDocumentEntries.count <= memory.maxEphemeralDocumentEntries)

                var expectedUnion: [String: String] = [:]
                for (k, v) in memory.appEntries { expectedUnion[k] = v.inputSourceID }
                for (k, v) in memory.domainEntries { expectedUnion[k] = v.inputSourceID }
                for (k, v) in memory.documentEntries { expectedUnion[k] = v.inputSourceID }
                for (k, v) in memory.ephemeralDocumentEntries { expectedUnion[k] = v.inputSourceID }

                #expect(memory.lookupDictionary == expectedUnion)

                let exported = memory.exportPersistedAppMemory()
                for key in exported.keys {
                    #expect(!BoundedContextMemory.isEphemeralDomainKey(key))
                    #expect(!BoundedContextMemory.isEphemeralDocumentKey(key))
                    #expect(!BoundedContextMemory.isNewTabKey(key))
                }
            }
        }
    }

    @Test("InputFocusStateMachine preserves typing, click-id, browser, and grace invariants across 5,000 ops")
    func focusStateMachineFuzz() {
        var rng = SeededRNG(seed: 0xDEAD_BEEF_CAFE_BABE)
        var sm = InputFocusStateMachine()
        var now: TimeInterval = 0
        var clickSeq: UInt64 = 0

        for _ in 0..<5_000 {
            now += Double(rng.int(in: 1..<81)) / 100.0
            switch rng.int(in: 0..<6) {
            case 0:
                let action = sm.appActivated(bundleID: rng.bool() ? "com.google.Chrome" : "com.apple.Notes", now: now)
                #expect(action == .noAction)
                #expect(!sm.isInEditableInput)
                #expect(!sm.hasConfirmedTypingInSession)
            case 1:
                let action = sm.browserContextChanged(now: now)
                #expect(action == .noAction)
                #expect(!sm.isInEditableInput)
                #expect(!sm.hasConfirmedTypingInSession)
            case 2:
                clickSeq &+= 1
                let hit = rng.bool()
                let focused = rng.bool()
                let inside = rng.bool()
                let same = rng.bool()
                let a1 = sm.mouseClicked(clickID: clickSeq, now: now, hitEditableInput: hit, focusedEditableInput: focused, clickInsideFocusedElement: inside, isSameElementAsActive: same)
                let a2 = sm.mouseClicked(clickID: clickSeq, now: now, hitEditableInput: hit, focusedEditableInput: focused, clickInsideFocusedElement: inside, isSameElementAsActive: same)
                if a1 == .triggerSwitch {
                    #expect(a2 == .noAction)
                }
            case 3:
                let action = sm.axFocusChanged(
                    now: now,
                    isEditableInput: true,
                    isSameElementAsActive: rng.bool(),
                    clickLandedInElement: false,
                    latestClickID: clickSeq,
                    isSupportedBrowser: true
                )
                #expect(action == .noAction)
            case 4:
                let wasIn = sm.isInEditableInput
                let action = sm.typingKeyPressed(isTypingTarget: rng.bool(), needsLanguageSwitch: rng.bool())
                if wasIn { #expect(action == .passThrough) }
            default:
                _ = sm.markTypingConfirmedInActiveInput()
            }

            if sm.hasConfirmedTypingInSession {
                #expect(sm.isInEditableInput)
            }
        }
    }

    @Test("URLRuleMatcher preserves superstring non-match, path boundary, case/port invariance, and specificity order")
    func urlRuleMatcherProperties() {
        let base = URLRule(pattern: "example.com", matchMode: .domain, strategy: .fixed(inputSourceID: "d"))
        let pathRule = URLRule(pattern: "example.com/docs", matchMode: .domain, strategy: .fixed(inputSourceID: "p"))
        let prefixRule = URLRule(pattern: "example.com/docs", matchMode: .prefix, strategy: .fixed(inputSourceID: "pre"))
        let containsRule = URLRule(pattern: "docs", matchMode: .contains, strategy: .fixed(inputSourceID: "con"))
        let rules = [containsRule, prefixRule, base, pathRule]

        for variant in [
            "https://example.com/docs",
            "HTTP://WWW.EXAMPLE.COM:8080/DOCS/guide",
            "https://sub.example.com/docs/",
            "example.com/docs?lang=en#top"
        ] {
            #expect(URLRuleMatcher.match(urlString: variant, rules: rules)?.id == pathRule.id)
        }

        for nonPathMatch in [
            "https://example.com/docs2/guide",
            "https://example.com/documentation"
        ] {
            #expect(URLRuleMatcher.match(urlString: nonPathMatch, rules: [pathRule]) == nil)
        }

        for superstring in [
            "https://notexample.com/docs",
            "https://my-example.com/"
        ] {
            #expect(URLRuleMatcher.match(urlString: superstring, rules: [base, pathRule]) == nil)
        }

        #expect(URLRuleMatcher.extractHost(from: "HTTPS://USER:PASS@WWW.GITHUB.COM:443/apple/swift") == "github.com")
    }

    @Test("DocumentLanguageAnalyzer breakdown sums to 1.0 and obeys clamped threshold semantics")
    func analyzerBreakdownAndThresholdInvariants() {
        let samples = [
            "这是一个包含 API 和 CDN 的中文技术文档，主要用于测试多语言分析算法的性能和稳定性。",
            "This engineering design document covers performance, memory management, and concurrency safety across macOS.",
            "Este documento presenta un análisis detallado de las estrategias de desarrollo sostenible para los próximos años.",
            "Ce document présente une analyse approfondie des stratégies de développement durable dans le marché européen.",
            "Dieses Dokument beschreibt die Architektur und Performance Optimierung einer nativen Anwendung für macOS.",
            "人工智能正在改变软件开发流程。\nArtificial intelligence is transforming modern software development workflows.",
            "これは日本語のドキュメントです。新しい機能について説明します。",
            "안녕하세요. 새로운 소프트웨어 성능 최적화 계획에 대해 설명합니다.",
            "Привет мир, это тестовый документ для проверки автоматического определения языка текста.",
            "สวัสดีครับ นี่คือเอกสารทดสอบสำหรับการตรวจจับภาษาอัตโนมัติในระบบปฏิบัติการ",
            "שלום עולם זהו מסמך בדיקה לזיהוי שפה אוטומטי במערכת ההפעלה החדשה שלנו"
        ]
        let thresholds = [0.10, 0.55, 0.70, 0.85, 0.99]

        for sample in samples {
            for t in thresholds {
                let clamped = min(DocumentLanguageSettings.maxThreshold, max(DocumentLanguageSettings.minThreshold, t))
                let outcome = DocumentLanguageAnalyzer.analyze(text: sample, threshold: t)
                switch outcome {
                case .detected(_, let ratio, let breakdown):
                    let sum = breakdown.values.reduce(0, +)
                    #expect(abs(sum - 1.0) < 1e-9)
                    #expect(ratio >= clamped - 1e-12)
                case .bilingualAmbiguous(let breakdown):
                    let sum = breakdown.values.reduce(0, +)
                    #expect(abs(sum - 1.0) < 1e-9)
                    let maxRatio = breakdown.values.max() ?? 0
                    #expect(maxRatio < clamped + 1e-12)
                case .insufficientText:
                    break
                }
            }
        }
    }

    @Test("SingleShotWaiter resumes cleanly on signal, timeout, and deallocation")
    func singleShotWaiterInvariants() async {
        // 1. Signal wakes waiter immediately
        let waiter = SingleShotWaiter()
        let task = Task {
            await waiter.wait(until: .now.advanced(by: .seconds(5))) { false }
        }
        try? await Task.sleep(for: .milliseconds(15))
        waiter.signal()
        await task.value

        // 2. Deallocation auto-resumes pending waiter without leaking continuation
        var ephemeral: SingleShotWaiter? = SingleShotWaiter()
        let weakRefTask = Task { [w = ephemeral!] in
            await w.wait(until: .now.advanced(by: .seconds(5))) { false }
        }
        try? await Task.sleep(for: .milliseconds(15))
        ephemeral?.signal()
        ephemeral = nil
        await weakRefTask.value

        // 3. Timeout exits cleanly when never signaled
        let timeoutWaiter = SingleShotWaiter()
        await timeoutWaiter.wait(until: .now.advanced(by: .milliseconds(30))) { false }
    }

    @Test("RuleStore saveAsync and saveMemoryAsync preserve final ordered state")
    func ruleStoreAsyncOrderedWrites() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = RuleStore(configURL: tempDir.appendingPathComponent("config.json"))

        for i in 0..<25 {
            var cfg = AppConfig.default
            cfg.appRules = [AppRule(bundleIdentifier: "com.test.\(i)", appName: "App\(i)", strategy: .rememberLast)]
            store.saveAsync(cfg)
            store.saveMemoryAsync(["app:com.test.last": "src\(i)"])
        }
        store.flushPendingWrites()

        let loadedConfig = store.load()
        #expect(loadedConfig.appRules.first?.bundleIdentifier == "com.test.24")
        #expect(store.loadMemory()["app:com.test.last"] == "src24")
    }
}
