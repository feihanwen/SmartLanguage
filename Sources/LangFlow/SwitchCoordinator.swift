// Main controller that connects app/browser/document monitors, rules, and input source switching.
import AppKit
import ApplicationServices
import Foundation
import LangFlowCore
import os
import ServiceManagement

public struct ActiveAppInfo: Equatable, Sendable {
    public let bundleIdentifier: String
    public let name: String
    public let path: String?
    public let pid: pid_t

    public init(bundleIdentifier: String, name: String, path: String?, pid: pid_t) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.path = path
        self.pid = pid
    }
}

@MainActor
public final class SwitchCoordinator: ObservableObject {
    @Published public private(set) var config: AppConfig
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var frontmostApp: ActiveAppInfo?
    @Published public private(set) var currentBrowserURL: String?
    @Published public private(set) var currentBrowserDomain: String?
    @Published public private(set) var currentDocumentIdentity: DocumentIdentity?
    @Published public private(set) var currentDocumentDetection: CachedDocumentDetection?
    @Published public private(set) var browserJavaScriptHintVisible: Bool = false
    @Published public private(set) var launchAtLoginEnabled: Bool = false
    @Published public private(set) var launchAtLoginError: String?
    @Published public private(set) var isDeepCursorIndicatorDisabled: Bool = false
    @Published public private(set) var isNativeMenuBarIndicatorHidden: Bool = false
    @Published public private(set) var lastDiagnosticEvent: String = ""

    private static let logger = Logger(subsystem: "com.langflow.app", category: "coordinator")

    public let inputSourceManager: InputSourceManager
    public let permissionManager: PermissionManager
    public let browserMonitor: BrowserMonitor
    public let documentWindowMonitor: DocumentWindowMonitor
    public let documentContentExtractor: DocumentContentExtractor
    public let documentDetectionCache: DocumentDetectionCache
    public let uiContentExtractor: UIContentExtractor
    public let uiDetectionCache: UIContentDetectionCache
    public let inputFocusMonitor: InputFocusMonitor
    public let ruleStore: RuleStore
    public let notchHUDController: NotchHUDController
    public let floatingIndicatorController: FloatingIndicatorController

    private var contextMemory: BoundedContextMemory
    private var activeContextKey: String = ""
    nonisolated(unsafe) private var workspaceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var terminateAppObserver: NSObjectProtocol?
    nonisolated(unsafe) private var willTerminateObserver: NSObjectProtocol?
    nonisolated(unsafe) private var didWakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screensDidWakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var sessionActiveObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activeSpaceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenParamsObserver: NSObjectProtocol?
    nonisolated(unsafe) private var memorySaveTask: Task<Void, Never>?
    nonisolated(unsafe) private var browserPruneTask: Task<Void, Never>?
    nonisolated(unsafe) private var manualSwitchProbeTask: Task<Void, Never>?
    nonisolated(unsafe) private var wakeRecoveryTask: Task<Void, Never>?
    nonisolated(unsafe) private var healthCheckTask: Task<Void, Never>?
    private let selfBundleID: String?
    private var managedCursorIndicatorHidden: Bool = false
    private var managedNativeMenuBarIndicatorHidden: Bool = false
    private var hasPreparedForTermination: Bool = false

    public init(
        ruleStore: RuleStore = RuleStore(),
        inputSourceManager: InputSourceManager = InputSourceManager(),
        permissionManager: PermissionManager = PermissionManager(),
        browserMonitor: BrowserMonitor = BrowserMonitor(),
        documentWindowMonitor: DocumentWindowMonitor = DocumentWindowMonitor(),
        documentContentExtractor: DocumentContentExtractor = DocumentContentExtractor(),
        uiContentExtractor: UIContentExtractor = UIContentExtractor(),
        inputFocusMonitor: InputFocusMonitor? = nil,
        notchHUDController: NotchHUDController? = nil,
        floatingIndicatorController: FloatingIndicatorController? = nil
    ) {
        self.ruleStore = ruleStore
        // Set process-wide default AX messaging timeout so child AXUIElement IPC never stalls for 6s
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        let loadedConfig = ruleStore.load()
        L10n.setLanguage(loadedConfig.appLanguage)
        var initialMemory = BoundedContextMemory(persistedAppEntries: ruleStore.loadMemory())
        // Clean up any historical persisted memory for default-ignored system shells (e.g. Finder)
        // unless the user explicitly configured an AppRule for them.
        for ignoredBundleID in RuleResolver.defaultIgnoredBundleIDs {
            let hasExplicitRule = loadedConfig.appRules.contains { $0.bundleIdentifier == ignoredBundleID && $0.isEnabled }
            if !hasExplicitRule {
                initialMemory.removeMemory(forKey: RuleResolver.appContextKey(bundleIdentifier: ignoredBundleID))
            }
        }
        self.config = loadedConfig
        self.contextMemory = initialMemory
        self.inputSourceManager = inputSourceManager
        self.permissionManager = permissionManager
        self.browserMonitor = browserMonitor
        self.documentWindowMonitor = documentWindowMonitor
        self.documentContentExtractor = documentContentExtractor
        self.documentDetectionCache = DocumentDetectionCache(extractor: documentContentExtractor)
        self.uiContentExtractor = uiContentExtractor
        self.uiDetectionCache = UIContentDetectionCache(extractor: uiContentExtractor)
        self.selfBundleID = Bundle.main.bundleIdentifier
        self.inputFocusMonitor = inputFocusMonitor ?? InputFocusMonitor(selfBundleID: Bundle.main.bundleIdentifier)
        self.notchHUDController = notchHUDController ?? NotchHUDController()
        self.floatingIndicatorController = floatingIndicatorController ?? FloatingIndicatorController()

        self.inputFocusMonitor.isTypingKeyTriggerEnabled = self.config.typingKeyTriggerEnabled
        self.inputFocusMonitor.updateAccessibilityTrusted(self.permissionManager.isAccessibilityGranted)
        self.isDeepCursorIndicatorDisabled = SystemCursorIndicatorManager.isRedesignedCursorFeatureFlagDisabled()
        if self.config.hideNativeMenuBarInputIndicator {
            self.managedNativeMenuBarIndicatorHidden = true
            if !SystemCursorIndicatorManager.isNativeMenuBarInputIndicatorHidden() {
                SystemCursorIndicatorManager.setNativeMenuBarInputIndicatorHidden(true)
            }
        }
        self.isNativeMenuBarIndicatorHidden = SystemCursorIndicatorManager.isNativeMenuBarInputIndicatorHidden()
        reconcileSystemCursorIndicatorState()

        refreshLaunchAtLoginStatus()
        bindCallbacks()
        observeWorkspace()
        startHealthCheckLoop()

        if let initialApp = NSWorkspace.shared.frontmostApplication {
            handleAppActivated(initialApp)
        }

        syncPersistentIndicators()
    }

