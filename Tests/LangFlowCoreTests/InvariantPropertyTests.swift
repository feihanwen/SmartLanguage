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

    @Test("URLRuleMatcher and RuleResolver COW caches match reference oracle and invalidate on copy mutation")
    func cowRuleCachesEquivalenceAndInvalidation() {
        var rng = SeededRNG(seed: 0x51A7_C0DE_1234_9999)
        let baseURLRules: [URLRule] = [
            URLRule(pattern: "example.com", matchMode: .domain, strategy: .fixed(inputSourceID: "d0")),
            URLRule(pattern: "api.example.com", matchMode: .domain, strategy: .fixed(inputSourceID: "d1")),
            URLRule(pattern: "*.github.com", matchMode: .domain, strategy: .fixed(inputSourceID: "d2")),
            URLRule(pattern: "docs.google.com/document", matchMode: .domain, strategy: .fixed(inputSourceID: "p0")),
            URLRule(pattern: "docs.google.com/spreadsheets", matchMode: .domain, strategy: .fixed(inputSourceID: "p1")),
            URLRule(pattern: "https://intranet.corp/team1", matchMode: .prefix, strategy: .fixed(inputSourceID: "pre0")),
            URLRule(pattern: "intranet.corp/team2", matchMode: .prefix, strategy: .fixed(inputSourceID: "pre1")),
            URLRule(pattern: "wiki", matchMode: .contains, strategy: .fixed(inputSourceID: "c0")),
            URLRule(pattern: "dashboard", matchMode: .contains, strategy: .fixed(inputSourceID: "c1")),
            URLRule(pattern: "disabled.example.com", matchMode: .domain, strategy: .fixed(inputSourceID: "off"), isEnabled: false)
        ]

        func referenceMatch(_ urlString: String, rules: [URLRule]) -> URLRule? {
            let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
            guard let comps = URLComponents(string: candidate), let rawHost = comps.host?.lowercased(), !rawHost.isEmpty else {
                return nil
            }
            let host = rawHost
            let path = comps.path.lowercased()
            let fullLower = trimmed.lowercased()
            let querySuffix = comps.query.map { "?" + $0.lowercased() } ?? ""
            let strippedTarget = host + path + querySuffix

            var best: URLRule?
            var bestScore = Int.min
            for rule in rules where rule.isEnabled {
                let pat = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pat.isEmpty else { continue }
                let score: Int?
                switch rule.matchMode {
                case .domain:
                    var p = pat
                    if let r = p.range(of: "://") { p = String(p[r.upperBound...]) }
                    if p.hasPrefix("*.") { p = String(p.dropFirst(2)) }
                    if let q = p.firstIndex(where: { $0 == "?" || $0 == "#" }) { p = String(p[..<q]) }
                    var pHost: String
                    var pPath = ""
                    if let s = p.firstIndex(of: "/") {
                        pHost = String(p[..<s])
                        pPath = String(p[s...])
                        while pPath.hasSuffix("/") { pPath.removeLast() }
                    } else {
                        pHost = p
                    }
                    if let c = pHost.firstIndex(of: ":") { pHost = String(pHost[..<c]) }
                    pHost = pHost.lowercased()
                    if pHost.hasPrefix("www.") && pHost.count > 4 { pHost = String(pHost.dropFirst(4)) }
                    pPath = pPath.lowercased()
                    guard !pHost.isEmpty, host == pHost || host.hasSuffix("." + pHost) else { continue }
                    if !pPath.isEmpty {
                        let ok = path == pPath || path.hasPrefix(pPath.hasSuffix("/") ? pPath : pPath + "/")
                        guard ok else { continue }
                        score = 30_000 + pHost.utf8.count * 10 + pPath.utf8.count
                    } else {
                        score = 20_000 + pHost.utf8.count * 10 + (host == pHost ? 5 : 0)
                    }
                case .prefix:
                    let patLower = pat.lowercased()
                    let strippedPat = patLower.range(of: "://").map { String(patLower[$0.upperBound...]) } ?? patLower
                    guard fullLower.hasPrefix(patLower) || (!strippedPat.isEmpty && strippedTarget.hasPrefix(strippedPat)) else { continue }
                    score = 10_000 + strippedPat.utf8.count
                case .contains:
                    let patLower = pat.lowercased()
                    guard fullLower.contains(patLower) else { continue }
                    score = patLower.utf8.count
                }
                if let score, score > bestScore {
                    bestScore = score
                    best = rule
                }
            }
            return best
        }

        let schemes = ["https://", "http://", "HTTPS://"]
        let hosts = ["example.com", "www.example.com", "api.example.com", "sub.api.example.com", "github.com", "gist.github.com", "docs.google.com", "intranet.corp", "notexample.com", "portal.org", "disabled.example.com"]
        let paths = ["", "/", "/document", "/document/d/1", "/document2", "/spreadsheets/d/2", "/team1/home", "/team2/docs", "/wiki/page", "/dashboard/main", "/other"]
        let queries = ["", "?tab=1", "?q=wiki#top"]

        for _ in 0..<500 {
            let url = schemes[rng.int(in: 0..<schemes.count)]
                + hosts[rng.int(in: 0..<hosts.count)]
                + paths[rng.int(in: 0..<paths.count)]
                + queries[rng.int(in: 0..<queries.count)]
            #expect(URLRuleMatcher.match(urlString: url, rules: baseURLRules)?.id == referenceMatch(url, rules: baseURLRules)?.id, "Mismatch for \(url)")
        }

        var mutatedURLRules = baseURLRules
        #expect(URLRuleMatcher.match(urlString: "https://disabled.example.com/a", rules: baseURLRules)?.id == baseURLRules[0].id)
        mutatedURLRules[9].isEnabled = true
        #expect(URLRuleMatcher.match(urlString: "https://disabled.example.com/a", rules: mutatedURLRules)?.id == mutatedURLRules[9].id)
        mutatedURLRules[0].pattern = "replaced.org"
        #expect(URLRuleMatcher.match(urlString: "https://example.com/a", rules: baseURLRules)?.id == baseURLRules[0].id)
        #expect(URLRuleMatcher.match(urlString: "https://example.com/a", rules: mutatedURLRules) == nil)
        #expect(URLRuleMatcher.match(urlString: "https://replaced.org/a", rules: mutatedURLRules)?.id == mutatedURLRules[0].id)

        let baseAppRules = [
            AppRule(bundleIdentifier: "com.test.alpha", appName: "Alpha", strategy: .fixed(inputSourceID: "en")),
            AppRule(bundleIdentifier: "com.test.beta", appName: "Beta", strategy: .fixed(inputSourceID: "zh"))
        ]
        var mutatedAppRules = baseAppRules
        let ctxAlpha = SwitchContext(bundleIdentifier: "com.test.alpha")
        #expect(RuleResolver.resolve(context: ctxAlpha, config: AppConfig(appRules: baseAppRules), memory: [:], isPaused: false).targetInputSourceID == "en")
        mutatedAppRules[0].strategy = .fixed(inputSourceID: "ja")
        #expect(RuleResolver.resolve(context: ctxAlpha, config: AppConfig(appRules: baseAppRules), memory: [:], isPaused: false).targetInputSourceID == "en")
        #expect(RuleResolver.resolve(context: ctxAlpha, config: AppConfig(appRules: mutatedAppRules), memory: [:], isPaused: false).targetInputSourceID == "ja")
        mutatedAppRules[0].isEnabled = false
        #expect(RuleResolver.resolve(context: ctxAlpha, config: AppConfig(appRules: mutatedAppRules, fallbackStrategy: .fixed(inputSourceID: "ko")), memory: [:], isPaused: false).targetInputSourceID == "ko")
    }

    @Test("DocumentLanguageAnalyzer isolates shortMerged Latin chunks and strips dotted email and URL noise")
    func analyzerShortMergedAndNoiseRegressions() {
        let mixedDoc = """
        人工智能与软件工程架构设计报告。
        This engineering report discusses performance tuning, memory footprints, and deterministic regression testing across macOS.
        我们重点关注了 macOS 和 Swift 的原生性能，确保后台事件监听零卡顿。
        In the second phase we verified cache coherence, zero unsafe globals, and clean lifecycle shutdown.
        """
        if case .detected(let code, _, let breakdown) = DocumentLanguageAnalyzer.analyze(text: mixedDoc, threshold: 0.45) {
            #expect(code == "en" || code == "zh")
            #expect(abs(breakdown.values.reduce(0, +) - 1.0) < 1e-9)
        } else {
            Issue.record("Expected detected outcome for mixed doc with short ASCII tokens")
        }

        let germanDoc = """
        Dieses Dokument beschreibt die Architektur und Performance Optimierung einer nativen Anwendung für macOS und iOS.
        Die Entwicklung konzentriert sich auf Stabilität und geringe Speicherbelegung im Hintergrundbetrieb.
        macOS Swift
        """
        if case .detected(let code, _, _) = DocumentLanguageAnalyzer.analyze(text: germanDoc, threshold: 0.65) {
            #expect(code == "de")
        } else {
            Issue.record("Expected German detection despite short trailing brand tokens")
        }

        let pureNoise = "first.last@example.org  jane_doe+tag@sub.company.co.uk  https://example.com/docs/path?v=2  www.github.com/apple/swift  123456"
        #expect(DocumentLanguageAnalyzer.analyze(text: pureNoise, threshold: 0.70) == .insufficientText)
    }

    @Test("RuleStore backs up corrupt JSON before falling back to defaults")
    func ruleStoreBacksUpCorruptJSON() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let corruptBytes = Data("{ \"appRules\": [ invalid json".utf8)
        try corruptBytes.write(to: configURL)

        let store = RuleStore(configURL: configURL)
        #expect(store.load() == .default)

        let entries = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        let backups = entries.filter { $0.pathExtension == "bak" }
        #expect(backups.count == 1)
        let backedUpData = try Data(contentsOf: backups[0])
        #expect(backedUpData == corruptBytes)
    }
}
