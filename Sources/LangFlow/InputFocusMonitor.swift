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
    public var isTypingKeyTriggerEnabled = true {
        didSet { refreshFastTapState() }
    }

    private static let logger = Logger(subsystem: "com.langflow.app", category: "focus")
    nonisolated private static let enhancedUIBundleIDs: Set<String> = ["com.google.GeminiMacOS", "com.google.antigravity"]
    nonisolated private static let ancestorStopRoles: Set<String> = [
        "AXWindow", "AXApplication", "AXWebArea", "AXTabGroup", "AXTab", "AXToolbar", "AXTitleBar",
        "AXMenuBar", "AXMenu", "AXMenuItem", "AXButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton",
        "AXLink", "AXScrollBar", "AXSplitter", "AXList", "AXOutline", "AXTable"
    ]
    nonisolated private static let directInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    private let selfBundleID: String?
    private let axQueue = DispatchQueue(label: "com.langflow.focus.ax", qos: .userInitiated)
    private let iBeamSignatures: [(size: NSSize, hotSpot: NSPoint, pixels: (Int, Int))]
    private let keyboardTap = KeyboardTriggerTap()
    private let observerSession = AXObserverSession()
    private let observers = ObserverBag()
    private let tasks = TaskBag()

    private var stateMachine = InputFocusStateMachine()
    private var activePID: pid_t?
    private var activeBundleID: String?
    private var apiDisabledForActivePID = false
    private var activeInputElement: AXUIElement?
    private var cachedFocusedAttrs: AXElementAttributes?
    private var focusProbeGeneration: UInt64 = 0
    private var isMouseMonitorActive = false

    private var latestClickID: UInt64 = 0
    private var latestClickQuartzPoint: CGPoint?
    private var latestClickTime: TimeInterval = -.infinity

    public init(selfBundleID: String? = Bundle.main.bundleIdentifier) {
        self.selfBundleID = selfBundleID
        self.iBeamSignatures = [NSCursor.iBeam, NSCursor.iBeamCursorForVerticalLayout].map(Self.cursorSignature)
        bindKeyboardTap()

        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        if trusted { restartMouseMonitor() }
    }

    public func updateAccessibilityTrusted(_ trusted: Bool) {
        keyboardTap.isAccessibilityTrusted = trusted
    }

    public func restartMouseMonitor() {
        observers.removeEventMonitors()
        isMouseMonitorActive = false

        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        guard trusted else {
            keyboardTap.stop()
            return
        }

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            let cocoaPoint = NSEvent.mouseLocation
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleGlobalMouseDown(
                    cocoaPoint: cocoaPoint,
                    primaryScreenHeight: primaryHeight,
                    isIBeam: self.isCurrentCursorIBeam()
                )
            }
        }) {
            observers.addEventMonitor(monitor)
            isMouseMonitorActive = true
        }
        keyboardTap.restart()
    }

    public func setSuppressPeekShortcut(_ suppress: Bool) { keyboardTap.suppressPeekShortcut = suppress }
    public func updatePeekShortcut(_ shortcut: PeekShortcutSettings) { keyboardTap.updatePeekShortcut(shortcut) }

    public func refreshFastTapState() {
        keyboardTap.updateSecureInput(IsSecureEventInputEnabled())

        guard keyboardTap.isAccessibilityTrusted,
              let bundleID = activeBundleID,
              let pid = activePID,
              bundleID != selfBundleID else {
            keyboardTap.updateTypingFastPath(shouldInterceptFirstPrintableKey: false, shouldNotifyConfirmedTyping: false)
            return
        }

        if stateMachine.isInEditableInput {
            keyboardTap.updateTypingFastPath(shouldInterceptFirstPrintableKey: false, shouldNotifyConfirmedTyping: !stateMachine.hasConfirmedTypingInSession)
            return
        }

        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        guard InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: cachedFocusedAttrs, isSupportedBrowser: isBrowser) else {
            keyboardTap.updateTypingFastPath(shouldInterceptFirstPrintableKey: false, shouldNotifyConfirmedTyping: false)
            return
        }

        if !isTypingKeyTriggerEnabled {
            keyboardTap.updateTypingFastPath(shouldInterceptFirstPrintableKey: false, shouldNotifyConfirmedTyping: !stateMachine.hasConfirmedTypingInSession)
            return
        }

        let needsSwitch = onNeedsTypingSwitchQuery?(bundleID, pid) ?? false
        keyboardTap.updateTypingFastPath(shouldInterceptFirstPrintableKey: needsSwitch, shouldNotifyConfirmedTyping: !needsSwitch && !stateMachine.hasConfirmedTypingInSession)
    }

    public func performHealthCheck() {
        let wasActive = keyboardTap.isAccessibilityTrusted || isMouseMonitorActive || keyboardTap.isRunning
        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        guard trusted else {
            stopAllMonitors()
            if wasActive { onAccessibilityRevoked?() }
            return
        }
        keyboardTap.ensureAlive()
        if !isMouseMonitorActive { restartMouseMonitor() }
        if !observerSession.isAttached, !apiDisabledForActivePID, let bundleID = activeBundleID, let pid = activePID {
            if tryAttachObserver(bundleID: bundleID, pid: pid) {
                scheduleFocusPreCache(bundleID: bundleID, pid: pid)
            }
        }
        refreshFastTapState()
    }

    public func stopAllMonitors() {
        keyboardTap.isAccessibilityTrusted = false
        keyboardTap.stop()
        observers.removeEventMonitors()
        isMouseMonitorActive = false
        tasks.cancelAll()
        observerSession.detach()
        stateMachine.resetSession()
        activeInputElement = nil
        cachedFocusedAttrs = nil
    }

    public func attach(bundleID: String, pid: pid_t) {
        _ = stateMachine.appActivated(bundleID: bundleID, now: ProcessInfo.processInfo.systemUptime)
        activeInputElement = nil
        cachedFocusedAttrs = nil
        cancelFocusTasks(includePendingClick: false)

        observerSession.detach()
        activeBundleID = bundleID
        activePID = pid
        apiDisabledForActivePID = false

        let trusted = AccessibilityTrust.isFullyTrusted()
        keyboardTap.isAccessibilityTrusted = trusted
        guard trusted else {
            refreshFastTapState()
            return
        }

        if !isMouseMonitorActive || !keyboardTap.isTapActiveOrBackingOff {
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

        let status = observerSession.attach(
            pid: pid,
            appElement: appElement,
            notifications: [kAXFocusedUIElementChangedNotification as String]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleAXFocusChanged() }
        }
        if status == .apiDisabled {
            apiDisabledForActivePID = true
            if !AccessibilityTrust.isFullyTrusted() {
                stopAllMonitors()
                onAccessibilityRevoked?()
            }
            return false
        }
        return status == .success
    }

    private func scheduleAttachRetry(bundleID: String, pid: pid_t) {
        tasks.set(Task { @MainActor [weak self] in
            for delay in [200, 600, 1500] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID,
                      AccessibilityTrust.isFullyTrusted(), !self.observerSession.isAttached, !self.apiDisabledForActivePID else { return }
                if self.tryAttachObserver(bundleID: bundleID, pid: pid) {
                    self.scheduleFocusPreCache(bundleID: bundleID, pid: pid)
                    return
                }
            }
        }, forKey: "attachRetry")
    }

    private func cancelFocusTasks(includePendingClick: Bool) {
        tasks.cancel(forKey: "focusProbe")
        tasks.cancel(forKey: "focusChange")
        tasks.cancel(forKey: "attachRetry")
        if includePendingClick { tasks.cancel(forKey: "pendingClick") }
    }

    public func detach() {
        cancelFocusTasks(includePendingClick: true)
        observerSession.detach()
        activeBundleID = nil
        activePID = nil
        apiDisabledForActivePID = false
        activeInputElement = nil
        cachedFocusedAttrs = nil
        refreshFastTapState()
    }

    public func notifyBrowserContextChanged() { handleContextChanged() }
    public func notifyDocumentContextChanged() { handleContextChanged() }

    private func handleContextChanged() {
        _ = stateMachine.browserContextChanged(now: ProcessInfo.processInfo.systemUptime)
        activeInputElement = nil
        cachedFocusedAttrs = nil
        refreshFastTapState()
        if let bundleID = activeBundleID, let pid = activePID { scheduleFocusPreCache(bundleID: bundleID, pid: pid) }
    }

    public func resetSession() {
        stateMachine.resetSession()
        activeInputElement = nil
        refreshFastTapState()
    }

    private func bindKeyboardTap() {
        keyboardTap.onBrowserCloseShortcutDetected = { [weak self] in self?.onBrowserCloseShortcut?() }
        keyboardTap.onPotentialManualSwitchKey = { [weak self] in self?.onPotentialManualSwitchKey?() }
        keyboardTap.onPeekShortcutTriggered = { [weak self] in self?.onPeekShortcutTriggered?() }
        keyboardTap.onAccessibilityRevoked = { [weak self] in
            self?.stopAllMonitors()
            self?.onAccessibilityRevoked?()
        }
        keyboardTap.onCircuitTripped = { [weak self] in
            self?.onDiagnosticEvent?("KeyboardTriggerTap · circuit breaker tripped (60s cooldown)")
        }
        keyboardTap.onPrintableKeyConfirmed = { [weak self] in
            guard let self else { return }
            if self.stateMachine.isInEditableInput {
                if self.stateMachine.markTypingConfirmedInActiveInput() { self.onConfirmedTypingInActiveInput?() }
            } else {
                _ = self.stateMachine.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: false)
                self.onConfirmedTypingInActiveInput?()
            }
            self.refreshFastTapState()
        }
        keyboardTap.onFirstTypingKeyIntercepted = { [weak self] keyCode, flags in
            self?.resolveInterceptedTypingKey(keyCode: keyCode, flags: flags)
        }
    }

    private func scheduleFocusPreCache(bundleID: String, pid: pid_t) {
        focusProbeGeneration &+= 1
        let gen = focusProbeGeneration
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled, self.focusProbeGeneration == gen,
                  self.activePID == pid, self.activeBundleID == bundleID, self.keyboardTap.isAccessibilityTrusted else { return }

            if let first = await self.probeFocusedAttributes(pid: pid, bundleID: bundleID, reassertManualAccessibility: false),
               !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID {
                self.cachedFocusedAttrs = first
                self.refreshFastTapState()
                return
            }
            guard !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID else { return }
            self.cachedFocusedAttrs = nil
            self.refreshFastTapState()

            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID, self.keyboardTap.isAccessibilityTrusted else { return }
            if let second = await self.probeFocusedAttributes(pid: pid, bundleID: bundleID, reassertManualAccessibility: true),
               !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID {
                self.cachedFocusedAttrs = second
                self.refreshFastTapState()
            }
        }, forKey: "focusProbe")
    }

    private func probeFocusedAttributes(pid: pid_t, bundleID: String, reassertManualAccessibility: Bool) async -> AXElementAttributes? {
        let existingBox = UncheckedSendableBox(value: observerSession.appElement)
        return await withCheckedContinuation { continuation in
            axQueue.async {
                let appElement = existingBox.value ?? Self.makeConfiguredAppElement(pid: pid, bundleID: bundleID)
                AXUIElementSetMessagingTimeout(appElement, 0.10)
                if reassertManualAccessibility {
                    _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                }
                let attrs = Self.copyFocusedElement(from: appElement, pid: pid, systemTimeout: 0.10).map(Self.extractAttributes(from:))
                continuation.resume(returning: attrs)
            }
        }
    }

    private func resolveInterceptedTypingKey(keyCode: UInt16, flags: CGEventFlags) -> (() async -> Void)? {
        defer { refreshFastTapState() }
        let hasCmdCtrlOrOpt = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate)
        guard InputElementClassifier.isPrintableTypingKey(keyCode: keyCode, hasCommandControlOrOption: hasCmdCtrlOrOpt) else { return nil }

        if stateMachine.isInEditableInput {
            if stateMachine.markTypingConfirmedInActiveInput() { onConfirmedTypingInActiveInput?() }
            return nil
        }
        guard isTypingKeyTriggerEnabled,
              let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else { return nil }

        let pid = frontApp.processIdentifier
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let attrs = (activePID == pid) ? cachedFocusedAttrs : nil
        guard InputElementClassifier.allowsKeyboardTypingTrigger(focusedAttrs: attrs, isSupportedBrowser: isBrowser),
              let check = onTypingKeyCheck else { return nil }

        let roleLabel = attrs?.role ?? "opaque"
        let switchClosure: (() async -> String)?
        if case .switchRequired(let perform) = check(bundleID, pid, roleLabel) {
            switchClosure = perform
        } else {
            switchClosure = nil
        }

        guard stateMachine.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: switchClosure != nil) == .interceptAndSwitch,
              let perform = switchClosure else { return nil }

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

    private func handleGlobalMouseDown(cocoaPoint: CGPoint, primaryScreenHeight: CGFloat, isIBeam: Bool) {
        latestClickID &+= 1
        let myClickID = latestClickID
        let quartzPoint = ScreenCoordinateConverter.cocoaToQuartz(point: cocoaPoint, primaryScreenHeight: primaryScreenHeight)
        latestClickQuartzPoint = quartzPoint
        latestClickTime = ProcessInfo.processInfo.systemUptime
        stateMachine.recordMouseClick(now: latestClickTime)

        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            await self.evaluateClickAfterSettle(clickID: myClickID, quartzPoint: quartzPoint, isIBeam: isIBeam, isRetry: false)
        }, forKey: "pendingClick")
    }

    private func evaluateClickAfterSettle(clickID: UInt64, quartzPoint: CGPoint, isIBeam: Bool, isRetry: Bool) async {
        guard keyboardTap.isAccessibilityTrusted else {
            stopAllMonitors()
            return
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else { return }

        let targetPID = frontApp.processIdentifier
        let appName = frontApp.localizedName ?? bundleID
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let existingAppBox = UncheckedSendableBox(value: (targetPID == activePID) ? observerSession.appElement : nil)
        let activeInputBox = UncheckedSendableBox(value: activeInputElement)

        let probe: ClickProbeResult = await withCheckedContinuation { continuation in
            axQueue.async {
                let deadline = CFAbsoluteTimeGetCurrent() + 0.15
                let appEl = existingAppBox.value ?? Self.makeConfiguredAppElement(pid: targetPID, bundleID: bundleID)
                AXUIElementSetMessagingTimeout(appEl, 0.10)

                let rawHit = Self.rawElementAt(point: quartzPoint, in: appEl)
                let hitRole = rawHit.flatMap { AXUIElementSetMessagingTimeout($0, 0.10); return Self.stringAttribute($0, key: kAXRoleAttribute as String) }
                let rawEditableHit = (CFAbsoluteTimeGetCurrent() < deadline) ? rawHit.flatMap { Self.findEditableAncestor(from: $0, deadline: deadline) } : nil

                let focusedEl = (CFAbsoluteTimeGetCurrent() < deadline) ? Self.copyFocusedElement(from: appEl, pid: targetPID, systemTimeout: 0.10) : nil
                let focusedAttrs: AXElementAttributes?
                let clickInsideFocused: Bool
                if let focusedEl, CFAbsoluteTimeGetCurrent() < deadline {
                    focusedAttrs = Self.extractAttributes(from: focusedEl)
                    clickInsideFocused = Self.elementFrame(focusedEl)?.contains(quartzPoint) ?? false
                } else {
                    focusedAttrs = nil
                    clickInsideFocused = false
                }
                let focusedRole = focusedAttrs?.role
                let focusedEditable = focusedAttrs.map(InputElementClassifier.isEditableInput) ?? false

                let editableHit: AXUIElement?
                if isBrowser && !focusedEditable, let candidate = rawEditableHit, CFAbsoluteTimeGetCurrent() < deadline {
                    let attrs = Self.extractAttributes(from: candidate)
                    editableHit = (attrs.role.map(Self.directInputRoles.contains) == true || attrs.isEditable == true) ? candidate : nil
                } else {
                    editableHit = rawEditableHit
                }

                let usedIBeam = !focusedEditable && editableHit == nil && isIBeam
                    && InputElementClassifier.allowsOpaqueIBeamFallback(hitRole: hitRole, focusedRole: focusedRole, isSupportedBrowser: isBrowser)
                let shouldRetry = !isRetry && !focusedEditable && editableHit == nil && !usedIBeam
                    && (focusedRole == nil || focusedRole == "AXWebArea" || hitRole == "AXWebArea")

                if shouldRetry {
                    AXUIElementSetMessagingTimeout(appEl, 0.10)
                    _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                }

                let candidate = editableHit ?? ((focusedEditable && clickInsideFocused) ? focusedEl : nil) ?? (usedIBeam ? (focusedEl ?? rawHit) : nil)
                let roleLabel = usedIBeam
                    ? "IBeam(\(hitRole ?? "nil"))"
                    : (candidate.flatMap { AXUIElementSetMessagingTimeout($0, 0.10); return Self.stringAttribute($0, key: kAXRoleAttribute as String) } ?? hitRole ?? focusedRole ?? "nil")

                continuation.resume(returning: ClickProbeResult(
                    focusedElement: UncheckedSendableBox(value: focusedEl),
                    focusedAttrs: focusedAttrs,
                    candidateElement: UncheckedSendableBox(value: candidate),
                    hitRole: hitRole,
                    focusedRole: focusedRole,
                    focusedEditable: focusedEditable,
                    clickInsideFocused: clickInsideFocused,
                    hitEditableInput: (editableHit != nil || usedIBeam),
                    usedIBeamFallback: usedIBeam,
                    shouldRetry: shouldRetry,
                    isSameElementAsActive: Self.sameElement(candidate, activeInputBox.value),
                    roleLabel: roleLabel
                ))
            }
        }

        guard !Task.isCancelled, clickID == latestClickID, keyboardTap.isAccessibilityTrusted else { return }
        if targetPID == activePID { cachedFocusedAttrs = probe.focusedAttrs }

        if probe.shouldRetry {
            tasks.set(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard let self, !Task.isCancelled else { return }
                await self.evaluateClickAfterSettle(clickID: clickID, quartzPoint: quartzPoint, isIBeam: isIBeam, isRetry: true)
            }, forKey: "pendingClick")
            return
        }

        let action = stateMachine.mouseClicked(
            clickID: clickID,
            now: ProcessInfo.processInfo.systemUptime,
            hitEditableInput: probe.hitEditableInput,
            focusedEditableInput: probe.focusedEditable,
            clickInsideFocusedElement: probe.clickInsideFocused,
            isSameElementAsActive: probe.isSameElementAsActive
        )
        if action == .triggerSwitch {
            activeInputElement = probe.candidateElement.value
            onInputFocused?(bundleID, targetPID, probe.candidateElement.value, probe.roleLabel)
        } else {
            if !probe.focusedEditable && !probe.usedIBeamFallback { activeInputElement = nil }
            onDiagnosticEvent?("\(appName) · click[\(probe.roleLabel)] iBeam=\(isIBeam ? "1" : "0") · \(L10n.tr("diag.ignored"))")
        }
        refreshFastTapState()
    }

    private func handleAXFocusChanged() {
        guard keyboardTap.isAccessibilityTrusted,
              let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else { return }

        let targetPID = frontApp.processIdentifier
        let appName = frontApp.localizedName ?? bundleID
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let existingAppBox = UncheckedSendableBox(value: (targetPID == activePID) ? observerSession.appElement : nil)
        let activeInputBox = UncheckedSendableBox(value: activeInputElement)
        let clickPoint = latestClickQuartzPoint
        let clickTime = latestClickTime
        let clickID = latestClickID
        let correlationWindow = stateMachine.clickCorrelationWindow

        tasks.set(Task { @MainActor [weak self] in
            guard let self else { return }
            let probe: FocusChangeProbeResult = await withCheckedContinuation { continuation in
                self.axQueue.async {
                    let deadline = CFAbsoluteTimeGetCurrent() + 0.12
                    let appEl = existingAppBox.value ?? Self.makeConfiguredAppElement(pid: targetPID, bundleID: bundleID)
                    AXUIElementSetMessagingTimeout(appEl, 0.10)

                    let focusedEl = Self.copyFocusedElement(from: appEl, pid: targetPID, systemTimeout: 0.10)
                    let focusedAttrs = (focusedEl != nil && CFAbsoluteTimeGetCurrent() < deadline) ? Self.extractAttributes(from: focusedEl!) : nil
                    let focusedRole = focusedAttrs?.role
                    let isEditable = focusedAttrs.map(InputElementClassifier.isEditableInput) ?? false

                    if !isEditable && (focusedRole == nil || focusedRole == "AXWebArea") && CFAbsoluteTimeGetCurrent() < deadline {
                        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    }

                    var clickLanded = false
                    if isEditable, let pt = clickPoint, (ProcessInfo.processInfo.systemUptime - clickTime) <= correlationWindow,
                       CFAbsoluteTimeGetCurrent() < deadline {
                        if let focusedEl, let frame = Self.elementFrame(focusedEl) {
                            clickLanded = frame.contains(pt)
                        } else if CFAbsoluteTimeGetCurrent() < deadline,
                                  let hit = Self.rawElementAt(point: pt, in: appEl),
                                  let hitEditable = Self.findEditableAncestor(from: hit, deadline: deadline),
                                  Self.sameElement(hitEditable, focusedEl) {
                            clickLanded = true
                        }
                    }

                    continuation.resume(returning: FocusChangeProbeResult(
                        focusedElement: UncheckedSendableBox(value: focusedEl),
                        focusedAttrs: focusedAttrs,
                        focusedRole: focusedRole,
                        isEditable: isEditable,
                        clickLandedInElement: clickLanded,
                        isSameElementAsActive: Self.sameElement(focusedEl, activeInputBox.value)
                    ))
                }
            }

            guard !Task.isCancelled, self.activePID == targetPID, self.activeBundleID == bundleID else { return }
            self.cachedFocusedAttrs = probe.focusedAttrs
            let action = self.stateMachine.axFocusChanged(
                now: ProcessInfo.processInfo.systemUptime,
                isEditableInput: probe.isEditable,
                isSameElementAsActive: probe.isSameElementAsActive,
                clickLandedInElement: probe.clickLandedInElement,
                latestClickID: clickID,
                isSupportedBrowser: isBrowser
            )
            let roleLabel = probe.focusedRole ?? "nil"
            if action == .triggerSwitch {
                self.activeInputElement = probe.focusedElement.value
                self.onInputFocused?(bundleID, targetPID, probe.focusedElement.value, roleLabel)
            } else {
                if !probe.isEditable { self.activeInputElement = nil }
                if probe.isEditable { self.onDiagnosticEvent?("\(appName) · focus[\(roleLabel)] · \(L10n.tr("diag.ignored"))") }
            }
            self.refreshFastTapState()
        }, forKey: "focusChange")
    }

    private static func cursorSignature(_ cursor: NSCursor) -> (size: NSSize, hotSpot: NSPoint, pixels: (Int, Int)) {
        let img = cursor.image
        var rect = NSRect(origin: .zero, size: img.size)
        let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        return (img.size, cursor.hotSpot, (cg?.width ?? 0, cg?.height ?? 0))
    }

    private func isCurrentCursorIBeam() -> Bool {
        guard let current = NSCursor.currentSystem else { return false }
        if current === NSCursor.iBeam || current === NSCursor.iBeamCursorForVerticalLayout { return true }
        let sig = Self.cursorSignature(current)
        return iBeamSignatures.contains { $0.size == sig.size && $0.hotSpot == sig.hotSpot && $0.pixels == sig.pixels }
    }

    nonisolated private static func enableAccessibilityTree(on appElement: AXUIElement, bundleID: String, timeout: Float) {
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
        if let el = AXElementHelper.copyElement(from: appElement, attribute: kAXFocusedUIElementAttribute as String, timeout: systemTimeout) {
            return el
        }
        guard let sysEl = AXElementHelper.copyElement(from: AXUIElementCreateSystemWide(), attribute: kAXFocusedUIElementAttribute as String, timeout: systemTimeout) else {
            return nil
        }
        var elementPID: pid_t = 0
        return (AXUIElementGetPid(sysEl, &elementPID) == .success && elementPID == pid) ? sysEl : nil
    }

    nonisolated private static func rawElementAt(point: CGPoint, in appElement: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(appElement, 0.10)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hit) == .success, let hit { return hit }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.10)
        _ = AXUIElementCopyElementAtPosition(sys, Float(point.x), Float(point.y), &hit)
        return hit
    }

    nonisolated private static func findEditableAncestor(from startElement: AXUIElement, deadline: CFAbsoluteTime = .infinity) -> AXUIElement? {
        var current: AXUIElement? = startElement
        for _ in 0...10 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            guard let el = current else { break }
            AXUIElementSetMessagingTimeout(el, 0.10)
            if let role = stringAttribute(el, key: kAXRoleAttribute as String), ancestorStopRoles.contains(role) { break }
            if isEditableInput(el) { return el }
            current = parentElement(of: el)
        }
        return nil
    }

    nonisolated public static func isEditableInput(_ element: AXUIElement) -> Bool {
        InputElementClassifier.isEditableInput(extractAttributes(from: element))
    }

    nonisolated public static func extractAttributes(from element: AXUIElement) -> AXElementAttributes {
        AXUIElementSetMessagingTimeout(element, 0.10)
        return AXElementAttributes(
            role: stringAttribute(element, key: kAXRoleAttribute as String),
            subrole: stringAttribute(element, key: kAXSubroleAttribute as String),
            roleDescription: stringAttribute(element, key: kAXRoleDescriptionAttribute as String),
            isEnabled: AXElementHelper.boolAttribute(element, key: kAXEnabledAttribute as String),
            isEditable: AXElementHelper.boolAttribute(element, key: "AXEditable"),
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
              CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posRef, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(sizeRef, to: AXValue.self), .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    nonisolated public static func sameElement(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
        switch (lhs, rhs) {
        case (let a?, let b?): CFEqual(a, b)
        case (nil, nil): true
        default: false
        }
    }

    nonisolated public static func extractWebAreaURL(from element: AXUIElement, deadline: CFAbsoluteTime = .infinity) -> String? {
        var current: AXUIElement? = element
        for _ in 0..<24 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            guard let el = current else { break }
            AXUIElementSetMessagingTimeout(el, 0.10)
            if let url = urlAttribute(el, key: "AXURL").flatMap(BrowserURLNormalizer.normalizeCandidateURL) { return url }
            if stringAttribute(el, key: kAXRoleAttribute as String) == "AXWebArea",
               let doc = urlAttribute(el, key: kAXDocumentAttribute as String).flatMap(BrowserURLNormalizer.normalizeCandidateURL) {
                return doc
            }
            current = parentElement(of: el)
        }
        return nil
    }

    nonisolated public static func parentElement(of element: AXUIElement) -> AXUIElement? {
        AXElementHelper.copyElement(from: element, attribute: kAXParentAttribute as String, timeout: 0.10)
    }

    nonisolated public static func stringAttribute(_ element: AXUIElement, key: String) -> String? {
        AXElementHelper.stringAttribute(element, key: key)
    }

    nonisolated public static func urlAttribute(_ element: AXUIElement, key: String) -> String? {
        AXElementHelper.urlAttribute(element, key: key)
    }
}
