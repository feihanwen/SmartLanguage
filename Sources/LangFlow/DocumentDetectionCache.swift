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

extension CachedDocumentDetection: TimestampedDetectionEntry {}

/// Keeps recent document detection results and prevents duplicate background checks.
@MainActor
public final class DocumentDetectionCache {
    private let extractor: DocumentContentExtractor
    private let storage: DetectionCacheStorage<CachedDocumentDetection>

    public init(extractor: DocumentContentExtractor, maxEntries: Int = 80) {
        self.extractor = extractor
        self.storage = DetectionCacheStorage(maxEntries: maxEntries)
    }

    public func cachedResult(for key: String) -> CachedDocumentDetection? {
        storage.cachedResult(for: key)
    }

    public func isInFlight(for key: String) -> Bool {
        storage.isInFlight(for: key)
    }

    public func shouldPreheat(for key: String) -> Bool {
        if storage.isInFlight(for: key) {
            return false
        }
        guard let existing = storage.cachedResult(for: key) else {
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
            if let existing = storage.cachedResult(for: key) {
                onComplete(existing)
            }
            return
        }

        storage.cancelInFlight(for: key)
        let token = storage.allocateToken()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let sample = await self.extractor.extractSample(identity: identity, browser: browser, pid: pid)
            let outcome = DocumentLanguageAnalyzer.analyze(
                text: sample.text,
                threshold: settings.bilingualThreshold,
                minUnits: settings.minEffectiveUnits,
                isTitleOnly: sample.isTitleOnly
            )
            let resolvedID = resolveDetectedInputSourceID(
                for: outcome,
                availableSources: availableSources,
                settings: settings
            )
            let result = CachedDocumentDetection(
                contextKey: key,
                outcome: outcome,
                source: sample.source,
                resolvedInputSourceID: resolvedID,
                browserJSBlocked: sample.browserJSBlocked,
                timestamp: Date()
            )

            if !Task.isCancelled {
                if self.storage.complete(for: key, token: token, result: result) {
                    onComplete(result)
                }
            } else {
                self.storage.finishCancelled(for: key, token: token)
            }
        }

        storage.startTask(for: key, token: token, task: task)
    }

    public func awaitIfInFlight(for key: String, timeoutMs: Int = 250) async -> CachedDocumentDetection? {
        await storage.awaitIfInFlight(for: key, timeoutMs: timeoutMs)
    }

    public func invalidate(for key: String) {
        storage.invalidate(for: key)
    }

    public func invalidateAll() {
        storage.invalidateAll()
    }
}
