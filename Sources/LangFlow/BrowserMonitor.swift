import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore

private final class CompiledScriptRunner: @unchecked Sendable {
    private let runner = AppleScriptRunner(
        queueLabel: "com.langflow.applescript",
        qos: .userInitiated,
        errorDomain: "LangFlow.AppleScript"
    )

    func fetchURL(for browser: SupportedBrowser) async -> Result<String, Error> {
        let result = await runner.runCachedDescriptor(key: "url:\(browser.bundleIdentifier)", source: browser.appleScriptSource)
        return result.map { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    func fetchAllOpenTabURLs(for browser: SupportedBrowser) async -> [String] {
        let script = """
        set outURLs to {}
        tell application id "\(browser.bundleIdentifier)"
            repeat with w in windows
                try
                    repeat with t in tabs of w
                        try
                            set u to URL of t
                            if u is not missing value then
                                set end of outURLs to (u as text)
                            end if
                        end try
                    end repeat
                end try
            end repeat
        end tell
        return outURLs
        """
        guard case .success(let result) = await runner.runCachedDescriptor(key: "tabs:\(browser.bundleIdentifier)", source: script) else {
            return []
        }
        let count = result.numberOfItems
        guard count > 0 else { return [] }
        var urls: [String] = []
        urls.reserveCapacity(count)
        for idx in 1...count {
            if let trimmed = result.atIndex(idx)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                urls.append(trimmed)
            }
        }
        return urls
    }
}

@MainActor
public final class BrowserMonitor {
    public var onURLChanged: ((String, SupportedBrowser) -> Void)?

    private var activeBrowser: SupportedBrowser?
    private var activePID: pid_t?
    private let observerSession = AXObserverSession()
    private let observers = ObserverBag()
    private let tasks = TaskBag()

    private var lastReportedURL: String?
    private var lastAppleScriptFetchTime: TimeInterval = -.infinity
    private var isAppleScriptInFlight = false
    private var isAXProbeInFlight = false
    private var pendingAXProbeForceEmit = false

    private let axQueue = DispatchQueue(label: "com.langflow.browser.ax", qos: .userInitiated)
    private let scriptRunner = CompiledScriptRunner()
    private let throttleInterval: TimeInterval = 0.08

    private static let appNotifications = [
        kAXFocusedWindowChangedNotification as String,
        kAXMainWindowChangedNotification as String,
        kAXFocusedUIElementChangedNotification as String
    ]
    private static let windowNotifications = [
        kAXTitleChangedNotification as String,
        kAXUIElementDestroyedNotification as String
    ]
    nonisolated private static let windowTreeSkipRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXButton", "AXImage", "AXStaticText"]

    public init() {}

