// Captures global keyboard events to switch input sources before the first key is typed.
import ApplicationServices
import Carbon
import Foundation
import os

private struct SendableCGEventBox: @unchecked Sendable {
    let event: CGEvent
}

public enum KeyInterceptDecision {
    case passThrough
    case interceptAndSwitch(() async -> Void)
}

@MainActor
public final class KeyboardTriggerTap {
    public var onKeyDownDecision: ((_ keyCode: UInt16, _ flags: CGEventFlags) -> KeyInterceptDecision)?
    public var onBrowserCloseShortcutDetected: (() -> Void)?
    public var onPotentialManualSwitchKey: (() -> Void)?
    public var onPeekShortcutMatched: ((_ keyCode: UInt16, _ flags: CGEventFlags) -> Bool)?
    public var onAccessibilityRevoked: (() -> Void)?
    public var suppressPeekShortcut: Bool = false

    private static let logger = Logger(subsystem: "com.langflow.app", category: "keytap")
    private static let replayMagicTag: Int64 = 0x4C46_5250_4C59_0001
    private static let maxBufferedEvents = 16
    private static let wKeyCode: UInt16 = 13
    private static let spaceKeyCode: UInt16 = 49
    private static let capsLockKeyCode: UInt16 = 57
    private static let fnGlobeKeyCode: UInt16 = 179

    private struct BufferedKeyEvent {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        let isKeyDown: Bool
    }

    nonisolated(unsafe) private var eventTap: CFMachPort?
    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?
    private var isBuffering: Bool = false
    private var bufferedEvents: [BufferedKeyEvent] = []
    nonisolated(unsafe) private var replayTask: Task<Void, Never>?
    nonisolated(unsafe) private var bufferWatchdogTask: Task<Void, Never>?

    public init() {}

    deinit {
        replayTask?.cancel()
        bufferWatchdogTask?.cancel()
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    public var isRunning: Bool {
        guard let tap = eventTap else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }

    public func ensureAlive() {
        guard AXIsProcessTrusted() else {
            stop()
            return
        }
        if let tap = eventTap, CFMachPortIsValid(tap) {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                Self.logger.info("Re-enabled disabled CGEventTap during health check")
            }
            return
        }
        Self.logger.warning("CGEventTap missing or invalid during health check; restarting")
        restart()
    }

    public func start() {
        guard eventTap == nil else { return }
        guard AXIsProcessTrusted() else {
            Self.logger.warning("Skipped KeyboardTriggerTap start because AX trusted=false")
            return
        }

        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let tap = Unmanaged<KeyboardTriggerTap>.fromOpaque(userInfo).takeUnretainedValue()
            let boxedEvent = SendableCGEventBox(event: event)
            return MainActor.assumeIsolated {
                tap.handleEvent(type: type, event: boxedEvent.event)
            }.map { Unmanaged.passUnretained($0.event) }
        }

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            Self.logger.error("Failed to create CGEventTap for KeyboardTriggerTap")
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            Self.logger.error("Failed to create CFRunLoopSource for KeyboardTriggerTap")
            return
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        self.eventTap = port
        self.runLoopSource = source
        Self.logger.info("KeyboardTriggerTap started successfully")
    }

    public func stop() {
        replayTask?.cancel()
        replayTask = nil
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil
        if isBuffering {
            flushAndReplayBuffer()
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    public func restart() {
        stop()
        start()
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> SendableCGEventBox? {
        // Critical fail-safe: if Accessibility permission is revoked at runtime,
        // NEVER swallow keystrokes or attempt CGEvent.post replay (which macOS silently drops).
        // Pass the original event straight through and tear down the tap immediately.
        guard AXIsProcessTrusted() else {
            isBuffering = false
            bufferedEvents.removeAll(keepingCapacity: false)
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            Task { @MainActor [weak self] in
                self?.stop()
                self?.onAccessibilityRevoked?()
            }
            return SendableCGEventBox(event: event)
        }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard AXIsProcessTrusted() else {
                Task { @MainActor [weak self] in
                    self?.stop()
                    self?.onAccessibilityRevoked?()
                }
                return SendableCGEventBox(event: event)
            }
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            if isBuffering {
                flushAndReplayBuffer()
            }
            return SendableCGEventBox(event: event)
        }

        // Always pass replayed synthetic events straight through to prevent loops
        if event.getIntegerValueField(.eventSourceUserData) == Self.replayMagicTag {
            return SendableCGEventBox(event: event)
        }

        // Never touch secure/password input events
        if IsSecureEventInputEnabled() {
            return SendableCGEventBox(event: event)
        }

        if type == .flagsChanged {
            if !isBuffering {
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                if keyCode == Self.capsLockKeyCode || keyCode == Self.fnGlobeKeyCode {
                    onPotentialManualSwitchKey?()
                }
            }
            return SendableCGEventBox(event: event)
        }

        let isKeyDown = (type == .keyDown)
        guard isKeyDown || type == .keyUp else {
            return SendableCGEventBox(event: event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        // Detect common manual input-source switch shortcuts (non-intercepting) for fast HUD polling
        if !isBuffering && keyCode == Self.spaceKeyCode {
            if flags.contains(.maskControl) || flags.contains(.maskAlternate) || flags.contains(.maskCommand) {
                onPotentialManualSwitchKey?()
            }
        }

        // While an async input source switch is in flight, queue rapid follow-up keystrokes in strict FIFO order
        if isBuffering {
            bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: isKeyDown))
            if bufferedEvents.count >= Self.maxBufferedEvents {
                replayTask?.cancel()
                replayTask = nil
                flushAndReplayBuffer()
            }
            return nil
        }

        guard isKeyDown else {
            return SendableCGEventBox(event: event)
        }

        // Peek shortcut (B3): consume keystroke when matched so it doesn't type into the active app
        if !suppressPeekShortcut, onPeekShortcutMatched?(keyCode, flags) == true {
            return nil
        }

        // Detect Cmd+W (non-intercepting) so browser coordinator can lazily prune closed domains
        let isPureCmdW = keyCode == Self.wKeyCode
            && flags.contains(.maskCommand)
            && !flags.contains(.maskShift)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskControl)
        if isPureCmdW {
            onBrowserCloseShortcutDetected?()
            return SendableCGEventBox(event: event)
        }

        guard let decision = onKeyDownDecision?(keyCode, flags) else {
            return SendableCGEventBox(event: event)
        }

        switch decision {
        case .passThrough:
            return SendableCGEventBox(event: event)
        case .interceptAndSwitch(let performSwitch):
            isBuffering = true
            bufferedEvents.removeAll(keepingCapacity: true)
            bufferedEvents.append(BufferedKeyEvent(keyCode: keyCode, flags: flags, isKeyDown: true))

            bufferWatchdogTask?.cancel()
            bufferWatchdogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled, self.isBuffering else { return }
                Self.logger.warning("KeyboardTriggerTap buffer watchdog fired; force-flushing buffered keys")
                self.replayTask?.cancel()
                self.replayTask = nil
                self.flushAndReplayBuffer()
            }

            replayTask?.cancel()
            replayTask = Task { @MainActor [weak self] in
                await performSwitch()
                guard let self else { return }
                self.replayTask = nil
                self.flushAndReplayBuffer()
            }
            return nil
        }
    }

    private func flushAndReplayBuffer() {
        bufferWatchdogTask?.cancel()
        bufferWatchdogTask = nil
        let eventsToReplay = bufferedEvents
        bufferedEvents.removeAll(keepingCapacity: true)
        isBuffering = false

        guard !eventsToReplay.isEmpty, AXIsProcessTrusted() else { return }
        for item in eventsToReplay {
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
