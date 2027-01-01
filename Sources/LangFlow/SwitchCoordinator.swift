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
    @Published public private(set) var isPaused = false
    @Published public private(set) var frontmostApp: ActiveAppInfo?
    @Published public private(set) var currentBrowserURL: String?
    @Published public private(set) var currentBrowserDomain: String?
    @Published public private(set) var currentDocumentIdentity: DocumentIdentity?
    @Published public private(set) var currentDocumentDetection: CachedDocumentDetection?
    @Published public private(set) var browserJavaScriptHintVisible = false
    @Published public private(set) var launchAtLoginEnabled = false
    @Published public private(set) var launchAtLoginError: String?
    @Published public private(set) var isDeepCursorIndicatorDisabled = false
    @Published public private(set) var isNativeMenuBarIndicatorHidden = false
    @Published public private(set) var lastDiagnosticEvent = ""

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
    private var activeContextKey = ""
    private let observers = ObserverBag()
    private let tasks = TaskBag()
    private let selfBundleID: String?
    private var managedCursorIndicatorHidden = false
    private var managedNativeMenuBarIndicatorHidden = false
    private var hasPreparedForTermination = false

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
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)

        let loadedConfig = ruleStore.load()
        L10n.setLanguage(loadedConfig.appLanguage)
        var initialMemory = BoundedContextMemory(persistedAppEntries: ruleStore.loadMemory())
        for ignoredID in RuleResolver.defaultIgnoredBundleIDs {
            if !loadedConfig.appRules.contains(where: { $0.bundleIdentifier == ignoredID && $0.isEnabled }) {
                initialMemory.removeMemory(forKey: RuleResolver.appContextKey(bundleIdentifier: ignoredID))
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

        self.inputFocusMonitor.isTypingKeyTriggerEnabled = loadedConfig.typingKeyTriggerEnabled
        self.inputFocusMonitor.updatePeekShortcut(loadedConfig.peekShortcut)
        self.inputFocusMonitor.updateAccessibilityTrusted(permissionManager.isAccessibilityGranted)
        self.isDeepCursorIndicatorDisabled = SystemCursorIndicatorManager.isRedesignedCursorFeatureFlagDisabled()

        SystemCursorIndicatorManager.reconcileStaleOverridesIfNeeded(
            keepCursorHidden: loadedConfig.hideSystemCursorIndicator && loadedConfig.notchHUD.isEnabled,
            keepMenuBarHidden: loadedConfig.hideNativeMenuBarInputIndicator
        )
        if loadedConfig.hideNativeMenuBarInputIndicator {
            managedNativeMenuBarIndicatorHidden = true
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

    private func bindCallbacks() {
        inputSourceManager.onInputSourceChanged = { [weak self] descriptor, isProgrammatic in
            guard let self else { return }
            if !isProgrammatic {
                self.contextMemory.recordManualSwitch(sourceID: descriptor.id)
                self.scheduleMemorySaveIfNeeded()
            }
            self.syncPersistentIndicators(for: descriptor)
            self.inputFocusMonitor.refreshFastTapState()
        }

        inputSourceManager.onNotchDisplayEvent = { [weak self] descriptor, _ in
            guard let self, self.config.notchHUD.isEnabled else { return }
            self.notchHUDController.show(descriptor: descriptor, settings: self.config.notchHUD)
        }

        browserMonitor.onURLChanged = { [weak self] urlString, browser in
            guard let self, let app = self.frontmostApp, app.bundleIdentifier == browser.bundleIdentifier else { return }
            let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedURL = trimmed.isEmpty ? nil : trimmed
            let newDoc = normalizedURL.flatMap { DocumentURLParser.parse(urlString: $0, browserBundleID: browser.bundleIdentifier, windowTitle: nil) }
            let didURLChange = (normalizedURL != self.currentBrowserURL)
            let didDocChange = (newDoc?.contextKey != self.currentDocumentIdentity?.contextKey)

            if didURLChange || didDocChange {
                self.contextMemory.leaveCurrentContext(currentSourceID: self.inputSourceManager.currentInputSource?.id)
                self.scheduleMemorySaveIfNeeded()
                if didURLChange { self.contextMemory.clearNewTabManualOverride(browserBundleID: browser.bundleIdentifier) }
            }

            self.currentBrowserURL = normalizedURL
            self.currentBrowserDomain = normalizedURL.flatMap(URLRuleMatcher.extractHost)
            self.currentDocumentIdentity = newDoc
            self.currentDocumentDetection = newDoc.flatMap { self.documentDetectionCache.cachedResult(for: $0.contextKey) }
            self.updateActiveContextKey(didChangeContext: didURLChange || didDocChange)

            if let newDoc, let normalizedURL {
                let targetPID = app.pid
                let targetBundleID = browser.bundleIdentifier
                let targetDocKey = newDoc.contextKey
                Task { @MainActor [weak self] in
                    guard let title = await DocumentWindowMonitor.fetchFocusedWindowTitle(forPID: targetPID),
                          let self,
                          self.frontmostApp?.bundleIdentifier == targetBundleID,
                          self.currentBrowserURL == normalizedURL,
                          self.currentDocumentIdentity?.contextKey == targetDocKey,
                          let refined = DocumentURLParser.parse(urlString: normalizedURL, browserBundleID: targetBundleID, windowTitle: title) else { return }
                    self.currentDocumentIdentity = refined
                }
            }

            if didURLChange || didDocChange { self.inputFocusMonitor.notifyBrowserContextChanged() }

            if let newDoc {
                self.triggerDocumentPreheatIfNeeded(identity: newDoc, browser: browser, pid: app.pid)
            } else if didURLChange {
                self.triggerUIContentPreheatIfNeeded(bundleID: app.bundleIdentifier, pid: app.pid, urlString: normalizedURL, isBrowser: true, docIdentity: nil, delayMs: 350, retryOnInsufficientDelayMs: 900)
            }
        }

        documentWindowMonitor.onDocumentChanged = { [weak self] identity in
            guard let self, let app = self.frontmostApp,
                  NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: app.bundleIdentifier) else { return }
            let didDocChange = (identity?.contextKey != self.currentDocumentIdentity?.contextKey)
            if didDocChange {
                self.contextMemory.leaveCurrentContext(currentSourceID: self.inputSourceManager.currentInputSource?.id)
                self.scheduleMemorySaveIfNeeded()
            }
            self.currentDocumentIdentity = identity
            self.currentDocumentDetection = identity.flatMap { self.documentDetectionCache.cachedResult(for: $0.contextKey) }
            self.updateActiveContextKey(didChangeContext: didDocChange)
            if didDocChange { self.inputFocusMonitor.notifyDocumentContextChanged() }
            if let identity { self.triggerDocumentPreheatIfNeeded(identity: identity, browser: nil, pid: app.pid) }
        }

        inputFocusMonitor.onInputFocused = { [weak self] bundleID, pid, element, roleLabel in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleInputFocused(bundleID: bundleID, pid: pid, element: element, roleLabel: roleLabel)
            }
        }
        inputFocusMonitor.onTypingKeyCheck = { [weak self] bundleID, pid, roleLabel in
            self?.handleTypingKeyCheck(bundleID: bundleID, pid: pid, roleLabel: roleLabel) ?? .noSwitchNeeded
        }
        inputFocusMonitor.onNeedsTypingSwitchQuery = { [weak self] bundleID, pid in
            self?.needsTypingKeySwitch(bundleID: bundleID, pid: pid) ?? false
        }
        inputFocusMonitor.onConfirmedTypingInActiveInput = { [weak self] in
            guard let self, !self.isPaused, !self.activeContextKey.isEmpty,
                  let currentID = self.inputSourceManager.currentInputSource?.id else { return }
            self.contextMemory.confirmInputInteraction(effectiveSourceID: currentID)
            self.scheduleMemorySaveIfNeeded()
        }
        inputFocusMonitor.onBrowserCloseShortcut = { [weak self] in self?.scheduleBrowserDomainPruneIfNeeded() }
        inputFocusMonitor.onPotentialManualSwitchKey = { [weak self] in self?.scheduleManualSwitchProbe() }
        inputFocusMonitor.onDiagnosticEvent = { [weak self] in self?.lastDiagnosticEvent = $0 }
        inputFocusMonitor.onAccessibilityBecameGranted = { [weak self] in
            self?.permissionManager.refreshStatus()
            self?.reattachMonitorsIfNeeded()
        }
        inputFocusMonitor.onAccessibilityRevoked = { [weak self] in
            self?.permissionManager.refreshStatus()
            self?.handleAccessibilityRevoked()
        }
        inputFocusMonitor.onPeekShortcutTriggered = { [weak self] in self?.triggerNotchPeek() }

        permissionManager.onPermissionChanged = { [weak self] granted in
            guard let self else { return }
            self.inputFocusMonitor.updateAccessibilityTrusted(granted)
            if granted { self.reattachMonitorsIfNeeded() } else { self.handleAccessibilityRevoked() }
        }
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.addWorkspace(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor [weak self] in self?.handleAppActivated(app) }
        })
        observers.addWorkspace(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier else { return }
            Task { @MainActor [weak self] in self?.handleAppTerminated(bundleID: bundleID) }
        })
        observers.addApp(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForTermination() }
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.addWorkspace(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.scheduleSystemWakeRecovery() }
            })
        }
        observers.addWorkspace(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notchHUDController.handleActiveSpaceChanged()
                self?.floatingIndicatorController.handleScreenOrWakeChange()
            }
        })
        observers.addApp(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notchHUDController.handleScreenOrWakeChange()
                self?.floatingIndicatorController.handleScreenOrWakeChange()
            }
        })
    }

    private func scheduleSystemWakeRecovery() {
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.inputSourceManager.handleSystemWake()
            self.reattachMonitorsIfNeeded()
            self.notchHUDController.handleScreenOrWakeChange()
            self.floatingIndicatorController.handleScreenOrWakeChange()
            self.syncPersistentIndicators()
        }, forKey: "wake")
    }

    private func startHealthCheckLoop() {
        tasks.set(Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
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
        }, forKey: "health")
    }

    private func syncPersistentIndicators(for descriptor: InputSourceDescriptor? = nil) {
        let target = descriptor ?? inputSourceManager.currentInputSource
        notchHUDController.syncPersistentDisplay(descriptor: target, settings: config.notchHUD)
        floatingIndicatorController.update(descriptor: target, settings: config.floatingIndicator, customColors: config.notchHUD.customSourceColors)
    }

    private func resetActiveAppState(bundleID: String, pid: pid_t, runningApp: NSRunningApplication?) {
        frontmostApp = ActiveAppInfo(bundleIdentifier: bundleID, name: runningApp?.localizedName ?? bundleID, path: runningApp?.bundleURL?.path, pid: pid)
        currentBrowserURL = nil
        currentBrowserDomain = nil
        currentDocumentIdentity = nil
        currentDocumentDetection = nil
    }

    private func syncContextMonitors(bundleID: String, pid: pid_t) {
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

    private func handleAppTerminated(bundleID: String) {
        contextMemory.clearManualOverrides(forBundleID: bundleID)
        if SupportedBrowser.match(bundleIdentifier: bundleID) != nil {
            contextMemory.clearBrowserDomains(browserBundleID: bundleID)
            uiDetectionCache.clearBrowserDomains(browserBundleID: bundleID)
            let hasOther = NSWorkspace.shared.runningApplications.contains {
                guard let id = $0.bundleIdentifier, id != bundleID else { return false }
                return SupportedBrowser.match(bundleIdentifier: id) != nil
            }
            if !hasOther { contextMemory.clearAllURLManualOverrides() }
        }
        if let appTag = NativeDocumentIdentityParser.appTag(for: bundleID) {
            contextMemory.clearEphemeralDocuments(appTag: appTag)
        }
    }

    private func handleAppActivated(_ app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty, bundleID != selfBundleID else { return }
        contextMemory.leaveCurrentContext(currentSourceID: inputSourceManager.currentInputSource?.id)
        scheduleMemorySaveIfNeeded()
        if let prev = frontmostApp?.bundleIdentifier, SupportedBrowser.match(bundleIdentifier: prev) != nil {
            contextMemory.clearNewTabManualOverride(browserBundleID: prev)
        }
        resetActiveAppState(bundleID: bundleID, pid: app.processIdentifier, runningApp: app)
        syncContextMonitors(bundleID: bundleID, pid: app.processIdentifier)
        inputFocusMonitor.attach(bundleID: bundleID, pid: app.processIdentifier)
        updateActiveContextKey(didChangeContext: true)

        if SupportedBrowser.match(bundleIdentifier: bundleID) == nil,
           !NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: bundleID) {
            triggerUIContentPreheatIfNeeded(bundleID: bundleID, pid: app.processIdentifier, urlString: nil, isBrowser: false, docIdentity: nil, delayMs: 120)
        }
    }

    private func buildTypingSwitchEvaluation(bundleID: String, updateCachedDocument: Bool) -> (context: SwitchContext, decision: SwitchDecision, isDocumentPending: Bool) {
        let isBrowser = SupportedBrowser.match(bundleIdentifier: bundleID) != nil
        let urlToUse: String? = (isBrowser && config.browserRulesEnabled && (updateCachedDocument || frontmostApp?.bundleIdentifier == bundleID)) ? currentBrowserURL : nil

        var docIdentity: DocumentIdentity?
        if updateCachedDocument {
            docIdentity = currentDocumentIdentity
            if let urlToUse {
                let parsed = DocumentURLParser.parse(urlString: urlToUse, browserBundleID: bundleID, windowTitle: nil)
                if parsed?.contextKey != docIdentity?.contextKey {
                    docIdentity = parsed
                    currentDocumentIdentity = parsed
                    currentDocumentDetection = parsed.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
                }
            }
        } else if let urlToUse {
            docIdentity = DocumentURLParser.parse(urlString: urlToUse, browserBundleID: bundleID, windowTitle: nil) ?? currentDocumentIdentity
        } else if frontmostApp?.bundleIdentifier == bundleID {
            docIdentity = currentDocumentIdentity
        }

        let cachedDoc = docIdentity.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
        let isPending = isDocumentDetectionPending(for: docIdentity)
        let uiKey = eligibleUIContentContextKey(bundleID: bundleID, urlString: urlToUse, isBrowser: isBrowser, docIdentity: docIdentity)
        let context = SwitchContext(
            bundleIdentifier: bundleID,
            urlString: urlToUse,
            isSupportedBrowser: isBrowser,
            documentIdentity: docIdentity,
            detectedDocumentInputSourceID: cachedDoc?.resolvedInputSourceID,
            isDocumentDetectionPending: isPending,
            detectedUIInputSourceID: uiKey.flatMap { uiDetectionCache.cachedResult(for: $0)?.resolvedInputSourceID },
            isUIDetectionPending: uiKey.map { uiDetectionCache.isInFlight(for: $0) } ?? false
        )
        return (context, resolveRule(for: context), isPending)
    }

    private func needsTypingKeySwitch(bundleID: String, pid: pid_t) -> Bool {
        guard !isPaused else { return false }
        let eval = buildTypingSwitchEvaluation(bundleID: bundleID, updateCachedDocument: false)
        guard eval.decision.origin != .ignored, let targetID = eval.decision.targetInputSourceID else { return false }
        return targetID != inputSourceManager.currentInputSource?.id
    }

    private func handleTypingKeyCheck(bundleID: String, pid: pid_t, roleLabel: String) -> TypingKeyResolution {
        guard !isPaused else { return .noSwitchNeeded }
        if frontmostApp?.bundleIdentifier != bundleID {
            contextMemory.leaveCurrentContext(currentSourceID: inputSourceManager.currentInputSource?.id)
            resetActiveAppState(bundleID: bundleID, pid: pid, runningApp: NSRunningApplication(processIdentifier: pid) ?? NSWorkspace.shared.frontmostApplication)
            Task { @MainActor [weak self] in
                guard let self, self.frontmostApp?.pid == pid else { return }
                self.syncContextMonitors(bundleID: bundleID, pid: pid)
            }
        }

        let eval = buildTypingSwitchEvaluation(bundleID: bundleID, updateCachedDocument: true)
        if eval.decision.origin == .ignored {
            syncActiveContextKey(to: "")
            return .noSwitchNeeded
        }
        syncActiveContextKey(to: eval.decision.contextKey)

        let currentID = inputSourceManager.currentInputSource?.id
        guard let targetID = eval.decision.targetInputSourceID, targetID != currentID else {
            if !eval.isDocumentPending, let effective = eval.decision.targetInputSourceID ?? currentID {
                contextMemory.confirmInputInteraction(effectiveSourceID: effective)
                scheduleMemorySaveIfNeeded()
            }
            return .noSwitchNeeded
        }

        let targetName = inputSourceManager.descriptor(for: targetID)?.localizedName ?? targetID
        let useWorkaround = config.cjkWorkaroundEnabled
        return .switchRequired { [weak self] in
            guard let self else { return L10n.tr("diag.kept_current") }
            let switched = await self.inputSourceManager.selectInputSourceAndWait(id: targetID, reason: .typingKey, useIMEWorkaround: useWorkaround, maxWaitMilliseconds: 110)
            self.contextMemory.confirmInputInteraction(effectiveSourceID: targetID)
            self.scheduleMemorySaveIfNeeded()
            return switched ? L10n.tr("diag.switched_to", targetName) : L10n.tr("diag.already_on", targetName)
        }
    }

    private func handleInputFocused(bundleID: String, pid: pid_t, element: AXUIElement?, roleLabel: String) async {
        guard !isPaused else { return }
        if frontmostApp?.bundleIdentifier != bundleID {
            resetActiveAppState(bundleID: bundleID, pid: pid, runningApp: NSRunningApplication(processIdentifier: pid) ?? NSWorkspace.shared.frontmostApplication)
            syncContextMonitors(bundleID: bundleID, pid: pid)
        }
        guard let app = frontmostApp else { return }

        let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier)
        let isBrowser = browser != nil
        var urlToUse: String?
        if isBrowser && config.browserRulesEnabled {
            if let resolved = await browserMonitor.resolveCurrentURLNow(focusedElement: element) {
                guard frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }
                let trimmed = resolved.trimmingCharacters(in: .whitespacesAndNewlines)
                currentBrowserURL = trimmed.isEmpty ? nil : trimmed
                currentBrowserDomain = trimmed.isEmpty ? nil : URLRuleMatcher.extractHost(from: trimmed)
            }
            urlToUse = currentBrowserURL
        }
        guard frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }

        var docIdentity: DocumentIdentity?
        if let urlToUse {
            let title = await DocumentWindowMonitor.fetchFocusedWindowTitle(forPID: app.pid)
            guard frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }
            docIdentity = DocumentURLParser.parse(urlString: urlToUse, browserBundleID: app.bundleIdentifier, windowTitle: title)
        } else if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: app.bundleIdentifier) {
            docIdentity = await documentWindowMonitor.fetchDocumentIdentityNow() ?? currentDocumentIdentity
            guard frontmostApp?.bundleIdentifier == app.bundleIdentifier else { return }
        }
        if docIdentity?.contextKey != currentDocumentIdentity?.contextKey {
            currentDocumentIdentity = docIdentity
            currentDocumentDetection = docIdentity.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey) }
        }

        var cachedDoc: CachedDocumentDetection?
        if let docIdentity {
            let hasMem = config.documentLanguage.perDocumentMemoryEnabled && contextMemory.inputSourceID(for: docIdentity.contextKey) != nil
            if !hasMem && config.documentLanguage.isContentAutoDetectEnabled(for: docIdentity.kind) {
                triggerDocumentPreheatIfNeeded(identity: docIdentity, browser: browser, pid: app.pid)
                cachedDoc = await documentDetectionCache.awaitIfInFlight(for: docIdentity.contextKey, timeoutMs: 250)
                guard frontmostApp?.bundleIdentifier == app.bundleIdentifier, currentDocumentIdentity?.contextKey == docIdentity.contextKey else { return }
                currentDocumentDetection = cachedDoc
            } else {
                cachedDoc = documentDetectionCache.cachedResult(for: docIdentity.contextKey)
            }
        }

        var cachedUI: CachedUIDetection?
        var isUIPending = false
        if docIdentity == nil, let uiKey = eligibleUIContentContextKey(bundleID: app.bundleIdentifier, urlString: urlToUse, isBrowser: isBrowser, docIdentity: nil) {
            if uiDetectionCache.needsFreshDetectionOnFocus(for: uiKey), !uiDetectionCache.isInFlight(for: uiKey) {
                uiDetectionCache.preheat(contextKey: uiKey, pid: app.pid, isBrowser: isBrowser, focusedElement: element, settings: config.documentLanguage, availableSources: inputSourceManager.availableInputSources, force: true)
            }
            cachedUI = await uiDetectionCache.awaitIfInFlight(for: uiKey, timeoutMs: 220)
            guard frontmostApp?.bundleIdentifier == app.bundleIdentifier, !isBrowser || currentBrowserURL == urlToUse else { return }
            isUIPending = uiDetectionCache.isInFlight(for: uiKey)
        }

        let isPending = isDocumentDetectionPending(for: docIdentity)
        let context = SwitchContext(
            bundleIdentifier: app.bundleIdentifier,
            urlString: urlToUse,
            isSupportedBrowser: isBrowser,
            documentIdentity: docIdentity,
            detectedDocumentInputSourceID: cachedDoc?.resolvedInputSourceID,
            isDocumentDetectionPending: isPending,
            detectedUIInputSourceID: cachedUI?.resolvedInputSourceID,
            isUIDetectionPending: isUIPending
        )
        let decision = resolveRule(for: context)
        let outcome: String
        if decision.origin == .ignored {
            syncActiveContextKey(to: "")
            outcome = L10n.tr("diag.ignored_no_intervention")
        } else {
            syncActiveContextKey(to: decision.contextKey)
            if let targetID = decision.targetInputSourceID {
                let targetName = inputSourceManager.descriptor(for: targetID)?.localizedName ?? targetID
                let switched = inputSourceManager.selectInputSource(id: targetID, reason: .inputFocus, useIMEWorkaround: config.cjkWorkaroundEnabled)
                outcome = switched ? L10n.tr("diag.switched_to", targetName) : L10n.tr("diag.already_on", targetName)
            } else if case .documentBilingualKeepCurrent = decision.origin {
                outcome = L10n.tr(isPending ? "diag.detecting_kept_current" : "diag.bilingual_kept_current")
            } else {
                outcome = L10n.tr("diag.kept_current")
            }
        }
        lastDiagnosticEvent = "\(app.name) · \(docIdentity?.displayName ?? roleLabel) → \(outcome)"
    }

    private func resolveRule(for context: SwitchContext) -> SwitchDecision {
        RuleResolver.resolve(context: context, config: config, memory: contextMemory.lookupDictionary, manualOverrides: contextMemory.manualOverrides, isPaused: isPaused)
    }

    private func syncActiveContextKey(to key: String, forceEnter: Bool = false) {
        if forceEnter || activeContextKey != key { contextMemory.enterContext(key) }
        activeContextKey = key
    }

    private func updateActiveContextKey(didChangeContext: Bool = false) {
        guard let app = frontmostApp else {
            activeContextKey = ""
            contextMemory.enterContext("")
            return
        }
        let isBrowser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) != nil
        let doc = currentDocumentIdentity
        let decision = resolveRule(for: SwitchContext(
            bundleIdentifier: app.bundleIdentifier,
            urlString: isBrowser ? currentBrowserURL : nil,
            isSupportedBrowser: isBrowser,
            documentIdentity: doc,
            detectedDocumentInputSourceID: doc.flatMap { documentDetectionCache.cachedResult(for: $0.contextKey)?.resolvedInputSourceID },
            isDocumentDetectionPending: isDocumentDetectionPending(for: doc)
        ))
        syncActiveContextKey(to: decision.origin == .ignored ? "" : decision.contextKey, forceEnter: didChangeContext)
        inputFocusMonitor.refreshFastTapState()
    }

    private func eligibleUIContentContextKey(bundleID: String, urlString: String?, isBrowser: Bool, docIdentity: DocumentIdentity?) -> String? {
        guard !isPaused, config.uiContentAutoDetectEnabled, docIdentity == nil else { return nil }
        if isBrowser && config.browserRulesEnabled {
            guard let urlString, !urlString.isEmpty,
                  !URLRuleMatcher.isBrowserNewTabURL(urlString),
                  !URLRuleMatcher.isInternalBrowserURL(urlString) else { return nil }
        }
        let probe = resolveRule(for: SwitchContext(bundleIdentifier: bundleID, urlString: isBrowser ? urlString : nil, isSupportedBrowser: isBrowser))
        guard probe.targetInputSourceID == nil, !probe.contextKey.isEmpty,
              contextMemory.inputSourceID(for: probe.contextKey) == nil else { return nil }
        switch probe.origin {
        case .fallback:
            guard case .rememberLast = config.fallbackStrategy else { return nil }
        case .appRule, .urlRule: break
        default: return nil
        }
        return probe.contextKey
    }

    private func triggerUIContentPreheatIfNeeded(bundleID: String, pid: pid_t, urlString: String?, isBrowser: Bool, docIdentity: DocumentIdentity?, delayMs: Int, retryOnInsufficientDelayMs: Int? = nil) {
        guard let uiKey = eligibleUIContentContextKey(bundleID: bundleID, urlString: urlString, isBrowser: isBrowser, docIdentity: docIdentity) else { return }
        uiDetectionCache.preheat(contextKey: uiKey, pid: pid, isBrowser: isBrowser, settings: config.documentLanguage, availableSources: inputSourceManager.availableInputSources, delayMs: delayMs, retryOnInsufficientDelayMs: retryOnInsufficientDelayMs) { [weak self] in
            self?.inputFocusMonitor.refreshFastTapState()
        }
    }

    private func isDocumentDetectionPending(for identity: DocumentIdentity?) -> Bool {
        guard let identity, config.documentLanguage.isContentAutoDetectEnabled(for: identity.kind) else { return false }
        if config.documentLanguage.perDocumentMemoryEnabled, contextMemory.inputSourceID(for: identity.contextKey) != nil { return false }
        return documentDetectionCache.isInFlight(for: identity.contextKey)
    }

    private func triggerDocumentPreheatIfNeeded(identity: DocumentIdentity, browser: SupportedBrowser?, pid: pid_t, force: Bool = false) {
        guard config.documentLanguage.isContentAutoDetectEnabled(for: identity.kind) else { return }
        if !force, config.documentLanguage.perDocumentMemoryEnabled, contextMemory.inputSourceID(for: identity.contextKey) != nil { return }
        startDocumentPreheat(identity: identity, browser: browser, pid: pid, force: force, applySwitchIfResolved: false)
    }

    private func startDocumentPreheat(identity: DocumentIdentity, browser: SupportedBrowser?, pid: pid_t, force: Bool, applySwitchIfResolved: Bool) {
        let key = identity.contextKey
        documentDetectionCache.preheat(identity: identity, browser: browser, pid: pid, settings: config.documentLanguage, availableSources: inputSourceManager.availableInputSources, force: force) { [weak self] result in
            guard let self else { return }
            if result.browserJSBlocked { self.browserJavaScriptHintVisible = true }
            else if result.source == .browserJavaScript { self.browserJavaScriptHintVisible = false }
            guard self.currentDocumentIdentity?.contextKey == key else { return }
            self.currentDocumentDetection = result
            self.inputFocusMonitor.refreshFastTapState()
            if applySwitchIfResolved, let targetID = result.resolvedInputSourceID, !self.isPaused {
                _ = self.inputSourceManager.selectInputSource(id: targetID, reason: .inputFocus, useIMEWorkaround: self.config.cjkWorkaroundEnabled)
            }
        }
    }

    private func scheduleManualSwitchProbe() {
        tasks.set(Task { @MainActor [weak self] in
            for delay in [15, 45, 90, 140] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled else { return }
                self.inputSourceManager.pollForManualSwitchChange()
            }
        }, forKey: "manualProbe")
    }

    private func scheduleBrowserDomainPruneIfNeeded() {
        guard let app = frontmostApp, let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier),
              contextMemory.hasEphemeralDomains(for: browser.bundleIdentifier) else { return }
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, self.contextMemory.hasEphemeralDomains(for: browser.bundleIdentifier),
                  let activeHosts = await self.browserMonitor.fetchOpenHostsIfAuthorized(for: browser) else { return }
            self.contextMemory.pruneBrowserDomains(browserBundleID: browser.bundleIdentifier, activeHosts: activeHosts)
            self.uiDetectionCache.pruneBrowserDomains(browserBundleID: browser.bundleIdentifier, activeHosts: activeHosts)
        }, forKey: "browserPrune")
    }

    private func scheduleMemorySaveIfNeeded() {
        guard contextMemory.isDirty else { return }
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.contextMemory.isDirty else { return }
            self.ruleStore.saveMemoryAsync(self.contextMemory.exportPersistedAppMemory())
            self.contextMemory.markPersisted()
        }, forKey: "memorySave")
    }

    private var shouldHideSystemCursorIndicator: Bool { config.hideSystemCursorIndicator && config.notchHUD.isEnabled }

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
        SystemCursorIndicatorManager.updateRestoreGuard(
            restoreCursorIndicator: managedCursorIndicatorHidden,
            restoreNativeMenuBarIndicator: managedNativeMenuBarIndicatorHidden
        )
    }

    public func prepareForTermination() {
        guard !hasPreparedForTermination else { return }
        hasPreparedForTermination = true
        tasks.cancelAll()
        observers.removeAll()
        if contextMemory.isDirty {
            if ruleStore.saveMemory(contextMemory.exportPersistedAppMemory()) { contextMemory.markPersisted() }
        }
        ruleStore.flushPendingWrites()
        notchHUDController.hideImmediately()
        floatingIndicatorController.hide()
        SystemCursorIndicatorManager.restoreManagedOverridesSynchronously(
            restoreCursorIndicator: managedCursorIndicatorHidden,
            restoreNativeMenuBarIndicator: managedNativeMenuBarIndicatorHidden
        )
        managedCursorIndicatorHidden = false
        managedNativeMenuBarIndicatorHidden = false
    }

    // MARK: - Rule Mutations

    public func setAppRule(bundleID: String, appName: String, appPath: String?, strategy: RuleStrategy) {
        if let idx = config.appRules.firstIndex(where: { $0.bundleIdentifier == bundleID }) {
            config.appRules[idx].strategy = strategy
            config.appRules[idx].appName = appName
            config.appRules[idx].appPath = appPath ?? config.appRules[idx].appPath
            config.appRules[idx].isEnabled = true
        } else {
            config.appRules.append(AppRule(bundleIdentifier: bundleID, appName: appName, appPath: appPath, strategy: strategy))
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
        guard let idx = config.appRules.firstIndex(where: { $0.bundleIdentifier == bundleID }) else { return }
        config.appRules[idx].isEnabled.toggle()
        contextMemory.clearManualOverride(forKey: RuleResolver.appContextKey(bundleIdentifier: bundleID))
        persistAndResetIfActive(bundleID: bundleID)
    }

    public func appRule(for bundleID: String) -> AppRule? { config.appRules.first { $0.bundleIdentifier == bundleID } }

    public func addURLRule(pattern: String, matchMode: URLMatchMode, strategy: RuleStrategy) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = config.urlRules.firstIndex(where: { $0.matchMode == matchMode && $0.pattern.lowercased() == trimmed.lowercased() }) {
            config.urlRules[idx].strategy = strategy
            config.urlRules[idx].isEnabled = true
            contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: config.urlRules[idx].id))
        } else {
            config.urlRules.append(URLRule(pattern: trimmed, matchMode: matchMode, strategy: strategy))
        }
        persistAndResetCurrentBrowser()
    }

    public func updateURLRule(_ rule: URLRule) {
        guard let idx = config.urlRules.firstIndex(where: { $0.id == rule.id }) else { return }
        config.urlRules[idx] = rule
        contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: rule.id))
        persistAndResetCurrentBrowser()
    }

    public func removeURLRule(id: UUID) {
        config.urlRules.removeAll { $0.id == id }
        contextMemory.clearManualOverride(forKey: RuleResolver.urlContextKey(ruleID: id))
        persistAndResetCurrentBrowser()
    }

    public func setSiteRule(domain: String, strategy: RuleStrategy) { addURLRule(pattern: domain, matchMode: .domain, strategy: strategy) }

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

    // MARK: - Settings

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
            if enabled { browserMonitor.attach(to: browser, pid: app.pid) }
            else { browserMonitor.detach(); currentBrowserURL = nil; currentBrowserDomain = nil }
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
        if !enabled { uiDetectionCache.invalidateAll() }
        persist()
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
    }

    public func completeOnboarding() {
        guard !config.hasCompletedOnboarding else { return }
        config.hasCompletedOnboarding = true
        persist()
    }

    public func setCJKWorkaroundEnabled(_ enabled: Bool) { config.cjkWorkaroundEnabled = enabled; persist() }
    public func setMenuBarStyle(_ style: MenuBarDisplayStyle) { config.menuBarStyle = style; persist() }

    public func setTypingKeyTriggerEnabled(_ enabled: Bool) {
        config.typingKeyTriggerEnabled = enabled
        inputFocusMonitor.isTypingKeyTriggerEnabled = enabled
        persist()
    }

    public func setHideSystemCursorIndicator(_ hidden: Bool) {
        config.hideSystemCursorIndicator = hidden
        if hidden && !config.notchHUD.isEnabled {
            config.notchHUD.isEnabled = true
            notchHUDController.syncPersistentDisplay(descriptor: inputSourceManager.currentInputSource, settings: config.notchHUD)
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
            if !config.notchHUD.isEnabled { config.notchHUD.isEnabled = true }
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
        SystemCursorIndicatorManager.updateRestoreGuard(
            restoreCursorIndicator: managedCursorIndicatorHidden,
            restoreNativeMenuBarIndicator: managedNativeMenuBarIndicatorHidden
        )
        isNativeMenuBarIndicatorHidden = hidden
        if hidden && config.menuBarStyle == .minimalIcon { config.menuBarStyle = .dynamicBadge }
        persist()
    }

    public func updateFloatingIndicatorSettings(_ settings: FloatingIndicatorSettings) {
        config.floatingIndicator = settings
        persist()
        floatingIndicatorController.update(descriptor: inputSourceManager.currentInputSource, settings: settings, customColors: config.notchHUD.customSourceColors)
    }

    public func updatePeekShortcutSettings(_ settings: PeekShortcutSettings) {
        config.peekShortcut = settings
        inputFocusMonitor.updatePeekShortcut(settings)
        persist()
    }

    public func updateDocumentLanguageSettings(_ settings: DocumentLanguageSettings) {
        let shouldInvalidate = config.documentLanguage.bilingualThreshold != settings.bilingualThreshold
            || config.documentLanguage.minEffectiveUnits != settings.minEffectiveUnits
            || config.documentLanguage.languageInputSourceOverrides != settings.languageInputSourceOverrides
        config.documentLanguage = settings
        persist()
        if shouldInvalidate {
            documentDetectionCache.invalidateAll()
            uiDetectionCache.invalidateAll()
            currentDocumentDetection = nil
        }
        updateActiveContextKey()
        inputFocusMonitor.resetSession()
        if let app = frontmostApp, let doc = currentDocumentIdentity {
            triggerDocumentPreheatIfNeeded(identity: doc, browser: SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier), pid: app.pid, force: shouldInvalidate)
        }
    }

    public func currentDocumentMemorySourceID() -> String? {
        guard let doc = currentDocumentIdentity, config.documentLanguage.perDocumentMemoryEnabled else { return nil }
        return contextMemory.inputSourceID(for: doc.contextKey)
    }

    public func isCurrentDocumentDetectionInFlight() -> Bool {
        currentDocumentIdentity.map { documentDetectionCache.isInFlight(for: $0.contextKey) } ?? false
    }

    public func hasOfficeAutomationPermission(bundleID: String) -> Bool {
        documentContentExtractor.hasAutomationPermissionSilently(bundleID: bundleID)
    }

    public func redetectCurrentDocumentLanguage() {
        guard let app = frontmostApp, let doc = currentDocumentIdentity else { return }
        contextMemory.removeMemory(forKey: doc.contextKey)
        scheduleMemorySaveIfNeeded()
        documentDetectionCache.invalidate(for: doc.contextKey)
        currentDocumentDetection = nil
        inputFocusMonitor.resetSession()
        startDocumentPreheat(identity: doc, browser: SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier), pid: app.pid, force: true, applySwitchIfResolved: true)
    }

    public func setShortcutRecordingActive(_ active: Bool) { inputFocusMonitor.setSuppressPeekShortcut(active) }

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
            floatingIndicatorController.update(descriptor: inputSourceManager.currentInputSource, settings: config.floatingIndicator, customColors: settings.customSourceColors)
        }
    }

    public func togglePause() {
        isPaused.toggle()
        if !isPaused { inputFocusMonitor.resetSession() } else { inputFocusMonitor.refreshFastTapState() }
    }

    public func refreshLaunchAtLoginStatus() {
        launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Self.logger.error("Launch at login update failed: \(error.localizedDescription, privacy: .public)")
            launchAtLoginError = L10n.tr("general.launch_at_login_error")
        }
        refreshLaunchAtLoginStatus()
    }

    public func runDiagnosticSwitchTest() -> InputSourceDescriptor? {
        let sources = inputSourceManager.availableInputSources
        guard sources.count >= 2, let next = sources.first(where: { $0.id != inputSourceManager.currentInputSource?.id }) else { return nil }
        _ = inputSourceManager.selectInputSource(id: next.id, reason: .manualTest, useIMEWorkaround: config.cjkWorkaroundEnabled)
        return next
    }

    public func refreshCurrentBrowserURLIfNeeded() {
        guard config.browserRulesEnabled, let app = frontmostApp, SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) != nil else { return }
        browserMonitor.refreshNow()
    }

    private func handleAccessibilityRevoked() {
        inputFocusMonitor.stopAllMonitors()
        browserMonitor.detach()
        documentWindowMonitor.detach()
    }

    public func reattachMonitorsIfNeeded() {
        permissionManager.refreshStatus()
        inputFocusMonitor.restartMouseMonitor()
        if frontmostApp == nil,
           let current = NSWorkspace.shared.frontmostApplication,
           let bundleID = current.bundleIdentifier,
           bundleID != selfBundleID {
            frontmostApp = ActiveAppInfo(bundleIdentifier: bundleID, name: current.localizedName ?? bundleID, path: current.bundleURL?.path, pid: current.processIdentifier)
        }
        guard let app = frontmostApp else { return }
        inputFocusMonitor.attach(bundleID: app.bundleIdentifier, pid: app.pid)
        if config.browserRulesEnabled, let browser = SupportedBrowser.match(bundleIdentifier: app.bundleIdentifier) {
            browserMonitor.detach()
            browserMonitor.attach(to: browser, pid: app.pid)
        }
        if NativeDocumentIdentityParser.isSupportedNativeApp(bundleIdentifier: app.bundleIdentifier) {
            documentWindowMonitor.detach()
            documentWindowMonitor.attach(bundleIdentifier: app.bundleIdentifier, pid: app.pid)
        }
    }

    public func runningRegularApps() -> [ActiveAppInfo] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, id != selfBundleID else { return nil }
            return ActiveAppInfo(bundleIdentifier: id, name: app.localizedName ?? id, path: app.bundleURL?.path, pid: app.processIdentifier)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func persist() { ruleStore.saveAsync(config) }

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
