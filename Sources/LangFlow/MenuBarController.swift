// Manages the macOS menu bar icon, quick rule menu, and status display.
import AppKit
import Combine
import Foundation
import LangFlowCore

@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let coordinator: SwitchCoordinator
    private let openSettingsAction: () -> Void
    private var cancellables: Set<AnyCancellable> = []
    private var lastRenderedKey: String?

    public init(coordinator: SwitchCoordinator, openSettingsAction: @escaping () -> Void) {
        self.coordinator = coordinator
        self.openSettingsAction = openSettingsAction
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem.autosaveName = "com.langflow.statusItem"
        self.statusItem.behavior = []
        self.menu = NSMenu()

        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        bindState()
        updateStatusButton()
    }

    private func bindState() {
        coordinator.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateStatusButton()
                }
            }
            .store(in: &cancellables)

        coordinator.inputSourceManager.$currentInputSource
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateStatusButton()
                }
            }
            .store(in: &cancellables)
    }

    public func updateStatusButton() {
        guard let button = statusItem.button else { return }

        let currentSource = coordinator.inputSourceManager.currentInputSource
        let badge = currentSource?.shortBadge ?? "LF"
        let fullName = currentSource?.localizedName ?? "SmartLanguage"
        let isPaused = coordinator.isPaused
        let style = coordinator.config.menuBarStyle

        let renderKey = "\(badge)|\(style.rawValue)|\(isPaused)|\(fullName)|\(L10n.resolvedLanguageCode)"
        guard renderKey != lastRenderedKey else { return }
        lastRenderedKey = renderKey

        button.toolTip = isPaused
            ? L10n.tr("menu.status_tooltip_paused", fullName)
            : L10n.tr("menu.status_tooltip", fullName)

        switch style {
        case .dynamicBadge:
            statusItem.length = isPaused ? 34 : 28
            button.image = renderBadgeImage(text: badge, isPaused: isPaused)
            button.title = ""
            button.imagePosition = .imageOnly

        case .minimalIcon:
            statusItem.length = NSStatusItem.variableLength
            let symbolName = isPaused ? "pause.circle" : "globe"
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SmartLanguage")?
                .withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
            button.title = ""
            button.imagePosition = .imageOnly
        }

        button.alphaValue = isPaused ? 0.55 : 1.0
    }

    private func renderBadgeImage(text: String, isPaused: Bool) -> NSImage {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let nsText = text as NSString
        let textSize = nsText.size(withAttributes: attrs)
        let canvasWidth: CGFloat = isPaused ? 32 : 26
        let pillWidth = min(24, max(20, ceil(textSize.width) + 7))
        let pillHeight: CGFloat = 16
        let canvasSize = NSSize(width: canvasWidth, height: 18)

        let image = NSImage(size: canvasSize, flipped: false) { rect in
            let contentWidth = pillWidth + (isPaused ? 7 : 0)
            let startX = (rect.width - contentWidth) / 2
            let pillRect = NSRect(x: startX + 0.5, y: (rect.height - pillHeight) / 2, width: pillWidth - 1, height: pillHeight)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4)
            NSColor.black.setStroke()
            path.lineWidth = 1.2
            path.stroke()

            let textPoint = NSPoint(
                x: pillRect.midX - textSize.width / 2,
                y: pillRect.midY - textSize.height / 2 + 0.2
            )
            nsText.draw(at: textPoint, withAttributes: attrs)

            if isPaused {
                let pauseX = startX + pillWidth + 1.5
                let barH: CGFloat = 8
                let barY = (rect.height - barH) / 2
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: pauseX, y: barY, width: 2, height: barH), xRadius: 0.5, yRadius: 0.5).fill()
                NSBezierPath(roundedRect: NSRect(x: pauseX + 3.5, y: barY, width: 2, height: barH), xRadius: 0.5, yRadius: 0.5).fill()
            }

            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - NSMenuDelegate

    public func menuWillOpen(_ menu: NSMenu) {
        coordinator.permissionManager.refreshStatus()
        coordinator.refreshCurrentBrowserURLIfNeeded()
        coordinator.inputSourceManager.refreshCurrentSource()
        coordinator.refreshLaunchAtLoginStatus()
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        // 0. Accessibility warning if not granted
        if !coordinator.permissionManager.isAccessibilityGranted {
            let permItem = NSMenuItem(
                title: L10n.tr("menu.accessibility_needed"),
                action: #selector(handleRequestAccessibility),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
            menu.addItem(.separator())
        }

        // 1. Current Foreground App section
        if let app = coordinator.frontmostApp {
            let header = NSMenuItem(
                title: L10n.tr("menu.current_app", app.name),
                action: nil,
                keyEquivalent: ""
            )
            header.isEnabled = false
            if let path = app.path {
                let icon = NSWorkspace.shared.icon(forFile: path)
                icon.size = NSSize(width: 16, height: 16)
                header.image = icon
            }
            menu.addItem(header)

            let appRuleItem = NSMenuItem(
                title: L10n.tr("menu.set_rule_for_app", app.name),
                action: nil,
                keyEquivalent: ""
            )
            let appSubmenu = NSMenu()
            let existingAppRule = coordinator.appRule(for: app.bundleIdentifier)
            populateStrategySubmenu(
                appSubmenu,
                currentStrategy: existingAppRule?.isEnabled == true ? existingAppRule?.strategy : nil,
                targetKind: .app(app)
            )
            appRuleItem.submenu = appSubmenu
            menu.addItem(appRuleItem)
        } else {
            let noApp = NSMenuItem(title: L10n.tr("menu.no_app"), action: nil, keyEquivalent: "")
            noApp.isEnabled = false
            menu.addItem(noApp)
        }

        // 2. Current Browser Website section (when available)
        if coordinator.config.browserRulesEnabled,
           let domain = coordinator.currentBrowserDomain,
           !domain.isEmpty {
            let siteItem = NSMenuItem(
                title: L10n.tr("menu.set_rule_for_site", domain),
                action: nil,
                keyEquivalent: ""
            )
            if let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) {
                symbol.size = NSSize(width: 14, height: 14)
                siteItem.image = symbol
            }
            let siteSubmenu = NSMenu()
            let existingSiteRule = coordinator.urlRule(forDomain: domain)
            populateStrategySubmenu(
                siteSubmenu,
                currentStrategy: existingSiteRule?.isEnabled == true ? existingSiteRule?.strategy : nil,
                targetKind: .site(domain)
            )
            siteItem.submenu = siteSubmenu
            menu.addItem(siteItem)
        }

        // 2.5 Current Document status & quick re-detect (Word / PowerPoint / Google Docs / Slides / Sheets)
        if let docIdentity = coordinator.currentDocumentIdentity,
           (coordinator.config.documentLanguage.perDocumentMemoryEnabled
            || coordinator.config.documentLanguage.isContentAutoDetectEnabled(for: docIdentity.kind)) {
            let statusText = formatDocumentStatus(for: docIdentity)
            let docItem = NSMenuItem(
                title: statusText,
                action: nil,
                keyEquivalent: ""
            )
            docItem.isEnabled = false
            if let symbol = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil) {
                symbol.size = NSSize(width: 14, height: 14)
                docItem.image = symbol
            }
            menu.addItem(docItem)

            if coordinator.config.documentLanguage.isContentAutoDetectEnabled(for: docIdentity.kind) {
                let redetectItem = NSMenuItem(
                    title: L10n.tr("menu.doc_redetect"),
                    action: #selector(handleRedetectDocument),
                    keyEquivalent: ""
                )
                redetectItem.target = self
                menu.addItem(redetectItem)
            }
        }

        menu.addItem(.separator())

        // 3. Pause / Resume
        let pauseItem = NSMenuItem(
            title: coordinator.isPaused ? L10n.tr("menu.resume") : L10n.tr("menu.pause"),
            action: #selector(handleTogglePause),
            keyEquivalent: ""
        )
        pauseItem.target = self
        menu.addItem(pauseItem)

        // 4. Launch at Login
        let launchItem = NSMenuItem(
            title: L10n.tr("menu.launch_at_login"),
            action: #selector(handleToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = coordinator.launchAtLoginEnabled ? .on : .off
        menu.addItem(launchItem)

        // 5. Settings
        let settingsItem = NSMenuItem(
            title: L10n.tr("menu.settings"),
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        // 6. Quit
        let quitItem = NSMenuItem(
            title: L10n.tr("menu.quit"),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private enum RuleTargetKind {
        case app(ActiveAppInfo)
        case site(String)
    }

    private final class RuleMenuPayload {
        let target: RuleTargetKind
        let strategy: RuleStrategy? // nil means clear rule

        init(target: RuleTargetKind, strategy: RuleStrategy?) {
            self.target = target
            self.strategy = strategy
        }
    }

    private func populateStrategySubmenu(
        _ submenu: NSMenu,
        currentStrategy: RuleStrategy?,
        targetKind: RuleTargetKind
    ) {
        let sources = coordinator.inputSourceManager.availableInputSources
        for source in sources {
            let item = NSMenuItem(
                title: "[\(source.shortBadge)] \(source.localizedName)",
                action: #selector(handleSelectRule(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = RuleMenuPayload(target: targetKind, strategy: .fixed(inputSourceID: source.id))
            if case .fixed(let id) = currentStrategy, id == source.id {
                item.state = .on
            }
            submenu.addItem(item)
        }

        submenu.addItem(.separator())

        let rememberItem = NSMenuItem(
            title: L10n.tr("menu.remember_last"),
            action: #selector(handleSelectRule(_:)),
            keyEquivalent: ""
        )
        rememberItem.target = self
        rememberItem.representedObject = RuleMenuPayload(target: targetKind, strategy: .rememberLast)
        if case .rememberLast = currentStrategy {
            rememberItem.state = .on
        }
        submenu.addItem(rememberItem)

        let ignoreItem = NSMenuItem(
            title: L10n.tr("menu.ignore"),
            action: #selector(handleSelectRule(_:)),
            keyEquivalent: ""
        )
        ignoreItem.target = self
        ignoreItem.representedObject = RuleMenuPayload(target: targetKind, strategy: .ignore)
        if case .ignore = currentStrategy {
            ignoreItem.state = .on
        }
        submenu.addItem(ignoreItem)

        if currentStrategy != nil {
            submenu.addItem(.separator())
            let clearItem = NSMenuItem(
                title: L10n.tr("menu.clear_rule"),
                action: #selector(handleSelectRule(_:)),
                keyEquivalent: ""
            )
            clearItem.target = self
            clearItem.representedObject = RuleMenuPayload(target: targetKind, strategy: nil)
            submenu.addItem(clearItem)
        }
    }

    @objc private func handleSelectRule(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? RuleMenuPayload else { return }
        switch payload.target {
        case .app(let app):
            if let strategy = payload.strategy {
                coordinator.setAppRule(
                    bundleID: app.bundleIdentifier,
                    appName: app.name,
                    appPath: app.path,
                    strategy: strategy
                )
            } else {
                coordinator.removeAppRule(bundleID: app.bundleIdentifier)
            }
        case .site(let domain):
            if let strategy = payload.strategy {
                coordinator.setSiteRule(domain: domain, strategy: strategy)
            } else {
                coordinator.clearSiteRule(domain: domain)
            }
        }
    }

    @objc private func handleRequestAccessibility() {
        coordinator.permissionManager.requestAccessibilityPrompt()
        coordinator.permissionManager.openAccessibilitySettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.coordinator.reattachMonitorsIfNeeded()
        }
    }

    @objc private func handleTogglePause() {
        coordinator.togglePause()
    }

    @objc private func handleToggleLaunchAtLogin() {
        coordinator.setLaunchAtLogin(!coordinator.launchAtLoginEnabled)
    }

    @objc private func handleOpenSettings() {
        openSettingsAction()
    }

    @objc private func handleRedetectDocument() {
        coordinator.redetectCurrentDocumentLanguage()
    }

    private func formatDocumentStatus(for identity: DocumentIdentity) -> String {
        let name = identity.displayName.count > 26
            ? String(identity.displayName.prefix(25)) + "…"
            : identity.displayName

        if let rememberedID = coordinator.currentDocumentMemorySourceID() {
            let sourceName = coordinator.inputSourceManager.descriptor(for: rememberedID)?.shortBadge
                ?? coordinator.inputSourceManager.descriptor(for: rememberedID)?.localizedName
                ?? rememberedID
            return L10n.tr("menu.doc_remembered", name, sourceName)
        }

        if coordinator.isCurrentDocumentDetectionInFlight() {
            return L10n.tr("menu.doc_detecting", name)
        }

        if let detection = coordinator.currentDocumentDetection,
           detection.contextKey == identity.contextKey {
            switch detection.outcome {
            case .detected(let langCode, let ratio, _):
                let langLabel = LanguageInputSourceMapper.displayName(forLanguageCode: langCode)
                let pct = Int((ratio * 100.0).rounded())
                return L10n.tr("menu.doc_detected", name, langLabel, pct)
            case .bilingualAmbiguous:
                return L10n.tr("menu.doc_bilingual", name)
            case .insufficientText:
                return L10n.tr("menu.doc_insufficient", name)
            }
        }

        return L10n.tr("menu.doc_active", name)
    }

    @objc private func handleQuit() {
        NSApplication.shared.terminate(nil)
    }
}
