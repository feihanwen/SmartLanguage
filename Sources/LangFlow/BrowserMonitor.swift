// Watches supported browsers to read the active tab URL via Accessibility or AppleScript.
import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os

private struct SendableBrowserAXBox: @unchecked Sendable {
    let element: AXUIElement?
}

private struct SendableBrowserAXElement: @unchecked Sendable {
    let element: AXUIElement
}

/// Runs cached AppleScripts on a background queue so the UI never freezes.
private final class CompiledScriptRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.langflow.applescript", qos: .userInitiated)
    private var compiledScripts: [String: NSAppleScript] = [:]
    private var compiledOpenTabsScripts: [String: NSAppleScript] = [:]

    func fetchURL(for browser: SupportedBrowser) async -> Result<String, Error> {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .failure(NSError(
                        domain: "LangFlow.AppleScript",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Script runner released"]
                    )))
                    return
                }

                let script: NSAppleScript
                if let cached = self.compiledScripts[browser.bundleIdentifier] {
                    script = cached
                } else {
                    guard let created = NSAppleScript(source: browser.appleScriptSource) else {
                        continuation.resume(returning: .failure(NSError(
                            domain: "LangFlow.AppleScript",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Failed to create AppleScript"]
                        )))
                        return
                    }
                    var compileError: NSDictionary?
                    if !created.compileAndReturnError(&compileError) {
                        let message = (compileError?[NSAppleScript.errorMessage] as? String) ?? "Compile failed"
                        let code = (compileError?[NSAppleScript.errorNumber] as? Int) ?? -1
                        continuation.resume(returning: .failure(NSError(
                            domain: "LangFlow.AppleScript",
                            code: code,
                            userInfo: [NSLocalizedDescriptionKey: message]
                        )))
                        return
                    }
                    self.compiledScripts[browser.bundleIdentifier] = created
                    script = created
                }

                var errorInfo: NSDictionary?
                let result = script.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let message = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
                    let code = (errorInfo[NSAppleScript.errorNumber] as? Int) ?? -1
                    continuation.resume(returning: .failure(NSError(
                        domain: "LangFlow.AppleScript",
                        code: code,
                        userInfo: [NSLocalizedDescriptionKey: message]
                    )))
                    return
                }
                let urlString = result.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: .success(urlString))
            }
        }
    }

    func fetchAllOpenTabURLs(for browser: SupportedBrowser) async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: [])
                    return
                }

                let script: NSAppleScript
                if let cached = self.compiledOpenTabsScripts[browser.bundleIdentifier] {
                    script = cached
                } else {
                    let source = Self.allOpenTabsAppleScript(for: browser)
                    guard let created = NSAppleScript(source: source) else {
                        continuation.resume(returning: [])
                        return
                    }
                    var compileError: NSDictionary?
                    guard created.compileAndReturnError(&compileError) else {
                        continuation.resume(returning: [])
                        return
                    }
                    self.compiledOpenTabsScripts[browser.bundleIdentifier] = created
                    script = created
                }

                var errorInfo: NSDictionary?
                let result = script.executeAndReturnError(&errorInfo)
                guard errorInfo == nil else {
                    continuation.resume(returning: [])
                    return
                }

                var urls: [String] = []
                let count = result.numberOfItems
                if count > 0 {
                    urls.reserveCapacity(count)
                    for idx in 1...count {
                        if let item = result.atIndex(idx)?.stringValue {
                            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                urls.append(trimmed)
                            }
                        }
                    }
                }
                continuation.resume(returning: urls)
            }
        }
    }

    private static func allOpenTabsAppleScript(for browser: SupportedBrowser) -> String {
        """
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
    }
}

@MainActor
public final class BrowserMonitor {
    public var onURLChanged: ((String, SupportedBrowser) -> Void)?

    private static let logger = Logger(subsystem: "com.langflow.app", category: "browser")

    private var activeBrowser: SupportedBrowser?
    private var activePID: pid_t?
    nonisolated(unsafe) private var axObserver: AXObserver?
    private var axAppElement: AXUIElement?
    private var axFocusedWindow: AXUIElement?
    nonisolated(unsafe) private var mouseUpMonitor: Any?

    private var lastReportedURL: String?
    private var lastAppleScriptFetchTime: TimeInterval = -.infinity
    private var isAppleScriptInFlight: Bool = false
    private var isAXProbeInFlight: Bool = false
    private var pendingAXProbeForceEmit: Bool = false
    nonisolated(unsafe) private var trailingTask: Task<Void, Never>?
    nonisolated(unsafe) private var axProbeTask: Task<Void, Never>?
    nonisolated(unsafe) private var windowBindTask: Task<Void, Never>?

    private let axQueue = DispatchQueue(label: "com.langflow.browser.ax", qos: .userInitiated)
    private let scriptRunner = CompiledScriptRunner()
    private let throttleInterval: TimeInterval = 0.08

    private static let appNotifications: [String] = [
        kAXFocusedWindowChangedNotification as String,
        kAXMainWindowChangedNotification as String,
        kAXFocusedUIElementChangedNotification as String
    ]

    private static let windowNotifications: [String] = [
        kAXTitleChangedNotification as String,
        kAXUIElementDestroyedNotification as String
    ]

    public init() {}

    deinit {
        trailingTask?.cancel()
        axProbeTask?.cancel()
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

        // Start leading-edge URL check immediately (AX first, AppleScript fallback)
        triggerURLCheck(forceEmit: true, confirmWithAppleScript: true)

        guard AXIsProcessTrusted() else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        let appBox = SendableBrowserAXElement(element: appElement)
        let isChromium = (browser.scriptKind == .chromium)
        axQueue.async {
            AXUIElementSetMessagingTimeout(appBox.element, 0.15)
            _ = AXUIElementSetAttributeValue(
                appBox.element,
                "AXManualAccessibility" as CFString,
                kCFBooleanTrue
            )
            if isChromium {
                _ = AXUIElementSetAttributeValue(
                    appBox.element,
                    "AXEnhancedUserInterface" as CFString,
                    kCFBooleanTrue
                )
            }
        }

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let name = notification as String
            let monitor = Unmanaged<BrowserMonitor>.fromOpaque(refcon).takeUnretainedValue()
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
        stopBrowserMouseUpMonitor()
        startBrowserMouseUpMonitor()
        Self.logger.info("Attached BrowserMonitor to \(browser.bundleIdentifier, privacy: .public) (pid=\(pid))")
    }

    public func detach() {
        trailingTask?.cancel()
        trailingTask = nil
        axProbeTask?.cancel()
        axProbeTask = nil
        windowBindTask?.cancel()
        windowBindTask = nil
        isAXProbeInFlight = false
        pendingAXProbeForceEmit = false

        stopBrowserMouseUpMonitor()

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
        activeBrowser = nil
        activePID = nil
        lastReportedURL = nil
        isAppleScriptInFlight = false
    }

    public func fetchCurrentURLNow(for browser: SupportedBrowser) async -> Result<String, Error> {
        await scriptRunner.fetchURL(for: browser)
    }

    /// Silently checks Automation permission without ever displaying a prompt to the user.
    public func hasAutomationPermissionSilently(for browser: SupportedBrowser) -> Bool {
        var target = AEAddressDesc()
        let bundleID = browser.bundleIdentifier
        let createStatus = bundleID.withCString { cStr -> OSErr in
            AECreateDesc(typeApplicationBundleID, cStr, strlen(cStr), &target)
        }
        guard createStatus == noErr else { return false }
        defer { AEDisposeDesc(&target) }

        let status = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false)
        return status == noErr
    }

    /// Lazily fetches all open tab hosts for the browser ONLY when Automation permission is already granted.
    /// Returns `nil` immediately without prompting when unauthorized.
    public func fetchOpenHostsIfAuthorized(for browser: SupportedBrowser) async -> Set<String>? {
        guard hasAutomationPermissionSilently(for: browser) else {
            return nil
        }
        let urls = await scriptRunner.fetchAllOpenTabURLs(for: browser)
        var hosts = Set<String>()
        for url in urls {
            if let host = URLRuleMatcher.extractHost(from: url) {
                hosts.insert(host)
            }
        }
        return hosts
    }

    /// Triggers an immediate refresh (used when opening the menu bar dropdown).
    public func refreshNow() {
        guard activeBrowser != nil else { return }
        triggerURLCheck(forceEmit: true, confirmWithAppleScript: true)
    }

    /// Pure in-memory cached URL lookup (safe to call from CGEventTap / main thread).
    public func cachedURLNow() -> String? {
        lastReportedURL
    }

    /// Background-queue Layer 1 AX URL lookup with strict wall-clock deadline and per-element timeout.
    public func fetchInstantURL(from focusedElement: AXUIElement?, pid: pid_t, browser: SupportedBrowser) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let focusedBox = SendableBrowserAXBox(element: focusedElement)
        let existingAppBox = SendableBrowserAXBox(element: (pid == activePID) ? axAppElement : nil)
        return await withCheckedContinuation { continuation in
            axQueue.async {
                let deadline = CFAbsoluteTimeGetCurrent() + 0.12
                let result = Self.instantURLSync(
                    from: focusedBox.element,
                    existingAppElement: existingAppBox.element,
                    pid: pid,
                    browser: browser,
                    deadline: deadline
                )
                continuation.resume(returning: result)
            }
        }
    }

    /// Layer 1 + Layer 3 resolution specifically for input-focus events.
    /// Runs Layer 1 AX lookup off the main thread with deadline before falling back to AppleScript.
    public func resolveCurrentURLNow(focusedElement: AXUIElement?) async -> String? {
        guard let browser = activeBrowser, let pid = activePID else {
            return nil
        }

        if let instant = await fetchInstantURL(from: focusedElement, pid: pid, browser: browser) {
            if activePID == pid && activeBrowser == browser {
                emitIfNeeded(urlString: instant, browser: browser, forceEmit: false)
            }
            return instant
        }

        if case .success(let raw) = await scriptRunner.fetchURL(for: browser) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if activePID == pid && activeBrowser == browser {
                    emitIfNeeded(urlString: trimmed, browser: browser, forceEmit: false)
                }
                return trimmed
            }
        }

        return lastReportedURL
    }

    /// Layer 1: Background-safe AX URL extraction from focused element, AXDocument, address bar, or AXWebArea.
    nonisolated private static func instantURLSync(
        from focusedElement: AXUIElement?,
        existingAppElement: AXUIElement?,
        pid: pid_t,
        browser: SupportedBrowser,
        deadline: CFAbsoluteTime
    ) -> String? {
        if let focusedElement,
           let url = InputFocusMonitor.extractWebAreaURL(from: focusedElement, deadline: deadline) {
            return url
        }
        if CFAbsoluteTimeGetCurrent() >= deadline { return nil }

        let appElement = existingAppElement ?? AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.08)

        if let focusedEl = copyAXElement(from: appElement, attribute: kAXFocusedUIElementAttribute as String),
           let url = InputFocusMonitor.extractWebAreaURL(from: focusedEl, deadline: deadline) {
            return url
        }
        if CFAbsoluteTimeGetCurrent() >= deadline { return nil }

        guard let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
            ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(window, 0.08)

        if let docURL = InputFocusMonitor.urlAttribute(window, key: kAXDocumentAttribute as String),
           let normalized = BrowserURLNormalizer.normalizeCandidateURL(docURL) {
            return normalized
        }
        if CFAbsoluteTimeGetCurrent() >= deadline { return nil }

        return findURLInWindowTree(window, browser: browser, deadline: deadline)
    }

    // MARK: - Window Observer & Mouse-Up

    private func bindFocusedWindowObserver() {
        unbindFocusedWindowObserver()
        windowBindTask?.cancel()
        guard let appElement = axAppElement, let pid = activePID, let browser = activeBrowser else { return }

        let appBox = SendableBrowserAXElement(element: appElement)
        let queue = axQueue
        windowBindTask = Task { @MainActor [weak self] in
            let windowBox: SendableBrowserAXBox = await withCheckedContinuation { continuation in
                queue.async {
                    AXUIElementSetMessagingTimeout(appBox.element, 0.10)
                    let win = Self.copyAXElement(from: appBox.element, attribute: kAXFocusedWindowAttribute as String)
                        ?? Self.copyAXElement(from: appBox.element, attribute: kAXMainWindowAttribute as String)
                    continuation.resume(returning: SendableBrowserAXBox(element: win))
                }
            }
            guard let self, !Task.isCancelled,
                  self.activePID == pid,
                  self.activeBrowser == browser,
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

    private func stopBrowserMouseUpMonitor() {
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
            self.mouseUpMonitor = nil
        }
    }

    private func startBrowserMouseUpMonitor() {
        guard AXIsProcessTrusted(), mouseUpMonitor == nil else { return }
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let browser = self.activeBrowser else { return }
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == browser.bundleIdentifier else {
                    return
                }
                self.triggerURLCheck(forceEmit: false, confirmWithAppleScript: true)
            }
        }
    }

    private func handleAXNotification(name: String) {
        if name == (kAXFocusedWindowChangedNotification as String)
            || name == (kAXMainWindowChangedNotification as String) {
            bindFocusedWindowObserver()
            triggerURLCheck(forceEmit: false, confirmWithAppleScript: true)
            return
        }

        if name == (kAXUIElementDestroyedNotification as String) {
            unbindFocusedWindowObserver()
            bindFocusedWindowObserver()
            triggerURLCheck(forceEmit: false, confirmWithAppleScript: true)
            return
        }

        // Title change on focused window or focus change inside browser
        triggerURLCheck(forceEmit: false, confirmWithAppleScript: true)
    }

    // MARK: - Leading-Edge + Coalesced Trailing Throttle

    private func triggerURLCheck(forceEmit: Bool, confirmWithAppleScript: Bool) {
        guard let browser = activeBrowser, let pid = activePID else { return }

        // Layer 1: Async coalesced AX probe off the main thread
        if AXIsProcessTrusted() {
            if isAXProbeInFlight {
                if forceEmit {
                    pendingAXProbeForceEmit = true
                }
            } else {
                isAXProbeInFlight = true
                pendingAXProbeForceEmit = false
                let existingAppBox = SendableBrowserAXBox(element: axAppElement)
                axProbeTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    let instant: String? = await withCheckedContinuation { continuation in
                        self.axQueue.async {
                            let deadline = CFAbsoluteTimeGetCurrent() + 0.12
                            let url = Self.instantURLSync(
                                from: nil,
                                existingAppElement: existingAppBox.element,
                                pid: pid,
                                browser: browser,
                                deadline: deadline
                            )
                            continuation.resume(returning: url)
                        }
                    }
                    self.isAXProbeInFlight = false
                    let shouldRerunForce = self.pendingAXProbeForceEmit
                    self.pendingAXProbeForceEmit = false
                    guard !Task.isCancelled, self.activeBrowser == browser, self.activePID == pid else { return }
                    if let instant {
                        self.emitIfNeeded(urlString: instant, browser: browser, forceEmit: forceEmit)
                    } else if shouldRerunForce {
                        self.triggerURLCheck(forceEmit: true, confirmWithAppleScript: false)
                    }
                }
            }
        }

        guard confirmWithAppleScript else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastAppleScriptFetchTime

        if !isAppleScriptInFlight && elapsed >= throttleInterval {
            runAppleScriptFetch(for: browser, forceEmit: forceEmit)
        } else {
            scheduleTrailingFetch(for: browser, forceEmit: forceEmit)
        }
    }

    private func scheduleTrailingFetch(for browser: SupportedBrowser, forceEmit: Bool) {
        guard trailingTask == nil else { return }
        let remainingMs = max(
            15,
            Int((throttleInterval - (ProcessInfo.processInfo.systemUptime - lastAppleScriptFetchTime)) * 1000)
        )
        trailingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(remainingMs))
            guard let self, !Task.isCancelled else { return }
            self.trailingTask = nil
            guard self.activeBrowser == browser else { return }
            if !self.isAppleScriptInFlight {
                self.runAppleScriptFetch(for: browser, forceEmit: forceEmit)
            }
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

            let hasValidCachedURL = !(self.lastReportedURL?.isEmpty ?? true)
            switch result {
            case .success(let urlString):
                self.emitIfNeeded(urlString: urlString, browser: browser, forceEmit: forceEmit && !hasValidCachedURL)
            case .failure:
                if forceEmit && !hasValidCachedURL {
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

    // MARK: - Shallow AX Window Search (nonisolated for background queue)

    nonisolated private static func findURLInWindowTree(_ window: AXUIElement, browser: SupportedBrowser, deadline: CFAbsoluteTime) -> String? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        let maxNodes = 40
        let maxDepth = (browser.scriptKind == .safari) ? 5 : 6

        while !queue.isEmpty && visited < maxNodes {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.08)

            let role = InputFocusMonitor.stringAttribute(node, key: kAXRoleAttribute as String)

            if role == "AXWebArea" {
                if let url = InputFocusMonitor.urlAttribute(node, key: "AXURL"),
                   let normalized = BrowserURLNormalizer.normalizeCandidateURL(url) {
                    return normalized
                }
                if let doc = InputFocusMonitor.urlAttribute(node, key: kAXDocumentAttribute as String),
                   let normalized = BrowserURLNormalizer.normalizeCandidateURL(doc) {
                    return normalized
                }
            }

            if browser.scriptKind == .safari && role == "AXTextField" {
                let identifier = InputFocusMonitor.stringAttribute(node, key: kAXIdentifierAttribute as String)
                if identifier == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" {
                    if let url = InputFocusMonitor.urlAttribute(node, key: "AXURL"),
                       let normalized = BrowserURLNormalizer.normalizeCandidateURL(url) {
                        return normalized
                    }
                    if let value = InputFocusMonitor.stringAttribute(node, key: kAXValueAttribute as String),
                       let normalized = BrowserURLNormalizer.normalizeCandidateURL(value) {
                        return normalized
                    }
                }
            }

            guard depth < maxDepth else { continue }
            // Skip irrelevant subtrees for speed
            if role == "AXMenuBar" || role == "AXMenu" || role == "AXButton" || role == "AXImage" || role == "AXStaticText" {
                continue
            }

            if let children = copyChildren(of: node) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }

        return nil
    }

    nonisolated private static func copyAXElement(from element: AXUIElement, attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, 0.08)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    nonisolated private static func copyChildren(of element: AXUIElement) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(element, 0.08)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? NSArray else {
            return nil
        }
        return array.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(ref, to: AXUIElement.self)
        }
    }
}
