import ApplicationServices
import Foundation
import LangFlowCore

public struct CachedUIDetection: Equatable, Sendable {
    public let contextKey: String
    public let outcome: DocumentLanguageOutcome
    public let resolvedInputSourceID: String?
    public let timestamp: Date

    public init(contextKey: String, outcome: DocumentLanguageOutcome, resolvedInputSourceID: String?, timestamp: Date = Date()) {
        self.contextKey = contextKey
        self.outcome = outcome
        self.resolvedInputSourceID = resolvedInputSourceID
        self.timestamp = timestamp
    }
}

extension CachedUIDetection: TimestampedDetectionEntry {}

@MainActor
public final class UIContentDetectionCache {
    private let extractor: UIContentExtractor
    private let storage: DetectionCacheStorage<CachedUIDetection>
    private var retryTasks: [String: Task<Void, Never>] = [:]

    public init(extractor: UIContentExtractor = UIContentExtractor(), maxEntries: Int = 120) {
        self.extractor = extractor
        self.storage = DetectionCacheStorage(maxEntries: maxEntries)
    }

    public func cachedResult(for key: String) -> CachedUIDetection? { storage.cachedResult(for: key) }
    public func isInFlight(for key: String) -> Bool { storage.isInFlight(for: key) }

    public func shouldPreheat(for key: String) -> Bool {
        guard !key.isEmpty, !storage.isInFlight(for: key) else { return false }
        guard let existing = storage.cachedResult(for: key) else { return true }
        if case .insufficientText = existing.outcome, Date().timeIntervalSince(existing.timestamp) >= 3.0 { return true }
        return false
    }

    public func needsFreshDetectionOnFocus(for key: String) -> Bool {
        guard !key.isEmpty else { return false }
        guard let existing = storage.cachedResult(for: key) else { return true }
        if case .insufficientText = existing.outcome { return true }
        return false
    }

    public func preheat(
        contextKey: String,
        pid: pid_t,
        isBrowser: Bool,
        focusedElement: AXUIElement? = nil,
        settings: DocumentLanguageSettings,
        availableSources: [InputSourceDescriptor],
        delayMs: Int = 0,
        retryOnInsufficientDelayMs: Int? = nil,
        force: Bool = false,
        onCompleted: (() -> Void)? = nil
    ) {
        guard !contextKey.isEmpty, force || shouldPreheat(for: contextKey) else { return }

        retryTasks.removeValue(forKey: contextKey)?.cancel()
        storage.cancelInFlight(for: contextKey)
        let token = storage.allocateToken()

        let task = Task { @MainActor [weak self] in
            if delayMs > 0 { try? await Task.sleep(for: .milliseconds(delayMs)) }
            guard let self else { return }
            guard !Task.isCancelled else {
                self.storage.finishCancelled(for: contextKey, token: token)
                return
            }

            let text = await self.extractor.extractVisibleText(pid: pid, isBrowser: isBrowser, focusedElement: focusedElement)
            let outcome = DocumentLanguageAnalyzer.analyze(text: text, threshold: settings.bilingualThreshold, minUnits: min(settings.minEffectiveUnits, 6.0), isTitleOnly: false)
            let result = CachedUIDetection(
                contextKey: contextKey,
                outcome: outcome,
                resolvedInputSourceID: resolveDetectedInputSourceID(for: outcome, availableSources: availableSources, settings: settings)
            )
            guard !Task.isCancelled else {
                self.storage.finishCancelled(for: contextKey, token: token)
                return
            }
            guard self.storage.complete(for: contextKey, token: token, result: result) else { return }
            onCompleted?()

            if case .insufficientText = outcome, let retryDelay = retryOnInsufficientDelayMs, retryDelay > 0 {
                self.retryTasks[contextKey]?.cancel()
                self.retryTasks[contextKey] = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(retryDelay))
                    guard let self, !Task.isCancelled else { return }
                    self.retryTasks.removeValue(forKey: contextKey)
                    guard self.needsFreshDetectionOnFocus(for: contextKey), !self.isInFlight(for: contextKey) else { return }
                    self.preheat(contextKey: contextKey, pid: pid, isBrowser: isBrowser, settings: settings, availableSources: availableSources, force: true, onCompleted: onCompleted)
                }
            }
        }
        storage.startTask(for: contextKey, token: token, task: task)
    }

    public func awaitIfInFlight(for key: String, timeoutMs: Int = 200) async -> CachedUIDetection? {
        await storage.awaitIfInFlight(for: key, timeoutMs: timeoutMs)
    }

    public func clearBrowserDomains(browserBundleID: String) {
        let prefix = "domain:\(browserBundleID):"
        for key in Array(storage.entries.keys) where key.hasPrefix(prefix) { storage.entries.removeValue(forKey: key) }
        for key in Array(retryTasks.keys) where key.hasPrefix(prefix) { retryTasks.removeValue(forKey: key)?.cancel() }
        for key in Array(storage.inFlightTasks.keys) where key.hasPrefix(prefix) {
            storage.cancelInFlight(for: key)
            storage.resumeWaiters(for: key, result: nil)
        }
    }

    public func pruneBrowserDomains(browserBundleID: String, activeHosts: Set<String>) {
        let normalized = Set(activeHosts.map { $0.lowercased() })
        let prefix = "domain:\(browserBundleID):"
        let shouldPrune: (String) -> Bool = { $0.hasPrefix(prefix) && !normalized.contains(String($0.dropFirst(prefix.count))) }
        for key in Array(storage.entries.keys) where shouldPrune(key) { storage.entries.removeValue(forKey: key) }
        for key in Array(retryTasks.keys) where shouldPrune(key) { retryTasks.removeValue(forKey: key)?.cancel() }
    }

    public func invalidate(for key: String) {
        retryTasks.removeValue(forKey: key)?.cancel()
        storage.invalidate(for: key)
    }

    public func invalidateAll() {
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
        storage.invalidateAll()
    }
}
