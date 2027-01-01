import Foundation
import LangFlowCore
import Testing

@Suite("PerformanceBaseline")
struct PerformanceBaselineTests {
    private static var isBenchmarkMode: Bool {
        ProcessInfo.processInfo.environment["LANGFLOW_BENCHMARK"] == "1"
    }

    private func reportBenchmark(name: String, iterations: Int, duration: Duration) {
        guard Self.isBenchmarkMode else { return }
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let totalMs = seconds * 1000.0
        let perOpUs = (seconds * 1_000_000.0) / Double(max(1, iterations))
        let opsPerSec = seconds > 0 ? Double(iterations) / seconds : 0
        print(String(
            format: "[BENCH] %@: iters=%d, total=%.2fms, per_op=%.3fus, ops_per_sec=%.0f",
            name, iterations, totalMs, perOpUs, opsPerSec
        ))
    }

    @Test("RuleResolver with full-capacity BoundedContextMemory lookupDictionary")
    func ruleResolutionWithMemoryLookup() {
        let iterations = Self.isBenchmarkMode ? 10_000 : 100
        var memory = BoundedContextMemory(
            maxAppEntries: 100,
            maxEphemeralDomainEntries: 32,
            maxDocumentEntries: 150,
            maxEphemeralDocumentEntries: 40
        )
        for i in 0..<100 {
            memory.enterContext("app:com.example.app\(i)")
            memory.confirmInputInteraction(effectiveSourceID: i.isMultiple(of: 2) ? "en" : "zh")
        }
        for i in 0..<32 {
            memory.enterContext(RuleResolver.ephemeralDomainContextKey(browserBundleID: "com.google.Chrome", host: "site\(i).com"))
            memory.confirmInputInteraction(effectiveSourceID: i.isMultiple(of: 2) ? "zh" : "en")
        }
        for i in 0..<150 {
            memory.enterContext("doc:word:file:///Users/test/doc\(i).docx")
            memory.confirmInputInteraction(effectiveSourceID: i.isMultiple(of: 3) ? "ja" : "en")
        }
        for i in 0..<40 {
            memory.enterContext("doc-ephemeral:word:123:document\(i)")
            memory.confirmInputInteraction(effectiveSourceID: "zh")
        }

        var appRules: [AppRule] = []
        for i in 0..<20 {
            appRules.append(AppRule(bundleIdentifier: "com.fixed.app\(i)", appName: "App\(i)", strategy: .fixed(inputSourceID: "en")))
        }
        var urlRules: [URLRule] = []
        for i in 0..<30 {
            urlRules.append(URLRule(pattern: "rule\(i).example.com", matchMode: .domain, strategy: .fixed(inputSourceID: "zh")))
        }
        let config = AppConfig(appRules: appRules, urlRules: urlRules, fallbackStrategy: .rememberLast, browserRulesEnabled: true)
        let contexts = [
            SwitchContext(bundleIdentifier: "com.example.app42"),
            SwitchContext(bundleIdentifier: "com.google.Chrome", urlString: "https://site10.com/page", isSupportedBrowser: true),
            SwitchContext(bundleIdentifier: "com.google.Chrome", urlString: "https://rule15.example.com/issue/1", isSupportedBrowser: true),
            SwitchContext(bundleIdentifier: "com.fixed.app19")
        ]

        let clock = ContinuousClock()
        var resolvedCount = 0
        let duration = clock.measure {
            for i in 0..<iterations {
                let ctx = contexts[i & 3]
                let decision = RuleResolver.resolve(
                    context: ctx,
                    config: config,
                    memory: memory.lookupDictionary,
                    manualOverrides: memory.manualOverrides,
                    isPaused: false
                )
                if decision.targetInputSourceID != nil {
                    resolvedCount &+= 1
                }
            }
        }
        #expect(resolvedCount == iterations)
        reportBenchmark(name: "ruleResolutionWithMemoryLookup", iterations: iterations, duration: duration)
    }