    public func attach(to browser: SupportedBrowser, pid: pid_t) {
        if activePID == pid && activeBrowser == browser {
            triggerURLCheck(forceEmit: true, confirmWithAppleScript: true)
            return
        }
        detach()
        activeBrowser = browser
        activePID = pid
        lastReportedURL = nil
        lastAppleScriptFetchTime = -.infinity

        triggerURLCheck(forceEmit: true, confirmWithAppleScript: true)
        guard AccessibilityTrust.isFullyTrusted() else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        let appBox = UncheckedSendableBox(value: appElement)
        let isChromium = (browser.scriptKind == .chromium)
        axQueue.async {
            AXElementHelper.enableAccessibilityTree(on: appBox.value, enableEnhanced: isChromium)
        }

        guard observerSession.attach(pid: pid, appElement: appElement, notifications: Self.appNotifications, handler: { [weak self] name in
            Task { @MainActor [weak self] in self?.handleAXNotification(name: name) }
        }) == .success else { return }

        bindFocusedWindowObserver()
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let browser = self.activeBrowser,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == browser.bundleIdentifier else { return }
                self.triggerURLCheck(forceEmit: false, confirmWithAppleScript: true)
            }
        }) {
            observers.addEventMonitor(monitor)
        }
    }

    public func detach() {
        tasks.cancelAll()
        observers.removeEventMonitors()
        observerSession.detach()
        isAXProbeInFlight = false
        pendingAXProbeForceEmit = false
        activeBrowser = nil
        activePID = nil
        lastReportedURL = nil
        isAppleScriptInFlight = false
    }

    public func fetchCurrentURLNow(for browser: SupportedBrowser) async -> Result<String, Error> {
        await scriptRunner.fetchURL(for: browser)
    }

    public func hasAutomationPermissionSilently(for browser: SupportedBrowser) -> Bool {
        AutomationPermissionChecker.isAuthorizedSilently(bundleID: browser.bundleIdentifier)
    }

    public func fetchOpenHostsIfAuthorized(for browser: SupportedBrowser) async -> Set<String>? {
        guard hasAutomationPermissionSilently(for: browser) else { return nil }
        return Set(await scriptRunner.fetchAllOpenTabURLs(for: browser).compactMap(URLRuleMatcher.extractHost))
    }

    public func refreshNow() {
        guard activeBrowser != nil else { return }
        triggerURLCheck(forceEmit: true, confirmWithAppleScript: true)
    }

    public func cachedURLNow() -> String? { lastReportedURL }

    public func fetchInstantURL(from focusedElement: AXUIElement?, pid: pid_t, browser: SupportedBrowser) async -> String? {
        guard AccessibilityTrust.isFullyTrusted() else { return nil }
        return await probeInstantURL(
            from: focusedElement,
            existingAppElement: (pid == activePID) ? observerSession.appElement : nil,
            pid: pid,
            browser: browser
        )
    }

    private func probeInstantURL(
        from focusedElement: AXUIElement?,
        existingAppElement: AXUIElement?,
        pid: pid_t,
        browser: SupportedBrowser
    ) async -> String? {
        let focusedBox = UncheckedSendableBox(value: focusedElement)
        let appBox = UncheckedSendableBox(value: existingAppElement)
        return await withCheckedContinuation { continuation in
            axQueue.async {
                let deadline = CFAbsoluteTimeGetCurrent() + 0.12
                continuation.resume(returning: Self.instantURLSync(
                    from: focusedBox.value,
                    existingAppElement: appBox.value,
                    pid: pid,
                    browser: browser,
                    deadline: deadline
                ))
            }
        }
    }

    public func resolveCurrentURLNow(focusedElement: AXUIElement?) async -> String? {
        guard let browser = activeBrowser, let pid = activePID else { return nil }
        if let instant = await fetchInstantURL(from: focusedElement, pid: pid, browser: browser) {
            if activePID == pid && activeBrowser == browser { emitIfNeeded(urlString: instant, browser: browser, forceEmit: false) }
            return instant
        }
        if case .success(let raw) = await scriptRunner.fetchURL(for: browser) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if activePID == pid && activeBrowser == browser { emitIfNeeded(urlString: trimmed, browser: browser, forceEmit: false) }
                return trimmed
            }
        }
        return lastReportedURL
    }

    nonisolated private static func instantURLSync(
        from focusedElement: AXUIElement?,
        existingAppElement: AXUIElement?,
        pid: pid_t,
        browser: SupportedBrowser,
        deadline: CFAbsoluteTime
    ) -> String? {
        if let focusedElement, let url = InputFocusMonitor.extractWebAreaURL(from: focusedElement, deadline: deadline) { return url }
        if CFAbsoluteTimeGetCurrent() >= deadline { return nil }

        let appEl = existingAppElement ?? AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.08)

        if let focusedEl = AXElementHelper.copyElement(from: appEl, attribute: kAXFocusedUIElementAttribute as String, timeout: 0.08),
           let url = InputFocusMonitor.extractWebAreaURL(from: focusedEl, deadline: deadline) { return url }
        if CFAbsoluteTimeGetCurrent() >= deadline { return nil }

        guard let window = AXElementHelper.focusedOrMainWindow(of: appEl, timeout: 0.08) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.08)
        if let doc = normalizedURLAttribute(window, key: kAXDocumentAttribute as String) { return doc }
        if CFAbsoluteTimeGetCurrent() >= deadline { return nil }
        return findURLInWindowTree(window, browser: browser, deadline: deadline)
    }

    private func bindFocusedWindowObserver() {
        observerSession.unbindWindow()
        guard let appEl = observerSession.appElement, let pid = activePID, let browser = activeBrowser else { return }
        let appBox = UncheckedSendableBox(value: appEl)
        let queue = axQueue
        tasks.set(Task { @MainActor [weak self] in
            let winBox: UncheckedSendableBox<AXUIElement?> = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: UncheckedSendableBox(value: AXElementHelper.focusedOrMainWindow(of: appBox.value, timeout: 0.10)))
                }
            }
            guard let self, !Task.isCancelled, self.activePID == pid, self.activeBrowser == browser, let win = winBox.value else { return }
            AXUIElementSetMessagingTimeout(win, 0.10)
            self.observerSession.bindWindow(win, notifications: Self.windowNotifications)
        }, forKey: "windowBind")
    }

    private func handleAXNotification(name: String) {
        if name == (kAXFocusedWindowChangedNotification as String)
            || name == (kAXMainWindowChangedNotification as String)
            || name == (kAXUIElementDestroyedNotification as String) {
            bindFocusedWindowObserver()
        }
        triggerURLCheck(forceEmit: false, confirmWithAppleScript: true)
    }

    private func triggerURLCheck(forceEmit: Bool, confirmWithAppleScript: Bool) {
        guard let browser = activeBrowser, let pid = activePID else { return }
        if AccessibilityTrust.isFullyTrusted() {
            if isAXProbeInFlight {
                if forceEmit { pendingAXProbeForceEmit = true }
            } else {
                isAXProbeInFlight = true
                pendingAXProbeForceEmit = false
                let existingApp = observerSession.appElement
                tasks.set(Task { @MainActor [weak self] in
                    guard let self else { return }
                    let instant = await self.probeInstantURL(from: nil, existingAppElement: existingApp, pid: pid, browser: browser)
                    self.isAXProbeInFlight = false
                    let shouldRerun = self.pendingAXProbeForceEmit
                    self.pendingAXProbeForceEmit = false
                    guard !Task.isCancelled, self.activeBrowser == browser, self.activePID == pid else { return }
                    if let instant {
                        self.emitIfNeeded(urlString: instant, browser: browser, forceEmit: forceEmit)
                    } else if shouldRerun {
                        self.triggerURLCheck(forceEmit: true, confirmWithAppleScript: false)
                    }
                }, forKey: "axProbe")
            }
        }
        guard confirmWithAppleScript else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - lastAppleScriptFetchTime
        if !isAppleScriptInFlight && elapsed >= throttleInterval {
            runAppleScriptFetch(for: browser, forceEmit: forceEmit)
        } else if !tasks.contains("trailing") {
            let remainingMs = max(15, Int((throttleInterval - elapsed) * 1000))
            tasks.set(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(remainingMs))
                guard let self, !Task.isCancelled else { return }
                self.tasks.cancel(forKey: "trailing")
                guard self.activeBrowser == browser, !self.isAppleScriptInFlight else { return }
                self.runAppleScriptFetch(for: browser, forceEmit: forceEmit)
            }, forKey: "trailing")
        }
    }

    private func runAppleScriptFetch(for browser: SupportedBrowser, forceEmit: Bool) {
        isAppleScriptInFlight = true
        lastAppleScriptFetchTime = ProcessInfo.processInfo.systemUptime
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.scriptRunner.fetchURL(for: browser)
            self.isAppleScriptInFlight = false
            guard self.activeBrowser == browser else { return }
            let hasCached = !(self.lastReportedURL?.isEmpty ?? true)
            switch result {
            case .success(let url):
                self.emitIfNeeded(urlString: url, browser: browser, forceEmit: forceEmit && !hasCached)
            case .failure:
                if forceEmit && !hasCached {
                    self.lastReportedURL = nil
                    self.onURLChanged?("", browser)
                }
            }
        }
    }

    private func emitIfNeeded(urlString: String, browser: SupportedBrowser, forceEmit: Bool) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if forceEmit || trimmed != lastReportedURL {
            lastReportedURL = trimmed
            onURLChanged?(trimmed, browser)
        }
    }

    nonisolated private static func findURLInWindowTree(_ window: AXUIElement, browser: SupportedBrowser, deadline: CFAbsoluteTime) -> String? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        var visited = 0
        let maxDepth = (browser.scriptKind == .safari) ? 5 : 6

        while head < queue.count && visited < 40 {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = queue[head]
            head += 1
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.08)
            let role = AXElementHelper.stringAttribute(node, key: kAXRoleAttribute as String)

            if role == "AXWebArea",
               let url = normalizedURLAttribute(node, key: "AXURL") ?? normalizedURLAttribute(node, key: kAXDocumentAttribute as String) {
                return url
            }
            if browser.scriptKind == .safari && role == "AXTextField",
               AXElementHelper.stringAttribute(node, key: kAXIdentifierAttribute as String) == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" {
                if let url = normalizedURLAttribute(node, key: "AXURL") { return url }
                if let val = AXElementHelper.stringAttribute(node, key: kAXValueAttribute as String).flatMap(BrowserURLNormalizer.normalizeCandidateURL) {
                    return val
                }
            }
            guard depth < maxDepth else { continue }
            if let role, windowTreeSkipRoles.contains(role) { continue }
            if let children = AXElementHelper.copyChildren(of: node, timeout: 0.08) {
                for child in children { queue.append((child, depth + 1)) }
            }
        }
        return nil
    }

    nonisolated private static func normalizedURLAttribute(_ element: AXUIElement, key: String) -> String? {
        AXElementHelper.urlAttribute(element, key: key).flatMap(BrowserURLNormalizer.normalizeCandidateURL)
    }
}
