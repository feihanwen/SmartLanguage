// Caches document language detection results in memory to avoid repeating slow scans.
import Foundation
import LangFlowCore

/// One saved document language check result.
public struct CachedDocumentDetection: Equatable, Sendable {
    public let contextKey: String
    public let outcome: DocumentLanguageOutcome
    public let source: ExtractionSource
    public let resolvedInputSourceID: String?
    public let browserJSBlocked: Bool
    public let timestamp: Date

    public init(
        contextKey: String,
        outcome: DocumentLanguageOutcome,
        source: ExtractionSource,
        resolvedInputSourceID: String?,
        browserJSBlocked: Bool,
        timestamp: Date = Date()
    ) {
        self.contextKey = contextKey
        self.outcome = outcome
        self.source = source
        self.resolvedInputSourceID = resolvedInputSourceID
        self.browserJSBlocked = browserJSBlocked
        self.timestamp = timestamp
    }
}

/// Keeps recent document detection results and prevents duplicate background checks.
@MainActor
public final class DocumentDetectionCache {
    private let extractor: DocumentContentExtractor
    private let maxEntries: Int
    private var entries: [String: CachedDocumentDetection] = [:]
    private var inFlightTasks: [String: Task<CachedDocumentDetection, Never>] = [:]
    private var waiters: [String: [CheckedContinuation<CachedDocumentDetection?, Never>]] = [:]

    public init(extractor: DocumentContentExtractor, maxEntries: Int = 80) {
        self.extractor = extractor
        self.maxEntries = max(16, maxEntries)
    }

    public func cachedResult(for key: String) -> CachedDocumentDetection? {
        entries[key]
    }

    public func isInFlight(for key: String) -> Bool {
        inFlightTasks[key] != nil
    }

    public func shouldPreheat(for key: String) -> Bool {
        if inFlightTasks[key] != nil {
            return false
        }
        guard let existing = entries[key] else {
            return true
        }
        // Allow re-trying blank/tiny documents after 5 seconds (e.g. after user pastes content)
        if case .insufficientText = existing.outcome,
           Date().timeIntervalSince(existing.timestamp) >= 5.0 {
            return true
        }
        return false
    }

    public func preheat(
        identity: DocumentIdentity,
        browser: SupportedBrowser?,
        pid: pid_t,
        settings: DocumentLanguageSettings,
        availableSources: [InputSourceDescriptor],
        force: Bool = false,
        onComplete: @escaping (CachedDocumentDetection) -> Void
    ) {
        let key = identity.contextKey
        guard settings.isContentAutoDetectEnabled(for: identity.kind) else { return }
        if !force && !shouldPreheat(for: key) {
            if let existing = entries[key] {
                onComplete(existing)
            }
            return
        }

        inFlightTasks[key]?.cancel()

        let task = Task { @MainActor [weak self] () -> CachedDocumentDetection in
            guard let self else {
                return CachedDocumentDetection(
                    contextKey: key,
                    outcome: .insufficientText,
                    source: .browserAXFallback,
                    resolvedInputSourceID: nil,
                    browserJSBlocked: false
                )
            }

            let sample = await self.extractor.extractSample(identity: identity, browser: browser, pid: pid)
            let outcome = DocumentLanguageAnalyzer.analyze(
                text: sample.text,
                threshold: settings.bilingualThreshold,
                minUnits: settings.minEffectiveUnits,
                isTitleOnly: sample.isTitleOnly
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

            let result = CachedDocumentDetection(
                contextKey: key,
                outcome: outcome,
                source: sample.source,
                resolvedInputSourceID: resolvedID,
                browserJSBlocked: sample.browserJSBlocked,
                timestamp: Date()
            )

            if !Task.isCancelled {
                self.entries[key] = result
                self.evictIfNeeded()
                self.inFlightTasks.removeValue(forKey: key)
                self.resumeWaiters(for: key, result: result)
                onComplete(result)
            } else {
                self.inFlightTasks.removeValue(forKey: key)
                self.resumeWaiters(for: key, result: nil)
            }
            return result
        }

        inFlightTasks[key] = task
    }

    public func awaitIfInFlight(for key: String, timeoutMs: Int = 250) async -> CachedDocumentDetection? {
        if inFlightTasks[key] == nil {
            return entries[key]
        }

        return await withCheckedContinuation { (continuation: CheckedContinuation<CachedDocumentDetection?, Never>) in
            waiters[key, default: []].append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(max(20, timeoutMs)))
                guard let self else { return }
                self.resumeWaiters(for: key, result: self.entries[key])
            }
        }
    }

    public func invalidate(for key: String) {
        inFlightTasks[key]?.cancel()
        inFlightTasks.removeValue(forKey: key)
        entries.removeValue(forKey: key)
        resumeWaiters(for: key, result: nil)
    }

    public func invalidateAll() {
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

    private func resumeWaiters(for key: String, result: CachedDocumentDetection?) {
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
