// Manages macOS keyboard input sources (listing, switching, and watching manual changes).
import Carbon
import Foundation
import LangFlowCore

/// Why an input source switch was requested.
public enum SwitchReason: Sendable {
    case inputFocus
    case typingKey
    case manualTest
}

@MainActor
public final class InputSourceManager: ObservableObject {
    @Published public private(set) var availableInputSources: [InputSourceDescriptor] = []
    @Published public private(set) var currentInputSource: InputSourceDescriptor?

    /// Invoked whenever the active keyboard input source changes.
    /// The `Bool` parameter is `true` if triggered programmatically by LangFlow.
    public var onInputSourceChanged: ((InputSourceDescriptor, Bool) -> Void)?

    /// Invoked for genuine input source transitions (both manual and programmatic),
    /// suppressing launch initialization and intermediate CJK ASCII flush bounces.
    public var onNotchDisplayEvent: ((InputSourceDescriptor, Bool) -> Void)?

    private var rawSourcesByID: [String: TISInputSource] = [:]
    private var descriptorsByID: [String: InputSourceDescriptor] = [:]
    private var asciiLayoutID: String?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var switchGeneration: UInt64 = 0
    private var programmaticSuppressionUntil: Date = .distantPast
    private var lastProgrammaticTargetID: String?
    private var lastNotifiedSourceID: String?
    nonisolated(unsafe) private var pendingRetryTask: Task<Void, Never>?
    nonisolated(unsafe) private var reconciliationTask: Task<Void, Never>?
    private var isInIntermediateFlush: Bool = false
    private var waitingForSourceID: String?
    private var waitContinuation: CheckedContinuation<Void, Never>?
    private var lastNotchEmittedID: String?
    private var lastNotchEmitGeneration: UInt64 = 0

    public init() {
        reloadAvailableSources()
        refreshCurrentSource()
        lastNotifiedSourceID = currentInputSource?.id
        registerNotifications()
        startReconciliationLoop()
    }

    deinit {
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        pendingRetryTask?.cancel()
        reconciliationTask?.cancel()
    }

    /// Re-registers distributed notifications and refreshes cached TISInputSource handles after system wake.
    public func handleSystemWake() {
        let dnc = DistributedNotificationCenter.default()
        for observer in observers {
            dnc.removeObserver(observer)
        }
        observers.removeAll()
        registerNotifications()
        reloadAvailableSources()
        handleSelectedSourceChanged()
    }

