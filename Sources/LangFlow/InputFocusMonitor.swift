// Watches mouse clicks, Accessibility focus, and key presses to know when the user is typing.
import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os

private struct ClickProbeResult: Sendable {
    let focusedElement: UncheckedSendableBox<AXUIElement?>
    let focusedAttrs: AXElementAttributes?
    let candidateElement: UncheckedSendableBox<AXUIElement?>
    let hitRole: String?
    let focusedRole: String?
    let focusedEditable: Bool
    let clickInsideFocused: Bool
    let hitEditableInput: Bool
    let usedIBeamFallback: Bool
    let shouldRetry: Bool
    let isSameElementAsActive: Bool
    let roleLabel: String
}

private struct FocusChangeProbeResult: Sendable {
    let focusedElement: UncheckedSendableBox<AXUIElement?>
    let focusedAttrs: AXElementAttributes?
    let focusedRole: String?
    let isEditable: Bool
    let clickLandedInElement: Bool
    let isSameElementAsActive: Bool
}

public enum TypingKeyResolution {
    case noSwitchNeeded
    case switchRequired(perform: () async -> String)
}

@MainActor
public final class InputFocusMonitor {
    public var onInputFocused: ((String, pid_t, AXUIElement?, String) -> Void)?
    public var onTypingKeyCheck: ((String, pid_t, String) -> TypingKeyResolution)?
    public var onNeedsTypingSwitchQuery: ((String, pid_t) -> Bool)?
    public var onConfirmedTypingInActiveInput: (() -> Void)?
    public var onBrowserCloseShortcut: (() -> Void)?
    public var onPotentialManualSwitchKey: (() -> Void)?
    public var onDiagnosticEvent: ((String) -> Void)?
    public var onAccessibilityBecameGranted: (() -> Void)?
    public var onAccessibilityRevoked: (() -> Void)?
    public var onPeekShortcutTriggered: (() -> Void)?
    public var isTypingKeyTriggerEnabled: Bool = true {
        didSet {
            refreshFastTapState()
        }
    }