    deinit {
        memorySaveTask?.cancel()
        browserPruneTask?.cancel()
        manualSwitchProbeTask?.cancel()
        wakeRecoveryTask?.cancel()
        healthCheckTask?.cancel()
        let wsNC = NSWorkspace.shared.notificationCenter
        for observer in [workspaceObserver, terminateAppObserver, didWakeObserver, screensDidWakeObserver, sessionActiveObserver, activeSpaceObserver] {
            if let observer {
                wsNC.removeObserver(observer)
            }
        }
        for observer in [willTerminateObserver, screenParamsObserver] {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    // MARK: - Reactive Bindings

    private func bindCallbacks() {
        inputSourceManager.onInputSourceChanged = { [weak self] descriptor, isProgrammatic in
            guard let self else { return }
            if !isProgrammatic {
                self.contextMemory.recordManualSwitch(sourceID: descriptor.id)
                self.scheduleMemorySaveIfNeeded()
            }
            self.notchHUDController.syncPersistentDisplay(descriptor: descriptor, settings: self.config.notchHUD)
            self.floatingIndicatorController.update(
                descriptor: descriptor,
                settings: self.config.floatingIndicator,
                customColors: self.config.notchHUD.customSourceColors
            )
            self.objectWillChange.send()
        }

        inputSourceManager.onNotchDisplayEvent = { [weak self] descriptor, _ in
            guard let self, self.config.notchHUD.isEnabled else { return }
            self.notchHUDController.show(descriptor: descriptor, settings: self.config.notchHUD)
        }

        browserMonitor.onURLChanged = { [weak self] urlString, browser in
            guard let self else { return }
            guard let app = self.frontmostApp, app.bundleIdentifier == browser.bundleIdentifier else { return }

            let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedURL = trimmed.isEmpty ? nil : trimmed
            // Parse immediately without synchronous AX IPC; refine display name asynchronously if needed
            let newDocIdentity = normalizedURL.flatMap {
                DocumentURLParser.parse(urlString: $0, browserBundleID: browser.bundleIdentifier, windowTitle: nil)
            }

            let didURLChange = (normalizedURL != self.currentBrowserURL)
            let didDocChange = (newDocIdentity?.contextKey != self.currentDocumentIdentity?.contextKey)

            if didURLChange || didDocChange {
                self.contextMemory.leaveCurrentContext(currentSourceID: self.inputSourceManager.currentInputSource?.id)
                self.scheduleMemorySaveIfNeeded()
                if didURLChange {
                    self.contextMemory.clearNewTabManualOverride(browserBundleID: browser.bundleIdentifier)
                }
            }

            self.currentBrowserURL = normalizedURL
            self.currentBrowserDomain = normalizedURL.flatMap { URLRuleMatcher.extractHost(from: $0) }
            self.currentDocumentIdentity = newDocIdentity
            self.currentDocumentDetection = newDocIdentity.flatMap { self.documentDetectionCache.cachedResult(for: $0.contextKey) }
            self.updateActiveContextKey(didChangeContext: didURLChange || didDocChange)

            if let newDocIdentity, let normalizedURL {
                let targetPID = app.pid
                let targetBundleID = browser.bundleIdentifier
                let targetDocKey = newDocIdentity.contextKey
                Task { @MainActor [weak self] in
                    guard let title = await DocumentWindowMonitor.fetchFocusedWindowTitle(forPID: targetPID),
                          let self,
                          self.frontmostApp?.bundleIdentifier == targetBundleID,
                          self.currentBrowserURL == normalizedURL,
                          self.currentDocumentIdentity?.contextKey == targetDocKey,
                          let refined = DocumentURLParser.parse(
                              urlString: normalizedURL,
                              browserBundleID: targetBundleID,
                              windowTitle: title
                          ) else {
                        return
                    }
                    self.currentDocumentIdentity = refined
                }
            }

            // Never switch language immediately on tab switch — only reset input session so
            // the next click/focus/first-keystroke inside an input field applies the new site/doc rule.
            if didURLChange || didDocChange {
                self.inputFocusMonitor.notifyBrowserContextChanged()
            }

            if let newDocIdentity {
                self.triggerDocumentPreheatIfNeeded(identity: newDocIdentity, browser: browser, pid: app.pid)
            } else if didURLChange {
                self.triggerUIContentPreheatIfNeeded(
                    bundleID: app.bundleIdentifier,
                    pid: app.pid,
                    urlString: normalizedURL,
                    isBrowser: true,
                    docIdentity: nil,
                    delayMs: 350,
                    retryOnInsufficientDelayMs: 900
                )
            }
        }

        documentWindowMonitor.onDocumentChanged = { [weak self] identity in
            guard let self, let app = self.frontmostApp else { return }
            guard NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: app.bundleIdentifier) else { return }

            let didDocChange = (identity?.contextKey != self.currentDocumentIdentity?.contextKey)
            if didDocChange {
                self.contextMemory.leaveCurrentContext(currentSourceID: self.inputSourceManager.currentInputSource?.id)
                self.scheduleMemorySaveIfNeeded()
            }

            self.currentDocumentIdentity = identity
            self.currentDocumentDetection = identity.flatMap { self.documentDetectionCache.cachedResult(for: $0.contextKey) }
            self.updateActiveContextKey(didChangeContext: didDocChange)

            if didDocChange {
                self.inputFocusMonitor.notifyDocumentContextChanged()
            }

            if let identity {
                self.triggerDocumentPreheatIfNeeded(identity: identity, browser: nil, pid: app.pid)
            }
        }

        inputFocusMonitor.onInputFocused = { [weak self] bundleID, pid, element, roleLabel in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleInputFocused(bundleID: bundleID, pid: pid, element: element, roleLabel: roleLabel)
            }
        }

        inputFocusMonitor.onTypingKeyCheck = { [weak self] bundleID, pid, roleLabel in
            guard let self else { return .noSwitchNeeded }
            return self.handleTypingKeyCheck(bundleID: bundleID, pid: pid, roleLabel: roleLabel)
        }

        inputFocusMonitor.onConfirmedTypingInActiveInput = { [weak self] in
            guard let self, !self.isPaused, !self.activeContextKey.isEmpty else { return }
            if let currentID = self.inputSourceManager.currentInputSource?.id {
                self.contextMemory.confirmInputInteraction(effectiveSourceID: currentID)
                self.scheduleMemorySaveIfNeeded()
            }
        }

        inputFocusMonitor.onBrowserCloseShortcut = { [weak self] in
            self?.scheduleBrowserDomainPruneIfNeeded()
        }

        inputFocusMonitor.onPotentialManualSwitchKey = { [weak self] in
            self?.scheduleManualSwitchProbe()
        }

        inputFocusMonitor.onDiagnosticEvent = { [weak self] message in
            self?.lastDiagnosticEvent = message
        }

        inputFocusMonitor.onAccessibilityBecameGranted = { [weak self] in
            guard let self else { return }
            self.permissionManager.refreshStatus()
            self.reattachMonitorsIfNeeded()
        }

        inputFocusMonitor.onAccessibilityRevoked = { [weak self] in
            guard let self else { return }
            self.permissionManager.refreshStatus()
            self.handleAccessibilityRevoked()
        }

        permissionManager.onPermissionChanged = { [weak self] granted in
            guard let self else { return }
            self.inputFocusMonitor.updateAccessibilityTrusted(granted)
            if granted {
                self.reattachMonitorsIfNeeded()
            } else {
                self.handleAccessibilityRevoked()
            }
            self.objectWillChange.send()
        }

        inputFocusMonitor.onPeekShortcutMatched = { [weak self] keyCode, flags in
            guard let self, self.config.peekShortcut.isEnabled else { return false }
            let expected = self.config.peekShortcut
            guard keyCode == expected.keyCode else { return false }
            var currentMods: ShortcutModifiers = []
            if flags.contains(.maskCommand) { currentMods.insert(.command) }
            if flags.contains(.maskAlternate) { currentMods.insert(.option) }
            if flags.contains(.maskControl) { currentMods.insert(.control) }
            if flags.contains(.maskShift) { currentMods.insert(.shift) }
            guard currentMods == expected.modifiers else { return false }
            self.triggerNotchPeek()
            return true
        }
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObserver = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleAppActivated(app)
            }
        }

        terminateAppObserver = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleAppTerminated(bundleID: bundleID)
            }
        }

        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.prepareForTermination()
            }
        }

        didWakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleSystemWakeRecovery(reason: "didWake")
            }
        }

        screensDidWakeObserver = nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleSystemWakeRecovery(reason: "screensDidWake")
            }
        }

        sessionActiveObserver = nc.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleSystemWakeRecovery(reason: "sessionDidBecomeActive")
            }
        }

        activeSpaceObserver = nc.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notchHUDController.handleActiveSpaceChanged()
                self?.floatingIndicatorController.handleScreenOrWakeChange()
            }
        }

        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notchHUDController.handleScreenOrWakeChange()
                self?.floatingIndicatorController.handleScreenOrWakeChange()
            }
        }
    }

    private func scheduleSystemWakeRecovery(reason: String) {
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            Self.logger.info("Running system wake recovery (reason=\(reason, privacy: .public))")
            self.inputSourceManager.handleSystemWake()
            self.reattachMonitorsIfNeeded()
            self.notchHUDController.handleScreenOrWakeChange()
            self.floatingIndicatorController.handleScreenOrWakeChange()
            self.syncPersistentIndicators()
        }
    }

    private func startHealthCheckLoop() {
        healthCheckTask?.cancel()
        healthCheckTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { return }
                self.inputFocusMonitor.performHealthCheck()
                if let currentApp = NSWorkspace.shared.frontmostApplication,
                   let bundleID = currentApp.bundleIdentifier,
                   bundleID != self.selfBundleID,
                   bundleID != self.frontmostApp?.bundleIdentifier {
                    self.handleAppActivated(currentApp)
                }
                self.syncPersistentIndicators()
            }
        }
    }

    private func syncPersistentIndicators() {
        let current = inputSourceManager.currentInputSource
        notchHUDController.syncPersistentDisplay(descriptor: current, settings: config.notchHUD)
        floatingIndicatorController.update(
            descriptor: current,
            settings: config.floatingIndicator,
            customColors: config.notchHUD.customSourceColors
        )
    }

    private func handleAppTerminated(bundleID: String) {
        contextMemory.clearManualOverrides(forBundleID: bundleID)
        if SupportedBrowser.match(bundleIdentifier: bundleID) != nil {
            contextMemory.clearBrowserDomains(browserBundleID: bundleID)
            uiDetectionCache.clearBrowserDomains(browserBundleID: bundleID)
            let hasOtherBrowserRunning = NSWorkspace.shared.runningApplications.contains { app in
                guard let id = app.bundleIdentifier, id != bundleID else { return false }
                return SupportedBrowser.match(bundleIdentifier: id) != nil
            }
            if !hasOtherBrowserRunning {
                contextMemory.clearAllURLManualOverrides()
            }
        }
        if let appTag = NativeDocumentIdentityParser.appTag(for: bundleID) {
            contextMemory.clearEphemeralDocuments(appTag: appTag)
        }
    }

    private func handleAppActivated(_ app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return }

        // Ignore activating LangFlow itself (e.g. when opening Settings window)
        if let selfBundleID, bundleID == selfBundleID {
            return
        }

        // Snapshot leaving context ONLY if the visit had real typing/input or manual switch
        contextMemory.leaveCurrentContext(currentSourceID: inputSourceManager.currentInputSource?.id)
        scheduleMemorySaveIfNeeded()
        if let prevBundleID = frontmostApp?.bundleIdentifier,
           SupportedBrowser.match(bundleIdentifier: prevBundleID) != nil {
            contextMemory.clearNewTabManualOverride(browserBundleID: prevBundleID)
        }

        let name = app.localizedName ?? bundleID
        let path = app.bundleURL?.path
        frontmostApp = ActiveAppInfo(bundleIdentifier: bundleID, name: name, path: path, pid: app.processIdentifier)

        // Always clear previous browser URL & document state when switching apps to avoid stale contexts
        currentBrowserURL = nil
        currentBrowserDomain = nil
        currentDocumentIdentity = nil
        currentDocumentDetection = nil

        if let browser = SupportedBrowser.match(bundleIdentifier: bundleID), config.browserRulesEnabled {
            browserMonitor.attach(to: browser, pid: app.processIdentifier)
        } else {
            browserMonitor.detach()
        }

        if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: bundleID) {
            documentWindowMonitor.attach(bundleIdentifier: bundleID, pid: app.processIdentifier)
        } else {
            documentWindowMonitor.detach()
        }

        inputFocusMonitor.attach(bundleID: bundleID, pid: app.processIdentifier)
        updateActiveContextKey(didChangeContext: true)

        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        if !isBrowser && !NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: bundleID) {
            triggerUIContentPreheatIfNeeded(
                bundleID: bundleID,
                pid: app.processIdentifier,
                urlString: nil,
                isBrowser: false,
                docIdentity: nil,
                delayMs: 120
            )
        }
    }

    /// Pure in-memory resolution for CGEventTap callbacks:
    /// ZERO AX IPC, ZERO synchronous monitor attach, ZERO AppleScript.
    private func handleTypingKeyCheck(bundleID: String, pid: pid_t, roleLabel: String) -> TypingKeyResolution {
        guard !isPaused else { return .noSwitchNeeded }

        // Ensure frontmostApp stays in sync in memory if fast switching raced ahead of notification,
        // and schedule monitor attachment asynchronously off the event tap callback.
        if frontmostApp?.bundleIdentifier != bundleID {
            contextMemory.leaveCurrentContext(currentSourceID: inputSourceManager.currentInputSource?.id)
            let running = NSRunningApplication(processIdentifier: pid) ?? NSWorkspace.shared.frontmostApplication
            let name = running?.localizedName ?? bundleID
            let path = running?.bundleURL?.path
            frontmostApp = ActiveAppInfo(bundleIdentifier: bundleID, name: name, path: path, pid: pid)
            currentBrowserURL = nil
            currentBrowserDomain = nil
            currentDocumentIdentity = nil
            currentDocumentDetection = nil
            Task { @MainActor [weak self] in
                guard let self, self.frontmostApp?.pid == pid else { return }
                if let browser = SupportedBrowser.match(bundleIdentifier: bundleID), self.config.browserRulesEnabled {
                    self.browserMonitor.attach(to: browser, pid: pid)
                } else {
                    self.browserMonitor.detach()
                }
                if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: bundleID) {
                    self.documentWindowMonitor.attach(bundleIdentifier: bundleID, pid: pid)
                } else {
                    self.documentWindowMonitor.detach()
                }
            }
        }

        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let urlToUse = isBrowser && config.browserRulesEnabled ? currentBrowserURL : nil

        // Pure-string document lookup from cached URL/identity (never call AX or AppleScript in CGEventTap)
        var docIdentity = currentDocumentIdentity
        if isBrowser && config.browserRulesEnabled, let urlToUse {
            let parsedDoc = DocumentURLParser.parse(urlString: urlToUse, browserBundleID: bundleID, windowTitle: nil)
            if let parsedDoc {
                if parsedDoc.contextKey != docIdentity?.contextKey {
                    docIdentity = parsedDoc
                    currentDocumentIdentity = docIdentity
                    currentDocumentDetection = docIdentity.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
                }
            } else if docIdentity != nil {
                docIdentity = nil
                currentDocumentIdentity = nil
                currentDocumentDetection = nil
            }
        }

        let cachedDetection = docIdentity.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
        let isPending = isDocumentDetectionPending(for: docIdentity)

        let eligibleUIKey = eligibleUIContentContextKey(
            bundleID: bundleID,
            urlString: isBrowser ? urlToUse : nil,
            isBrowser: isBrowser,
            docIdentity: docIdentity
        )
        let cachedUIDetection = eligibleUIKey.flatMap { uiDetectionCache.cachedResult(for: $0) }
        let isUIPending = eligibleUIKey.map { uiDetectionCache.isInFlight(for: $0) } ?? false

        let context = SwitchContext(
            bundleIdentifier: bundleID,
            urlString: isBrowser ? urlToUse : nil,
            isSupportedBrowser: isBrowser,
            documentIdentity: docIdentity,
            detectedDocumentInputSourceID: cachedDetection?.resolvedInputSourceID,
            isDocumentDetectionPending: isPending,
            detectedUIInputSourceID: cachedUIDetection?.resolvedInputSourceID,
            isUIDetectionPending: isUIPending
        )
        let decision = RuleResolver.resolve(
            context: context,
            config: config,
            memory: contextMemory.lookupDictionary,
            manualOverrides: contextMemory.manualOverrides,
            isPaused: isPaused
        )

        if decision.origin == .ignored {
            if !activeContextKey.isEmpty {
                contextMemory.enterContext("")
                activeContextKey = ""
            }
            return .noSwitchNeeded
        }

        if activeContextKey != decision.contextKey {
            contextMemory.enterContext(decision.contextKey)
            activeContextKey = decision.contextKey
        }

        let currentID = inputSourceManager.currentInputSource?.id
        guard let targetID = decision.targetInputSourceID, targetID != currentID else {
            // Real printable typing occurred: confirm interaction unless document detection is still in-flight
            if !isPending, let effective = decision.targetInputSourceID ?? currentID {
                contextMemory.confirmInputInteraction(effectiveSourceID: effective)
                scheduleMemorySaveIfNeeded()
            }
            return .noSwitchNeeded
        }

        let targetName = inputSourceManager.descriptor(for: targetID)?.localizedName ?? targetID
        let useWorkaround = config.cjkWorkaroundEnabled
        return .switchRequired { [weak self] in
            guard let self else { return L10n.tr("diag.kept_current") }
            let switched = await self.inputSourceManager.selectInputSourceAndWait(
                id: targetID,
                reason: .typingKey,
                useIMEWorkaround: useWorkaround,
                maxWaitMilliseconds: 110
            )
            self.contextMemory.confirmInputInteraction(effectiveSourceID: targetID)
            self.scheduleMemorySaveIfNeeded()
            return switched ? L10n.tr("diag.switched_to", targetName) : L10n.tr("diag.already_on", targetName)
        }
    }

    private func handleInputFocused(bundleID: String, pid: pid_t, element: AXUIElement?, roleLabel: String) async {
        guard !isPaused else { return }

        // Ensure frontmostApp stays in sync even if a fast cross-app click races ahead of didActivateApplicationNotification
        if frontmostApp?.bundleIdentifier != bundleID {
            let running = NSRunningApplication(processIdentifier: pid) ?? NSWorkspace.shared.frontmostApplication
            let name = running?.localizedName ?? bundleID
            let path = running?.bundleURL?.path
            frontmostApp = ActiveAppInfo(bundleIdentifier: bundleID, name: name, path: path, pid: pid)
            currentBrowserURL = nil
            currentBrowserDomain = nil
            currentDocumentIdentity = nil
            currentDocumentDetection = nil
            if let browser = SupportedBrowser.match(bundleIdentifier: bundleID), config.browserRulesEnabled {
                browserMonitor.attach(to: browser, pid: pid)
            } else {
                browserMonitor.detach()
            }
            if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: bundleID) {
                documentWindowMonitor.attach(bundleIdentifier: bundleID, pid: pid)
            } else {
                documentWindowMonitor.detach()
            }
        }

        guard let app = frontmostApp else { return }

        let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier)
        let isBrowser = browser != nil
        var urlToUse: String? = nil

        if isBrowser && config.browserRulesEnabled {
            let resolved = await browserMonitor.resolveCurrentURLNow(focusedElement: element)
            if let resolved {
                guard self.frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }
                let trimmed = resolved.trimmingCharacters(in: .whitespacesAndNewlines)
                currentBrowserURL = trimmed.isEmpty ? nil : trimmed
                currentBrowserDomain = trimmed.isEmpty ? nil : URLRuleMatcher.extractHost(from: trimmed)
            }
            urlToUse = currentBrowserURL
        }

        guard self.frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }

        // Resolve current document identity (Google Docs/Slides/Sheets or Word/PPT)
        var docIdentity: DocumentIdentity? = nil
        if isBrowser && config.browserRulesEnabled, let urlToUse {
            let windowTitle = await DocumentWindowMonitor.fetchFocusedWindowTitle(forPID: app.pid)
            guard self.frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }
            docIdentity = DocumentURLParser.parse(urlString: urlToUse, browserBundleID: app.bundleIdentifier, windowTitle: windowTitle)
        } else if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: app.bundleIdentifier) {
            docIdentity = await documentWindowMonitor.fetchDocumentIdentityNow() ?? currentDocumentIdentity
            guard self.frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }
        }

        if docIdentity?.contextKey != currentDocumentIdentity?.contextKey {
            currentDocumentIdentity = docIdentity
            currentDocumentDetection = docIdentity.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
        }

        // Trigger/await background detection briefly ONLY when this document has no saved memory yet
        var cachedDetection: CachedDocumentDetection? = nil
        if let docIdentity {
            let hasMemory = config.documentLanguage.perDocumentMemoryEnabled
                && contextMemory.inputSourceID(for: docIdentity.contextKey) != nil
            if !hasMemory && config.documentLanguage.isContentAutoDetectEnabled(for: docIdentity.kind) {
                triggerDocumentPreheatIfNeeded(identity: docIdentity, browser: browser, pid: app.pid)
                if documentDetectionCache.isInFlight(for: docIdentity.contextKey) {
                    cachedDetection = await documentDetectionCache.awaitIfInFlight(for: docIdentity.contextKey, timeoutMs: 250)
                } else {
                    cachedDetection = documentDetectionCache.cachedResult(for: docIdentity.contextKey)
                }
                guard self.frontmostApp?.bundleIdentifier == app.bundleIdentifier,
                      self.currentDocumentIdentity?.contextKey == docIdentity.contextKey else {
                    return
                }
                currentDocumentDetection = cachedDetection
            } else {
                cachedDetection = documentDetectionCache.cachedResult(for: docIdentity.contextKey)
            }
        }

        let isPending = isDocumentDetectionPending(for: docIdentity)

        // First-open UI text auto-detection for `.rememberLast` contexts without user memory or document content
        var cachedUIDetection: CachedUIDetection? = nil
        var isUIPending = false
        if docIdentity == nil,
           let uiKey = eligibleUIContentContextKey(
               bundleID: app.bundleIdentifier,
               urlString: isBrowser ? urlToUse : nil,
               isBrowser: isBrowser,
               docIdentity: nil
           ) {
            if uiDetectionCache.needsFreshDetectionOnFocus(for: uiKey),
               !uiDetectionCache.isInFlight(for: uiKey) {
                uiDetectionCache.preheat(
                    contextKey: uiKey,
                    pid: app.pid,
                    isBrowser: isBrowser,
                    focusedElement: element,
                    settings: config.documentLanguage,
                    availableSources: inputSourceManager.availableInputSources,
                    delayMs: 0,
                    force: true
                )
            }
            if uiDetectionCache.isInFlight(for: uiKey) {
                cachedUIDetection = await uiDetectionCache.awaitIfInFlight(for: uiKey, timeoutMs: 220)
            } else {
                cachedUIDetection = uiDetectionCache.cachedResult(for: uiKey)
            }
            guard self.frontmostApp?.bundleIdentifier == app.bundleIdentifier,
                  (!isBrowser || self.currentBrowserURL == urlToUse) else {
                return
            }
            isUIPending = uiDetectionCache.isInFlight(for: uiKey)
        }

        let outcome = applyRule(
            bundleIdentifier: app.bundleIdentifier,
            urlString: urlToUse,
            isSupportedBrowser: isBrowser,
            documentIdentity: docIdentity,
            detectedDocumentInputSourceID: cachedDetection?.resolvedInputSourceID,
            isDocumentDetectionPending: isPending,
            detectedUIInputSourceID: cachedUIDetection?.resolvedInputSourceID,
            isUIDetectionPending: isUIPending,
            reason: .inputFocus
        )
        let contextLabel = docIdentity.map { "\($0.displayName)" } ?? roleLabel
        let eventSummary = "\(app.name) · \(contextLabel) → \(outcome)"
        lastDiagnosticEvent = eventSummary
        Self.logger.info("\(eventSummary, privacy: .public)")
    }

    private func updateActiveContextKey(didChangeContext: Bool = false) {
        guard let app = frontmostApp else {
            activeContextKey = ""
            contextMemory.enterContext("")
            return
        }
        let isBrowser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) != nil
        let docIdentity = currentDocumentIdentity
        let cachedDetection = docIdentity.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
        let context = SwitchContext(
            bundleIdentifier: app.bundleIdentifier,
            urlString: isBrowser ? currentBrowserURL : nil,
            isSupportedBrowser: isBrowser,
            documentIdentity: docIdentity,
            detectedDocumentInputSourceID: cachedDetection?.resolvedInputSourceID,
            isDocumentDetectionPending: isDocumentDetectionPending(for: docIdentity)
        )
        let decision = RuleResolver.resolve(
            context: context,
            config: config,
            memory: contextMemory.lookupDictionary,
            manualOverrides: contextMemory.manualOverrides,
            isPaused: isPaused
        )
        let effectiveKey = (decision.origin == .ignored) ? "" : decision.contextKey
        if didChangeContext || activeContextKey != effectiveKey {
            contextMemory.enterContext(effectiveKey)
        }
        activeContextKey = effectiveKey
    }

    @discardableResult
    private func applyRule(
        bundleIdentifier: String,
        urlString: String?,
        isSupportedBrowser: Bool,
        documentIdentity: DocumentIdentity? = nil,
        detectedDocumentInputSourceID: String? = nil,
        isDocumentDetectionPending: Bool = false,
        detectedUIInputSourceID: String? = nil,
        isUIDetectionPending: Bool = false,
        reason: SwitchReason
    ) -> String {
        let context = SwitchContext(
            bundleIdentifier: bundleIdentifier,
            urlString: urlString,
            isSupportedBrowser: isSupportedBrowser,
            documentIdentity: documentIdentity,
            detectedDocumentInputSourceID: detectedDocumentInputSourceID,
            isDocumentDetectionPending: isDocumentDetectionPending,
            detectedUIInputSourceID: detectedUIInputSourceID,
            isUIDetectionPending: isUIDetectionPending
        )

        let decision = RuleResolver.resolve(
            context: context,
            config: config,
            memory: contextMemory.lookupDictionary,
            manualOverrides: contextMemory.manualOverrides,
            isPaused: isPaused
        )

        if decision.origin == .ignored {
            if !activeContextKey.isEmpty {
                contextMemory.enterContext("")
            }
            activeContextKey = ""
            return L10n.tr("diag.ignored_no_intervention")
        }

        if activeContextKey != decision.contextKey {
            contextMemory.enterContext(decision.contextKey)
        }
        activeContextKey = decision.contextKey

        guard let targetID = decision.targetInputSourceID else {
            // Never write to contextMemory on focus alone; memory is only recorded on real typing or manual switch.
            if case .documentBilingualKeepCurrent = decision.origin {
                return isDocumentDetectionPending ? L10n.tr("diag.detecting_kept_current") : L10n.tr("diag.bilingual_kept_current")
            }
            return L10n.tr("diag.kept_current")
        }

        let targetName = inputSourceManager.descriptor(for: targetID)?.localizedName ?? targetID
        let switched = inputSourceManager.selectInputSource(
            id: targetID,
            reason: reason,
            useIMEWorkaround: config.cjkWorkaroundEnabled
        )
        // Focus-triggered switch does NOT confirm typing; memory will only lock when the user types or manually switches.
        return switched ? L10n.tr("diag.switched_to", targetName) : L10n.tr("diag.already_on", targetName)
    }

    /// Returns the contextKey eligible for first-open UI text auto-detection, or `nil` when:
    /// - paused, ignored, fixed/keepCurrent rule, document context, or user-confirmed memory already exists.
    private func eligibleUIContentContextKey(
        bundleID: String,
        urlString: String?,
        isBrowser: Bool,
        docIdentity: DocumentIdentity?
    ) -> String? {
        guard !isPaused, config.uiContentAutoDetectEnabled, docIdentity == nil else { return nil }
        if isBrowser && config.browserRulesEnabled {
            // Wait until the browser has an actual non-new-tab, non-internal URL/host instead of running UI detection
            guard let urlString,
                  !urlString.isEmpty,
                  !URLRuleMatcher.isBrowserNewTabURL(urlString),
                  !URLRuleMatcher.isInternalBrowserURL(urlString) else {
                return nil
            }
        }

        let probeContext = SwitchContext(
            bundleIdentifier: bundleID,
            urlString: isBrowser ? urlString : nil,
            isSupportedBrowser: isBrowser,
            documentIdentity: nil,
            detectedDocumentInputSourceID: nil,
            isDocumentDetectionPending: false,
            detectedUIInputSourceID: nil,
            isUIDetectionPending: false
        )
        let probeDecision = RuleResolver.resolve(
            context: probeContext,
            config: config,
            memory: contextMemory.lookupDictionary,
            manualOverrides: contextMemory.manualOverrides,
            isPaused: isPaused
        )

        guard probeDecision.origin != .ignored,
              probeDecision.origin != .paused,
              probeDecision.targetInputSourceID == nil,
              !probeDecision.contextKey.isEmpty,
              contextMemory.inputSourceID(for: probeDecision.contextKey) == nil else {
            return nil
        }

        // Only `.rememberLast` contexts qualify (exclude `.keepCurrent` fallback)
        switch probeDecision.origin {
        case .fallback:
            guard case .rememberLast = config.fallbackStrategy else { return nil }
        case .appRule, .urlRule:
            break
        default:
            return nil
        }

        return probeDecision.contextKey
    }

    private func triggerUIContentPreheatIfNeeded(
        bundleID: String,
        pid: pid_t,
        urlString: String?,
        isBrowser: Bool,
        docIdentity: DocumentIdentity?,
        delayMs: Int,
        retryOnInsufficientDelayMs: Int? = nil
    ) {
        guard let uiKey = eligibleUIContentContextKey(
            bundleID: bundleID,
            urlString: urlString,
            isBrowser: isBrowser,
            docIdentity: docIdentity
        ) else {
            return
        }
        uiDetectionCache.preheat(
            contextKey: uiKey,
            pid: pid,
            isBrowser: isBrowser,
            settings: config.documentLanguage,
            availableSources: inputSourceManager.availableInputSources,
            delayMs: delayMs,
            retryOnInsufficientDelayMs: retryOnInsufficientDelayMs
        )
    }

    private func isDocumentDetectionPending(for identity: DocumentIdentity?) -> Bool {
        guard let identity,
              config.documentLanguage.isContentAutoDetectEnabled(for: identity.kind) else {
            return false
        }
        if config.documentLanguage.perDocumentMemoryEnabled,
           contextMemory.inputSourceID(for: identity.contextKey) != nil {
            return false
        }
        return documentDetectionCache.isInFlight(for: identity.contextKey)
    }

    private func triggerDocumentPreheatIfNeeded(
        identity: DocumentIdentity,
        browser: SupportedBrowser?,
        pid: pid_t,
        force: Bool = false
    ) {
        guard config.documentLanguage.isContentAutoDetectEnabled(for: identity.kind) else { return }
        if !force,
           config.documentLanguage.perDocumentMemoryEnabled,
           contextMemory.inputSourceID(for: identity.contextKey) != nil {
            return
        }
        let settings = config.documentLanguage
        let sources = inputSourceManager.availableInputSources
        documentDetectionCache.preheat(
            identity: identity,
            browser: browser,
            pid: pid,
            settings: settings,
            availableSources: sources,
            force: force
        ) { [weak self] result in
            guard let self else { return }
            if result.browserJSBlocked {
                self.browserJavaScriptHintVisible = true
            } else if result.source == .browserJavaScript {
                self.browserJavaScriptHintVisible = false
            }
            if self.currentDocumentIdentity?.contextKey == identity.contextKey {
                self.currentDocumentDetection = result
                self.objectWillChange.send()
            }
        }
    }

    private func scheduleManualSwitchProbe() {
        manualSwitchProbeTask?.cancel()
        manualSwitchProbeTask = Task { @MainActor [weak self] in
            let delaysMs = [15, 45, 90, 140] // ~15ms, ~60ms, ~150ms, ~290ms after keypress
            for delay in delaysMs {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled else { return }
                self.inputSourceManager.pollForManualSwitchChange()
            }
        }
    }

    private func scheduleBrowserDomainPruneIfNeeded() {
        guard let app = frontmostApp,
              let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier),
              contextMemory.hasEphemeralDomains(for: browser.bundleIdentifier) else {
            return
        }
        browserPruneTask?.cancel()
        browserPruneTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled else { return }
            guard self.contextMemory.hasEphemeralDomains(for: browser.bundleIdentifier) else { return }
            if let activeHosts = await self.browserMonitor.fetchOpenHostsIfAuthorized(for: browser) {
                self.contextMemory.pruneBrowserDomains(
                    browserBundleID: browser.bundleIdentifier,
                    activeHosts: activeHosts
                )
                self.uiDetectionCache.pruneBrowserDomains(
                    browserBundleID: browser.bundleIdentifier,
                    activeHosts: activeHosts
                )
            }
        }
    }

    private func scheduleMemorySaveIfNeeded() {
        guard contextMemory.isDirty else { return }
        memorySaveTask?.cancel()
        memorySaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.flushMemoryToDiskNow()
        }
    }

    private var shouldHideSystemCursorIndicator: Bool {
        config.hideSystemCursorIndicator && config.notchHUD.isEnabled
    }

    private func reconcileSystemCursorIndicatorState() {
        if shouldHideSystemCursorIndicator {
            managedCursorIndicatorHidden = true
            if !SystemCursorIndicatorManager.isSystemIndicatorDisabled() {
                SystemCursorIndicatorManager.setSystemIndicatorHidden(true)
            }
        } else if managedCursorIndicatorHidden {
            managedCursorIndicatorHidden = false
            SystemCursorIndicatorManager.setSystemIndicatorHidden(false)
        }
        syncSystemIndicatorRestoreGuard()
    }

    private func syncSystemIndicatorRestoreGuard() {
        SystemCursorIndicatorManager.updateRestoreGuard(
            restoreCursorIndicator: managedCursorIndicatorHidden,
            restoreNativeMenuBarIndicator: managedNativeMenuBarIndicatorHidden
        )
    }

    public func prepareForTermination() {
        guard !hasPreparedForTermination else { return }
        hasPreparedForTermination = true
        flushMemoryToDiskNow()
        notchHUDController.hideImmediately()
        floatingIndicatorController.hide()
        SystemCursorIndicatorManager.restoreManagedOverridesSynchronously(
            restoreCursorIndicator: managedCursorIndicatorHidden,
            restoreNativeMenuBarIndicator: managedNativeMenuBarIndicatorHidden
        )
        managedCursorIndicatorHidden = false
        managedNativeMenuBarIndicatorHidden = false
    }

    private func flushMemoryToDiskNow() {
        guard contextMemory.isDirty else { return }
        let exported = contextMemory.exportPersistedAppMemory()
        if ruleStore.saveMemory(exported) {
            contextMemory.markPersisted()
        }
    }

    // MARK: - Rule Mutations

    public func setAppRule(bundleID: String, appName: String, appPath: String?, strategy: RuleStrategy) {
        if let index = config.appRules.firstIndex(where: { $0.bundleIdentifier == bundleID }) {
            config.appRules[index].strategy = strategy
            config.appRules[index].appName = appName
            config.appRules[index].appPath = appPath ?? config.appRules[index].appPath
            config.appRules[index].isEnabled = true
        } else {
            config.appRules.append(AppRule(
                bundleIdentifier: bundleID,
                appName: appName,
                appPath: appPath,
                strategy: strategy,
                isEnabled: true
            ))
            config.appRules.sort { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
        }
        contextMemory.clearManualOverride(forKey: RuleResolver.appContextKey(bundleIdentifier: bundleID))
        persistAndResetIfActive(bundleID: bundleID)
    }

    public func removeAppRule(bundleID: String) {
        config.appRules.removeAll { $0.bundleIdentifier == bundleID }
        contextMemory.clearManualOverride(forKey: RuleResolver.appContextKey(bundleIdentifier: bundleID))
        persistAndResetIfActive(bundleID: bundleID)
    }

    public func toggleAppRule(bundleID: String) {
        guard let index = config.appRules.firstIndex(where: { $0.bundleIdentifier == bundleID }) else { return }
        config.appRules[index].isEnabled.toggle()
        contextMemory.clearManualOverride(forKey: RuleResolver.appContextKey(bundleIdentifier: bundleID))
        persistAndResetIfActive(bundleID: bundleID)
    }

    public func appRule(for bundleID: String) -> AppRule? {
        config.appRules.first { $0.bundleIdentifier == bundleID }
    }

    public func addURLRule(pattern: String, matchMode: URLMatchMode, strategy: RuleStrategy) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let index = config.urlRules.firstIndex(where: {
            $0.matchMode == matchMode && $0.pattern.lowercased() == trimmed.lowercased()
        }) {
            config.urlRules[index].strategy = strategy
            config.urlRules[index].isEnabled = true
            contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: config.urlRules[index].id))
        } else {
            config.urlRules.append(URLRule(
                pattern: trimmed,
                matchMode: matchMode,
                strategy: strategy,
                isEnabled: true
            ))
        }
        persistAndResetCurrentBrowser()
    }

    public func updateURLRule(_ rule: URLRule) {
        guard let index = config.urlRules.firstIndex(where: { $0.id == rule.id }) else { return }
        config.urlRules[index] = rule
        contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: rule.id))
        persistAndResetCurrentBrowser()
    }

    public func removeURLRule(id: UUID) {
        config.urlRules.removeAll { $0.id == id }
        contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: id))
        persistAndResetCurrentBrowser()
    }

    public func setSiteRule(domain: String, strategy: RuleStrategy) {
        addURLRule(pattern: domain, matchMode: .domain, strategy: strategy)
    }

    public func clearSiteRule(domain: String) {
        let normalized = domain.lowercased()
        for rule in config.urlRules where rule.matchMode == .domain && rule.pattern.lowercased() == normalized {
            contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: rule.id))
        }
        config.urlRules.removeAll { $0.matchMode == .domain && $0.pattern.lowercased() == normalized }
        persistAndResetCurrentBrowser()
    }

    public func urlRule(forDomain domain: String) -> URLRule? {
        let normalized = domain.lowercased()
        return config.urlRules.first { $0.matchMode == .domain && $0.pattern.lowercased() == normalized }
    }

    // MARK: - Settings Updates

    public func setAppLanguage(_ language: AppLanguage) {
        guard config.appLanguage != language else { return }
        L10n.setLanguage(language)
        config.appLanguage = language
        launchAtLoginError = nil
        persist()
    }

    public func updateFallbackStrategy(_ strategy: FallbackStrategy) {
        config.fallbackStrategy = strategy
        persist()
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
    }

    public func setBrowserRulesEnabled(_ enabled: Bool) {
        config.browserRulesEnabled = enabled
        persist()
        if let app = frontmostApp, let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) {
            if enabled {
                browserMonitor.attach(to: browser, pid: app.pid)
            } else {
                browserMonitor.detach()
                currentBrowserURL = nil
                currentBrowserDomain = nil
            }
        }
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
    }

    public func updateBrowserNewTabStrategy(_ strategy: BrowserNewTabStrategy) {
        config.browserNewTabStrategy = strategy
        contextMemory.clearAllNewTabManualOverrides()
        persist()
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
    }

    public func setUIContentAutoDetectEnabled(_ enabled: Bool) {
        config.uiContentAutoDetectEnabled = enabled
        if !enabled {
            uiDetectionCache.invalidateAll()
        }
        persist()
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
    }

    public func completeOnboarding() {
        guard !config.hasCompletedOnboarding else { return }
        config.hasCompletedOnboarding = true
        persist()
    }

    public func setCJKWorkaroundEnabled(_ enabled: Bool) {
        config.cjkWorkaroundEnabled = enabled
        persist()
    }

    public func setMenuBarStyle(_ style: MenuBarDisplayStyle) {
        config.menuBarStyle = style
        persist()
    }

    public func setTypingKeyTriggerEnabled(_ enabled: Bool) {
        config.typingKeyTriggerEnabled = enabled
        inputFocusMonitor.isTypingKeyTriggerEnabled = enabled
        persist()
    }

    public func setHideSystemCursorIndicator(_ hidden: Bool) {
        config.hideSystemCursorIndicator = hidden
        if hidden && !config.notchHUD.isEnabled {
            config.notchHUD.isEnabled = true
            notchHUDController.syncPersistentDisplay(
                descriptor: inputSourceManager.currentInputSource,
                settings: config.notchHUD
            )
        }
        reconcileSystemCursorIndicatorState()
        persist()
    }

    public func refreshCursorIndicatorStatus() {
        isDeepCursorIndicatorDisabled = SystemCursorIndicatorManager.isRedesignedCursorFeatureFlagDisabled()
    }

    public func setDeepCursorIndicatorDisabled(_ disabled: Bool) async -> Bool {
        let ok = await SystemCursorIndicatorManager.setRedesignedCursorFeatureFlagDisabled(disabled)
        refreshCursorIndicatorStatus()
        if ok && disabled {
            config.hideSystemCursorIndicator = true
            if !config.notchHUD.isEnabled {
                config.notchHUD.isEnabled = true
            }
            reconcileSystemCursorIndicatorState()
            persist()
        }
        return ok
    }

    public func refreshNativeMenuBarIndicatorStatus() {
        isNativeMenuBarIndicatorHidden = SystemCursorIndicatorManager.isNativeMenuBarInputIndicatorHidden()
    }

    public func setHideNativeMenuBarInputIndicator(_ hidden: Bool) {
        config.hideNativeMenuBarInputIndicator = hidden
        managedNativeMenuBarIndicatorHidden = hidden
        SystemCursorIndicatorManager.setNativeMenuBarInputIndicatorHidden(hidden)
        syncSystemIndicatorRestoreGuard()
        isNativeMenuBarIndicatorHidden = hidden
        // Option A linkage: when hiding native macOS menu bar indicator, auto-switch LangFlow to dynamic badge
        if hidden && config.menuBarStyle == .minimalIcon {
            config.menuBarStyle = .dynamicBadge
        }
        persist()
    }

    public func updateFloatingIndicatorSettings(_ settings: FloatingIndicatorSettings) {
        config.floatingIndicator = settings
        persist()
        floatingIndicatorController.update(
            descriptor: inputSourceManager.currentInputSource,
            settings: settings,
            customColors: config.notchHUD.customSourceColors
        )
    }

    public func updatePeekShortcutSettings(_ settings: PeekShortcutSettings) {
        config.peekShortcut = settings
        persist()
    }

    public func updateDocumentLanguageSettings(_ settings: DocumentLanguageSettings) {
        let shouldInvalidate = (config.documentLanguage.bilingualThreshold != settings.bilingualThreshold)
            || (config.documentLanguage.minEffectiveUnits != settings.minEffectiveUnits)
            || (config.documentLanguage.languageInputSourceOverrides != settings.languageInputSourceOverrides)
        config.documentLanguage = settings
        persist()
        if shouldInvalidate {
            documentDetectionCache.invalidateAll()
            uiDetectionCache.invalidateAll()
            currentDocumentDetection = nil
        }
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
        if let app = frontmostApp, let docIdentity = currentDocumentIdentity {
            let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier)
            triggerDocumentPreheatIfNeeded(identity: docIdentity, browser: browser, pid: app.pid, force: shouldInvalidate)
        }
    }

    public func currentDocumentMemorySourceID() -> String? {
        guard let docIdentity = currentDocumentIdentity,
              config.documentLanguage.perDocumentMemoryEnabled else {
            return nil
        }
        return contextMemory.inputSourceID(for: docIdentity.contextKey)
    }

    public func isCurrentDocumentDetectionInFlight() -> Bool {
        guard let docIdentity = currentDocumentIdentity else { return false }
        return documentDetectionCache.isInFlight(for: docIdentity.contextKey)
    }

    public func hasOfficeAutomationPermission(bundleID: String) -> Bool {
        documentContentExtractor.hasAutomationPermissionSilently(bundleID: bundleID)
    }

    public func redetectCurrentDocumentLanguage() {
        guard let app = frontmostApp, let docIdentity = currentDocumentIdentity else { return }
        let key = docIdentity.contextKey
        contextMemory.removeMemory(forKey: key)
        scheduleMemorySaveIfNeeded()
        documentDetectionCache.invalidate(for: key)
        currentDocumentDetection = nil
        inputFocusMonitor.resetSession()

        let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier)
        let settings = config.documentLanguage
        let sources = inputSourceManager.availableInputSources
        documentDetectionCache.preheat(
            identity: docIdentity,
            browser: browser,
            pid: app.pid,
            settings: settings,
            availableSources: sources,
            force: true
        ) { [weak self] result in
            guard let self else { return }
            if result.browserJSBlocked {
                self.browserJavaScriptHintVisible = true
            } else if result.source == .browserJavaScript {
                self.browserJavaScriptHintVisible = false
            }
            guard self.currentDocumentIdentity?.contextKey == key else { return }
            self.currentDocumentDetection = result
            if let targetID = result.resolvedInputSourceID, !self.isPaused {
                _ = self.inputSourceManager.selectInputSource(
                    id: targetID,
                    reason: .inputFocus,
                    useIMEWorkaround: self.config.cjkWorkaroundEnabled
                )
            }
            self.objectWillChange.send()
        }
    }

    public func setShortcutRecordingActive(_ active: Bool) {
        inputFocusMonitor.setSuppressPeekShortcut(active)
    }

    public func triggerNotchPeek() {
        inputSourceManager.refreshCurrentSource()
        if let current = inputSourceManager.currentInputSource {
            notchHUDController.show(descriptor: current, settings: config.notchHUD, forceShow: true)
        }
    }

    public func updateNotchHUDSettings(_ settings: NotchHUDSettings, preview: Bool = true) {
        let persistenceChanged = (config.notchHUD.isPersistent != settings.isPersistent)
        let colorsChanged = (config.notchHUD.customSourceColors != settings.customSourceColors)
        config.notchHUD = settings
        persist()
        reconcileSystemCursorIndicatorState()
        if !settings.isEnabled {
            notchHUDController.hideImmediately()
        } else if preview, let current = inputSourceManager.currentInputSource {
            notchHUDController.show(descriptor: current, settings: settings)
        } else if persistenceChanged {
            notchHUDController.syncPersistentDisplay(descriptor: inputSourceManager.currentInputSource, settings: settings)
        }
        if colorsChanged {
            floatingIndicatorController.update(
                descriptor: inputSourceManager.currentInputSource,
                settings: config.floatingIndicator,
                customColors: settings.customSourceColors
            )
        }
    }

    public func togglePause() {
        isPaused.toggle()
        if !isPaused {
            inputFocusMonitor.resetSession()
        }
    }

    // MARK: - Launch at Login (SMAppService)

    public func refreshLaunchAtLoginStatus() {
        launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Self.logger.error("Failed to update launch at login (enabled=\(enabled)): \(error.localizedDescription, privacy: .public)")
            launchAtLoginError = L10n.tr("general.launch_at_login_error")
        }
        refreshLaunchAtLoginStatus()
    }

    // MARK: - Utilities

    public func runDiagnosticSwitchTest() -> InputSourceDescriptor? {
        let sources = inputSourceManager.availableInputSources
        guard sources.count >= 2 else { return nil }
        let currentID = inputSourceManager.currentInputSource?.id
        guard let next = sources.first(where: { $0.id != currentID }) else { return nil }
        _ = inputSourceManager.selectInputSource(
            id: next.id,
            reason: .manualTest,
            useIMEWorkaround: config.cjkWorkaroundEnabled
        )
        return next
    }

    public func refreshCurrentBrowserURLIfNeeded() {
        guard config.browserRulesEnabled,
              let app = frontmostApp,
              SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) != nil else {
            return
        }
        browserMonitor.refreshNow()
    }

    private func handleAccessibilityRevoked() {
        Self.logger.warning("Accessibility permission revoked; detaching all monitors immediately")
        inputFocusMonitor.stopAllMonitors()
        browserMonitor.detach()
        documentWindowMonitor.detach()
        objectWillChange.send()
    }

    public func reattachMonitorsIfNeeded() {
        permissionManager.refreshStatus()
        inputFocusMonitor.restartMouseMonitor()

        if frontmostApp == nil,
           let current = NSWorkspace.shared.frontmostApplication,
           let bundleID = current.bundleIdentifier,
           bundleID != selfBundleID {
            frontmostApp = ActiveAppInfo(
                bundleIdentifier: bundleID,
                name: current.localizedName ?? bundleID,
                path: current.bundleURL?.path,
                pid: current.processIdentifier
            )
        }

        guard let app = frontmostApp else { return }

        inputFocusMonitor.attach(bundleID: app.bundleIdentifier, pid: app.pid)

        if config.browserRulesEnabled,
           let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) {
            browserMonitor.detach()
            browserMonitor.attach(to: browser, pid: app.pid)
        }

        if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: app.bundleIdentifier) {
            documentWindowMonitor.detach()
            documentWindowMonitor.attach(bundleIdentifier: app.bundleIdentifier, pid: app.pid)
        }
    }

    public func runningRegularApps() -> [ActiveAppInfo] {
        NSWorkspace.shared.runningApplications
            .filter { app in
                app.activationPolicy == .regular
                    && app.bundleIdentifier != nil
                    && app.bundleIdentifier != selfBundleID
            }
            .compactMap { app in
                guard let id = app.bundleIdentifier else { return nil }
                return ActiveAppInfo(
                    bundleIdentifier: id,
                    name: app.localizedName ?? id,
                    path: app.bundleURL?.path,
                    pid: app.processIdentifier
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func persist() {
        ruleStore.save(config)
    }

    private func persistAndResetIfActive(bundleID: String) {
        persist()
        if frontmostApp?.bundleIdentifier == bundleID {
            updateActiveContextKey()
            inputFocusMonitor.resetSession()
        }
    }

    private func persistAndResetCurrentBrowser() {
        persist()
        if let app = frontmostApp, SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) != nil {
            updateActiveContextKey()
            inputFocusMonitor.resetSession()
        }
    }
}
