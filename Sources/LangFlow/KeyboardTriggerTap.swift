import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os

private struct KeyboardTapFastState: Sendable {
    var isTrusted = false
    var isSecureInput = false
    var suppressPeekShortcut = false
    var peekShortcut = PeekShortcutSettings()
    var shouldInterceptFirstPrintableKey = false
    var shouldNotifyConfirmedTyping = false
}

private struct BufferedKeyEvent: Sendable {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
    let isKeyDown: Bool
}

private struct TapSharedState {
    var fast = KeyboardTapFastState()
    var isBuffering = false
    var bufferingStartedUptime: TimeInterval = 0
    var bufferedEvents: [BufferedKeyEvent] = []
}

private struct TapRuntimeState: @unchecked Sendable {
    var eventTap: CFMachPort?
    var runLoop: CFRunLoop?
    var isStopped = false
    var isStarted = false
}

private final class TapThreadWorker: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.langflow.app", category: "keytap")
    private static let replayMagicTag: Int64 = 0x4C46_5250_4C59_0001
    private static let maxBufferedEvents = 16
    private static let wKeyCode: UInt16 = 13
    private static let spaceKeyCode: UInt16 = 49
    private static let capsLockKeyCode: UInt16 = 57
    private static let fnGlobeKeyCode: UInt16 = 179

    private let sharedState: OSAllocatedUnfairLock<TapSharedState>
    private let runtimeState = OSAllocatedUnfairLock(initialState: TapRuntimeState())
    private weak var owner: KeyboardTriggerTap?

    init(sharedState: OSAllocatedUnfairLock<TapSharedState>, owner: KeyboardTriggerTap) {
        self.sharedState = sharedState
        self.owner = owner
    }

    var isRunning: Bool {
        runtimeState.withLock { s in
            guard !s.isStopped, let tap = s.eventTap else { return false }
            return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
        }
    }

    var isStarting: Bool { runtimeState.withLock { !$0.isStopped && !$0.isStarted } }

    var isAliveOrStarting: Bool {
        runtimeState.withLock { s in
            guard !s.isStopped else { return false }
            if !s.isStarted { return true }
            return s.eventTap.map(CFMachPortIsValid) ?? false
        }
    }

    func setTapEnabled(_ enabled: Bool) -> Bool {
        runtimeState.withLock { s in
            guard !s.isStopped, let tap = s.eventTap, CFMachPortIsValid(tap) else { return false }
            CGEvent.tapEnable(tap: tap, enable: enabled)
            return true
        }
    }

    func start() {
        let thread = Thread { [self] in self.runThreadLoop() }
        thread.name = "com.langflow.keytap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let handles = runtimeState.withLock { s -> UncheckedSendableBox<(CFMachPort?, CFRunLoop?)> in
            s.isStopped = true
            return UncheckedSendableBox(value: (s.eventTap, s.runLoop))
        }
        if let tap = handles.value.0, CFMachPortIsValid(tap) { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoop = handles.value.1 {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(runLoop) }
            CFRunLoopWakeUp(runLoop)
        }
    }

    private func runThreadLoop() {
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            return Unmanaged<TapThreadWorker>.fromOpaque(userInfo).takeUnretainedValue().handleEventOnTapThread(type: type, event: event)
        }

        guard !runtimeState.withLock({ $0.isStopped }),
              let port = CGEvent.tapCreate(
                  tap: .cgSessionEventTap,
                  place: .headInsertEventTap,
                  options: .defaultTap,
                  eventsOfInterest: mask,
                  callback: callback,
                  userInfo: refcon
              ) else {
            runtimeState.withLock { $0.isStarted = true }
            Self.logger.error("Failed to create CGEventTap")
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            runtimeState.withLock { $0.isStarted = true }
            return
        }

        let currentRunLoop = CFRunLoopGetCurrent()
        let portBox = UncheckedSendableBox(value: port)
        let loopBox = UncheckedSendableBox(value: currentRunLoop)
        let shouldRun = runtimeState.withLock { s -> Bool in
            guard !s.isStopped else { return false }
            s.eventTap = portBox.value
            s.runLoop = loopBox.value
            s.isStarted = true
            return true
        }
        guard shouldRun else {
            CFMachPortInvalidate(port)
            return
        }

        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        if !runtimeState.withLock({ $0.isStopped }) { CFRunLoopRun() }

        CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        runtimeState.withLock { s in
            s.eventTap = nil
            s.runLoop = nil
            s.isStopped = true
        }
    }

    private func disableTapImmediately() {
        runtimeState.withLock { s in
            if let tap = s.eventTap, CFMachPortIsValid(tap) { CGEvent.tapEnable(tap: tap, enable: false) }
        }
    }

    private func handleEventOnTapThread(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout {
            disableTapImmediately()
            let drained = drainBufferLocked()
            let owner = self.owner
            Task { @MainActor in owner?.handleTapDisabledByTimeout(worker: self, drainedEvents: drained) }
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByUserInput {
            let drained = drainBufferLocked()
            let owner = self.owner
            Task { @MainActor in owner?.handleTapDisabledByUserInput(worker: self, drainedEvents: drained) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.replayMagicTag {
            return Unmanaged.passUnretained(event)
        }

        let isKeyDown = (type == .keyDown)
        let isKeyUp = (type == .keyUp)
        let isFlagsChanged = (type == .flagsChanged)
        guard isKeyDown || isKeyUp || isFlagsChanged else { return Unmanaged.passUnretained(event) }

        enum FastAction {
            case passThrough, revokeAndPassThrough, consumeForPeek, notifyBrowserClose
            case notifyManualSwitch, notifyConfirmedTyping, swallowWhileBuffering
            case flushBuffer([BufferedKeyEvent])
            case interceptFirstPrintableKey(UInt16, CGEventFlags)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let now = ProcessInfo.processInfo.systemUptime

        let action: FastAction = sharedState.withLock { state in
            guard state.fast.isTrusted else {
                state.isBuffering = false
                state.bufferingStartedUptime = 0
                state.bufferedEvents.removeAll(keepingCapacity: false)
                return .revokeAndPassThrough
            }
            if state.fast.isSecureInput { return .passThrough }

            if isFlagsChanged {
                return (!state.isBuffering && (keyCode == Self.capsLockKeyCode || keyCode == Self.fnGlobeKeyCode))
                    ? .notifyManualSwitch : .passThrough
            }
            if !state.isBuffering, keyCode == Self.spaceKeyCode,
               !flags.intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty {
                return .notifyManualSwitch
            }
            if state.isBuffering {
                state.bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: isKeyDown))
                if (now - state.bufferingStartedUptime) >= 0.45 || state.bufferedEvents.count >= Self.maxBufferedEvents {
                    let drained = state.bufferedEvents
                    state.bufferedEvents.removeAll(keepingCapacity: true)
                    state.isBuffering = false
                    state.bufferingStartedUptime = 0
                    return .flushBuffer(drained)
                }
                return .swallowWhileBuffering
            }
            guard isKeyDown else { return .passThrough }

            if !state.fast.suppressPeekShortcut,
               Self.matchesPeekShortcut(keyCode: keyCode, flags: flags, expected: state.fast.peekShortcut) {
                return .consumeForPeek
            }
            if keyCode == Self.wKeyCode && flags.contains(.maskCommand)
                && !flags.contains(.maskShift) && !flags.contains(.maskAlternate) && !flags.contains(.maskControl) {
                return .notifyBrowserClose
            }

            let hasCmdCtrlOrOpt = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate)
            guard InputElementClassifier.isPrintableTypingKey(keyCode: keyCode, hasCommandControlOrOption: hasCmdCtrlOrOpt) else {
                return .passThrough
            }
            if state.fast.shouldInterceptFirstPrintableKey {
                state.fast.shouldInterceptFirstPrintableKey = false
                state.fast.shouldNotifyConfirmedTyping = false
                state.isBuffering = true
                state.bufferingStartedUptime = now
                state.bufferedEvents.removeAll(keepingCapacity: true)
                state.bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: true))
                return .interceptFirstPrintableKey(keyCode, flags)
            }
            if state.fast.shouldNotifyConfirmedTyping {
                state.fast.shouldNotifyConfirmedTyping = false
                return .notifyConfirmedTyping
            }
            return .passThrough
        }

        let owner = self.owner
        switch action {
        case .passThrough: return Unmanaged.passUnretained(event)
        case .revokeAndPassThrough:
            disableTapImmediately()
            Task { @MainActor in owner?.handleAccessibilityRevokedFromTap(worker: self) }
            return Unmanaged.passUnretained(event)
        case .consumeForPeek:
            Task { @MainActor in owner?.handlePeekShortcutTriggered(worker: self) }
            return nil
        case .notifyBrowserClose:
            Task { @MainActor in owner?.handleBrowserCloseShortcut(worker: self) }
            return Unmanaged.passUnretained(event)
        case .notifyManualSwitch:
            Task { @MainActor in owner?.handlePotentialManualSwitchKey(worker: self) }
            return Unmanaged.passUnretained(event)
        case .notifyConfirmedTyping:
            Task { @MainActor in owner?.handlePrintableKeyConfirmed(worker: self) }
            return Unmanaged.passUnretained(event)
        case .swallowWhileBuffering:
            return nil
        case .flushBuffer(let drained):
            Task { @MainActor in owner?.cancelReplayAndReplay(worker: self, events: drained) }
            return nil
        case .interceptFirstPrintableKey(let kc, let fl):
            Task { @MainActor in owner?.handleInterceptedFirstPrintableKey(worker: self, keyCode: kc, flags: fl) }
            return nil
        }
    }

    private func drainBufferLocked() -> [BufferedKeyEvent] {
        sharedState.withLock { state in
            let drained = state.bufferedEvents
            state.bufferedEvents.removeAll(keepingCapacity: true)
            state.isBuffering = false
            state.bufferingStartedUptime = 0
            return drained
        }
    }

    private static func matchesPeekShortcut(keyCode: UInt16, flags: CGEventFlags, expected: PeekShortcutSettings) -> Bool {
        guard expected.isEnabled, keyCode == expected.keyCode else { return false }
        var mods: ShortcutModifiers = []
        if flags.contains(.maskCommand) { mods.insert(.command) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        if flags.contains(.maskControl) { mods.insert(.control) }
        if flags.contains(.maskShift) { mods.insert(.shift) }
        return mods == expected.modifiers
    }
}

