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

        coordinator.$config.map { "\($0.menuBarStyle.rawValue)|\($0.appLanguage.rawValue)" }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateStatusButton() } }
            .store(in: &cancellables)

        coordinator.$isPaused
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateStatusButton() } }
            .store(in: &cancellables)

        coordinator.inputSourceManager.$currentInputSource
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateStatusButton() } }
            .store(in: &cancellables)

        updateStatusButton()
    }

    public func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let current = coordinator.inputSourceManager.currentInputSource
        let badge = current?.shortBadge ?? "LF"
        let fullName = current?.localizedName ?? "SmartLanguage"
        let isPaused = coordinator.isPaused
        let style = coordinator.config.menuBarStyle
        let key = "\(badge)|\(style.rawValue)|\(isPaused)|\(fullName)|\(L10n.resolvedLanguageCode)"
        guard key != lastRenderedKey else { return }
        lastRenderedKey = key

        button.toolTip = L10n.tr(isPaused ? "menu.status_tooltip_paused" : "menu.status_tooltip", fullName)
        switch style {
        case .dynamicBadge:
            statusItem.length = isPaused ? 34 : 28
            button.image = renderBadgeImage(text: badge, isPaused: isPaused)
        case .minimalIcon:
            statusItem.length = NSStatusItem.variableLength
            let image = NSImage(systemSymbolName: isPaused ? "pause.circle" : "globe", accessibilityDescription: "SmartLanguage")?
                .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
            image?.isTemplate = true
            button.image = image
        }
        button.title = ""
        button.imagePosition = .imageOnly
        button.alphaValue = isPaused ? 0.55 : 1.0
    }

    private func renderBadgeImage(text: String, isPaused: Bool) -> NSImage {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let nsText = text as NSString
        let textSize = nsText.size(withAttributes: attrs)
        let pillW = min(24, max(20, ceil(textSize.width) + 7))
        let pillH: CGFloat = 16
        let canvas = NSSize(width: isPaused ? 32 : 26, height: 18)

        let image = NSImage(size: canvas, flipped: false) { rect in
            let startX = (rect.width - (pillW + (isPaused ? 7 : 0))) / 2
            let pillRect = NSRect(x: startX + 0.5, y: (rect.height - pillH) / 2, width: pillW - 1, height: pillH)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4)
            NSColor.black.setStroke()
            path.lineWidth = 1.2
            path.stroke()
            nsText.draw(at: NSPoint(x: pillRect.midX - textSize.width / 2, y: pillRect.midY - textSize.height / 2 + 0.2), withAttributes: attrs)
            if isPaused {
                let px = startX + pillW + 1.5
                let py = (rect.height - 8) / 2
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: px, y: py, width: 2, height: 8), xRadius: 0.5, yRadius: 0.5).fill()
                NSBezierPath(roundedRect: NSRect(x: px + 3.5, y: py, width: 2, height: 8), xRadius: 0.5, yRadius: 0.5).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    public func menuWillOpen(_ menu: NSMenu) {
        coordinator.permissionManager.refreshStatus()
        coordinator.refreshCurrentBrowserURLIfNeeded()
        coordinator.inputSourceManager.refreshCurrentSource()
        coordinator.refreshLaunchAtLoginStatus()
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        if !coordinator.permissionManager.isAccessibilityGranted {
            addActionItem(to: menu, title: L10n.tr("menu.accessibility_needed"), action: #selector(handleRequestAccessibility))
            menu.addItem(.separator())
        }

        if let app = coordinator.frontmostApp {
            let header = NSMenuItem(title: L10n.tr("menu.current_app", app.name), action: nil, keyEquivalent: "")
            header.isEnabled = false
            if let path = app.path {
                let icon = AppIconResolver.icon(path: path, bundleID: app.bundleIdentifier)
                icon.size = NSSize(width: 16, height: 16)
                header.image = icon
            }
            menu.addItem(header)

            let appRuleItem = NSMenuItem(title: L10n.tr("menu.set_rule_for_app", app.name), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let existing = coordinator.appRule(for: app.bundleIdentifier)
            populateStrategySubmenu(sub, currentStrategy: existing?.isEnabled == true ? existing?.strategy : nil, targetKind: .app(app))
            appRuleItem.submenu = sub
            menu.addItem(appRuleItem)
        } else {
            let noApp = NSMenuItem(title: L10n.tr("menu.no_app"), action: nil, keyEquivalent: "")
            noApp.isEnabled = false
            menu.addItem(noApp)
        }

        if coordinator.config.browserRulesEnabled, let domain = coordinator.currentBrowserDomain, !domain.isEmpty {
            let siteItem = NSMenuItem(title: L10n.tr("menu.set_rule_for_site", domain), action: nil, keyEquivalent: "")
            if let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) {
                symbol.size = NSSize(width: 14, height: 14)
                siteItem.image = symbol
            }
            let sub = NSMenu()
            let existing = coordinator.urlRule(forDomain: domain)
            populateStrategySubmenu(sub, currentStrategy: existing?.isEnabled == true ? existing?.strategy : nil, targetKind: .site(domain))
            siteItem.submenu = sub
            menu.addItem(siteItem)
        }

        if let doc = coordinator.currentDocumentIdentity,
           coordinator.config.documentLanguage.perDocumentMemoryEnabled || coordinator.config.documentLanguage.isContentAutoDetectEnabled(for: doc.kind) {
            let docItem = NSMenuItem(title: formatDocumentStatus(for: doc), action: nil, keyEquivalent: "")
            docItem.isEnabled = false
            if let symbol = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil) {
                symbol.size = NSSize(width: 14, height: 14)
                docItem.image = symbol
            }
            menu.addItem(docItem)
            if coordinator.config.documentLanguage.isContentAutoDetectEnabled(for: doc.kind) {
                addActionItem(to: menu, title: L10n.tr("menu.doc_redetect"), action: #selector(handleRedetectDocument))
            }
        }

        menu.addItem(.separator())
        addActionItem(to: menu, title: L10n.tr(coordinator.isPaused ? "menu.resume" : "menu.pause"), action: #selector(handleTogglePause))
        addActionItem(to: menu, title: L10n.tr("menu.launch_at_login"), action: #selector(handleToggleLaunchAtLogin), state: coordinator.launchAtLoginEnabled ? .on : .off)
        addActionItem(to: menu, title: L10n.tr("menu.settings"), action: #selector(handleOpenSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        addActionItem(to: menu, title: L10n.tr("menu.quit"), action: #selector(handleQuit), keyEquivalent: "q")
    }

    private func addActionItem(to menu: NSMenu, title: String, action: Selector, keyEquivalent: String = "", state: NSControl.StateValue = .off) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.state = state
        menu.addItem(item)
    }

    private enum RuleTargetKind { case app(ActiveAppInfo), site(String) }
    private struct RuleMenuPayload { let target: RuleTargetKind; let strategy: RuleStrategy? }

    private func addRuleItem(to submenu: NSMenu, title: String, target: RuleTargetKind, strategy: RuleStrategy?, isSelected: Bool) {
        let item = NSMenuItem(title: title, action: #selector(handleSelectRule(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = RuleMenuPayload(target: target, strategy: strategy)
        if isSelected { item.state = .on }
        submenu.addItem(item)
    }

    private func populateStrategySubmenu(_ submenu: NSMenu, currentStrategy: RuleStrategy?, targetKind: RuleTargetKind) {
        for source in coordinator.inputSourceManager.availableInputSources {
            let selected: Bool = if case .fixed(let id) = currentStrategy { id == source.id } else { false }
            addRuleItem(to: submenu, title: "[\(source.shortBadge)] \(source.localizedName)", target: targetKind, strategy: .fixed(inputSourceID: source.id), isSelected: selected)
        }
        submenu.addItem(.separator())
        addRuleItem(to: submenu, title: L10n.tr("menu.remember_last"), target: targetKind, strategy: .rememberLast, isSelected: currentStrategy == .rememberLast)
        addRuleItem(to: submenu, title: L10n.tr("menu.ignore"), target: targetKind, strategy: .ignore, isSelected: currentStrategy == .ignore)
        if currentStrategy != nil {
            submenu.addItem(.separator())
            addRuleItem(to: submenu, title: L10n.tr("menu.clear_rule"), target: targetKind, strategy: nil, isSelected: false)
        }
    }

    @objc private func handleSelectRule(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? RuleMenuPayload else { return }
        switch payload.target {
        case .app(let app):
            if let s = payload.strategy { coordinator.setAppRule(bundleID: app.bundleIdentifier, appName: app.name, appPath: app.path, strategy: s) }
            else { coordinator.removeAppRule(bundleID: app.bundleIdentifier) }
        case .site(let domain):
            if let s = payload.strategy { coordinator.setSiteRule(domain: domain, strategy: s) }
            else { coordinator.clearSiteRule(domain: domain) }
        }
    }

    @objc private func handleRequestAccessibility() {
        coordinator.permissionManager.requestAccessibilityPrompt()
        coordinator.permissionManager.openAccessibilitySettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.coordinator.reattachMonitorsIfNeeded() }
    }

    @objc private func handleTogglePause() { coordinator.togglePause() }
    @objc private func handleToggleLaunchAtLogin() { coordinator.setLaunchAtLogin(!coordinator.launchAtLoginEnabled) }
    @objc private func handleOpenSettings() { openSettingsAction() }
    @objc private func handleRedetectDocument() { coordinator.redetectCurrentDocumentLanguage() }
    @objc private func handleQuit() { NSApplication.shared.terminate(nil) }

    private func formatDocumentStatus(for identity: DocumentIdentity) -> String {
        let name = identity.displayName.count > 26 ? String(identity.displayName.prefix(25)) + "…" : identity.displayName
        if let memID = coordinator.currentDocumentMemorySourceID() {
            return L10n.tr("menu.doc_remembered", name, coordinator.inputSourceManager.descriptor(for: memID)?.shortBadge ?? memID)
        }
        if coordinator.isCurrentDocumentDetectionInFlight() { return L10n.tr("menu.doc_detecting", name) }
        if let detection = coordinator.currentDocumentDetection, detection.contextKey == identity.contextKey {
            switch detection.outcome {
            case .detected(let code, let ratio, _):
                return L10n.tr("menu.doc_detected", name, LanguageInputSourceMapper.displayName(forLanguageCode: code), Int((ratio * 100.0).rounded()))
            case .bilingualAmbiguous: return L10n.tr("menu.doc_bilingual", name)
            case .insufficientText: return L10n.tr("menu.doc_insufficient", name)
            }
        }
        return L10n.tr("menu.doc_active", name)
    }
}
