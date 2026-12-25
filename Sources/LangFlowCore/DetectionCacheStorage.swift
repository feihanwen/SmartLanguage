// In-memory LRU detection cache storage with task-token ownership and isolated waiter timeouts.
import Foundation

public protocol TimestampedDetectionEntry {
    var timestamp: Date { get }
}

public func resolveDetectedInputSourceID(
    for outcome: DocumentLanguageOutcome,
    availableSources: [InputSourceDescriptor],
    settings: DocumentLanguageSettings
) -> String? {
    guard case .detected(let langCode, _, _) = outcome else {
        return nil
    }
    return LanguageInputSourceMapper.resolveInputSourceID(
        forLanguageCode: langCode,
        availableSources: availableSources,
        overrides: settings.languageInputSourceOverrides
    )
}

@MainActor
public final class DetectionCacheStorage<Entry: TimestampedDetectionEntry & Sendable> {
    public struct InFlightTask {
        public let token: UInt64
        public let task: Task<Void, Never>
    }

    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Entry?, Never>
    }

    public let maxEntries: Int
    public var entries: [String: Entry] = [:]
    public var inFlightTasks: [String: InFlightTask] = [:]
    private var nextToken: UInt64 = 0
    private var nextWaiterID: UInt64 = 0
    nonisolated(unsafe) private var waiters: [String: [Waiter]] = [:]

    public init(maxEntries: Int) {
        self.maxEntries = max(16, maxEntries)
    }

    deinit {
        for pending in waiters.values {
            for waiter in pending {
                waiter.continuation.resume(returning: nil)
            }
        }
        waiters.removeAll()
    }

    public func cachedResult(for key: String) -> Entry? {
        entries[key]
    }

    public func isInFlight(for key: String) -> Bool {
        inFlightTasks[key] != nil
    }

    public func allocateToken() -> UInt64 {
        nextToken &+= 1
        return nextToken
    }

    public func startTask(for key: String, token: UInt64, task: Task<Void, Never>) {
        inFlightTasks[key] = InFlightTask(token: token, task: task)
    }

    public func cancelInFlight(for key: String) {
        inFlightTasks.removeValue(forKey: key)?.task.cancel()
    }

    @discardableResult
    public func complete(for key: String, token: UInt64, result: Entry) -> Bool {
        guard inFlightTasks[key]?.token == token else { return false }
        entries[key] = result
        evictIfNeeded()
        inFlightTasks.removeValue(forKey: key)
        resumeWaiters(for: key, result: result)
        return true
    }

    public func finishCancelled(for key: String, token: UInt64) {
        guard inFlightTasks[key]?.token == token else { return }
        inFlightTasks.removeValue(forKey: key)
        resumeWaiters(for: key, result: nil)
    }

    public func awaitIfInFlight(for key: String, timeoutMs: Int) async -> Entry? {
        if inFlightTasks[key] == nil {
            return entries[key]
        }

        nextWaiterID &+= 1
        let waiterID = nextWaiterID

        return await withCheckedContinuation { (continuation: CheckedContinuation<Entry?, Never>) in
            waiters[key, default: []].append(Waiter(id: waiterID, continuation: continuation))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(max(20, timeoutMs)))
                guard let self else { return }
                self.resumeWaiter(for: key, waiterID: waiterID, result: self.entries[key])
            }
        }
    }

    public func invalidate(for key: String) {
        cancelInFlight(for: key)
        entries.removeValue(forKey: key)
        resumeWaiters(for: key, result: nil)
    }

    public func invalidateAll() {
        for entry in inFlightTasks.values {
            entry.task.cancel()
        }
        inFlightTasks.removeAll()
        entries.removeAll()
        for key in Array(waiters.keys) {
            resumeWaiters(for: key, result: nil)
        }
    }

    public func resumeWaiters(for key: String, result: Entry?) {
        guard let pending = waiters.removeValue(forKey: key), !pending.isEmpty else { return }
        for waiter in pending {
            waiter.continuation.resume(returning: result)
        }
    }

    private func resumeWaiter(for key: String, waiterID: UInt64, result: Entry?) {
        guard var pending = waiters[key],
              let index = pending.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        let waiter = pending.remove(at: index)
        if pending.isEmpty {
            waiters.removeValue(forKey: key)
        } else {
            waiters[key] = pending
        }
        waiter.continuation.resume(returning: result)
    }

    private func evictIfNeeded() {
        guard entries.count > maxEntries else { return }
        let sorted = entries.sorted { $0.value.timestamp < $1.value.timestamp }
        for entry in sorted.prefix(entries.count - maxEntries) {
            entries.removeValue(forKey: entry.key)
        }
    }
}
