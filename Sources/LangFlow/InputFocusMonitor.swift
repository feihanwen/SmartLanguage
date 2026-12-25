// Watches mouse clicks, Accessibility focus, and key presses to know when the user is typing.
import AppKit
import ApplicationServices
import Foundation
import LangFlowCore
import os

public enum TypingKeyResolution {
    case noSwitchNeeded
    case switchRequired(perform: () async -> String)
}

@MainActor
public final class InputFocusMonitor {
    public var onInputFocused: ((String, pid_t, AXUIElement?, String) -> Void)?
    public var onTypingKeyCheck: ((String, pid_t, AXUIElement?, String) -> TypingKeyResolution)?
    public var onConfirmedTypingInActiveInput: (() -> Void)?
    public var onBrowserCloseShortcut: (() -> Void)?
    public var onPotentialManualSwitchKey: (() -> Void)?
    public var onDiagnosticEvent: ((String) -> Void)?
    public var onAccessibilityBecameGranted: (() -> Void)?
    public var onAccessibilityRevoked: (() -> Void)?
    public var onPeekShortcutMatched: ((_ keyCode: UInt16, _ flags: CGEventFlags) -> Bool)?
    public var isTypingKeyTriggerEnabled: Bool = true

    private static let logger = Logger(subsystem: "com.langflow.app", category: "focus")
    private static let enhancedUIBundleIDs: Set<String> = [
        "com.google.GeminiMacOS",
        "com.google.antigravity"
    ]
    private static let ancestorStopRoles: Set<String> = [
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
    private static let directInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox"
    ]

    private let selfBundleID: String?
    private let standardIBeamTIFF: Data?
    private let verticalIBeamTIFF: Data?
    private let keyboardTap = KeyboardTriggerTap()
    private var stateMachine = InputFocusStateMachine()
    private var activePID: pid_t?
    private var activeBundleID: String?
    nonisolated(unsafe) private var axObserver: AXObserver?
    private var axAppElement: AXUIElement?
    private var activeInputElement: AXUIElement?
    private var cachedFocusedAttrs: AXElementAttributes?
    nonisolated(unsafe) private var focusProbeTask: Task<Void, Never>?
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

