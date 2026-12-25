// Watches supported browsers to read the active tab URL via Accessibility or AppleScript.
import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os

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
    nonisolated(unsafe) private var trailingTask: Task<Void, Never>?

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
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        _ = AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
        if browser.scriptKind == .chromium {
            _ = AXUIElementSetAttributeValue(
                appElement,
                "AXEnhancedUserInterface" as CFString,
                kCFBooleanTrue
            )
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

    /// Fast synchronous Layer 1 AX-only URL lookup (never blocks on AppleScript).
    public func instantURLNow(focusedElement: AXUIElement?) -> String? {
        guard AXIsProcessTrusted(), let browser = activeBrowser, let pid = activePID else {
            return nil
        }
        guard let instant = instantURL(from: focusedElement, pid: pid, browser: browser) else {
            return nil
        }
        emitIfNeeded(urlString: instant, browser: browser, forceEmit: false)
        return instant
    }

    /// Layer 1 + Layer 3 resolution specifically for input-focus events.
    /// Returns the URL of the active tab in < 1ms when AXURL is available on the focused element's AXWebArea.
    public func resolveCurrentURLNow(focusedElement: AXUIElement?) async -> String? {
        guard let browser = activeBrowser, let pid = activePID else {
            return nil
        }

        if AXIsProcessTrusted(),
           let instant = instantURL(from: focusedElement, pid: pid, browser: browser) {
            emitIfNeeded(urlString: instant, browser: browser, forceEmit: false)
            return instant
        }

        if case .success(let raw) = await scriptRunner.fetchURL(for: browser) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                emitIfNeeded(urlString: trimmed, browser: browser, forceEmit: false)
                return trimmed
            }
        }

        return lastReportedURL
    }

    /// Layer 1: Synchronous (< 1ms) AX URL extraction from focused element, AXDocument, address bar, or AXWebArea.
    public func instantURL(from focusedElement: AXUIElement?, pid: pid_t, browser: SupportedBrowser) -> String? {
        if let focusedElement,
           let url = InputFocusMonitor.extractWebAreaURL(from: focusedElement) {
            return url
        }

        let appElement = (pid == activePID && axAppElement != nil)
            ? axAppElement!
            : AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)

        if let focusedEl = copyAXElement(from: appElement, attribute: kAXFocusedUIElementAttribute as String),
           let url = InputFocusMonitor.extractWebAreaURL(from: focusedEl) {
            return url
        }

        guard let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
            ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) else {
            return nil
        }

        if let docURL = InputFocusMonitor.urlAttribute(window, key: kAXDocumentAttribute as String),
           let normalized = BrowserURLNormalizer.normalizeCandidateURL(docURL) {
            return normalized
        }

        return findURLInWindowTree(window, browser: browser)
    }

    // MARK: - Window Observer & Mouse-Up

    private func bindFocusedWindowObserver() {
        unbindFocusedWindowObserver()
        guard let observer = axObserver, let appElement = axAppElement else { return }

        guard let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
            ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) else {
            return
        }

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.windowNotifications {
            AXObserverAddNotification(observer, window, notification as CFString, selfPointer)
        }
        axFocusedWindow = window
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

        // Layer 1: Try instant (< 1ms) AX URL read synchronously first
        var foundViaAX = false
        if AXIsProcessTrusted(), let instant = instantURL(from: nil, pid: pid, browser: browser) {
            foundViaAX = true
            emitIfNeeded(urlString: instant, browser: browser, forceEmit: forceEmit)
        }

        guard confirmWithAppleScript || !foundViaAX else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastAppleScriptFetchTime

        if !isAppleScriptInFlight && elapsed >= throttleInterval {
            runAppleScriptFetch(for: browser, forceEmit: forceEmit && !foundViaAX)
        } else {
            scheduleTrailingFetch(for: browser, forceEmit: forceEmit && !foundViaAX)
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

            switch result {
            case .success(let urlString):
                self.emitIfNeeded(urlString: urlString, browser: browser, forceEmit: forceEmit)
            case .failure:
                if forceEmit {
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

    // MARK: - Shallow AX Window Search

    private func findURLInWindowTree(_ window: AXUIElement, browser: SupportedBrowser) -> String? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        let maxNodes = 40
        let maxDepth = (browser.scriptKind == .safari) ? 5 : 6

        while !queue.isEmpty && visited < maxNodes {
            let (node, depth) = queue.removeFirst()
            visited += 1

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

    private func copyAXElement(from element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyChildren(of element: AXUIElement) -> [AXUIElement]? {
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