@MainActor
public final class KeyboardTriggerTap {
    public var onFirstTypingKeyIntercepted: ((_ keyCode: UInt16, _ flags: CGEventFlags) -> (() async -> Void)?)?
    public var onPrintableKeyConfirmed: (() -> Void)?
    public var onBrowserCloseShortcutDetected: (() -> Void)?
    public var onPotentialManualSwitchKey: (() -> Void)?
    public var onPeekShortcutTriggered: (() -> Void)?
    public var onAccessibilityRevoked: (() -> Void)?
    public var onCircuitTripped: (() -> Void)?

    private static let logger = Logger(subsystem: "com.langflow.app", category: "keytap")
    private static let replayMagicTag: Int64 = 0x4C46_5250_4C59_0001

    private let sharedState: OSAllocatedUnfairLock<TapSharedState>
    private let workerSlot = OSAllocatedUnfairLock<TapThreadWorker?>(initialState: nil)
    private let tasks = TaskBag()
    private var circuitBreaker = EventTapCircuitBreaker()

    public init() {
        var initial = TapSharedState()
        initial.fast.isTrusted = AccessibilityTrust.isFullyTrusted()
        initial.fast.isSecureInput = IsSecureEventInputEnabled()
        self.sharedState = OSAllocatedUnfairLock(initialState: initial)
    }