    @Test("URLRuleMatcher across 40 mixed domain, path, prefix, and contains rules")
    func urlRuleMatching() {
        let iterations = Self.isBenchmarkMode ? 10_000 : 100
        var rules: [URLRule] = []
        for i in 0..<20 {
            rules.append(URLRule(pattern: "service\(i).example.com", matchMode: .domain, strategy: .fixed(inputSourceID: "en")))
        }
        for i in 0..<8 {
            rules.append(URLRule(pattern: "docs.google.com/section\(i)", matchMode: .domain, strategy: .fixed(inputSourceID: "zh")))
        }
        for i in 0..<6 {
            rules.append(URLRule(pattern: "https://intranet.corp/team\(i)", matchMode: .prefix, strategy: .fixed(inputSourceID: "ja")))
        }
        for i in 0..<6 {
            rules.append(URLRule(pattern: "keyword\(i)", matchMode: .contains, strategy: .rememberLast))
        }
        let urls = [
            "https://service18.example.com/dashboard?tab=1",
            "https://docs.google.com/section5/edit",
            "https://intranet.corp/team4/wiki",
            "https://portal.other.org/path/keyword3/view"
        ]

        let clock = ContinuousClock()
        var matched = 0
        let duration = clock.measure {
            for i in 0..<iterations {
                if URLRuleMatcher.match(urlString: urls[i & 3], rules: rules) != nil {
                    matched &+= 1
                }
            }
        }
        #expect(matched == iterations)
        reportBenchmark(name: "urlRuleMatching", iterations: iterations, duration: duration)
    }

    @Test("InputFocusStateMachine transition throughput")
    func focusStateMachineTransitions() {
        let iterations = Self.isBenchmarkMode ? 100_000 : 1_000
        var sm = InputFocusStateMachine()
        let clock = ContinuousClock()
        var triggers = 0
        let duration = clock.measure {
            for i in 0..<iterations {
                let t = Double(i) * 2.0
                switch i & 3 {
                case 0:
                    _ = sm.appActivated(bundleID: "com.example.App", now: t)
                case 1:
                    if sm.mouseClicked(
                        clickID: UInt64(i),
                        now: t,
                        hitEditableInput: true,
                        focusedEditableInput: true,
                        clickInsideFocusedElement: true,
                        isSameElementAsActive: false
                    ) == .triggerSwitch {
                        triggers &+= 1
                    }
                case 2:
                    _ = sm.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: true)
                default:
                    _ = sm.axFocusChanged(
                        now: t,
                        isEditableInput: false,
                        isSameElementAsActive: false,
                        clickLandedInElement: false,
                        latestClickID: nil
                    )
                }
            }
        }
        #expect(triggers == iterations / 4)
        reportBenchmark(name: "focusStateMachineTransitions", iterations: iterations, duration: duration)
    }

    @Test("DocumentLanguageAnalyzer on ~1,500-char mixed CJK/English/noise samples")
    func documentLanguageAnalysis() {
        let iterations = Self.isBenchmarkMode ? 200 : 20
        let paragraph = """
        人工智能与现代软件架构设计文档 https://example.com/docs/architecture?v=2 联系邮箱 team@example.org。
        在本季度我们重点推进了原生 macOS 应用的性能优化、内存占用分析以及 Swift 并发安全性加固，确保后台事件监听零卡顿且首键切换即时响应。
        Our engineering team also reviewed multi-region deployment benchmarks, observability pipelines, and deterministic regression testing workflows across CI environments.

        """
        let sample = String(repeating: paragraph, count: 4)
        #expect(sample.count >= 1200)

        let clock = ContinuousClock()
        var nonEmpty = 0
        let duration = clock.measure {
            for _ in 0..<iterations {
                if DocumentLanguageAnalyzer.analyze(text: sample, threshold: 0.70) != .insufficientText {
                    nonEmpty &+= 1
                }
            }
        }
        #expect(nonEmpty == iterations)
        reportBenchmark(name: "documentLanguageAnalysis", iterations: iterations, duration: duration)
    }
}
