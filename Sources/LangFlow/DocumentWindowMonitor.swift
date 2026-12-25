// Watches Word and PowerPoint windows to notice when the user switches documents.
import AppKit
import ApplicationServices
import Foundation
import LangFlowCore
import os

private struct SendableDocAXBox: @unchecked Sendable {
    let element: AXUIElement?
}

private struct SendableDocAXElement: @unchecked Sendable {
    let element: AXUIElement
}

@MainActor
public final class DocumentWindowMonitor {
    public var onDocumentChanged: ((DocumentIdentity?) -> Void)?

    private static let logger = Logger(subsystem: "com.langflow.app", category: "doc-window")
    nonisolated private static let axQueue = DispatchQueue(label: "com.langflow.docwindow.ax", qos: .userInitiated)

    private var activeBundleID: String?
    private var activePID: pid_t?
    nonisolated(unsafe) private var axObserver: AXObserver?
    private var axAppElement: AXUIElement?
    private var axFocusedWindow: AXUIElement?
    nonisolated(unsafe) private var mouseUpMonitor: Any?
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    nonisolated(unsafe) private var refreshTask: Task<Void, Never>?
    nonisolated(unsafe) private var windowBindTask: Task<Void, Never>?

    private var lastReportedIdentity: DocumentIdentity?

    private static let appNotifications: [String] = [
        kAXFocusedWindowChangedNotification as String,
        kAXMainWindowChangedNotification as String
    ]

    private static let windowNotifications: [String] = [
        kAXTitleChangedNotification as String,
        kAXUIElementDestroyedNotification as String
    ]

    public init() {}