        if AXIsProcessTrusted() {
            Self.logger.info("InputFocusMonitor initialized (AX trusted=true)")
            restartMouseMonitor()
        } else {
            Self.logger.warning("InputFocusMonitor initialized (AX trusted=false), polling for permission")
            startPermissionPolling()
        }
    }

    deinit {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
        focusProbeTask?.cancel()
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

    /// Re-registers the global left-mouse-down monitor and keyboard trigger tap.
    /// Crucial after Accessibility permission transitions from false -> true, because macOS
    /// does not retroactively activate monitors registered while untrusted.
    public func restartMouseMonitor() {
        if let existing = mouseMonitor {
            NSEvent.removeMonitor(existing)
            mouseMonitor = nil
        }

        guard AXIsProcessTrusted() else {
            keyboardTap.stop()
            Self.logger.warning("Skipped mouse/keyboard monitor registration because AX trusted=false")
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

    public func performHealthCheck() {
        guard AXIsProcessTrusted() else {
            stopAllMonitors()
            return
        }
        keyboardTap.ensureAlive()
        if mouseMonitor == nil {
            restartMouseMonitor()
        }
        if axObserver == nil, let bundleID = activeBundleID, let pid = activePID {
            if tryAttachObserver(bundleID: bundleID, pid: pid) {
                scheduleFocusPreCache(bundleID: bundleID, pid: pid)
            }
        }
    }

    /// Immediately tears down all global event taps, mouse monitors, and AX observers
    /// (called when Accessibility permission is revoked at runtime).
    public func stopAllMonitors() {
        keyboardTap.stop()
        if let existing = mouseMonitor {
            NSEvent.removeMonitor(existing)
            mouseMonitor = nil
        }
        focusProbeTask?.cancel()
        focusProbeTask = nil
        attachRetryTask?.cancel()
        attachRetryTask = nil
        pendingClickTask?.cancel()
        pendingClickTask = nil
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
        focusProbeTask?.cancel()
        focusProbeTask = nil
        attachRetryTask?.cancel()
        attachRetryTask = nil

        detachObserverOnly()
        activeBundleID = bundleID
        activePID = pid

        guard AXIsProcessTrusted() else {
            Self.logger.debug("Deferring AXObserver attach for \(bundleID, privacy: .public) (trusted=false)")
            startPermissionPolling()
            return
        }

        if mouseMonitor == nil || !keyboardTap.isRunning {
            restartMouseMonitor()
        }

        if tryAttachObserver(bundleID: bundleID, pid: pid) {
            scheduleFocusPreCache(bundleID: bundleID, pid: pid)
        } else {
            scheduleAttachRetry(bundleID: bundleID, pid: pid)
        }
    }

    private func tryAttachObserver(bundleID: String, pid: pid_t) -> Bool {
        let appElement = makeConfiguredAppElement(pid: pid, bundleID: bundleID)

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
                guard self.activePID == pid, self.activeBundleID == bundleID, AXIsProcessTrusted() else { return }
                if self.axObserver != nil { return }
                if self.tryAttachObserver(bundleID: bundleID, pid: pid) {
                    self.attachRetryTask = nil
                    self.scheduleFocusPreCache(bundleID: bundleID, pid: pid)
                    return
                }
            }
            self?.attachRetryTask = nil
        }
    }

    public func detach() {
        focusProbeTask?.cancel()
        focusProbeTask = nil
        attachRetryTask?.cancel()
        attachRetryTask = nil
        pendingClickTask?.cancel()
        pendingClickTask = nil
        detachObserverOnly()
        activeBundleID = nil
        activePID = nil
        activeInputElement = nil
        cachedFocusedAttrs = nil
    }

    public func notifyBrowserContextChanged() {
        _ = stateMachine.browserContextChanged(now: ProcessInfo.processInfo.systemUptime)
        activeInputElement = nil
        cachedFocusedAttrs = nil
        if let bundleID = activeBundleID, let pid = activePID {
            scheduleFocusPreCache(bundleID: bundleID, pid: pid)
        }
    }

    public func notifyDocumentContextChanged() {
        _ = stateMachine.browserContextChanged(now: ProcessInfo.processInfo.systemUptime)
        activeInputElement = nil
        cachedFocusedAttrs = nil
        if let bundleID = activeBundleID, let pid = activePID {
            scheduleFocusPreCache(bundleID: bundleID, pid: pid)
        }
    }

    public func resetSession() {
        stateMachine.resetSession()
        activeInputElement = nil
    }

    private func bindKeyboardTap() {
        keyboardTap.onBrowserCloseShortcutDetected = { [weak self] in
            self?.onBrowserCloseShortcut?()
        }
        keyboardTap.onPotentialManualSwitchKey = { [weak self] in
            self?.onPotentialManualSwitchKey?()
        }
        keyboardTap.onPeekShortcutMatched = { [weak self] keyCode, flags in
            guard let self else { return false }
            return self.onPeekShortcutMatched?(keyCode, flags) ?? false
        }
        keyboardTap.onAccessibilityRevoked = { [weak self] in
            guard let self else { return }
            Self.logger.warning("Accessibility permission revoked in KeyboardTriggerTap; stopping all monitors")
            self.stopAllMonitors()
            self.onAccessibilityRevoked?()
        }
        keyboardTap.onKeyDownDecision = { [weak self] keyCode, flags in
            guard let self else { return .passThrough }
            return self.evaluateTypingKeyDown(keyCode: keyCode, flags: flags)
        }
    }

    private func scheduleFocusPreCache(bundleID: String, pid: pid_t) {
        focusProbeTask?.cancel()
        focusProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            guard self.activePID == pid, self.activeBundleID == bundleID, AXIsProcessTrusted() else { return }
            let appElement = self.axAppElement ?? self.makeConfiguredAppElement(pid: pid, bundleID: bundleID)
            if let focused = self.copyFocusedElement(from: appElement, pid: pid) {
                self.cachedFocusedAttrs = Self.extractAttributes(from: focused)
                return
            }
            self.cachedFocusedAttrs = nil

            // Second probe for slower cold-start Electron/Chromium/native apps
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            guard self.activePID == pid, self.activeBundleID == bundleID, AXIsProcessTrusted() else { return }
            _ = AXUIElementSetAttributeValue(
                appElement,
                "AXManualAccessibility" as CFString,
                kCFBooleanTrue
            )
            if let focused = self.copyFocusedElement(from: appElement, pid: pid) {
                self.cachedFocusedAttrs = Self.extractAttributes(from: focused)
            }
        }
    }

    private func evaluateTypingKeyDown(keyCode: UInt16, flags: CGEventFlags) -> KeyInterceptDecision {
        let hasCmdCtrlOrOpt = flags.contains(.maskCommand)
            || flags.contains(.maskControl)
            || flags.contains(.maskAlternate)
        guard InputElementClassifier.isPrintableTypingKey(
            keyCode: keyCode,
            hasCommandControlOrOption: hasCmdCtrlOrOpt
        ) else {
            return .passThrough
        }

        // Fast O(1) path when already focused in an editable input:
        // confirm real typing once per session without ever intercepting or delaying the keystroke.
        if stateMachine.isInEditableInput {
            if stateMachine.markTypingConfirmedInActiveInput() {
                onConfirmedTypingInActiveInput?()
            }
            return .passThrough
        }

        guard isTypingKeyTriggerEnabled || !stateMachine.hasConfirmedTypingInSession else {
            return .passThrough
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else {
            return .passThrough
        }

        let pid = frontApp.processIdentifier
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil

        var focusedElement: AXUIElement? = nil
        var attrs = cachedFocusedAttrs
        if attrs == nil || activePID != pid {
            let appElement: AXUIElement
            if pid == activePID, let existing = axAppElement {
                appElement = existing
                AXUIElementSetMessagingTimeout(appElement, 0.015)
            } else {
                appElement = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appElement, 0.015)
            }
            if let focused = copyFocusedElement(from: appElement, pid: pid, systemTimeout: 0.015) {
                focusedElement = focused
                attrs = Self.extractLightweightAttributes(from: focused)
                if pid == activePID {
                    cachedFocusedAttrs = attrs
                }
            }
            if pid == activePID, let existing = axAppElement {
                AXUIElementSetMessagingTimeout(existing, 0.25)
            }
        }

        let isTypingTarget = InputElementClassifier.allowsKeyboardTypingTrigger(
            focusedAttrs: attrs,
            isSupportedBrowser: isBrowser
        )
        guard isTypingTarget else {
            return .passThrough
        }

        // When first-keystroke auto-switch is disabled by user preference, still confirm real typing
        // for accurate `.rememberLast` memory without intercepting the key.
        if !isTypingKeyTriggerEnabled {
            _ = stateMachine.typingKeyPressed(isTypingTarget: true, needsLanguageSwitch: false)
            onConfirmedTypingInActiveInput?()
            return .passThrough
        }

        let roleLabel = attrs?.role ?? "opaque"
        guard let check = onTypingKeyCheck else {
            return .passThrough
        }

        let resolution = check(bundleID, pid, focusedElement, roleLabel)
        let needsSwitch: Bool
        let switchClosure: (() async -> String)?
        switch resolution {
        case .noSwitchNeeded:
            needsSwitch = false
            switchClosure = nil
        case .switchRequired(let perform):
            needsSwitch = true
            switchClosure = perform
        }

        let action = stateMachine.typingKeyPressed(
            isTypingTarget: true,
            needsLanguageSwitch: needsSwitch
        )

        switch action {
        case .passThrough, .markSessionWithoutSwitch:
            return .passThrough
        case .interceptAndSwitch:
            guard let perform = switchClosure else { return .passThrough }
            let appName = frontApp.localizedName ?? bundleID
            return .interceptAndSwitch { [weak self] in
                let start = ContinuousClock.now
                let outcome = await perform()
                let elapsed = start.duration(to: .now)
                let ms = Int((Double(elapsed.components.seconds) * 1000.0) + (Double(elapsed.components.attoseconds) / 1e15))
                let summary = "\(appName) · key[\(roleLabel)] → \(outcome) (\(ms)ms)"
                Self.logger.info("\(summary, privacy: .public)")
                self?.onDiagnosticEvent?(summary)
            }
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
                if AXIsProcessTrusted() {
                    self.permissionPollTask = nil
                    Self.logger.info("Accessibility permission became granted; restarting monitors")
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
            self.evaluateClickAfterSettle(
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
    ) {
        guard AXIsProcessTrusted() else {
            stopAllMonitors()
            return
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else {
            return
        }

        let targetPID = frontApp.processIdentifier
        let targetAppElement = (targetPID == activePID && axAppElement != nil)
            ? axAppElement!
            : makeConfiguredAppElement(pid: targetPID, bundleID: bundleID)

        let rawHitElement = rawElementAt(point: quartzPoint, in: targetAppElement)
        let hitRole = rawHitElement.flatMap { Self.stringAttribute($0, key: kAXRoleAttribute as String) }
        let rawEditableHit = rawHitElement.flatMap { Self.findEditableAncestor(from: $0) }

        let focusedElement = copyFocusedElement(from: targetAppElement, pid: targetPID)
        let focusedAttrs = focusedElement.map { Self.extractAttributes(from: $0) }
        if targetPID == activePID {
            cachedFocusedAttrs = focusedAttrs
        }
        let focusedRole = focusedAttrs?.role
        let focusedEditable = focusedAttrs.map { InputElementClassifier.isEditableInput($0) } ?? false
        let clickInsideFocused = focusedElement.flatMap { Self.elementFrame($0)?.contains(quartzPoint) } ?? false

        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let editableHitElement: AXUIElement?
        if isBrowser && !focusedEditable, let candidate = rawEditableHit {
            let candidateAttrs = Self.extractAttributes(from: candidate)
            if let r = candidateAttrs.role, Self.directInputRoles.contains(r) {
                editableHitElement = candidate
            } else if candidateAttrs.isEditable == true {
                editableHitElement = candidate
            } else {
                editableHitElement = nil
            }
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

        // Cold-start Chromium / Electron AX trees may need ~140ms to materialize after enabling AXEnhancedUserInterface.
        if !isRetry
            && !focusedEditable
            && editableHitElement == nil
            && !usedIBeamFallback
            && (focusedRole == nil || focusedRole == "AXWebArea" || hitRole == "AXWebArea") {
            _ = AXUIElementSetAttributeValue(
                targetAppElement,
                "AXEnhancedUserInterface" as CFString,
                kCFBooleanTrue
            )
            pendingClickTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard let self, !Task.isCancelled else { return }
                self.evaluateClickAfterSettle(
                    clickID: clickID,
                    quartzPoint: quartzPoint,
                    isIBeam: isIBeam,
                    isRetry: true
                )
            }
            return
        }

        let candidateElement = editableHitElement
            ?? ((focusedEditable && clickInsideFocused) ? focusedElement : nil)
            ?? (usedIBeamFallback ? (focusedElement ?? rawHitElement) : nil)

        let isSame = Self.sameElement(candidateElement, activeInputElement)
        let now = ProcessInfo.processInfo.systemUptime

        let action = stateMachine.mouseClicked(
            clickID: clickID,
            now: now,
            hitEditableInput: (editableHitElement != nil || usedIBeamFallback),
            focusedEditableInput: focusedEditable,
            clickInsideFocusedElement: clickInsideFocused,
            isSameElementAsActive: isSame
        )

        let roleLabel = usedIBeamFallback
            ? "IBeam(\(hitRole ?? "nil"))"
            : (candidateElement.flatMap { Self.stringAttribute($0, key: kAXRoleAttribute as String) }
                ?? hitRole
                ?? focusedRole
                ?? "nil")

        let appName = frontApp.localizedName ?? bundleID

        if action == .triggerSwitch {
            activeInputElement = candidateElement
            Self.logger.info("Click triggered switch: app=\(bundleID, privacy: .public) role=\(roleLabel, privacy: .public) hit=\(hitRole ?? "nil", privacy: .public) focused=\(focusedRole ?? "nil", privacy: .public) focusedEd=\(focusedEditable) iBeam=\(isIBeam)")
            onInputFocused?(bundleID, targetPID, candidateElement, roleLabel)
        } else {
            if !focusedEditable && !usedIBeamFallback {
                activeInputElement = nil
            }
            let detail = "\(appName) · click[\(roleLabel)] iBeam=\(isIBeam ? "1" : "0") · \(L10n.tr("diag.ignored"))"
            Self.logger.debug("Click ignored: app=\(bundleID, privacy: .public) hit=\(hitRole ?? "nil", privacy: .public) focused=\(focusedRole ?? "nil", privacy: .public) editable=\(focusedEditable) iBeam=\(isIBeam) same=\(isSame)")
            onDiagnosticEvent?(detail)
        }
    }

    private func handleAXFocusChanged() {
        guard AXIsProcessTrusted() else {
            startPermissionPolling()
            return
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != selfBundleID else {
            return
        }

        let targetPID = frontApp.processIdentifier
        let appElement = (targetPID == activePID && axAppElement != nil)
            ? axAppElement!
            : makeConfiguredAppElement(pid: targetPID, bundleID: bundleID)

        let focusedElement = copyFocusedElement(from: appElement, pid: targetPID)
        let focusedAttrs = focusedElement.map { Self.extractAttributes(from: $0) }
        if targetPID == activePID {
            cachedFocusedAttrs = focusedAttrs
        }
        let focusedRole = focusedAttrs?.role
        let isEditable = focusedAttrs.map { InputElementClassifier.isEditableInput($0) } ?? false
        let now = ProcessInfo.processInfo.systemUptime

        if !isEditable && (focusedRole == nil || focusedRole == "AXWebArea") {
            _ = AXUIElementSetAttributeValue(
                appElement,
                "AXEnhancedUserInterface" as CFString,
                kCFBooleanTrue
            )
        }

        var clickLandedInElement = false
        if isEditable,
           let pt = latestClickQuartzPoint,
           (now - latestClickTime) <= stateMachine.clickCorrelationWindow {
            if let focusedElement, let frame = Self.elementFrame(focusedElement) {
                clickLandedInElement = frame.contains(pt)
            } else if let hitEditable = editableElementAt(point: pt, in: appElement),
                      Self.sameElement(hitEditable, focusedElement) {
                clickLandedInElement = true
            }
        }

        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let isSame = Self.sameElement(focusedElement, activeInputElement)
        let action = stateMachine.axFocusChanged(
            now: now,
            isEditableInput: isEditable,
            isSameElementAsActive: isSame,
            clickLandedInElement: clickLandedInElement,
            latestClickID: latestClickID,
            isSupportedBrowser: isBrowser
        )

        let roleLabel = focusedRole ?? "nil"
        let appName = frontApp.localizedName ?? bundleID

        if action == .triggerSwitch {
            activeInputElement = focusedElement
            Self.logger.info("AX focus triggered switch: app=\(bundleID, privacy: .public) role=\(roleLabel, privacy: .public)")
            onInputFocused?(bundleID, targetPID, focusedElement, roleLabel)
        } else {
            if !isEditable {
                activeInputElement = nil
            }
            Self.logger.debug("AX focus ignored: app=\(bundleID, privacy: .public) role=\(roleLabel, privacy: .public) editable=\(isEditable) clickIn=\(clickLandedInElement) same=\(isSame)")
            if isEditable {
                onDiagnosticEvent?("\(appName) · focus[\(roleLabel)] · \(L10n.tr("diag.ignored"))")
            }
        }
    }

    // MARK: - Cursor Inspection

    private func isCurrentCursorIBeam() -> Bool {
        guard let currentTIFF = NSCursor.currentSystem?.image.tiffRepresentation else {
            return false
        }
        if let standard = standardIBeamTIFF, currentTIFF == standard {
            return true
        }
        if let vertical = verticalIBeamTIFF, currentTIFF == vertical {
            return true
        }
        return false
    }

    // MARK: - AX Helpers

    private func makeConfiguredAppElement(pid: pid_t, bundleID: String) -> AXUIElement {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        // Enable DOM accessibility tree in Electron apps
        _ = AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
        // Chrome / Chromium browsers & select WebView apps require AXEnhancedUserInterface
        if SupportedBrowser.match(bundleIdentifier: bundleID)?.scriptKind == .chromium
            || Self.enhancedUIBundleIDs.contains(bundleID) {
            _ = AXUIElementSetAttributeValue(
                appElement,
                "AXEnhancedUserInterface" as CFString,
                kCFBooleanTrue
            )
        }
        return appElement
    }

    private func copyFocusedElement(from appElement: AXUIElement, pid: pid_t, systemTimeout: Float = 0.15) -> AXUIElement? {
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

    private func rawElementAt(point: CGPoint, in appElement: AXUIElement) -> AXUIElement? {
        var hit: AXUIElement?
        let appResult = AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hit)
        if appResult == .success, let hit {
            return hit
        }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        _ = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit)
        return hit
    }

    private func editableElementAt(point: CGPoint, in appElement: AXUIElement) -> AXUIElement? {
        guard let hit = rawElementAt(point: point, in: appElement) else { return nil }
        return Self.findEditableAncestor(from: hit)
    }

    private static func findEditableAncestor(from startElement: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = startElement
        for _ in 0...10 {
            guard let element = current else { break }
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

    public static func isEditableInput(_ element: AXUIElement) -> Bool {
        InputElementClassifier.isEditableInput(extractAttributes(from: element))
    }

    /// Minimal, ultra-fast attribute read for CGEventTap callbacks to avoid WindowServer tap timeouts.
    public static func extractLightweightAttributes(from element: AXUIElement) -> AXElementAttributes {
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

    public static func extractAttributes(from element: AXUIElement) -> AXElementAttributes {
        let role = stringAttribute(element, key: kAXRoleAttribute as String)
        let subrole = stringAttribute(element, key: kAXSubroleAttribute as String)
        let roleDescription = stringAttribute(element, key: kAXRoleDescriptionAttribute as String)
        let isEnabled = boolAttribute(element, key: kAXEnabledAttribute as String)
        let isEditable = boolAttribute(element, key: "AXEditable")

        var valueSettable = DarwinBoolean(false)
        let hasValueSettable = AXUIElementIsAttributeSettable(
            element,
            kAXValueAttribute as CFString,
            &valueSettable
        ) == .success && valueSettable.boolValue

        var selectedTextSettable = DarwinBoolean(false)
        let hasSelectedTextSettable = AXUIElementIsAttributeSettable(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedTextSettable
        ) == .success && selectedTextSettable.boolValue

        var insertionPointValue: CFTypeRef?
        let hasInsertionPoint = AXUIElementCopyAttributeValue(
            element,
            kAXInsertionPointLineNumberAttribute as CFString,
            &insertionPointValue
        ) == .success && insertionPointValue != nil

        var selectedRangeValue: CFTypeRef?
        let hasSelectedRange = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &selectedRangeValue
        ) == .success && selectedRangeValue != nil

        return AXElementAttributes(
            role: role,
            subrole: subrole,
            roleDescription: roleDescription,
            isEnabled: isEnabled,
            isEditable: isEditable,
            isValueSettable: hasValueSettable,
            isSelectedTextSettable: hasSelectedTextSettable,
            hasInsertionPointLineNumber: hasInsertionPoint,
            hasSelectedTextRange: hasSelectedRange
        )
    }

    public static func elementFrame(_ element: AXUIElement) -> CGRect? {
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

    public static func sameElement(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
        switch (lhs, rhs) {
        case (let a?, let b?):
            return CFEqual(a, b)
        case (nil, nil):
            return true
        default:
            return false
        }
    }

    public static func extractWebAreaURL(from element: AXUIElement) -> String? {
        var current: AXUIElement? = element
        for _ in 0..<24 {
            guard let el = current else { break }
            if let urlString = urlAttribute(el, key: "AXURL") {
                if let normalized = BrowserURLNormalizer.normalizeCandidateURL(urlString) {
                    return normalized
                }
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

    public static func parentElement(of element: AXUIElement) -> AXUIElement? {
        var parentRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef) == .success,
              let parentRef,
              CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(parentRef, to: AXUIElement.self)
    }

    public static func stringAttribute(_ element: AXUIElement, key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value else {
            return nil
        }
        if let str = value as? String {
            return str
        }
        return nil
    }

    public static func urlAttribute(_ element: AXUIElement, key: String) -> String? {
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

    public static func boolAttribute(_ element: AXUIElement, key: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == CFBooleanGetTypeID() else {
            return nil
        }
        return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
    }
}
