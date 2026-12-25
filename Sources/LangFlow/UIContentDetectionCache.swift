// Caches screen/webpage text language detection for the current session only.
import ApplicationServices
import Foundation
import LangFlowCore

/// One cached result from reading visible text on screen.
public struct CachedUIDetection: Equatable, Sendable {
    public let contextKey: String
    public let outcome: DocumentLanguageOutcome
    public let resolvedInputSourceID: String?
    public let timestamp: Date

    public init(
        contextKey: String,
        outcome: DocumentLanguageOutcome,
        resolvedInputSourceID: String?,
        timestamp: Date = Date()
    ) {
        self.contextKey = contextKey
        self.outcome = outcome
        self.resolvedInputSourceID = resolvedInputSourceID
        self.timestamp = timestamp
    }
}

extension CachedUIDetection: TimestampedDetectionEntry {}

/// Session-scoped, in-memory cache of first-open UI/webpage language detection results.
/// Strictly separated from user-confirmed `BoundedContextMemory` so read-only visits never pollute memory.
@MainActor
public final class UIContentDetectionCache {
    private let extractor: UIContentExtractor
    private let storage: DetectionCacheStorage<CachedUIDetection>
    private var retryTasks: [String: Task<Void, Never>] = [:]

    public init(extractor: UIContentExtractor = UIContentExtractor(), maxEntries: Int = 120) {
        self.extractor = extractor
        self.storage = DetectionCacheStorage(maxEntries: maxEntries)
    }

    public func cachedResult(for key: String) -> CachedUIDetection? {
        storage.cachedResult(for: key)
    }

    public func isInFlight(for key: String) -> Bool {
        storage.isInFlight(for: key)
    }

    /// Once a context yields a concrete `.detected` or `.bilingualAmbiguous` result, it stays locked
    /// for subsequent visits until the user actually types or manually switches.
    /// Only `.insufficientText` (e.g. page still loading on first visit) can be retried after a short cooldown.
    public func shouldPreheat(for key: String) -> Bool {
        guard !key.isEmpty else { return false }
        if storage.isInFlight(for: key) {
            return false
        }
        guard let existing = storage.cachedResult(for: key) else {
            return true
        }
        if case .insufficientText = existing.outcome,
           Date().timeIntervalSince(existing.timestamp) >= 3.0 {
            return true
        }
        return false
    }

    /// When the user explicitly focuses an input box to start typing, bypass the background cooldown
    /// if the previous result was missing or `.insufficientText` (e.g. captured during blank page load).
    public func needsFreshDetectionOnFocus(for key: String) -> Bool {
        guard !key.isEmpty else { return false }
        guard let existing = storage.cachedResult(for: key) else { return true }
        if case .insufficientText = existing.outcome {
            return true
        }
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
        guard !contextKey.isEmpty else { return }
        if !force && !shouldPreheat(for: contextKey) {
            return
        }

        retryTasks.removeValue(forKey: contextKey)?.cancel()
        storage.cancelInFlight(for: contextKey)
        let token = storage.allocateToken()

        let task = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard let self else { return }
            guard !Task.isCancelled else {
                self.storage.finishCancelled(for: contextKey, token: token)
                return
            }

            let text = await self.extractor.extractVisibleText(
                pid: pid,
                isBrowser: isBrowser,
                focusedElement: focusedElement
            )
            let minUnits = min(settings.minEffectiveUnits, 6.0)
            let outcome = DocumentLanguageAnalyzer.analyze(
                text: text,
                threshold: settings.bilingualThreshold,
                minUnits: minUnits,
                isTitleOnly: false
            )
            let resolvedID = resolveDetectedInputSourceID(
                for: outcome,
                availableSources: availableSources,
                settings: settings
            )
            let result = CachedUIDetection(
                contextKey: contextKey,
                outcome: outcome,
                resolvedInputSourceID: resolvedID,
                timestamp: Date()
            )

            guard !Task.isCancelled else {
                self.storage.finishCancelled(for: contextKey, token: token)
                return
            }

            guard self.storage.complete(for: contextKey, token: token, result: result) else {
                return
            }
            onCompleted?()

            // If the initial preheat ran while a newly opened webpage was still loading,
            // schedule ONE read-only background retry (never triggers any input source switch).
            if case .insufficientText = outcome,
               let retryDelay = retryOnInsufficientDelayMs,
               retryDelay > 0 {
                self.retryTasks[contextKey]?.cancel()
                self.retryTasks[contextKey] = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(retryDelay))
                    guard let self, !Task.isCancelled else { return }
                    self.retryTasks.removeValue(forKey: contextKey)
                    guard self.needsFreshDetectionOnFocus(for: contextKey),
                          !self.isInFlight(for: contextKey) else {
                        return
                    }
                    self.preheat(
                        contextKey: contextKey,
                        pid: pid,
                        isBrowser: isBrowser,
                        focusedElement: nil,
                        settings: settings,
                        availableSources: availableSources,
                        delayMs: 0,
                        retryOnInsufficientDelayMs: nil,
                        force: true,
                        onCompleted: onCompleted
                    )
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
        for key in Array(storage.entries.keys) where key.hasPrefix(prefix) {
            storage.entries.removeValue(forKey: key)
        }
        for key in Array(retryTasks.keys) where key.hasPrefix(prefix) {
            retryTasks.removeValue(forKey: key)?.cancel()
        }
        for key in Array(storage.inFlightTasks.keys) where key.hasPrefix(prefix) {
            storage.cancelInFlight(for: key)
            storage.resumeWaiters(for: key, result: nil)
        }
    }

    public func pruneBrowserDomains(browserBundleID: String, activeHosts: Set<String>) {
        let normalizedHosts = Set(activeHosts.map { $0.lowercased() })
        let prefix = "domain:\(browserBundleID):"
        let shouldPrune: (String) -> Bool = { key in
            key.hasPrefix(prefix) && !normalizedHosts.contains(String(key.dropFirst(prefix.count)))
        }
        for key in Array(storage.entries.keys) where shouldPrune(key) {
            storage.entries.removeValue(forKey: key)
        }
        for key in Array(retryTasks.keys) where shouldPrune(key) {
            retryTasks.removeValue(forKey: key)?.cancel()
        }
    }

    public func invalidate(for key: String) {
        retryTasks.removeValue(forKey: key)?.cancel()
        storage.invalidate(for: key)
    }

    public func invalidateAll() {
        for task in retryTasks.values {
            task.cancel()
        }
        retryTasks.removeAll()
        storage.invalidateAll()
    }
}
