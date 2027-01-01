import Foundation
import os

public protocol TimestampedDetectionEntry {
    var timestamp: Date { get }
}

public func resolveDetectedInputSourceID(
    for outcome: DocumentLanguageOutcome,
    availableSources: [InputSourceDescriptor],
    settings: DocumentLanguageSettings
) -> String? {
    guard case .detected(let langCode, _, _) = outcome else { return nil }
    return LanguageInputSourceMapper.resolveInputSourceID(
        forLanguageCode: langCode,
        availableSources: availableSources,
        overrides: settings.languageInputSourceOverrides
    )
}

public final class SingleShotWaiter: Sendable {
    private let continuation = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)

    public init() {}

    deinit {
        signal()
    }

    public func signal() {
        let pending = continuation.withLock { slot -> CheckedContinuation<Void, Never>? in
            let current = slot
            slot = nil
            return current
        }
        pending?.resume()
    }

    public func wait(until deadline: ContinuousClock.Instant, isCancelled: @escaping @Sendable () -> Bool) async {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero, !isCancelled() else { return }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let previous = continuation.withLock { slot -> CheckedContinuation<Void, Never>? in
                let prev = slot
                slot = cont
                return prev
            }
            previous?.resume()

            Task { [weak self] in
                try? await Task.sleep(for: remaining)
                guard let self, !isCancelled() else { return }
                self.signal()
            }
        }
    }
}

@MainActor
public final class DetectionCacheStorage<Entry: TimestampedDetectionEntry & Sendable> {
    public struct InFlightTask {
        public let token: UInt64
        public let task: Task<Void, Never>
    }

    private struct Waiter: Sendable {
        let id: UInt64
        let continuation: CheckedContinuation<Entry?, Never>
    }

    public let maxEntries: Int
    public var entries: [String: Entry] = [:]
    public var inFlightTasks: [String: InFlightTask] = [:]
    private var nextToken: UInt64 = 0
    private var nextWaiterID: UInt64 = 0
    private let waiters = OSAllocatedUnfairLock<[String: [Waiter]]>(initialState: [:])

    public init(maxEntries: Int) {
        self.maxEntries = max(16, maxEntries)
    }

    deinit {
        let drained = waiters.withLock { map -> [Waiter] in
            let all = map.values.flatMap { $0 }
            map.removeAll()
            return all
        }
        for waiter in drained {
            waiter.continuation.resume(returning: nil)
        }
    }

    public func cachedResult(for key: String) -> Entry? { entries[key] }
    public func isInFlight(for key: String) -> Bool { inFlightTasks[key] != nil }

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
        if inFlightTasks[key] == nil { return entries[key] }

        nextWaiterID &+= 1
        let waiterID = nextWaiterID

        return await withCheckedContinuation { (continuation: CheckedContinuation<Entry?, Never>) in
            waiters.withLock { $0[key, default: []].append(Waiter(id: waiterID, continuation: continuation)) }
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
        for entry in inFlightTasks.values { entry.task.cancel() }
        inFlightTasks.removeAll()
        entries.removeAll()
        let drained = waiters.withLock { map -> [Waiter] in
            let all = map.values.flatMap { $0 }
            map.removeAll()
            return all
        }
        for waiter in drained {
            waiter.continuation.resume(returning: nil)
        }
    }

    public func resumeWaiters(for key: String, result: Entry?) {
        let pending = waiters.withLock { $0.removeValue(forKey: key) } ?? []
        for waiter in pending {
            waiter.continuation.resume(returning: result)
        }
    }

    private func resumeWaiter(for key: String, waiterID: UInt64, result: Entry?) {
        let waiter = waiters.withLock { map -> Waiter? in
            guard var pending = map[key], let index = pending.firstIndex(where: { $0.id == waiterID }) else {
                return nil
            }
            let found = pending.remove(at: index)
            if pending.isEmpty {
                map.removeValue(forKey: key)
            } else {
                map[key] = pending
            }
            return found
        }
        waiter?.continuation.resume(returning: result)
    }

    private func evictIfNeeded() {
        guard entries.count > maxEntries else { return }
        let sorted = entries.sorted { $0.value.timestamp < $1.value.timestamp }
        for entry in sorted.prefix(entries.count - maxEntries) {
            entries.removeValue(forKey: entry.key)
        }
    }
}