    private static let logger = Logger(subsystem: "com.langflow.app", category: "focus")
    nonisolated private static let enhancedUIBundleIDs: Set<String> = [
        "com.google.GeminiMacOS",
        "com.google.antigravity"
    ]
    nonisolated private static let ancestorStopRoles: Set<String> = [
        "AXWindow",
        "AXApplication",
        "AXWebArea",
        "AXTabGroup",
        "AXTab",
        "AXToolbar",
        "AXTitleBar",
        "AXMenuBar",
        "AXMenu",
        "AXMenuItem",
        "AXButton",
        "AXRadioButton",
        "AXCheckBox",
        "AXPopUpButton",
        "AXLink",
        "AXScrollBar",
        "AXSplitter",
        "AXList",
        "AXOutline",
        "AXTable"
    ]
    nonisolated private static let directInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox"
    ]

    private let selfBundleID: String?
    private let axQueue = DispatchQueue(label: "com.langflow.focus.ax", qos: .userInitiated)
    private let standardIBeamTIFF: Data?
    private let verticalIBeamTIFF: Data?
    private let keyboardTap = KeyboardTriggerTap()
    private var stateMachine = InputFocusStateMachine()
    private var activePID: pid_t?
    private var activeBundleID: String?
    private var apiDisabledForActivePID: Bool = false
    nonisolated(unsafe) private var axObserver: AXObserver?
    private var axAppElement: AXUIElement?
    private var activeInputElement: AXUIElement?
    private var cachedFocusedAttrs: AXElementAttributes?
    nonisolated(unsafe) private var focusProbeTask: Task<Void, Never>?
    private var focusProbeGeneration: UInt64 = 0
    nonisolated(unsafe) private var focusChangeTask: Task<Void, Never>?
    nonisolated(unsafe) private var attachRetryTask: Task<Void, Never>?
    nonisolated(unsafe) private var mouseMonitor: Any?
    nonisolated(unsafe) private var pendingClickTask: Task<Void, Never>?
    nonisolated(unsafe) private var permissionPollTask: Task<Void, Never>?

    private var latestClickID: UInt64 = 0
    private var latestClickQuartzPoint: CGPoint?
    private var latestClickTime: TimeInterval = -.infinity

    public init(selfBundleID: String? = Bundle.main.bundleIdentifier) {
        self.selfBundleID = selfBundleID
        self.standardIBeamTIFF = NSCursor.iBeam.image.tiffRepresentation
        self.verticalIBeamTIFF = NSCursor.iBeamCursorForVerticalLayout.image.tiffRepresentation

        bindKeyboardTap()

        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        if trusted {
            Self.logger.info("InputFocusMonitor initialized (AX+PostEvent trusted=true)")
            restartMouseMonitor()
        } else {
            Self.logger.warning("InputFocusMonitor initialized (AX+PostEvent trusted=false), polling for permission")
            startPermissionPolling()
        }
    }

    deinit {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
        focusProbeTask?.cancel()
        focusChangeTask?.cancel()
        attachRetryTask?.cancel()
        pendingClickTask?.cancel()
        permissionPollTask?.cancel()
        if let observer = axObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
    }

    public func updateAccessibilityTrusted(_ trusted: Bool) {
        keyboardTap.isAccessibilityTrusted = trusted
    }

    /// Re-registers the global left-mouse-down monitor and keyboard trigger tap.
    /// Crucial after Accessibility permission transitions from false -> true, because macOS
    /// does not retroactively activate monitors registered while untrusted.
    public func restartMouseMonitor() {
        if let existing = mouseMonitor {
            NSEvent.removeMonitor(existing)
            mouseMonitor = nil
        }

        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        guard trusted else {
            keyboardTap.stop()
            Self.logger.warning("Skipped mouse/keyboard monitor registration because AX+PostEvent trusted=false")
            startPermissionPolling()
            return
        }

        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let cocoaPoint = NSEvent.mouseLocation
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            Task { @MainActor [weak self] in
                guard let self else { return }
                let isIBeam = self.isCurrentCursorIBeam()
                self.handleGlobalMouseDown(
                    cocoaPoint: cocoaPoint,
                    primaryScreenHeight: primaryHeight,
                    isIBeam: isIBeam
                )
            }
        }
        keyboardTap.restart()
        Self.logger.info("Global mouse & keyboard monitors registered (trusted=true, mouse=\(self.mouseMonitor != nil), keytap=\(self.keyboardTap.isRunning))")
    }

    public func setSuppressPeekShortcut(_ suppress: Bool) {
        keyboardTap.suppressPeekShortcut = suppress
    }

    public func updatePeekShortcut(_ shortcut: PeekShortcutSettings) {
        keyboardTap.updatePeekShortcut(shortcut)
    }

    public func refreshFastTapState() {
        keyboardTap.updateSecureInput(IsSecureEventInputEnabled())

        guard keyboardTap.isAccessibilityTrusted,
              let bundleID = activeBundleID,
              let pid = activePID,
              bundleID != selfBundleID else {
            keyboardTap.updateTypingFastPath(
                shouldInterceptFirstPrintableKey: false,
                shouldNotifyConfirmedTyping: false
            )
            return
        }

        if stateMachine.isInEditableInput {
            keyboardTap.updateTypingFastPath(
                shouldInterceptFirstPrintableKey: false,
                shouldNotifyConfirmedTyping: !stateMachine.hasConfirmedTypingInSession
            )
            return
        }

        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let isTypingTarget = InputElementClassifier.allowsKeyboardTypingTrigger(
            focusedAttrs: cachedFocusedAttrs,
            isSupportedBrowser: isBrowser
        )
        guard isTypingTarget else {
            keyboardTap.updateTypingFastPath(
                shouldInterceptFirstPrintableKey: false,
                shouldNotifyConfirmedTyping: false
            )
            return
        }

        if !isTypingKeyTriggerEnabled {
            keyboardTap.updateTypingFastPath(
                shouldInterceptFirstPrintableKey: false,
                shouldNotifyConfirmedTyping: !stateMachine.hasConfirmedTypingInSession
            )
            return
        }

        let needsSwitch = onNeedsTypingSwitchQuery?(bundleID, pid) ?? false
        keyboardTap.updateTypingFastPath(
            shouldInterceptFirstPrintableKey: needsSwitch,
            shouldNotifyConfirmedTyping: !needsSwitch && !stateMachine.hasConfirmedTypingInSession
        )
    }

    public func performHealthCheck() {
        let wasActive = keyboardTap.isAccessibilityTrusted || mouseMonitor != nil || keyboardTap.isRunning
        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        guard trusted else {
            stopAllMonitors()
            if wasActive {
                onAccessibilityRevoked?()
            }
            return
        }
        keyboardTap.ensureAlive()
        if mouseMonitor == nil {
            restartMouseMonitor()
        }
        if axObserver == nil, !apiDisabledForActivePID, let bundleID = activeBundleID, let pid = activePID {
            if tryAttachObserver(bundleID: bundleID, pid: pid) {
                scheduleFocusPreCache(bundleID: bundleID, pid: pid)
            }
        }
        refreshFastTapState()
    }

    /// Immediately tears down all global event taps, mouse monitors, and AX observers
    /// (called when Accessibility permission is revoked at runtime).
    public func stopAllMonitors() {
        keyboardTap.isAccessibilityTrusted = false
        keyboardTap.stop()
        if let existing = mouseMonitor {
            NSEvent.removeMonitor(existing)
            mouseMonitor = nil
        }
        cancelFocusTasks(includePendingClick: true)
        detachObserverOnly()
        stateMachine.resetSession()
        activeInputElement = nil
        cachedFocusedAttrs = nil
        startPermissionPolling()
    }

    public func attach(bundleID: String, pid: pid_t) {
        let now = ProcessInfo.processInfo.systemUptime
        _ = stateMachine.appActivated(bundleID: bundleID, now: now)
        activeInputElement = nil
        cachedFocusedAttrs = nil
        // Deliberately keep pendingClickTask alive so cross-app clicks racing with activation still fire.
        cancelFocusTasks(includePendingClick: false)

        detachObserverOnly()
        activeBundleID = bundleID
        activePID = pid
        apiDisabledForActivePID = false

        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        guard trusted else {
            Self.logger.debug("Deferring AXObserver attach for \(bundleID, privacy: .public) (trusted=false)")
            refreshFastTapState()
            startPermissionPolling()
            return
        }

        if mouseMonitor == nil || !keyboardTap.isTapActiveOrBackingOff {
            restartMouseMonitor()
        }

        if tryAttachObserver(bundleID: bundleID, pid: pid) {
            scheduleFocusPreCache(bundleID: bundleID, pid: pid)
        } else if !apiDisabledForActivePID {
            scheduleAttachRetry(bundleID: bundleID, pid: pid)
        }
        refreshFastTapState()
    }

    private func tryAttachObserver(bundleID: String, pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)

        let appBox = UncheckedSendableBox(value: appElement)
        axQueue.async {
            Self.enableAccessibilityTree(on: appBox.value, bundleID: bundleID, timeout: 0.15)
        }

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<InputFocusMonitor>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                monitor.handleAXFocusChanged()
            }
        }

        let createStatus = AXObserverCreate(pid, callback, &observer)
        guard createStatus == .success, let observer else {
            Self.logger.error("AXObserverCreate failed for \(bundleID, privacy: .public): \(createStatus.rawValue)")
            return false
        }

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let addStatus = AXObserverAddNotification(
            observer,
            appElement,
            kAXFocusedUIElementChangedNotification as CFString,
            selfPointer
        )
        if addStatus != .success && addStatus != .notificationAlreadyRegistered {
            Self.logger.warning("AXObserverAddNotification failed for \(bundleID, privacy: .public): \(addStatus.rawValue)")
            if addStatus == .apiDisabled {
                apiDisabledForActivePID = true
                if !AccessibilityTrust.isFullyTrusted() {
                    Self.logger.error("AXError.apiDisabled (-25211) confirmed permission/signature loss; stopping monitors")
                    stopAllMonitors()
                    onAccessibilityRevoked?()
                }
            }
            return false
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        self.axObserver = observer
        self.axAppElement = appElement
        Self.logger.info("Attached InputFocusMonitor to \(bundleID, privacy: .public) (pid=\(pid))")
        return true
    }

    private func scheduleAttachRetry(bundleID: String, pid: pid_t) {
        attachRetryTask?.cancel()
        attachRetryTask = Task { @MainActor [weak self] in
            let delaysMs = [200, 600, 1500]
            for delay in delaysMs {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled else { return }
                guard self.activePID == pid, self.activeBundleID == bundleID, AccessibilityTrust.isFullyTrusted() else { return }
                if self.axObserver != nil || self.apiDisabledForActivePID { return }
                if self.tryAttachObserver(bundleID: bundleID, pid: pid) {
                    self.attachRetryTask = nil
                    self.scheduleFocusPreCache(bundleID: bundleID, pid: pid)
                    return
                }
            }
            self?.attachRetryTask = nil
        }
    }

    private func cancelFocusTasks(includePendingClick: Bool) {
        focusProbeTask?.cancel()
        focusProbeTask = nil
        focusChangeTask?.cancel()
        focusChangeTask = nil
        attachRetryTask?.cancel()
        attachRetryTask = nil
        if includePendingClick {
            pendingClickTask?.cancel()
            pendingClickTask = nil
        }
    }

    public func detach() {
        cancelFocusTasks(includePendingClick: true)
        detachObserverOnly()
        activeBundleID = nil
        activePID = nil
        apiDisabledForActivePID = false
        activeInputElement = nil
        cachedFocusedAttrs = nil
        refreshFastTapState()
    }

    public func notifyBrowserContextChanged() {
        handleContextChanged()
    }

    public func notifyDocumentContextChanged() {
        handleContextChanged()
    }

    private func handleContextChanged() {
        _ = stateMachine.browserContextChanged(now: ProcessInfo.processInfo.systemUptime)
        activeInputElement = nil
        cachedFocusedAttrs = nil
        refreshFastTapState()
        if let bundleID = activeBundleID, let pid = activePID {
            scheduleFocusPreCache(bundleID: bundleID, pid: pid)
        }
    }

    public func resetSession() {
        stateMachine.resetSession()
        activeInputElement = nil
        refreshFastTapState()
    }

    private func bindKeyboardTap() {
        keyboardTap.onBrowserCloseShortcutDetected = { [weak self] in
            self?.onBrowserCloseShortcut?()
        }
        keyboardTap.onPotentialManualSwitchKey = { [weak self] in
            self?.onPotentialManualSwitchKey?()
        }
        keyboardTap.onPeekShortcutTriggered = { [weak self] in
            self?.onPeekShortcutTriggered?()
        }
        keyboardTap.onAccessibilityRevoked = { [weak self] in
            guard let self else { return }
            Self.logger.warning("Accessibility/PostEvent permission revoked in KeyboardTriggerTap; stopping all monitors")
            self.stopAllMonitors()
            self.onAccessibilityRevoked?()
        }
        keyboardTap.onCircuitTripped = { [weak self] in
            guard let self else { return }
            Self.logger.error("KeyboardTriggerTap circuit breaker tripped; cooling down")
            self.onDiagnosticEvent?("KeyboardTriggerTap · circuit breaker tripped (60s cooldown)")
        }
        keyboardTap.onPrintableKeyConfirmed = { [weak self] in
            guard let self else { return }
            if self.stateMachine.isInEditableInput {
                if self.stateMachine.markTypingConfirmedInActiveInput() {
                    self.onConfirmedTypingInActiveInput?()
                }
            } else {
                _ = self.stateMachine.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: false)
                self.onConfirmedTypingInActiveInput?()
            }
            self.refreshFastTapState()
        }
        keyboardTap.onFirstTypingKeyIntercepted = { [weak self] keyCode, flags in
            guard let self else { return nil }
            return self.resolveInterceptedTypingKey(keyCode: keyCode, flags: flags)
        }
    }

    private func scheduleFocusPreCache(bundleID: String, pid: pid_t) {
        focusProbeTask?.cancel()
        focusProbeGeneration &+= 1
        let gen = focusProbeGeneration
        focusProbeTask = Task { @MainActor [weak self] in
            defer {
                if self?.focusProbeGeneration == gen {
                    self?.focusProbeTask = nil
                }
            }
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            guard self.activePID == pid, self.activeBundleID == bundleID, self.keyboardTap.isAccessibilityTrusted else { return }

            let firstAttrs = await self.probeFocusedAttributes(
                pid: pid,
                bundleID: bundleID,
                reassertManualAccessibility: false
            )
            guard !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID else { return }
            if let firstAttrs {
                self.cachedFocusedAttrs = firstAttrs
                self.refreshFastTapState()
                return
            }
            self.cachedFocusedAttrs = nil
            self.refreshFastTapState()

            // Second probe for slower cold-start Electron/Chromium/native apps
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID, self.keyboardTap.isAccessibilityTrusted else { return }
            let secondAttrs = await self.probeFocusedAttributes(
                pid: pid,
                bundleID: bundleID,
                reassertManualAccessibility: true
            )
            guard !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID else { return }
            if let secondAttrs {
                self.cachedFocusedAttrs = secondAttrs
                self.refreshFastTapState()
            }
        }
    }

    private func probeFocusedAttributes(
        pid: pid_t,
        bundleID: String,
        reassertManualAccessibility: Bool
    ) async -> AXElementAttributes? {
        let existingBox = UncheckedSendableBox(value: axAppElement)
        return await withCheckedContinuation { continuation in
            axQueue.async {
                let appElement = existingBox.value ?? Self.makeConfiguredAppElement(pid: pid, bundleID: bundleID)
                AXUIElementSetMessagingTimeout(appElement, 0.10)
                if reassertManualAccessibility {
                    _ = AXUIElementSetAttributeValue(
                        appElement,
                        "AXManualAccessibility" as CFString,
                        kCFBooleanTrue
                    )
                }
                let attrs = Self.copyFocusedElement(from: appElement, pid: pid, systemTimeout: 0.10)
                    .map(Self.extractAttributes(from:))
                continuation.resume(returning: attrs)
            }
        }
    }

    private func resolveInterceptedTypingKey(keyCode: UInt16, flags: CGEventFlags) -> (() async -> Void)? {
        defer { refreshFastTapState() }

        let hasCmdCtrlOrOpt = flags.contains(.maskCommand)
            || flags.contains(.maskControl)
            || flags.contains(.maskAlternate)
        guard InputElementClassifier.isPrintableTypingKey(
            keyCode: keyCode,
            hasCommandControlOrOption: hasCmdCtrlOrOpt
        ) else {
            return nil
        }

        if stateMachine.isInEditableInput {
            if stateMachine.markTypingConfirmedInActiveInput() {
                onConfirmedTypingInActiveInput?()
            }
            return nil
        }

        guard isTypingKeyTriggerEnabled else {
            return nil
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else {
            return nil
        }

        let pid = frontApp.processIdentifier
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let attrs = (activePID == pid) ? cachedFocusedAttrs : nil
        guard InputElementClassifier.allowsKeyboardTypingTrigger(
            focusedAttrs: attrs,
            isSupportedBrowser: isBrowser
        ) else {
            return nil
        }

        let roleLabel = attrs?.role ?? "opaque"
        guard let check = onTypingKeyCheck else {
            return nil
        }

        let switchClosure: (() async -> String)?
        if case .switchRequired(let perform) = check(bundleID, pid, roleLabel) {
            switchClosure = perform
        } else {
            switchClosure = nil
        }

        let action = stateMachine.typingKeyPressed(
            isTypingTarget: true,
            needsLanguageSwitch: switchClosure != nil
        )
        guard action == .interceptAndSwitch, let perform = switchClosure else {
            return nil
        }

        let appName = frontApp.localizedName ?? bundleID
        return { [weak self] in
            let start = ContinuousClock.now
            let outcome = await perform()
            let elapsed = start.duration(to: .now)
            let ms = Int((Double(elapsed.components.seconds) * 1000.0) + (Double(elapsed.components.attoseconds) / 1e15))
            let summary = "\(appName) · key[\(roleLabel)] → \(outcome) (\(ms)ms)"
            Self.logger.info("\(summary, privacy: .public)")
            self?.onDiagnosticEvent?(summary)
            self?.refreshFastTapState()
        }
    }

    private func detachObserverOnly() {
        if let observer = axObserver {
            if let appElement = axAppElement {
                AXObserverRemoveNotification(
                    observer,
                    appElement,
                    kAXFocusedUIElementChangedNotification as CFString
                )
            }
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
        axObserver = nil
        axAppElement = nil
    }

    // MARK: - Permission Polling

    private func startPermissionPolling() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                if AccessibilityTrust.isFullyTrusted() {
                    self.permissionPollTask = nil
                    self.keyboardTap.isAccessibilityTrusted = true
                    Self.logger.info("Accessibility+PostEvent permission became granted; restarting monitors")
                    self.restartMouseMonitor()
                    self.onAccessibilityBecameGranted?()
                    return
                }
            }
        }
    }

    // MARK: - Event Handling

    private func handleGlobalMouseDown(cocoaPoint: CGPoint, primaryScreenHeight: CGFloat, isIBeam: Bool) {
        latestClickID &+= 1
        let myClickID = latestClickID
        let clickTime = ProcessInfo.processInfo.systemUptime
        let quartzPoint = ScreenCoordinateConverter.cocoaToQuartz(
            point: cocoaPoint,
            primaryScreenHeight: primaryScreenHeight
        )

        latestClickQuartzPoint = quartzPoint
        latestClickTime = clickTime
        stateMachine.recordMouseClick(now: clickTime)

        pendingClickTask?.cancel()
        pendingClickTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            await self.evaluateClickAfterSettle(
                clickID: myClickID,
                quartzPoint: quartzPoint,
                isIBeam: isIBeam,
                isRetry: false
            )
        }
    }

    private func evaluateClickAfterSettle(
        clickID: UInt64,
        quartzPoint: CGPoint,
        isIBeam: Bool,
        isRetry: Bool
    ) async {
        guard keyboardTap.isAccessibilityTrusted else {
            stopAllMonitors()
            return
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else {
            return
        }

        let targetPID = frontApp.processIdentifier
        let appName = frontApp.localizedName ?? bundleID
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let existingAppBox = UncheckedSendableBox(value: (targetPID == activePID) ? axAppElement : nil)
        let activeInputBox = UncheckedSendableBox(value: activeInputElement)

        let probe: ClickProbeResult = await withCheckedContinuation { continuation in
            axQueue.async {
                let deadline = CFAbsoluteTimeGetCurrent() + 0.15
                let targetAppElement = existingAppBox.value ?? Self.makeConfiguredAppElement(pid: targetPID, bundleID: bundleID)
                AXUIElementSetMessagingTimeout(targetAppElement, 0.10)

                let rawHitElement = Self.rawElementAt(point: quartzPoint, in: targetAppElement)
                let hitRole: String? = rawHitElement.flatMap {
                    AXUIElementSetMessagingTimeout($0, 0.10)
                    return Self.stringAttribute($0, key: kAXRoleAttribute as String)
                }
                let rawEditableHit = (CFAbsoluteTimeGetCurrent() < deadline)
                    ? rawHitElement.flatMap { Self.findEditableAncestor(from: $0, deadline: deadline) }
                    : nil

                let focusedElement = (CFAbsoluteTimeGetCurrent() < deadline)
                    ? Self.copyFocusedElement(from: targetAppElement, pid: targetPID, systemTimeout: 0.10)
                    : nil
                let focusedAttrs: AXElementAttributes?
                let clickInsideFocused: Bool
                if let focusedElement, CFAbsoluteTimeGetCurrent() < deadline {
                    focusedAttrs = Self.extractAttributes(from: focusedElement)
                    clickInsideFocused = Self.elementFrame(focusedElement)?.contains(quartzPoint) ?? false
                } else {
                    focusedAttrs = nil
                    clickInsideFocused = false
                }
                let focusedRole = focusedAttrs?.role
                let focusedEditable = focusedAttrs.map { InputElementClassifier.isEditableInput($0) } ?? false

                let editableHitElement: AXUIElement?
                if isBrowser && !focusedEditable, let candidate = rawEditableHit, CFAbsoluteTimeGetCurrent() < deadline {
                    let candidateAttrs = Self.extractAttributes(from: candidate)
                    let isDirectOrEditable = candidateAttrs.role.map(Self.directInputRoles.contains) == true
                        || candidateAttrs.isEditable == true
                    editableHitElement = isDirectOrEditable ? candidate : nil
                } else {
                    editableHitElement = rawEditableHit
                }

                let usedIBeamFallback = !focusedEditable
                    && editableHitElement == nil
                    && isIBeam
                    && InputElementClassifier.allowsOpaqueIBeamFallback(
                        hitRole: hitRole,
                        focusedRole: focusedRole,
                        isSupportedBrowser: isBrowser
                    )

                let shouldRetry = !isRetry
                    && !focusedEditable
                    && editableHitElement == nil
                    && !usedIBeamFallback
                    && (focusedRole == nil || focusedRole == "AXWebArea" || hitRole == "AXWebArea")

                if shouldRetry {
                    AXUIElementSetMessagingTimeout(targetAppElement, 0.10)
                    _ = AXUIElementSetAttributeValue(
                        targetAppElement,
                        "AXEnhancedUserInterface" as CFString,
                        kCFBooleanTrue
                    )
                }

                let candidateElement = editableHitElement
                    ?? ((focusedEditable && clickInsideFocused) ? focusedElement : nil)
                    ?? (usedIBeamFallback ? (focusedElement ?? rawHitElement) : nil)

                let isSame = Self.sameElement(candidateElement, activeInputBox.value)
                let roleLabel = usedIBeamFallback
                    ? "IBeam(\(hitRole ?? "nil"))"
                    : (candidateElement.flatMap {
                        AXUIElementSetMessagingTimeout($0, 0.10)
                        return Self.stringAttribute($0, key: kAXRoleAttribute as String)
                    } ?? hitRole ?? focusedRole ?? "nil")

                continuation.resume(returning: ClickProbeResult(
                    focusedElement: UncheckedSendableBox(value: focusedElement),
                    focusedAttrs: focusedAttrs,
                    candidateElement: UncheckedSendableBox(value: candidateElement),
                    hitRole: hitRole,
                    focusedRole: focusedRole,
                    focusedEditable: focusedEditable,
                    clickInsideFocused: clickInsideFocused,
                    hitEditableInput: (editableHitElement != nil || usedIBeamFallback),
                    usedIBeamFallback: usedIBeamFallback,
                    shouldRetry: shouldRetry,
                    isSameElementAsActive: isSame,
                    roleLabel: roleLabel
                ))
            }
        }

        guard !Task.isCancelled, clickID == latestClickID, keyboardTap.isAccessibilityTrusted else { return }

        if targetPID == activePID {
            cachedFocusedAttrs = probe.focusedAttrs
        }

        // Cold-start Chromium / Electron AX trees may need ~140ms to materialize after enabling AXEnhancedUserInterface.
        if probe.shouldRetry {
            pendingClickTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard let self, !Task.isCancelled else { return }
                await self.evaluateClickAfterSettle(
                    clickID: clickID,
                    quartzPoint: quartzPoint,
                    isIBeam: isIBeam,
                    isRetry: true
                )
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let action = stateMachine.mouseClicked(
            clickID: clickID,
            now: now,
            hitEditableInput: probe.hitEditableInput,
            focusedEditableInput: probe.focusedEditable,
            clickInsideFocusedElement: probe.clickInsideFocused,
            isSameElementAsActive: probe.isSameElementAsActive
        )

        if action == .triggerSwitch {
            activeInputElement = probe.candidateElement.value
            Self.logger.info("Click triggered switch: app=\(bundleID, privacy: .public) role=\(probe.roleLabel, privacy: .public) hit=\(probe.hitRole ?? "nil", privacy: .public) focused=\(probe.focusedRole ?? "nil", privacy: .public) focusedEd=\(probe.focusedEditable) iBeam=\(isIBeam)")
            onInputFocused?(bundleID, targetPID, probe.candidateElement.value, probe.roleLabel)
        } else {
            if !probe.focusedEditable && !probe.usedIBeamFallback {
                activeInputElement = nil
            }
            let detail = "\(appName) · click[\(probe.roleLabel)] iBeam=\(isIBeam ? "1" : "0") · \(L10n.tr("diag.ignored"))"
            Self.logger.debug("Click ignored: app=\(bundleID, privacy: .public) hit=\(probe.hitRole ?? "nil", privacy: .public) focused=\(probe.focusedRole ?? "nil", privacy: .public) editable=\(probe.focusedEditable) iBeam=\(isIBeam) same=\(probe.isSameElementAsActive)")
            onDiagnosticEvent?(detail)
        }
        refreshFastTapState()
    }

    private func handleAXFocusChanged() {
        guard keyboardTap.isAccessibilityTrusted else {
            startPermissionPolling()
            return
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else {
            return
        }

        let targetPID = frontApp.processIdentifier
        let appName = frontApp.localizedName ?? bundleID
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let existingAppBox = UncheckedSendableBox(value: (targetPID == activePID) ? axAppElement : nil)
        let activeInputBox = UncheckedSendableBox(value: activeInputElement)
        let clickPoint = latestClickQuartzPoint
        let clickTime = latestClickTime
        let clickID = latestClickID
        let clickCorrelationWindow = stateMachine.clickCorrelationWindow

        focusChangeTask?.cancel()
        focusChangeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let probe: FocusChangeProbeResult = await withCheckedContinuation { continuation in
                self.axQueue.async {
                    let deadline = CFAbsoluteTimeGetCurrent() + 0.12
                    let appElement = existingAppBox.value ?? Self.makeConfiguredAppElement(pid: targetPID, bundleID: bundleID)
                    AXUIElementSetMessagingTimeout(appElement, 0.10)

                    let focusedElement = Self.copyFocusedElement(from: appElement, pid: targetPID, systemTimeout: 0.10)
                    let focusedAttrs: AXElementAttributes? = if let focusedElement, CFAbsoluteTimeGetCurrent() < deadline {
                        Self.extractAttributes(from: focusedElement)
                    } else {
                        nil
                    }
                    let focusedRole = focusedAttrs?.role
                    let isEditable = focusedAttrs.map { InputElementClassifier.isEditableInput($0) } ?? false

                    if !isEditable && (focusedRole == nil || focusedRole == "AXWebArea") && CFAbsoluteTimeGetCurrent() < deadline {
                        _ = AXUIElementSetAttributeValue(
                            appElement,
                            "AXEnhancedUserInterface" as CFString,
                            kCFBooleanTrue
                        )
                    }

                    let probeNow = ProcessInfo.processInfo.systemUptime
                    var clickLandedInElement = false
                    if isEditable,
                       let pt = clickPoint,
                       (probeNow - clickTime) <= clickCorrelationWindow,
                       CFAbsoluteTimeGetCurrent() < deadline {
                        if let focusedElement, let frame = Self.elementFrame(focusedElement) {
                            clickLandedInElement = frame.contains(pt)
                        } else if CFAbsoluteTimeGetCurrent() < deadline,
                                  let hit = Self.rawElementAt(point: pt, in: appElement),
                                  let hitEditable = Self.findEditableAncestor(from: hit, deadline: deadline),
                                  Self.sameElement(hitEditable, focusedElement) {
                            clickLandedInElement = true
                        }
                    }

                    let isSame = Self.sameElement(focusedElement, activeInputBox.value)
                    continuation.resume(returning: FocusChangeProbeResult(
                        focusedElement: UncheckedSendableBox(value: focusedElement),
                        focusedAttrs: focusedAttrs,
                        focusedRole: focusedRole,
                        isEditable: isEditable,
                        clickLandedInElement: clickLandedInElement,
                        isSameElementAsActive: isSame
                    ))
                }
            }

            guard !Task.isCancelled, self.activePID == targetPID, self.activeBundleID == bundleID else { return }

            self.cachedFocusedAttrs = probe.focusedAttrs
            let now = ProcessInfo.processInfo.systemUptime
            let action = self.stateMachine.axFocusChanged(
                now: now,
                isEditableInput: probe.isEditable,
                isSameElementAsActive: probe.isSameElementAsActive,
                clickLandedInElement: probe.clickLandedInElement,
                latestClickID: clickID,
                isSupportedBrowser: isBrowser
            )

            let roleLabel = probe.focusedRole ?? "nil"
            if action == .triggerSwitch {
                self.activeInputElement = probe.focusedElement.value
                Self.logger.info("AX focus triggered switch: app=\(bundleID, privacy: .public) role=\(roleLabel, privacy: .public)")
                self.onInputFocused?(bundleID, targetPID, probe.focusedElement.value, roleLabel)
            } else {
                if !probe.isEditable {
                    self.activeInputElement = nil
                }
                Self.logger.debug("AX focus ignored: app=\(bundleID, privacy: .public) role=\(roleLabel, privacy: .public) editable=\(probe.isEditable) clickIn=\(probe.clickLandedInElement) same=\(probe.isSameElementAsActive)")
                if probe.isEditable {
                    self.onDiagnosticEvent?("\(appName) · focus[\(roleLabel)] · \(L10n.tr("diag.ignored"))")
                }
            }
            self.refreshFastTapState()
        }
    }

    // MARK: - Cursor Inspection

    private func isCurrentCursorIBeam() -> Bool {
        guard let currentTIFF = NSCursor.currentSystem?.image.tiffRepresentation else {
            return false
        }
        return currentTIFF == standardIBeamTIFF || currentTIFF == verticalIBeamTIFF
    }

    // MARK: - AX Helpers (nonisolated for background queue execution)

    nonisolated private static func enableAccessibilityTree(on appElement: AXUIElement, bundleID: String, timeout: Float) {
        // Enable DOM accessibility tree in Electron apps; Chrome/Chromium & select WebView apps require AXEnhancedUserInterface
        let enableEnhanced = SupportedBrowser.match(bundleIdentifier: bundleID)?.scriptKind == .chromium
            || enhancedUIBundleIDs.contains(bundleID)
        AXElementHelper.enableAccessibilityTree(on: appElement, timeout: timeout, enableEnhanced: enableEnhanced)
    }

    nonisolated private static func makeConfiguredAppElement(pid: pid_t, bundleID: String) -> AXUIElement {
        let appElement = AXUIElementCreateApplication(pid)
        enableAccessibilityTree(on: appElement, bundleID: bundleID, timeout: 0.10)
        return appElement
    }

    nonisolated private static func copyFocusedElement(from appElement: AXUIElement, pid: pid_t, systemTimeout: Float = 0.10) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(appElement, systemTimeout)
        var value: CFTypeRef?
        let appResult = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &value)
        if appResult == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return unsafeDowncast(value, to: AXUIElement.self)
        }

        // System-wide fallback (verified to belong to the target PID)
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, systemTimeout)
        var sysValue: CFTypeRef?
        let sysResult = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &sysValue)
        guard sysResult == .success,
              let sysValue,
              CFGetTypeID(sysValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let sysElement = unsafeDowncast(sysValue, to: AXUIElement.self)
        var elementPID: pid_t = 0
        guard AXUIElementGetPid(sysElement, &elementPID) == .success, elementPID == pid else {
            return nil
        }
        return sysElement
    }

    nonisolated private static func rawElementAt(point: CGPoint, in appElement: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(appElement, 0.10)
        var hit: AXUIElement?
        let appResult = AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hit)
        if appResult == .success, let hit {
            return hit
        }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.10)
        _ = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit)
        return hit
    }

    nonisolated private static func findEditableAncestor(from startElement: AXUIElement, deadline: CFAbsoluteTime = .infinity) -> AXUIElement? {
        var current: AXUIElement? = startElement
        for _ in 0...10 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            guard let element = current else { break }
            AXUIElementSetMessagingTimeout(element, 0.10)
            if let role = stringAttribute(element, key: kAXRoleAttribute as String),
               ancestorStopRoles.contains(role) {
                break
            }
            if isEditableInput(element) {
                return element
            }
            current = parentElement(of: element)
        }
        return nil
    }

    nonisolated public static func isEditableInput(_ element: AXUIElement) -> Bool {
        InputElementClassifier.isEditableInput(extractAttributes(from: element))
    }

    /// Minimal, ultra-fast attribute read for lightweight probes.
    nonisolated public static func extractLightweightAttributes(from element: AXUIElement) -> AXElementAttributes {
        AXUIElementSetMessagingTimeout(element, 0.015)
        let role = stringAttribute(element, key: kAXRoleAttribute as String)
        let subrole = stringAttribute(element, key: kAXSubroleAttribute as String)
        let isEnabled = boolAttribute(element, key: kAXEnabledAttribute as String)
        let isEditable = boolAttribute(element, key: "AXEditable")
        return AXElementAttributes(
            role: role,
            subrole: subrole,
            roleDescription: nil,
            isEnabled: isEnabled,
            isEditable: isEditable,
            isValueSettable: false,
            isSelectedTextSettable: false,
            hasInsertionPointLineNumber: false,
            hasSelectedTextRange: false
        )
    }

    nonisolated public static func extractAttributes(from element: AXUIElement) -> AXElementAttributes {
        AXUIElementSetMessagingTimeout(element, 0.10)
        return AXElementAttributes(
            role: stringAttribute(element, key: kAXRoleAttribute as String),
            subrole: stringAttribute(element, key: kAXSubroleAttribute as String),
            roleDescription: stringAttribute(element, key: kAXRoleDescriptionAttribute as String),
            isEnabled: boolAttribute(element, key: kAXEnabledAttribute as String),
            isEditable: boolAttribute(element, key: "AXEditable"),
            isValueSettable: isAttributeSettable(element, key: kAXValueAttribute as String),
            isSelectedTextSettable: isAttributeSettable(element, key: kAXSelectedTextAttribute as String),
            hasInsertionPointLineNumber: hasAttribute(element, key: kAXInsertionPointLineNumberAttribute as String),
            hasSelectedTextRange: hasAttribute(element, key: kAXSelectedTextRangeAttribute as String)
        )
    }

    nonisolated private static func isAttributeSettable(_ element: AXUIElement, key: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, key as CFString, &settable) == .success && settable.boolValue
    }

    nonisolated private static func hasAttribute(_ element: AXUIElement, key: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success && value != nil
    }

    nonisolated public static func elementFrame(_ element: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(element, 0.10)
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }

        let posValue = unsafeDowncast(posRef, to: AXValue.self)
        let sizeValue = unsafeDowncast(sizeRef, to: AXValue.self)

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue, .cgSize, &size),
              size.width > 0, size.height > 0 else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    nonisolated public static func sameElement(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
        switch (lhs, rhs) {
        case (let a?, let b?):
            return CFEqual(a, b)
        case (nil, nil):
            return true
        default:
            return false
        }
    }

    nonisolated public static func extractWebAreaURL(from element: AXUIElement, deadline: CFAbsoluteTime = .infinity) -> String? {
        var current: AXUIElement? = element
        for _ in 0..<24 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            guard let el = current else { break }
            AXUIElementSetMessagingTimeout(el, 0.10)
            if let urlString = urlAttribute(el, key: "AXURL"),
               let normalized = BrowserURLNormalizer.normalizeCandidateURL(urlString) {
                return normalized
            }
            if stringAttribute(el, key: kAXRoleAttribute as String) == "AXWebArea" {
                if let docURL = urlAttribute(el, key: kAXDocumentAttribute as String),
                   let normalized = BrowserURLNormalizer.normalizeCandidateURL(docURL) {
                    return normalized
                }
            }
            current = parentElement(of: el)
        }
        return nil
    }

    nonisolated public static func parentElement(of element: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, 0.10)
        var parentRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef) == .success,
              let parentRef,
              CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(parentRef, to: AXUIElement.self)
    }

    nonisolated public static func stringAttribute(_ element: AXUIElement, key: String) -> String? {
        AXElementHelper.stringAttribute(element, key: key)
    }

    nonisolated public static func urlAttribute(_ element: AXUIElement, key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value else {
            return nil
        }
        if let url = value as? URL {
            return url.absoluteString
        }
        if let nsURL = value as? NSURL {
            return nsURL.absoluteString
        }
        if let str = value as? String {
            return str
        }
        return nil
    }

    nonisolated public static func boolAttribute(_ element: AXUIElement, key: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == CFBooleanGetTypeID() else {
            return nil
        }
        return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
    }
}
