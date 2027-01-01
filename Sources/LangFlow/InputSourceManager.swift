import Carbon
import Foundation
import LangFlowCore
import os

public enum SwitchReason: Sendable {
    case inputFocus, typingKey, manualTest
}

@MainActor
public final class InputSourceManager: ObservableObject {
    @Published public private(set) var availableInputSources: [InputSourceDescriptor] = []
    @Published public private(set) var currentInputSource: InputSourceDescriptor?

    public var onInputSourceChanged: ((InputSourceDescriptor, Bool) -> Void)?
    public var onNotchDisplayEvent: ((InputSourceDescriptor, Bool) -> Void)?

    private var rawSourcesByID: [String: TISInputSource] = [:]
    private var descriptorsByID: [String: InputSourceDescriptor] = [:]
    private var asciiLayoutID: String?
    private let observers = ObserverBag()
    private let tasks = TaskBag()
    private let waiter = SingleShotWaiter()

    private var switchGeneration: UInt64 = 0 {
        didSet {
            let gen = switchGeneration
            generationLock.withLock { $0 = gen }
        }
    }
    private let generationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private var programmaticSuppressionUntil: Date = .distantPast
    private var lastProgrammaticTargetID: String?
    private var lastNotifiedSourceID: String?
    private var isInIntermediateFlush = false
    private var waitingForSourceID: String?
    private var lastNotchEmittedID: String?
    private var lastNotchEmitGeneration: UInt64 = 0

    public init() {
        reloadAvailableSources()
        refreshCurrentSource()
        lastNotifiedSourceID = currentInputSource?.id
        registerNotifications()
    }

    public func handleSystemWake() {
        observers.removeDistributed()
        registerNotifications()
        reloadAvailableSources()
        handleSelectedSourceChanged()
    }

    public func descriptor(for id: String) -> InputSourceDescriptor? { descriptorsByID[id] }

    public func reloadAvailableSources() {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as CFString,
            kTISPropertyInputSourceIsEnabled: true,
            kTISPropertyInputSourceIsSelectCapable: true
        ]
        guard let cfList = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() else { return }

        let allowedTypes: Set<String> = [
            kTISTypeKeyboardLayout as String,
            kTISTypeKeyboardInputMode as String,
            kTISTypeKeyboardInputMethodWithoutModes as String
        ]
        let keyboardCategory = kTISCategoryKeyboardInputSource as String

        var newMap: [String: TISInputSource] = [:]
        var newDescMap: [String: InputSourceDescriptor] = [:]
        var descriptors: [InputSourceDescriptor] = []
        var detectedASCII: String?

        for item in (cfList as NSArray) {
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == TISInputSourceGetTypeID() else { continue }
            let source = unsafeDowncast(ref, to: TISInputSource.self)

            guard stringProperty(source, key: kTISPropertyInputSourceCategory) == keyboardCategory,
                  boolProperty(source, key: kTISPropertyInputSourceIsEnabled) == true,
                  boolProperty(source, key: kTISPropertyInputSourceIsSelectCapable) == true,
                  let sourceType = stringProperty(source, key: kTISPropertyInputSourceType),
                  allowedTypes.contains(sourceType),
                  let id = stringProperty(source, key: kTISPropertyInputSourceID), !id.isEmpty,
                  newMap[id] == nil else { continue }

            if sourceType == (kTISTypeKeyboardLayout as String),
               boolProperty(source, key: kTISPropertyInputSourceIsASCIICapable) == true {
                if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" || detectedASCII == nil {
                    detectedASCII = id
                }
            }