    private func startReconciliationLoop() {
        reconciliationTask?.cancel()
        reconciliationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled else { return }
                self.pollForManualSwitchChange()
            }
        }
    }

    public func descriptor(for id: String) -> InputSourceDescriptor? {
        descriptorsByID[id]
    }

    public func reloadAvailableSources() {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as CFString,
            kTISPropertyInputSourceIsEnabled: true,
            kTISPropertyInputSourceIsSelectCapable: true
        ]
        guard let cfList = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() else {
            return
        }
        let sources = (cfList as NSArray).compactMap { item -> TISInputSource? in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == TISInputSourceGetTypeID() else {
                return nil
            }
            return unsafeDowncast(ref, to: TISInputSource.self)
        }

        var newMap: [String: TISInputSource] = [:]
        var newDescriptorMap: [String: InputSourceDescriptor] = [:]
        var descriptors: [InputSourceDescriptor] = []
        var detectedASCIILayout: String?

        let allowedTypes: Set<String> = [
            kTISTypeKeyboardLayout as String,
            kTISTypeKeyboardInputMode as String,
            kTISTypeKeyboardInputMethodWithoutModes as String
        ]

        let keyboardCategory = kTISCategoryKeyboardInputSource as String

        for source in sources {
            guard let category = stringProperty(source, key: kTISPropertyInputSourceCategory),
                  category == keyboardCategory else {
                continue
            }

            guard boolProperty(source, key: kTISPropertyInputSourceIsEnabled) == true,
                  boolProperty(source, key: kTISPropertyInputSourceIsSelectCapable) == true else {
                continue
            }

            guard let sourceType = stringProperty(source, key: kTISPropertyInputSourceType),
                  allowedTypes.contains(sourceType) else {
                continue
            }

            guard let id = stringProperty(source, key: kTISPropertyInputSourceID),
                  !id.isEmpty else {
                continue
            }

            if newMap[id] != nil {
                continue
            }

            if sourceType == (kTISTypeKeyboardLayout as String),
               boolProperty(source, key: kTISPropertyInputSourceIsASCIICapable) == true {
                if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" || detectedASCIILayout == nil {
                    detectedASCIILayout = id
                }
            }

            let descriptor = makeDescriptor(from: source, id: id, sourceType: sourceType)

            newMap[id] = source
            newDescriptorMap[id] = descriptor
            descriptors.append(descriptor)
        }

        // Stable, intuitive ordering: layouts first (alphabetical), then IME input modes (alphabetical)
        descriptors.sort { lhs, rhs in
            if lhs.isIME != rhs.isIME {
                return !lhs.isIME
            }
            return lhs.localizedName.localizedCaseInsensitiveCompare(rhs.localizedName) == .orderedAscending
        }

        self.rawSourcesByID = newMap
        self.descriptorsByID = newDescriptorMap
        self.asciiLayoutID = detectedASCIILayout
        self.availableInputSources = descriptors
        refreshCurrentSource()
    }

    public func refreshCurrentSource() {
        guard let currentRef = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return
        }
        guard let id = stringProperty(currentRef, key: kTISPropertyInputSourceID) else {
            return
        }

        if rawSourcesByID[id] == nil {
            // Current source might have been newly enabled
            rawSourcesByID[id] = currentRef
        }

        if let found = descriptorsByID[id] {
            currentInputSource = found
        } else {
            let desc = makeDescriptor(from: currentRef, id: id)
            descriptorsByID[id] = desc
            currentInputSource = desc
        }
    }

    private func makeDescriptor(from source: TISInputSource, id: String, sourceType: String? = nil) -> InputSourceDescriptor {
        let resolvedType = sourceType ?? stringProperty(source, key: kTISPropertyInputSourceType) ?? ""
        return InputSourceDescriptor(
            id: id,
            localizedName: stringProperty(source, key: kTISPropertyLocalizedName) ?? id,
            languages: stringArrayProperty(source, key: kTISPropertyInputSourceLanguages),
            isInputMode: resolvedType == (kTISTypeKeyboardInputMode as String),
            sourceType: resolvedType
        )
    }

    /// Cheap manual-switch probe invoked shortly after CapsLock / Globe / Ctrl+Space etc.
    /// Deduplicates via `lastNotifiedSourceID` so the subsequent distributed notification never double-fires.
    public func pollForManualSwitchChange() {
        handleSelectedSourceChanged()
    }

    /// Selects the specified input source.
    /// Returns `true` if a switch was actually performed (i.e., target differed from current and succeeded).
    @discardableResult
    public func selectInputSource(
        id: String,
        reason: SwitchReason,
        useIMEWorkaround: Bool
    ) -> Bool {
        refreshCurrentSource()

        guard currentInputSource?.id != id else {
            return false
        }

        if rawSourcesByID[id] == nil {
            reloadAvailableSources()
        }
        guard let targetSource = rawSourcesByID[id] else {
            return false
        }
        return performSelect(target: targetSource, id: id, reason: reason, useIMEWorkaround: useIMEWorkaround)
    }

    /// Selects the specified input source and awaits system confirmation (with a hard ceiling
    /// so buffered typing keys never stall or drop).
    @discardableResult
    public func selectInputSourceAndWait(
        id: String,
        reason: SwitchReason,
        useIMEWorkaround: Bool,
        maxWaitMilliseconds: Int = 110
    ) async -> Bool {
        guard selectInputSource(id: id, reason: reason, useIMEWorkaround: useIMEWorkaround) else {
            return false
        }

        let targetIsIME = descriptor(for: id)?.isIME ?? false
        let myGeneration = switchGeneration
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(max(20, maxWaitMilliseconds)))

        let settleMs = isInIntermediateFlush ? 25 : (targetIsIME ? 12 : 8)
        await waitForSource(id: id, generation: myGeneration, deadline: deadline)
        if ContinuousClock.now < deadline {
            let remaining = ContinuousClock.now.duration(to: deadline)
            try? await Task.sleep(for: min(remaining, .milliseconds(settleMs)))
        }

        refreshCurrentSource()
        if let desc = (currentInputSource?.id == id ? currentInputSource : nil) ?? descriptor(for: id) {
            emitNotchIfNeeded(desc, isProgrammatic: true, generation: myGeneration)
        }
        return true
    }

    private func waitForSource(id: String, generation: UInt64, deadline: ContinuousClock.Instant) async {
        refreshCurrentSource()
        if !isInIntermediateFlush && currentInputSource?.id == id {
            return
        }

        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if let existing = waitContinuation {
                waitContinuation = nil
                waitingForSourceID = nil
                existing.resume()
            }
            waitingForSourceID = id
            waitContinuation = continuation

            Task { @MainActor [weak self] in
                try? await Task.sleep(for: remaining)
                guard let self, self.switchGeneration == generation else { return }
                self.resumeWaiterIfMatches(force: true)
            }
        }
    }

    private func resumeWaiterIfMatches(sourceID: String? = nil, force: Bool = false) {
        guard let continuation = waitContinuation else { return }
        if force || (!isInIntermediateFlush && sourceID != nil && sourceID == waitingForSourceID) {
            waitContinuation = nil
            waitingForSourceID = nil
            continuation.resume()
        }
    }

    private func performSelect(
        target: TISInputSource,
        id: String,
        reason: SwitchReason,
        useIMEWorkaround: Bool
    ) -> Bool {
        let previousID = currentInputSource?.id
        let previousIsIME = previousID.flatMap { descriptor(for: $0)?.isIME } ?? false
        let targetIsIME = descriptor(for: id)?.isIME ?? false

        pendingRetryTask?.cancel()
        resumeWaiterIfMatches(force: true)
        switchGeneration &+= 1
        let myGeneration = switchGeneration
        isInIntermediateFlush = false

        // Mark upcoming Carbon notifications for this target as programmatic so .rememberLast won't misattribute them.
        lastProgrammaticTargetID = id
        extendProgrammaticSuppression(seconds: 0.30)

        let needsFlushBounce = InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: previousIsIME,
            targetIsIME: targetIsIME,
            useIMEWorkaround: useIMEWorkaround,
            hasFlushLayout: asciiLayoutID != nil,
            targetIsFlushLayout: asciiLayoutID == id
        )

        if needsFlushBounce,
           let flushID = asciiLayoutID,
           let flushSource = rawSourcesByID[flushID] {
            // Only IME -> different IME: flush directly through ASCII layout (2 TIS calls instead of 3).
            isInIntermediateFlush = true
            let flushStatus = TISSelectInputSource(flushSource)
            guard flushStatus == noErr else {
                isInIntermediateFlush = false
                return false
            }
            pendingRetryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(15))
                guard let self, self.switchGeneration == myGeneration,
                      let targetRef = self.rawSourcesByID[id] else {
                    if let self, self.switchGeneration == myGeneration {
                        self.isInIntermediateFlush = false
                        self.resumeWaiterIfMatches(force: true)
                    }
                    return
                }
                self.isInIntermediateFlush = false
                self.lastProgrammaticTargetID = id
                self.extendProgrammaticSuppression(seconds: 0.25)
                TISSelectInputSource(targetRef)
                self.refreshCurrentSource()
                if let desc = self.currentInputSource, desc.id == id {
                    self.lastNotifiedSourceID = id
                    self.resumeWaiterIfMatches(sourceID: id)
                    self.onInputSourceChanged?(desc, true)
                    self.emitNotchIfNeeded(desc, isProgrammatic: true, generation: myGeneration)
                }

                if reason == .inputFocus {
                    try? await Task.sleep(for: .milliseconds(60))
                    guard self.switchGeneration == myGeneration else { return }
                    self.reselectTargetIfMismatch(id: id)
                }
            }
            return true
        }

        // Standard fast path: all layout <-> layout and layout <-> IME transitions (e.g. Spanish - ISO -> Pinyin)
        let status = TISSelectInputSource(target)
        guard status == noErr else {
            return false
        }

        refreshCurrentSource()

        if let desc = currentInputSource, desc.id == id {
            lastNotifiedSourceID = id
            onInputSourceChanged?(desc, true)
            emitNotchIfNeeded(desc, isProgrammatic: true, generation: myGeneration)
        }

        if useIMEWorkaround && targetIsIME {
            let checkDelayMs = (reason == .typingKey) ? 20 : 35
            scheduleVerificationTask(delayMs: checkDelayMs, retryOnMismatch: true, targetID: id, generation: myGeneration)
        } else if reason == .inputFocus {
            // Re-verify after focus/app activation settles (~60ms) so macOS focus transition doesn't revert the switch.
            scheduleVerificationTask(delayMs: 60, retryOnMismatch: true, targetID: id, generation: myGeneration)
        } else if currentInputSource?.id != id {
            // Async confirmation fallback for non-inputFocus paths (e.g. manualTest / typingKey without IME workaround)
            scheduleVerificationTask(delayMs: 35, retryOnMismatch: false, targetID: id, generation: myGeneration)
        }

        return true
    }

    private func reselectTargetIfMismatch(id: String) {
        refreshCurrentSource()
        if currentInputSource?.id != id, let targetRef = rawSourcesByID[id] {
            lastProgrammaticTargetID = id
            extendProgrammaticSuppression(seconds: 0.25)
            TISSelectInputSource(targetRef)
            refreshCurrentSource()
        }
    }

    private func notifyVerifiedSelection(id: String, generation: UInt64) {
        guard let desc = currentInputSource, desc.id == id else { return }
        let changed = (lastNotifiedSourceID != id)
        lastNotifiedSourceID = id
        resumeWaiterIfMatches(sourceID: id)
        if changed {
            onInputSourceChanged?(desc, true)
        }
        emitNotchIfNeeded(desc, isProgrammatic: true, generation: generation)
    }

    private func scheduleVerificationTask(delayMs: Int, retryOnMismatch: Bool, targetID: String, generation: UInt64) {
        pendingRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, self.switchGeneration == generation else { return }
            if retryOnMismatch {
                self.reselectTargetIfMismatch(id: targetID)
            } else {
                self.refreshCurrentSource()
            }
            self.notifyVerifiedSelection(id: targetID, generation: generation)
        }
    }

    private func emitNotchIfNeeded(_ descriptor: InputSourceDescriptor, isProgrammatic: Bool, generation: UInt64) {
        if isProgrammatic, lastNotchEmitGeneration == generation, lastNotchEmittedID == descriptor.id {
            return
        }
        lastNotchEmittedID = descriptor.id
        lastNotchEmitGeneration = generation
        onNotchDisplayEvent?(descriptor, isProgrammatic)
    }

    private func extendProgrammaticSuppression(seconds: TimeInterval) {
        let candidate = Date().addingTimeInterval(seconds)
        if candidate > programmaticSuppressionUntil {
            programmaticSuppressionUntil = candidate
        }
    }

    private func registerNotifications() {
        let dnc = DistributedNotificationCenter.default()

        let selectedObserver = dnc.addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSelectedSourceChanged()
            }
        }

        let enabledObserver = dnc.addObserver(
            forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadAvailableSources()
            }
        }

        observers = [selectedObserver, enabledObserver]
    }

    private func handleSelectedSourceChanged() {
        refreshCurrentSource()
        guard let current = currentInputSource else { return }

        if isInIntermediateFlush {
            return
        }

        resumeWaiterIfMatches(sourceID: current.id)

        // Decoupled from `currentInputSource` so earlier refreshCurrentSource() calls
        // (e.g. MenuBarController.menuWillOpen) can never swallow a manual switch event.
        guard current.id != lastNotifiedSourceID else { return }
        lastNotifiedSourceID = current.id

        let isProgrammatic = InputSourceSwitchPolicy.isProgrammaticChange(
            currentID: current.id,
            expectedTargetID: lastProgrammaticTargetID,
            now: Date(),
            suppressionUntil: programmaticSuppressionUntil
        )
        onInputSourceChanged?(current, isProgrammatic)
        if isProgrammatic {
            emitNotchIfNeeded(current, isProgrammatic: true, generation: switchGeneration)
        } else {
            lastProgrammaticTargetID = nil
            lastNotchEmittedID = current.id
            onNotchDisplayEvent?(current, false)
        }
    }

    // MARK: - Carbon CF Property Helpers (Get Rule: takeUnretainedValue)

    private func stringProperty(_ source: TISInputSource, key: CFString) -> String? {
        guard let rawPtr = TISGetInputSourceProperty(source, key) else {
            return nil
        }
        let cfStr = Unmanaged<CFString>.fromOpaque(rawPtr).takeUnretainedValue()
        return cfStr as String
    }

    private func boolProperty(_ source: TISInputSource, key: CFString) -> Bool? {
        guard let rawPtr = TISGetInputSourceProperty(source, key) else {
            return nil
        }
        let cfBool = Unmanaged<CFBoolean>.fromOpaque(rawPtr).takeUnretainedValue()
        return CFBooleanGetValue(cfBool)
    }

    private func stringArrayProperty(_ source: TISInputSource, key: CFString) -> [String] {
        guard let rawPtr = TISGetInputSourceProperty(source, key) else {
            return []
        }
        let cfArray = Unmanaged<CFArray>.fromOpaque(rawPtr).takeUnretainedValue()
        return (cfArray as NSArray).compactMap { $0 as? String }
    }
}
