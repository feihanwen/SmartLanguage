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

/// Session-scoped, in-memory cache of first-open UI/webpage language detection results.
/// Strictly separated from user-confirmed `BoundedContextMemory` so read-only visits never pollute memory.
@MainActor
public final class UIContentDetectionCache {
    private let extractor: UIContentExtractor
    private let maxEntries: Int
    private var entries: [String: CachedUIDetection] = [:]
    private var inFlightTasks: [String: Task<CachedUIDetection, Never>] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var waiters: [String: [CheckedContinuation<CachedUIDetection?, Never>]] = [:]

    public init(extractor: UIContentExtractor = UIContentExtractor(), maxEntries: Int = 120) {
        self.extractor = extractor
        self.maxEntries = max(16, maxEntries)
    }

    public func cachedResult(for key: String) -> CachedUIDetection? {
        entries[key]
    }

    public func isInFlight(for key: String) -> Bool {
        inFlightTasks[key] != nil
    }

    /// Once a context yields a concrete `.detected` or `.bilingualAmbiguous` result, it stays locked
    /// for subsequent visits until the user actually types or manually switches.
    /// Only `.insufficientText` (e.g. page still loading on first visit) can be retried after a short cooldown.
    public func shouldPreheat(for key: String) -> Bool {
        guard !key.isEmpty else { return false }
        if inFlightTasks[key] != nil {
            return false
        }
        guard let existing = entries[key] else {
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
        guard let existing = entries[key] else { return true }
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
        force: Bool = false
    ) {
        guard !contextKey.isEmpty else { return }
        if !force && !shouldPreheat(for: contextKey) {
            return
        }

        retryTasks.removeValue(forKey: contextKey)?.cancel()
        inFlightTasks[contextKey]?.cancel()

        let task = Task { @MainActor [weak self] () -> CachedUIDetection in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard let self, !Task.isCancelled else {
                if let self {
                    self.inFlightTasks.removeValue(forKey: contextKey)
                    self.resumeWaiters(for: contextKey, result: nil)
                }
                return CachedUIDetection(
                    contextKey: contextKey,
                    outcome: .insufficientText,
                    resolvedInputSourceID: nil
                )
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

            let resolvedID: String?
            if case .detected(let langCode, _, _) = outcome {
                resolvedID = LanguageInputSourceMapper.resolveInputSourceID(
                    forLanguageCode: langCode,
                    availableSources: availableSources,
                    overrides: settings.languageInputSourceOverrides
                )
            } else {
                resolvedID = nil
            }

            let result = CachedUIDetection(
                contextKey: contextKey,
                outcome: outcome,
                resolvedInputSourceID: resolvedID,
                timestamp: Date()
            )

            if !Task.isCancelled {
                self.entries[contextKey] = result
                self.evictIfNeeded()
                self.inFlightTasks.removeValue(forKey: contextKey)
                self.resumeWaiters(for: contextKey, result: result)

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
                            force: true
                        )
                    }
                }
            } else {
                self.inFlightTasks.removeValue(forKey: contextKey)
                self.resumeWaiters(for: contextKey, result: nil)
            }
            return result
        }

        inFlightTasks[contextKey] = task
    }

    public func awaitIfInFlight(for key: String, timeoutMs: Int = 200) async -> CachedUIDetection? {
        if inFlightTasks[key] == nil {
            return entries[key]
        }

        return await withCheckedContinuation { (continuation: CheckedContinuation<CachedUIDetection?, Never>) in
            waiters[key, default: []].append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(max(20, timeoutMs)))
                guard let self else { return }
                self.resumeWaiters(for: key, result: self.entries[key])
            }
        }
    }

    public func clearBrowserDomains(browserBundleID: String) {
        let prefix = "domain:\(browserBundleID):"
        for key in Array(entries.keys) where key.hasPrefix(prefix) {
            entries.removeValue(forKey: key)
        }
        for key in Array(retryTasks.keys) where key.hasPrefix(prefix) {
            retryTasks.removeValue(forKey: key)?.cancel()
        }
        for key in Array(inFlightTasks.keys) where key.hasPrefix(prefix) {
            inFlightTasks.removeValue(forKey: key)?.cancel()
            resumeWaiters(for: key, result: nil)
        }
    }

    public func pruneBrowserDomains(browserBundleID: String, activeHosts: Set<String>) {
        let normalizedHosts = Set(activeHosts.map { $0.lowercased() })
        let prefix = "domain:\(browserBundleID):"
        for key in Array(entries.keys) where key.hasPrefix(prefix) {
            let host = String(key.dropFirst(prefix.count))
            if !normalizedHosts.contains(host) {
                entries.removeValue(forKey: key)
            }
        }
        for key in Array(retryTasks.keys) where key.hasPrefix(prefix) {
            let host = String(key.dropFirst(prefix.count))
            if !normalizedHosts.contains(host) {
                retryTasks.removeValue(forKey: key)?.cancel()
            }
        }
    }

    public func invalidate(for key: String) {
        retryTasks.removeValue(forKey: key)?.cancel()
        inFlightTasks[key]?.cancel()
        inFlightTasks.removeValue(forKey: key)
        entries.removeValue(forKey: key)
        resumeWaiters(for: key, result: nil)
    }

    public func invalidateAll() {
        for (_, task) in retryTasks {
            task.cancel()
        }
        retryTasks.removeAll()
        for (_, task) in inFlightTasks {
            task.cancel()
        }
        inFlightTasks.removeAll()
        entries.removeAll()
        let keys = Array(waiters.keys)
        for key in keys {
            resumeWaiters(for: key, result: nil)
        }
    }

    private func resumeWaiters(for key: String, result: CachedUIDetection?) {
        guard let pending = waiters.removeValue(forKey: key), !pending.isEmpty else { return }
        for continuation in pending {
            continuation.resume(returning: result)
        }
    }

    private func evictIfNeeded() {
        guard entries.count > maxEntries else { return }
        let sorted = entries.sorted { $0.value.timestamp < $1.value.timestamp }
        let overflow = entries.count - maxEntries
        for idx in 0..<overflow {
            entries.removeValue(forKey: sorted[idx].key)
        }
    }
}