            let desc = makeDescriptor(from: source, id: id, sourceType: sourceType)
            newMap[id] = source
            newDescMap[id] = desc
            descriptors.append(desc)
        }

        descriptors.sort { lhs, rhs in
            if lhs.isIME != rhs.isIME { return !lhs.isIME }
            return lhs.localizedName.localizedCaseInsensitiveCompare(rhs.localizedName) == .orderedAscending
        }

        rawSourcesByID = newMap
        descriptorsByID = newDescMap
        asciiLayoutID = detectedASCII
        availableInputSources = descriptors
        refreshCurrentSource()
    }

    public func refreshCurrentSource() {
        guard let currentRef = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = stringProperty(currentRef, key: kTISPropertyInputSourceID) else { return }
        if rawSourcesByID[id] == nil { rawSourcesByID[id] = currentRef }
        if let found = descriptorsByID[id] {
            currentInputSource = found
        } else {
            let desc = makeDescriptor(from: currentRef, id: id)
            descriptorsByID[id] = desc
            currentInputSource = desc
        }
    }

    public func pollForManualSwitchChange() {
        handleSelectedSourceChanged()
    }

    @discardableResult
    public func selectInputSource(id: String, reason: SwitchReason, useIMEWorkaround: Bool) -> Bool {
        refreshCurrentSource()
        guard currentInputSource?.id != id else { return false }
        if rawSourcesByID[id] == nil { reloadAvailableSources() }
        guard let targetSource = rawSourcesByID[id] else { return false }
        return performSelect(target: targetSource, id: id, reason: reason, useIMEWorkaround: useIMEWorkaround)
    }

    @discardableResult
    public func selectInputSourceAndWait(
        id: String,
        reason: SwitchReason,
        useIMEWorkaround: Bool,
        maxWaitMilliseconds: Int = 110
    ) async -> Bool {
        guard selectInputSource(id: id, reason: reason, useIMEWorkaround: useIMEWorkaround) else { return false }

        let targetIsIME = descriptor(for: id)?.isIME ?? false
        let myGen = switchGeneration
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(max(20, maxWaitMilliseconds)))
        let settleMs = isInIntermediateFlush ? 25 : (targetIsIME ? 12 : 8)

        refreshCurrentSource()
        if isInIntermediateFlush || currentInputSource?.id != id {
            waitingForSourceID = id
            await waiter.wait(until: deadline) { [weak self] in
                guard let self else { return true }
                return self.generationLock.withLock { $0 != myGen }
            }
        }
        if ContinuousClock.now < deadline {
            try? await Task.sleep(for: min(ContinuousClock.now.duration(to: deadline), .milliseconds(settleMs)))
        }

        refreshCurrentSource()
        if let desc = (currentInputSource?.id == id ? currentInputSource : nil) ?? descriptor(for: id) {
            emitNotchIfNeeded(desc, isProgrammatic: true, generation: myGen)
        }
        return true
    }

    private func performSelect(target: TISInputSource, id: String, reason: SwitchReason, useIMEWorkaround: Bool) -> Bool {
        let previousIsIME = currentInputSource?.isIME ?? false
        let targetIsIME = descriptor(for: id)?.isIME ?? false

        tasks.cancel(forKey: "retry")
        waitingForSourceID = nil
        waiter.signal()
        switchGeneration &+= 1
        let myGen = switchGeneration
        isInIntermediateFlush = false

        lastProgrammaticTargetID = id
        extendSuppression(seconds: 0.30)

        let needsFlush = InputSourceSwitchPolicy.shouldUseIMEFlushBounce(
            previousIsIME: previousIsIME,
            targetIsIME: targetIsIME,
            useIMEWorkaround: useIMEWorkaround,
            hasFlushLayout: asciiLayoutID != nil,
            targetIsFlushLayout: asciiLayoutID == id
        )

        if needsFlush, let flushID = asciiLayoutID, let flushSource = rawSourcesByID[flushID] {
            isInIntermediateFlush = true
            guard TISSelectInputSource(flushSource) == noErr else {
                isInIntermediateFlush = false
                return false
            }
            tasks.set(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(15))
                guard let self, self.switchGeneration == myGen, let targetRef = self.rawSourcesByID[id] else {
                    if let self, self.switchGeneration == myGen {
                        self.isInIntermediateFlush = false
                        self.waitingForSourceID = nil
                        self.waiter.signal()
                    }
                    return
                }
                self.isInIntermediateFlush = false
                self.lastProgrammaticTargetID = id
                self.extendSuppression(seconds: 0.25)
                TISSelectInputSource(targetRef)
                self.refreshCurrentSource()
                if let desc = self.currentInputSource, desc.id == id {
                    self.lastNotifiedSourceID = id
                    self.signalIfWaiting(for: id)
                    self.onInputSourceChanged?(desc, true)
                    self.emitNotchIfNeeded(desc, isProgrammatic: true, generation: myGen)
                }
                if reason == .inputFocus {
                    try? await Task.sleep(for: .milliseconds(60))
                    guard self.switchGeneration == myGen else { return }
                    self.reselectTargetIfMismatch(id: id)
                }
            }, forKey: "retry")
            return true
        }

        guard TISSelectInputSource(target) == noErr else { return false }
        refreshCurrentSource()
        if let desc = currentInputSource, desc.id == id {
            lastNotifiedSourceID = id
            onInputSourceChanged?(desc, true)
            emitNotchIfNeeded(desc, isProgrammatic: true, generation: myGen)
        }

        if useIMEWorkaround && targetIsIME {
            scheduleVerification(delayMs: reason == .typingKey ? 20 : 35, retryOnMismatch: true, targetID: id, generation: myGen)
        } else if reason == .inputFocus {
            scheduleVerification(delayMs: 60, retryOnMismatch: true, targetID: id, generation: myGen)
        } else if currentInputSource?.id != id {
            scheduleVerification(delayMs: 35, retryOnMismatch: false, targetID: id, generation: myGen)
        }
        return true
    }

    private func reselectTargetIfMismatch(id: String) {
        refreshCurrentSource()
        if currentInputSource?.id != id, let targetRef = rawSourcesByID[id] {
            lastProgrammaticTargetID = id
            extendSuppression(seconds: 0.25)
            TISSelectInputSource(targetRef)
            refreshCurrentSource()
        }
    }

    private func scheduleVerification(delayMs: Int, retryOnMismatch: Bool, targetID: String, generation: UInt64) {
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, self.switchGeneration == generation else { return }
            if retryOnMismatch { self.reselectTargetIfMismatch(id: targetID) } else { self.refreshCurrentSource() }
            guard let desc = self.currentInputSource, desc.id == targetID else { return }
            let changed = (self.lastNotifiedSourceID != targetID)
            self.lastNotifiedSourceID = targetID
            self.signalIfWaiting(for: targetID)
            if changed { self.onInputSourceChanged?(desc, true) }
            self.emitNotchIfNeeded(desc, isProgrammatic: true, generation: generation)
        }, forKey: "retry")
    }

    private func signalIfWaiting(for sourceID: String) {
        guard !isInIntermediateFlush, waitingForSourceID == sourceID else { return }
        waitingForSourceID = nil
        waiter.signal()
    }

    private func emitNotchIfNeeded(_ descriptor: InputSourceDescriptor, isProgrammatic: Bool, generation: UInt64) {
        if isProgrammatic, lastNotchEmitGeneration == generation, lastNotchEmittedID == descriptor.id { return }
        lastNotchEmittedID = descriptor.id
        lastNotchEmitGeneration = generation
        onNotchDisplayEvent?(descriptor, isProgrammatic)
    }

    private func extendSuppression(seconds: TimeInterval) {
        let candidate = Date().addingTimeInterval(seconds)
        if candidate > programmaticSuppressionUntil { programmaticSuppressionUntil = candidate }
    }

    private func registerNotifications() {
        let dnc = DistributedNotificationCenter.default()
        observers.addDistributed(dnc.addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSelectedSourceChanged() }
        })
        observers.addDistributed(dnc.addObserver(
            forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAvailableSources() }
        })
    }

    private func handleSelectedSourceChanged() {
        refreshCurrentSource()
        guard let current = currentInputSource, !isInIntermediateFlush else { return }
        signalIfWaiting(for: current.id)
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

    private func stringProperty(_ source: TISInputSource, key: CFString) -> String? {
        TISGetInputSourceProperty(source, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }

    private func boolProperty(_ source: TISInputSource, key: CFString) -> Bool? {
        TISGetInputSourceProperty(source, key).map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) }
    }

    private func stringArrayProperty(_ source: TISInputSource, key: CFString) -> [String] {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return [] }
        return (Unmanaged<CFArray>.fromOpaque(ptr).takeUnretainedValue() as NSArray).compactMap { $0 as? String }
    }
}