    deinit {
        tasks.cancelAll()
        workerSlot.withLock { $0 }?.stop()
    }

    private var worker: TapThreadWorker? {
        get { workerSlot.withLock { $0 } }
        set { workerSlot.withLock { $0 = newValue } }
    }

    public var isAccessibilityTrusted: Bool {
        get { sharedState.withLock { $0.fast.isTrusted } }
        set { sharedState.withLock { $0.fast.isTrusted = newValue } }
    }

    public var suppressPeekShortcut: Bool {
        get { sharedState.withLock { $0.fast.suppressPeekShortcut } }
        set { sharedState.withLock { $0.fast.suppressPeekShortcut = newValue } }
    }

    public func updatePeekShortcut(_ shortcut: PeekShortcutSettings) {
        sharedState.withLock { $0.fast.peekShortcut = shortcut }
    }

    public func updateSecureInput(_ isSecure: Bool) {
        sharedState.withLock { $0.fast.isSecureInput = isSecure }
    }

    public func updateTypingFastPath(shouldInterceptFirstPrintableKey: Bool, shouldNotifyConfirmedTyping: Bool) {
        sharedState.withLock { state in
            state.fast.shouldInterceptFirstPrintableKey = shouldInterceptFirstPrintableKey
            state.fast.shouldNotifyConfirmedTyping = shouldNotifyConfirmedTyping
        }
    }

