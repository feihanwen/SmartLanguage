// Captures global keyboard events on a dedicated background thread to switch input sources before the first key is typed.
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os

private struct KeyboardTapFastState: Sendable {
    public var isTrusted: Bool = false
    public var isSecureInput: Bool = false
    public var suppressPeekShortcut: Bool = false
    public var peekShortcut: PeekShortcutSettings = PeekShortcutSettings()
    public var shouldInterceptFirstPrintableKey: Bool = false
    public var shouldNotifyConfirmedTyping: Bool = false
}

private struct BufferedKeyEvent: Sendable {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
    let isKeyDown: Bool
}

private struct TapSharedState {
    var fast = KeyboardTapFastState()
    var isBuffering: Bool = false
    var bufferingStartedUptime: TimeInterval = 0
    var bufferedEvents: [BufferedKeyEvent] = []
}

private struct TapRuntimeState: @unchecked Sendable {
    var eventTap: CFMachPort?
    var runLoop: CFRunLoop?
    var isStopped: Bool = false
    var isStarted: Bool = false
}

/// Runs a `CGEventTap` on a dedicated high-priority `Thread` + `CFRunLoop` completely isolated
/// from the main thread, performing zero IPC inside the event callback.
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
        runtimeState.withLock { state in
            guard !state.isStopped, let tap = state.eventTap else { return false }
            return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
        }
    }

    var isStarting: Bool {
        runtimeState.withLock { !$0.isStopped && !$0.isStarted }
    }

    var isAliveOrStarting: Bool {
        runtimeState.withLock { state in
            guard !state.isStopped else { return false }
            if !state.isStarted { return true }
            guard let tap = state.eventTap else { return false }
            return CFMachPortIsValid(tap)
        }
    }

    func setTapEnabled(_ enabled: Bool) -> Bool {
        runtimeState.withLock { state in
            guard !state.isStopped, let tap = state.eventTap, CFMachPortIsValid(tap) else {
                return false
            }
            CGEvent.tapEnable(tap: tap, enable: enabled)
            return true
        }
    }

    func start() {
        let thread = Thread { [self] in
            self.runThreadLoop()
        }
        thread.name = "com.langflow.keytap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let handles = runtimeState.withLock { state -> UncheckedSendableBox<(CFMachPort?, CFRunLoop?)> in
            state.isStopped = true
            return UncheckedSendableBox(value: (state.eventTap, state.runLoop))
        }
        if let tap = handles.value.0, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoop = handles.value.1 {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        }
    }

    private func runThreadLoop() {
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let worker = Unmanaged<TapThreadWorker>.fromOpaque(userInfo).takeUnretainedValue()
            return worker.handleEventOnTapThread(type: type, event: event)
        }

        let alreadyStopped = runtimeState.withLock { $0.isStopped }
        guard !alreadyStopped else { return }

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            runtimeState.withLock { $0.isStarted = true }
            Self.logger.error("Failed to create CGEventTap on dedicated thread")
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            runtimeState.withLock { $0.isStarted = true }
            Self.logger.error("Failed to create CFRunLoopSource for KeyboardTriggerTap")
            return
        }

        let currentRunLoop = CFRunLoopGetCurrent()
        let portBox = UncheckedSendableBox(value: port)
        let runLoopBox = UncheckedSendableBox(value: currentRunLoop)
        let shouldRun = runtimeState.withLock { state -> Bool in
            guard !state.isStopped else { return false }
            state.eventTap = portBox.value
            state.runLoop = runLoopBox.value
            state.isStarted = true
            return true
        }

        guard shouldRun else {
            CFMachPortInvalidate(port)
            return
        }

        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        Self.logger.info("KeyboardTriggerTap started on dedicated background thread")

        if !runtimeState.withLock({ $0.isStopped }) {
            CFRunLoopRun()
        }

        CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        runtimeState.withLock { state in
            state.eventTap = nil
            state.runLoop = nil
            state.isStopped = true
        }
    }

    private func disableTapImmediately() {
        runtimeState.withLock { state in
            if let tap = state.eventTap, CFMachPortIsValid(tap) {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
        }
    }

    /// Runs synchronously on the dedicated `com.langflow.keytap` thread.
    /// Strict invariant: ZERO IPC (no AX, no Carbon HIToolbox, no WindowServer, no MainActor wait).
    private func handleEventOnTapThread(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout {
            disableTapImmediately()
            let drained = drainBufferLocked()
            let owner = self.owner
            Task { @MainActor in
                owner?.handleTapDisabledByTimeout(worker: self, drainedEvents: drained)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByUserInput {
            let drained = drainBufferLocked()
            let owner = self.owner
            Task { @MainActor in
                owner?.handleTapDisabledByUserInput(worker: self, drainedEvents: drained)
            }
            return Unmanaged.passUnretained(event)
        }

        // Always pass replayed synthetic events straight through to prevent loops
        if event.getIntegerValueField(.eventSourceUserData) == Self.replayMagicTag {
            return Unmanaged.passUnretained(event)
        }

        enum FastAction {
            case passThrough
            case revokeAndPassThrough
            case consumeForPeek
            case notifyBrowserCloseAndPassThrough
            case notifyManualSwitchAndPassThrough
            case notifyConfirmedTypingAndPassThrough
            case swallowWhileBuffering
            case flushStuckBuffer([BufferedKeyEvent])
            case flushOverflowBuffer([BufferedKeyEvent])
            case interceptFirstPrintableKey(keyCode: UInt16, flags: CGEventFlags)
        }

        let isKeyDown = (type == .keyDown)
        let isKeyUp = (type == .keyUp)
        let isFlagsChanged = (type == .flagsChanged)
        guard isKeyDown || isKeyUp || isFlagsChanged else {
            return Unmanaged.passUnretained(event)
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

            if state.fast.isSecureInput {
                return .passThrough
            }

            if isFlagsChanged {
                if !state.isBuffering && (keyCode == Self.capsLockKeyCode || keyCode == Self.fnGlobeKeyCode) {
                    return .notifyManualSwitchAndPassThrough
                }
                return .passThrough
            }

            if !state.isBuffering, keyCode == Self.spaceKeyCode,
               !flags.intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty {
                return .notifyManualSwitchAndPassThrough
            }

            if state.isBuffering {
                if (now - state.bufferingStartedUptime) >= 0.45 {
                    state.bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: isKeyDown))
                    let drained = state.bufferedEvents
                    state.bufferedEvents.removeAll(keepingCapacity: true)
                    state.isBuffering = false
                    state.bufferingStartedUptime = 0
                    return .flushStuckBuffer(drained)
                }
                state.bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: isKeyDown))
                if state.bufferedEvents.count >= Self.maxBufferedEvents {
                    let drained = state.bufferedEvents
                    state.bufferedEvents.removeAll(keepingCapacity: true)
                    state.isBuffering = false
                    state.bufferingStartedUptime = 0
                    return .flushOverflowBuffer(drained)
                }
                return .swallowWhileBuffering
            }

            guard isKeyDown else {
                return .passThrough
            }

            if !state.fast.suppressPeekShortcut,
               Self.matchesPeekShortcut(keyCode: keyCode, flags: flags, expected: state.fast.peekShortcut) {
                return .consumeForPeek
            }

            let isPureCmdW = keyCode == Self.wKeyCode
                && flags.contains(.maskCommand)
                && !flags.contains(.maskShift)
                && !flags.contains(.maskAlternate)
                && !flags.contains(.maskControl)
            if isPureCmdW {
                return .notifyBrowserCloseAndPassThrough
            }

            let hasCmdCtrlOrOpt = flags.contains(.maskCommand)
                || flags.contains(.maskControl)
                || flags.contains(.maskAlternate)
            guard InputElementClassifier.isPrintableTypingKey(
                keyCode: keyCode,
                hasCommandControlOrOption: hasCmdCtrlOrOpt
            ) else {
                return .passThrough
            }

            if state.fast.shouldInterceptFirstPrintableKey {
                state.fast.shouldInterceptFirstPrintableKey = false
                state.fast.shouldNotifyConfirmedTyping = false
                state.isBuffering = true
                state.bufferingStartedUptime = now
                state.bufferedEvents.removeAll(keepingCapacity: true)
                state.bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: true))
                return .interceptFirstPrintableKey(keyCode: keyCode, flags: flags)
            }

            if state.fast.shouldNotifyConfirmedTyping {
                state.fast.shouldNotifyConfirmedTyping = false
                return .notifyConfirmedTypingAndPassThrough
            }

            return .passThrough
        }

        switch action {
        case .passThrough:
            return Unmanaged.passUnretained(event)

        case .revokeAndPassThrough:
            disableTapImmediately()
            let owner = self.owner
            Task { @MainActor in
                owner?.handleAccessibilityRevokedFromTap(worker: self)
            }
            return Unmanaged.passUnretained(event)

        case .consumeForPeek:
            let owner = self.owner
            Task { @MainActor in
                owner?.handlePeekShortcutTriggered(worker: self)
            }
            return nil

        case .notifyBrowserCloseAndPassThrough:
            let owner = self.owner
            Task { @MainActor in
                owner?.handleBrowserCloseShortcut(worker: self)
            }
            return Unmanaged.passUnretained(event)

        case .notifyManualSwitchAndPassThrough:
            let owner = self.owner
            Task { @MainActor in
                owner?.handlePotentialManualSwitchKey(worker: self)
            }
            return Unmanaged.passUnretained(event)

        case .notifyConfirmedTypingAndPassThrough:
            let owner = self.owner
            Task { @MainActor in
                owner?.handlePrintableKeyConfirmed(worker: self)
            }
            return Unmanaged.passUnretained(event)

        case .swallowWhileBuffering:
            return nil

        case .flushStuckBuffer(let drained):
            Self.logger.warning("KeyboardTriggerTap stuck-buffer guard fired; flushing buffered keys in FIFO order")
            let owner = self.owner
            Task { @MainActor in
                owner?.cancelReplayAndReplay(worker: self, events: drained)
            }
            return nil

        case .flushOverflowBuffer(let drained):
            let owner = self.owner
            Task { @MainActor in
                owner?.cancelReplayAndReplay(worker: self, events: drained)
            }
            return nil

        case .interceptFirstPrintableKey(let keyCode, let flags):
            let owner = self.owner
            Task { @MainActor in
                owner?.handleInterceptedFirstPrintableKey(worker: self, keyCode: keyCode, flags: flags)
            }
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

    private static func matchesPeekShortcut(
        keyCode: UInt16,
        flags: CGEventFlags,
        expected: PeekShortcutSettings
    ) -> Bool {
        guard expected.isEnabled, keyCode == expected.keyCode else { return false }
        var currentMods: ShortcutModifiers = []
        if flags.contains(.maskCommand) { currentMods.insert(.command) }
        if flags.contains(.maskAlternate) { currentMods.insert(.option) }
        if flags.contains(.maskControl) { currentMods.insert(.control) }
        if flags.contains(.maskShift) { currentMods.insert(.shift) }
        return currentMods == expected.modifiers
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
    nonisolated(unsafe) private var worker: TapThreadWorker?
    private var circuitBreaker = EventTapCircuitBreaker()
    nonisolated(unsafe) private var replayTask: Task<Void, Never>?
    nonisolated(unsafe) private var bufferWatchdogTask: Task<Void, Never>?
    nonisolated(unsafe) private var reenableTask: Task<Void, Never>?

    public init() {
        var initial = TapSharedState()
        initial.fast.isTrusted = AccessibilityTrust.isFullyTrusted()
        initial.fast.isSecureInput = IsSecureEventInputEnabled()
        self.sharedState = OSAllocatedUnfairLock(initialState: initial)
    }

    deinit {
        replayTask?.cancel()
        bufferWatchdogTask?.cancel()
        reenableTask?.cancel()
        worker?.stop()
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

    public func updateTypingFastPath(
        shouldInterceptFirstPrintableKey: Bool,
        shouldNotifyConfirmedTyping: Bool
    ) {
        sharedState.withLock { state in
            state.fast.shouldInterceptFirstPrintableKey = shouldInterceptFirstPrintableKey
            state.fast.shouldNotifyConfirmedTyping = shouldNotifyConfirmedTyping
        }
    }

    public var isRunning: Bool {
        worker?.isRunning ?? false
    }

    public var isCircuitOpen: Bool {
        circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime)
    }

    /// True when the tap is starting, enabled, or intentionally paused for backoff/circuit-breaker cooldown.
    public var isTapActiveOrBackingOff: Bool {
        (worker?.isStarting == true) || isRunning || isCircuitOpen || reenableTask != nil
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
        if circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime) {
            return
        }
        if let worker, worker.isAliveOrStarting {
            if reenableTask == nil && !worker.isRunning {
                if worker.setTapEnabled(true) {
                    Self.logger.info("Re-enabled disabled CGEventTap during health check")
                }
            }
            return
        }
        Self.logger.warning("CGEventTap missing or invalid during health check; restarting")
        restart()
    }

    public func start() {
        guard worker == nil else { return }
        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        updateSecureInput(IsSecureEventInputEnabled())
        guard trusted else {
            Self.logger.warning("Skipped KeyboardTriggerTap start because AX/PostEvent trusted=false")
            return
        }

        let newWorker = TapThreadWorker(sharedState: sharedState, owner: self)
        self.worker = newWorker
        newWorker.start()
    }

    public func stop() {
        replayTask?.cancel()
        replayTask = nil
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil
        reenableTask?.cancel()
        reenableTask = nil

        let drained = drainBuffer()
        if !drained.isEmpty && AccessibilityTrust.isFullyTrusted() {
            postSyntheticEvents(drained)
        }

        worker?.stop()
        worker = nil
    }

    public func restart() {
        circuitBreaker.reset()
        stop()
        start()
    }

    // MARK: - Async Handlers from Tap Thread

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
        replayTask?.cancel()
        replayTask = nil
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil

        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        guard trusted else {
            Self.logger.error("CGEventTap disabled by timeout and PostEvent/AX permission is no longer valid; stopping tap")
            stop()
            onAccessibilityRevoked?()
            return
        }

        if !drainedEvents.isEmpty {
            postSyntheticEvents(drainedEvents)
        }

        let action = circuitBreaker.recordTimeout(now: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .reenableAfter(let delaySeconds):
            Self.logger.warning("CGEventTap disabled by timeout; backing off for \(delaySeconds)s before re-enabling")
            scheduleReenable(after: delaySeconds)
        case .tripCircuit(let cooldownSeconds):
            Self.logger.error("CGEventTap circuit breaker tripped; disabling tap for \(cooldownSeconds)s cooldown")
            reenableTask?.cancel()
            reenableTask = nil
            onCircuitTripped?()
        }
    }

    fileprivate func handleTapDisabledByUserInput(worker: TapThreadWorker, drainedEvents: [BufferedKeyEvent]) {
        guard worker === self.worker else { return }
        replayTask?.cancel()
        replayTask = nil
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil

        let trusted = AccessibilityTrust.isFullyTrusted()
        isAccessibilityTrusted = trusted
        guard trusted else {
            stop()
            onAccessibilityRevoked?()
            return
        }

        if !drainedEvents.isEmpty {
            postSyntheticEvents(drainedEvents)
        }

        if !circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime), reenableTask == nil {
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

        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            let stillBuffering = self.sharedState.withLock { $0.isBuffering }
            guard stillBuffering else { return }
            Self.logger.warning("KeyboardTriggerTap buffer watchdog fired; force-flushing buffered keys")
            self.cancelReplayAndFlushBuffer()
        }

        replayTask?.cancel()
        replayTask = Task { @MainActor [weak self] in
            await performSwitch()
            guard let self else { return }
            self.replayTask = nil
            self.flushAndReplayBuffer()
        }
    }

    fileprivate func cancelReplayAndReplay(worker: TapThreadWorker, events: [BufferedKeyEvent]) {
        guard worker === self.worker else { return }
        replayTask?.cancel()
        replayTask = nil
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil
        guard !events.isEmpty, isAccessibilityTrusted else { return }
        postSyntheticEvents(events)
    }

    private func scheduleReenable(after delaySeconds: TimeInterval) {
        reenableTask?.cancel()
        reenableTask = Task { @MainActor [weak self] in
            let ms = max(50, Int((delaySeconds * 1000.0).rounded()))
            try? await Task.sleep(for: .milliseconds(ms))
            guard let self, !Task.isCancelled else { return }
            self.reenableTask = nil

            let trusted = AccessibilityTrust.isFullyTrusted()
            self.isAccessibilityTrusted = trusted
            guard trusted else {
                self.stop()
                self.onAccessibilityRevoked?()
                return
            }
            guard !self.circuitBreaker.isCircuitOpen(now: ProcessInfo.processInfo.systemUptime) else { return }
            if self.worker?.setTapEnabled(true) == true {
                Self.logger.info("Re-enabled CGEventTap after backoff (\(ms)ms)")
            }
        }
    }

    private func cancelReplayAndFlushBuffer() {
        replayTask?.cancel()
        replayTask = nil
        flushAndReplayBuffer()
    }

    private func flushAndReplayBuffer() {
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil
        let eventsToReplay = drainBuffer()
        guard !eventsToReplay.isEmpty, isAccessibilityTrusted else { return }
        postSyntheticEvents(eventsToReplay)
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
            guard let synthetic = CGEvent(
                keyboardEventSource: nil,
                virtualKey: item.keyCode,
                keyDown: item.isKeyDown
            ) else {
                continue
            }
            synthetic.flags = item.flags
            synthetic.setIntegerValueField(.eventSourceUserData, value: Self.replayMagicTag)
            synthetic.post(tap: .cgSessionEventTap)
        }
    }
}
