import AppKit
import ApplicationServices
import Foundation
import LangFlowCore

@MainActor
public final class DocumentWindowMonitor {
    public var onDocumentChanged: ((DocumentIdentity?) -> Void)?

    nonisolated private static let axQueue = DispatchQueue(label: "com.langflow.docwindow.ax", qos: .userInitiated)
    private static let appNotifications = [kAXFocusedWindowChangedNotification as String, kAXMainWindowChangedNotification as String]
    private static let windowNotifications = [kAXTitleChangedNotification as String, kAXUIElementDestroyedNotification as String]

    private var activeBundleID: String?
    private var activePID: pid_t?
    private let observerSession = AXObserverSession()
    private let observers = ObserverBag()
    private let tasks = TaskBag()
    private var lastReportedIdentity: DocumentIdentity?

    public init() {}

    public func attach(bundleIdentifier: String, pid: pid_t) {
        guard NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: bundleIdentifier) else {
            detach()
            return
        }
        if activePID == pid && activeBundleID == bundleIdentifier {
            refreshNow(forceEmit: true)
            return
        }
        detach()
        activeBundleID = bundleIdentifier
        activePID = pid
        lastReportedIdentity = nil

        guard AccessibilityTrust.isFullyTrusted() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.20)

        guard observerSession.attach(pid: pid, appElement: appElement, notifications: Self.appNotifications, handler: { [weak self] name in
            Task { @MainActor [weak self] in self?.handleAXNotification(name: name) }
        }) == .success else { return }

        bindFocusedWindowObserver()
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let bundleID = self.activeBundleID,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID else { return }
                self.scheduleCheck(delayMs: 80)
            }
        }) {
            observers.addEventMonitor(monitor)
        }
        refreshNow(forceEmit: true)
    }

    public func detach() {
        tasks.cancelAll()
        observers.removeEventMonitors()
        observerSession.detach()
        activeBundleID = nil
        activePID = nil
        lastReportedIdentity = nil
    }

    public func fetchDocumentIdentityNow() async -> DocumentIdentity? {
        guard AccessibilityTrust.isFullyTrusted(), let bundleID = activeBundleID, let pid = activePID else { return nil }
        return await Self.fetchDocumentIdentity(bundleID: bundleID, pid: pid, existingAppElement: observerSession.appElement)
    }

    public func refreshNow(forceEmit: Bool = false) {
        guard AccessibilityTrust.isFullyTrusted(), let bundleID = activeBundleID, let pid = activePID else { return }
        let existingApp = observerSession.appElement
        tasks.set(Task { @MainActor [weak self] in
            let identity = await Self.fetchDocumentIdentity(bundleID: bundleID, pid: pid, existingAppElement: existingApp)
            guard let self, !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID else { return }
            self.emitIfNeeded(identity: identity, forceEmit: forceEmit)
        }, forKey: "refresh")
    }

    public static func fetchFocusedWindowTitle(forPID pid: pid_t) async -> String? {
        guard AccessibilityTrust.isFullyTrusted() else { return nil }
        return await withCheckedContinuation { continuation in
            axQueue.async { continuation.resume(returning: focusedWindowTitleSync(forPID: pid)) }
        }
    }

    nonisolated static func focusedWindowTitleSync(forPID pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.10)
        guard let window = AXElementHelper.focusedOrMainWindow(of: appEl, timeout: 0.10) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.10)
        return AXElementHelper.stringAttribute(window, key: kAXTitleAttribute as String)
    }

    private static func fetchDocumentIdentity(bundleID: String, pid: pid_t, existingAppElement: AXUIElement?) async -> DocumentIdentity? {
        let appBox = UncheckedSendableBox(value: existingAppElement)
        return await withCheckedContinuation { continuation in
            axQueue.async {
                let appEl = appBox.value ?? AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appEl, 0.10)
                guard let window = AXElementHelper.focusedOrMainWindow(of: appEl, timeout: 0.10) else {
                    continuation.resume(returning: nil)
                    return
                }
                AXUIElementSetMessagingTimeout(window, 0.10)
                continuation.resume(returning: NativeDocumentIdentityParser.parse(
                    bundleIdentifier: bundleID,
                    axDocument: AXElementHelper.urlAttribute(window, key: kAXDocumentAttribute as String),
                    windowTitle: AXElementHelper.stringAttribute(window, key: kAXTitleAttribute as String),
                    windowSubrole: AXElementHelper.stringAttribute(window, key: kAXSubroleAttribute as String),
                    pid: pid
                ))
            }
        }
    }

    private func emitIfNeeded(identity: DocumentIdentity?, forceEmit: Bool) {
        if identity == nil && !forceEmit && lastReportedIdentity != nil { return }
        if forceEmit || identity?.contextKey != lastReportedIdentity?.contextKey || identity?.displayName != lastReportedIdentity?.displayName {
            lastReportedIdentity = identity
            onDocumentChanged?(identity)
        }
    }

    private func handleAXNotification(name: String) {
        if name == (kAXFocusedWindowChangedNotification as String) || name == (kAXMainWindowChangedNotification as String) {
            bindFocusedWindowObserver()
            scheduleCheck(delayMs: 35)
        } else if name == (kAXUIElementDestroyedNotification as String) {
            bindFocusedWindowObserver()
            scheduleCheck(delayMs: 60)
        } else {
            scheduleCheck(delayMs: 60)
        }
    }

    private func scheduleCheck(delayMs: Int) {
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            self.refreshNow(forceEmit: false)
        }, forKey: "debounce")
    }

    private func bindFocusedWindowObserver() {
        observerSession.unbindWindow()
        guard let appEl = observerSession.appElement, let pid = activePID, let bundleID = activeBundleID else { return }
        let appBox = UncheckedSendableBox(value: appEl)
        tasks.set(Task { @MainActor [weak self] in
            let winBox: UncheckedSendableBox<AXUIElement?> = await withCheckedContinuation { continuation in
                Self.axQueue.async {
                    continuation.resume(returning: UncheckedSendableBox(value: AXElementHelper.focusedOrMainWindow(of: appBox.value, timeout: 0.10)))
                }
            }
            guard let self, !Task.isCancelled, self.activePID == pid, self.activeBundleID == bundleID, let win = winBox.value else { return }
            self.observerSession.bindWindow(win, notifications: Self.windowNotifications)
        }, forKey: "windowBind")
    }
}