    public var isRunning: Bool { worker?.isRunning ?? false }
    public var isCircuitOpen: Bool { circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime) }
    public var isTapActiveOrBackingOff: Bool {
        (worker?.isStarting == true) || isRunning || isCircuitOpen || tasks.contains("reenable")
    }

    public func ensureAlive() {
        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        updateSecureInput(IsSecureEventInputEnabled())
        guard trusted else {
            stop()
            onAccessibilityRevoked?()
            return
        }
        if circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime) { return }
        if let worker, worker.isAliveOrStarting {
            if !tasks.contains("reenable") && !worker.isRunning { _ = worker.setTapEnabled(true) }
            return
        }
        restart()
    }

    public func start() {
        guard worker == nil else { return }
        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        updateSecureInput(IsSecureEventInputEnabled())
        guard trusted else { return }
        let newWorker = TapThreadWorker(sharedState: sharedState, owner: self)
        worker = newWorker
        newWorker.start()
    }

    public func stop() {
        tasks.cancelAll()
        let drained = drainBuffer()
        if !drained.isEmpty && AccessibilityTrust.isFullyTrusted() { postSyntheticEvents(drained) }
        worker?.stop()
        worker = nil
    }

    public func restart() {
        circuitBreaker.reset()
        stop()
        start()
    }

    fileprivate func handleAccessibilityRevokedFromTap(worker: TapThreadWorker) {
        guard worker === self.worker else { return }
        stop()
        onAccessibilityRevoked?()
    }

    fileprivate func handlePeekShortcutTriggered(worker: TapThreadWorker) {
        guard worker === self.worker else { return }
        onPeekShortcutTriggered?()
    }

    fileprivate func handleBrowserCloseShortcut(worker: TapThreadWorker) {
        guard worker === self.worker else { return }
        onBrowserCloseShortcutDetected?()
    }

    fileprivate func handlePotentialManualSwitchKey(worker: TapThreadWorker) {
        guard worker === self.worker else { return }
        onPotentialManualSwitchKey?()
    }

    fileprivate func handlePrintableKeyConfirmed(worker: TapThreadWorker) {
        guard worker === self.worker else { return }
        onPrintableKeyConfirmed?()
    }

    fileprivate func handleTapDisabledByTimeout(worker: TapThreadWorker, drainedEvents: [BufferedKeyEvent]) {
        guard worker === self.worker else { return }
        tasks.cancel(forKey: "replay")
        tasks.cancel(forKey: "watchdog")

        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        guard trusted else {
            stop()
            onAccessibilityRevoked?()
            return
        }
        if !drainedEvents.isEmpty { postSyntheticEvents(drainedEvents) }

        switch circuitBreaker.recordTimeout(now: ProcessInfo.processInfo.systemUptime) {
        case .reenableAfter(let delay):
            scheduleReenable(after: delay)
        case .tripCircuit:
            tasks.cancel(forKey: "reenable")
            onCircuitTripped?()
        }
    }

    fileprivate func handleTapDisabledByUserInput(worker: TapThreadWorker, drainedEvents: [BufferedKeyEvent]) {
        guard worker === self.worker else { return }
        tasks.cancel(forKey: "replay")
        tasks.cancel(forKey: "watchdog")
        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        guard trusted else {
            stop()
            onAccessibilityRevoked?()
            return
        }
        if !drainedEvents.isEmpty { postSyntheticEvents(drainedEvents) }
        if !circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime), !tasks.contains("reenable") {
            scheduleReenable(after: 0.5)
        }
    }

    fileprivate func handleInterceptedFirstPrintableKey(worker: TapThreadWorker, keyCode: UInt16, flags: CGEventFlags) {
        guard worker === self.worker else { return }
        if IsSecureEventInputEnabled() {
            updateSecureInput(true)
            flushAndReplayBuffer()
            return
        }
        guard let performSwitch = onFirstTypingKeyIntercepted?(keyCode, flags) else {
            flushAndReplayBuffer()
            return
        }

        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            if self.sharedState.withLock({ $0.isBuffering }) {
                self.tasks.cancel(forKey: "replay")
                self.flushAndReplayBuffer()
            }
        }, forKey: "watchdog")

        tasks.set(Task { @MainActor [weak self] in
            await performSwitch()
            guard let self else { return }
            self.tasks.cancel(forKey: "replay")
            self.flushAndReplayBuffer()
        }, forKey: "replay")
    }

    fileprivate func cancelReplayAndReplay(worker: TapThreadWorker, events: [BufferedKeyEvent]) {
        guard worker === self.worker else { return }
        tasks.cancel(forKey: "replay")
        tasks.cancel(forKey: "watchdog")
        guard !events.isEmpty, isAccessibilityTrusted else { return }
        postSyntheticEvents(events)
    }

    private func scheduleReenable(after delaySeconds: TimeInterval) {
        tasks.set(Task { @MainActor [weak self] in
            let ms = max(50, Int((delaySeconds * 1000.0).rounded()))
            try? await Task.sleep(for: .milliseconds(ms))
            guard let self, !Task.isCancelled else { return }
            self.tasks.cancel(forKey: "reenable")
            let trusted = AccessibilityTrust.isFullyTrusted()
            self.isAccessibilityTrusted = trusted
            guard trusted else {
                self.stop()
                self.onAccessibilityRevoked?()
                return
            }
            guard !self.circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime) else { return }
            if self.worker?.setTapEnabled(true) == true {
                Self.logger.info("Re-enabled CGEventTap after \(ms)ms")
            }
        }, forKey: "reenable")
    }

    private func flushAndReplayBuffer() {
        tasks.cancel(forKey: "watchdog")
        let events = drainBuffer()
        guard !events.isEmpty, isAccessibilityTrusted else { return }
        postSyntheticEvents(events)
    }

    private func drainBuffer() -> [BufferedKeyEvent] {
        sharedState.withLock { state in
            let events = state.bufferedEvents
            state.bufferedEvents.removeAll(keepingCapacity: true)
            state.isBuffering = false
            state.bufferingStartedUptime = 0
            return events
        }
    }

    private func postSyntheticEvents(_ events: [BufferedKeyEvent]) {
        for item in events {
            guard let synthetic = CGEvent(keyboardEventSource: nil, virtualKey: item.keyCode, keyDown: item.isKeyDown) else { continue }
            synthetic.flags = item.flags
            synthetic.setIntegerValueField(.eventSourceUserData, value: Self.replayMagicTag)
            synthetic.post(tap: .cgSessionEventTap)
        }
    }
}