    deinit {
        debounceTask?.cancel()
        refreshTask?.cancel()
        windowBindTask?.cancel()
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
        }
        if let observer = axObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
    }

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

        guard AXIsProcessTrusted() else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.20)

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let name = notification as String
            let monitor = Unmanaged<DocumentWindowMonitor>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                monitor.handleAXNotification(name: name)
            }
        }

        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
            return
        }

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.appNotifications {
            AXObserverAddNotification(observer, appElement, notification as CFString, selfPointer)
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        self.axObserver = observer
        self.axAppElement = appElement
        bindFocusedWindowObserver()
        startMouseUpMonitor()
        refreshNow(forceEmit: true)
        Self.logger.info("Attached DocumentWindowMonitor to \(bundleIdentifier, privacy: .public) (pid=\(pid))")
    }

    public func detach() {
        debounceTask?.cancel()
        debounceTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        windowBindTask?.cancel()
        windowBindTask = nil

        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
            self.mouseUpMonitor = nil
        }

        unbindFocusedWindowObserver()

        if let observer = axObserver {
            if let appElement = axAppElement {
                for notification in Self.appNotifications {
                    AXObserverRemoveNotification(observer, appElement, notification as CFString)
                }
            }
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }

        axObserver = nil
        axAppElement = nil
        activeBundleID = nil
        activePID = nil
        lastReportedIdentity = nil
    }

    /// Background-queue AX lookup of the active native document identity.
    /// Returns `nil` when focused window is a dialog/sheet or unsupported app.
    public func fetchDocumentIdentityNow() async -> DocumentIdentity? {
        guard AXIsProcessTrusted(), let bundleID = activeBundleID, let pid = activePID else {
            return nil
        }
        let existingAppBox = SendableDocAXBox(element: axAppElement)
        return await withCheckedContinuation { continuation in
            Self.axQueue.async {
                let id = Self.queryDocumentIdentitySync(
                    bundleID: bundleID,
                    pid: pid,
                    existingAppElement: existingAppBox.element
                )
                continuation.resume(returning: id)
            }
        }
    }

    public func refreshNow(forceEmit: Bool = false) {
        guard AXIsProcessTrusted(), let bundleID = activeBundleID, let pid = activePID else {
            return
        }
        refreshTask?.cancel()
        let existingAppBox = SendableDocAXBox(element: axAppElement)
        refreshTask = Task { @MainActor [weak self] in
            let identity: DocumentIdentity? = await withCheckedContinuation { continuation in
                Self.axQueue.async {
                    let id = Self.queryDocumentIdentitySync(
                        bundleID: bundleID,
                        pid: pid,
                        existingAppElement: existingAppBox.element
                    )
                    continuation.resume(returning: id)
                }
            }
            guard let self, !Task.isCancelled,
                  self.activePID == pid,
                  self.activeBundleID == bundleID else {
                return
            }
            self.emitIfNeeded(identity: identity, forceEmit: forceEmit)
        }
    }

    /// Async background-queue utility for BrowserMonitor / SwitchCoordinator to grab the front browser window's title via AX.
    public static func fetchFocusedWindowTitle(forPID pid: pid_t) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        return await withCheckedContinuation { continuation in
            axQueue.async {
                continuation.resume(returning: focusedWindowTitleSync(forPID: pid))
            }
        }
    }

    nonisolated static func focusedWindowTitleSync(forPID pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.10)
        guard let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
            ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(window, 0.10)
        return InputFocusMonitor.stringAttribute(window, key: kAXTitleAttribute as String)
    }

    nonisolated private static func queryDocumentIdentitySync(
        bundleID: String,
        pid: pid_t,
        existingAppElement: AXUIElement?
    ) -> DocumentIdentity? {
        let appElement = existingAppElement ?? AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.10)

        guard let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
            ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(window, 0.10)

        let subrole = InputFocusMonitor.stringAttribute(window, key: kAXSubroleAttribute as String)
        let title = InputFocusMonitor.stringAttribute(window, key: kAXTitleAttribute as String)
        let axDoc = InputFocusMonitor.urlAttribute(window, key: kAXDocumentAttribute as String)

        return NativeDocumentIdentityParser.parse(
            bundleIdentifier: bundleID,
            axDocument: axDoc,
            windowTitle: title,
            windowSubrole: subrole,
            pid: pid
        )
    }

    private func emitIfNeeded(identity: DocumentIdentity?, forceEmit: Bool) {
        // Ignore nil returned solely because a Save/Print dialog sheet is open while a doc was active
        if identity == nil && !forceEmit && lastReportedIdentity != nil {
            return
        }
        if forceEmit || identity?.contextKey != lastReportedIdentity?.contextKey || identity?.displayName != lastReportedIdentity?.displayName {
            lastReportedIdentity = identity
            onDocumentChanged?(identity)
        }
    }

    private func handleAXNotification(name: String) {
        if name == (kAXFocusedWindowChangedNotification as String)
            || name == (kAXMainWindowChangedNotification as String) {
            bindFocusedWindowObserver()
            scheduleCheck(delayMs: 35)
            return
        }
        if name == (kAXUIElementDestroyedNotification as String) {
            unbindFocusedWindowObserver()
            bindFocusedWindowObserver()
            scheduleCheck(delayMs: 60)
            return
        }
        // Title changed (e.g. saved Document1 -> report.docx, or tab switched)
        scheduleCheck(delayMs: 60)
    }

    private func scheduleCheck(delayMs: Int) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            self.refreshNow(forceEmit: false)
        }
    }

    private func bindFocusedWindowObserver() {
        unbindFocusedWindowObserver()
        windowBindTask?.cancel()
        guard let appElement = axAppElement, let pid = activePID, let bundleID = activeBundleID else { return }

        let appBox = SendableDocAXElement(element: appElement)
        windowBindTask = Task { @MainActor [weak self] in
            let windowBox: SendableDocAXBox = await withCheckedContinuation { continuation in
                Self.axQueue.async {
                    AXUIElementSetMessagingTimeout(appBox.element, 0.10)
                    let win = Self.copyAXElement(from: appBox.element, attribute: kAXFocusedWindowAttribute as String)
                        ?? Self.copyAXElement(from: appBox.element, attribute: kAXMainWindowAttribute as String)
                    continuation.resume(returning: SendableDocAXBox(element: win))
                }
            }
            guard let self, !Task.isCancelled,
                  self.activePID == pid,
                  self.activeBundleID == bundleID,
                  let observer = self.axObserver,
                  let window = windowBox.element else {
                return
            }
            self.unbindFocusedWindowObserver()
            let selfPointer = Unmanaged.passUnretained(self).toOpaque()
            for notification in Self.windowNotifications {
                AXObserverAddNotification(observer, window, notification as CFString, selfPointer)
            }
            self.axFocusedWindow = window
        }
    }

    private func unbindFocusedWindowObserver() {
        guard let observer = axObserver, let window = axFocusedWindow else {
            axFocusedWindow = nil
            return
        }
        for notification in Self.windowNotifications {
            AXObserverRemoveNotification(observer, window, notification as CFString)
        }
        axFocusedWindow = nil
    }

    private func startMouseUpMonitor() {
        guard AXIsProcessTrusted(), mouseUpMonitor == nil else { return }
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let bundleID = self.activeBundleID else { return }
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID else {
                    return
                }
                self.scheduleCheck(delayMs: 80)
            }
        }
    }

    nonisolated private static func copyAXElement(from element: AXUIElement, attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, 0.10)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
}
