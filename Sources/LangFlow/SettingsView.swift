// Main SwiftUI settings window for managing app rules, websites, appearance, and general options.
import AppKit
import LangFlowCore
import SwiftUI
import UniformTypeIdentifiers

private enum SettingsSection: String, CaseIterable, Identifiable {
    case apps
    case websites
    case appearance
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apps: return L10n.tr("tab.apps")
        case .websites: return L10n.tr("tab.websites")
        case .appearance: return L10n.tr("tab.appearance")
        case .general: return L10n.tr("tab.general")
        }
    }

    var systemImage: String {
        switch self {
        case .apps: return "app.badge.fill"
        case .websites: return "globe"
        case .appearance: return "sparkles"
        case .general: return "gearshape.fill"
        }
    }

    var iconColor: Color {
        switch self {
        case .apps: return .blue
        case .websites: return .teal
        case .appearance: return .purple
        case .general: return Color(nsColor: .systemIndigo)
        }
    }
}

public struct SettingsView: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject private var permissionManager: PermissionManager
    @ObservedObject private var inputSourceManager: InputSourceManager
    private let onOpenOnboarding: (() -> Void)?
    @State private var selection: SettingsSection = .apps

    public init(coordinator: SwitchCoordinator, onOpenOnboarding: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.permissionManager = coordinator.permissionManager
        self.inputSourceManager = coordinator.inputSourceManager
        self.onOpenOnboarding = onOpenOnboarding
    }

    public var body: some View {
        ZStack {
            FrostedWindowBackground()
                .ignoresSafeArea()

            HStack(spacing: 0) {
                SettingsSidebar(
                    coordinator: coordinator,
                    permissionManager: permissionManager,
                    inputSourceManager: inputSourceManager,
                    selection: $selection
                )
                .frame(width: 182)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.75)
                    .ignoresSafeArea()

                Group {
                    switch selection {
                    case .apps:
                        AppsSettingsPane(coordinator: coordinator, permissionManager: permissionManager)
                    case .websites:
                        WebsitesSettingsPane(coordinator: coordinator, permissionManager: permissionManager)
                    case .appearance:
                        AppearanceSettingsPane(coordinator: coordinator, inputSourceManager: inputSourceManager)
                    case .general:
                        GeneralSettingsPane(
                            coordinator: coordinator,
                            permissionManager: permissionManager,
                            onOpenOnboarding: onOpenOnboarding
                        )
                    }
                }
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 660, minHeight: 480)
        .onAppear {
            permissionManager.refreshStatus()
        }
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject var permissionManager: PermissionManager
    @ObservedObject var inputSourceManager: InputSourceManager
    @Binding var selection: SettingsSection

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Brand header (leaves room for traffic lights)
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.teal],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 28, height: 28)
                        .shadow(color: Color.accentColor.opacity(0.22), radius: 3, y: 1.5)
                    Image(systemName: "keyboard.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("SmartLanguage")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    if let current = inputSourceManager.currentInputSource {
                        Text("\(current.shortBadge) · \(shortName(current.localizedName))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 38)

            // Navigation items
            VStack(spacing: 3) {
                ForEach(SettingsSection.allCases) { section in
                    SidebarNavRow(
                        section: section,
                        badgeCount: badgeCount(for: section),
                        isSelected: selection == section
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            selection = section
                        }
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Minimal footer
            VStack(spacing: 8) {
                if !permissionManager.isAccessibilityGranted {
                    Button {
                        permissionManager.requestAccessibilityPrompt()
                        permissionManager.openAccessibilitySettings()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            coordinator.reattachMonitorsIfNeeded()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                            Text(L10n.tr("sidebar.status_permission_needed"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.orange.opacity(0.11))
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    coordinator.togglePause()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(coordinator.isPaused ? Color.secondary.opacity(0.55) : Color.green)
                            .frame(width: 6.5, height: 6.5)
                        Text(coordinator.isPaused ? L10n.tr("sidebar.status_paused") : L10n.tr("sidebar.status_ready"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: coordinator.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    )
                }
                .buttonStyle(.plain)
                .help(coordinator.isPaused ? L10n.tr("menu.resume") : L10n.tr("menu.pause"))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .background(
            VisualEffectMaterialView(material: .sidebar, blendingMode: .behindWindow, state: .active)
                .overlay(Color.black.opacity(0.06))
                .ignoresSafeArea()
        )
    }

    private func badgeCount(for section: SettingsSection) -> Int? {
        switch section {
        case .apps:
            return coordinator.config.appRules.isEmpty ? nil : coordinator.config.appRules.count
        case .websites:
            return coordinator.config.urlRules.isEmpty ? nil : coordinator.config.urlRules.count
        case .appearance, .general:
            return nil
        }
    }

    private func shortName(_ name: String) -> String {
        if let dash = name.range(of: " - ") {
            return String(name[..<dash.lowerBound])
        }
        return name
    }
}

private struct SidebarNavRow: View {
    let section: SettingsSection
    let badgeCount: Int?
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8.5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(isSelected ? section.iconColor : section.iconColor.opacity(0.82))
                        .frame(width: 21, height: 21)
                    Image(systemName: section.systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Text(section.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)

                Spacer()

                if let count = badgeCount {
                    Text("\(count)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                        )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.white.opacity(0.14)
                            : (isHovered ? Color.white.opacity(0.06) : .clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(
                                isSelected ? Color.white.opacity(0.20) : .clear,
                                lineWidth: 0.75
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Apps Pane

private struct AppsSettingsPane: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject var permissionManager: PermissionManager
    @State private var searchText = ""

    private var filteredRules: [AppRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return coordinator.config.appRules }
        return coordinator.config.appRules.filter {
            $0.appName.localizedCaseInsensitiveContains(query)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text(L10n.tr("tab.apps"))
                    .font(.system(size: 19, weight: .semibold))

                Spacer()

                HStack(spacing: 8) {
                    Menu {
                        let apps = coordinator.runningRegularApps()
                        if apps.isEmpty {
                            Text(L10n.tr("apps.no_running_apps"))
                        } else {
                            ForEach(apps, id: \.bundleIdentifier) { app in
                                Button(app.name) {
                                    let defaultID = coordinator.inputSourceManager.currentInputSource?.id
                                        ?? coordinator.inputSourceManager.availableInputSources.first?.id
                                        ?? "com.apple.keylayout.ABC"
                                    coordinator.setAppRule(
                                        bundleID: app.bundleIdentifier,
                                        appName: app.name,
                                        appPath: app.path,
                                        strategy: .fixed(inputSourceID: defaultID)
                                    )
                                }
                            }
                        }
                    } label: {
                        Label(L10n.tr("apps.running_apps"), systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                    .fixedSize()

                    Button {
                        chooseAppFromPanel()
                    } label: {
                        Label(L10n.tr("apps.choose_app"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if !permissionManager.isAccessibilityGranted {
                AccessibilityWarningBanner(permissionManager: permissionManager) {
                    coordinator.reattachMonitorsIfNeeded()
                }
            }

            if !coordinator.config.appRules.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField(L10n.tr("apps.search_placeholder"), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.ultraThinMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
                )
            }

            if filteredRules.isEmpty {
                EmptyStateCard(
                    systemImage: "keyboard",
                    title: L10n.tr("apps.empty_title"),
                    description: L10n.tr("apps.empty_desc")
                )
            } else {
                SettingsCard(padding: 0) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredRules.enumerated()), id: \.element.id) { index, rule in
                                AppRuleRow(
                                    rule: rule,
                                    availableSources: coordinator.inputSourceManager.availableInputSources,
                                    onToggle: { coordinator.toggleAppRule(bundleID: rule.bundleIdentifier) },
                                    onUpdateStrategy: { newStrategy in
                                        coordinator.setAppRule(
                                            bundleID: rule.bundleIdentifier,
                                            appName: rule.appName,
                                            appPath: rule.appPath,
                                            strategy: newStrategy
                                        )
                                    },
                                    onDelete: { coordinator.removeAppRule(bundleID: rule.bundleIdentifier) }
                                )
                                if index < filteredRules.count - 1 {
                                    InsetDivider(leading: 54)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 18)
    }

    private func chooseAppFromPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url) {
            guard let bundleID = bundle.bundleIdentifier else { return }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let defaultID = coordinator.inputSourceManager.currentInputSource?.id
                ?? coordinator.inputSourceManager.availableInputSources.first?.id
                ?? "com.apple.keylayout.ABC"
            coordinator.setAppRule(
                bundleID: bundleID,
                appName: name,
                appPath: url.path,
                strategy: .fixed(inputSourceID: defaultID)
            )
        }
    }
}

private struct AppRuleRow: View {
    let rule: AppRule
    let availableSources: [InputSourceDescriptor]
    let onToggle: () -> Void
    let onUpdateStrategy: (RuleStrategy) -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var appIcon: NSImage {
        if let path = rule.appPath, FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: appIcon)
                .resizable()
                .frame(width: 28, height: 28)

            Text(rule.appName)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .help(rule.bundleIdentifier)

            Spacer(minLength: 8)

            ModernStrategyControls(
                strategy: rule.strategy,
                availableSources: availableSources,
                onChange: onUpdateStrategy
            )

            Toggle("", isOn: Binding(get: { rule.isEnabled }, set: { _ in onToggle() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
                    .foregroundStyle(isHovered ? Color.red.opacity(0.85) : .secondary.opacity(0.35))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("apps.delete"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(isHovered ? Color.primary.opacity(0.025) : .clear)
        .opacity(rule.isEnabled ? 1.0 : 0.5)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Websites Pane

private struct WebsitesSettingsPane: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject var permissionManager: PermissionManager
    @State private var newPattern = ""
    @State private var newMatchMode: URLMatchMode = .domain
    @State private var newStrategy: RuleStrategy = .rememberLast
    @State private var initializedStrategy = false
    @State private var browserTestResults: [String: (ok: Bool, text: String)] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text(L10n.tr("tab.websites"))
                    .font(.system(size: 19, weight: .semibold))

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator.config.browserRulesEnabled },
                        set: { coordinator.setBrowserRulesEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if !permissionManager.isAccessibilityGranted {
                AccessibilityWarningBanner(permissionManager: permissionManager) {
                    coordinator.reattachMonitorsIfNeeded()
                }
            }

            // Quick-add bar
            SettingsCard(padding: 11) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("", selection: $newMatchMode) {
                            ForEach(URLMatchMode.allCases, id: \.self) { mode in
                                Text(modeLabel(mode)).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 78)

                        TextField(L10n.tr("websites.pattern_placeholder"), text: $newPattern)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit { addRuleIfValid() }

                        Button(L10n.tr("websites.add_rule")) {
                            addRuleIfValid()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack {
                        Spacer()
                        ModernStrategyControls(
                            strategy: newStrategy,
                            availableSources: coordinator.inputSourceManager.availableInputSources,
                            onChange: { newStrategy = $0 }
                        )
                    }
                }
            }

            if coordinator.config.urlRules.isEmpty {
                EmptyStateCard(
                    systemImage: "globe",
                    title: L10n.tr("websites.empty_title"),
                    description: L10n.tr("websites.empty_desc")
                )
            } else {
                SettingsCard(padding: 0) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(coordinator.config.urlRules.enumerated()), id: \.element.id) { index, rule in
                                URLRuleRow(
                                    rule: rule,
                                    availableSources: coordinator.inputSourceManager.availableInputSources,
                                    onUpdate: { coordinator.updateURLRule($0) },
                                    onDelete: { coordinator.removeURLRule(id: rule.id) }
                                )
                                if index < coordinator.config.urlRules.count - 1 {
                                    InsetDivider(leading: 14)
                                }
                            }
                        }
                    }
                }
            }

            // Compact browser connectivity strip
            let installedBrowsers = permissionManager.installedSupportedBrowsers()
            if !installedBrowsers.isEmpty {
                HStack(spacing: 8) {
                    Text(L10n.tr("websites.browsers_title"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    Spacer()

                    ForEach(installedBrowsers) { browser in
                        let status = browserTestResults[browser.bundleIdentifier]
                        Button {
                            testBrowser(browser)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(statusColor(for: status))
                                    .frame(width: 6, height: 6)
                                Text(browser.displayName)
                                    .font(.system(size: 11, weight: .medium))
                                if let status {
                                    Text(status.text)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.05))
                            )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("websites.test_browser", browser.displayName))
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 18)
        .onAppear {
            permissionManager.refreshStatus()
            if !initializedStrategy {
                if let firstID = coordinator.inputSourceManager.availableInputSources.first?.id {
                    newStrategy = .fixed(inputSourceID: firstID)
                }
                initializedStrategy = true
            }
        }
    }

    private func addRuleIfValid() {
        let trimmed = newPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.addURLRule(pattern: trimmed, matchMode: newMatchMode, strategy: newStrategy)
        newPattern = ""
    }

    private func statusColor(for status: (ok: Bool, text: String)?) -> Color {
        guard let status else { return .secondary.opacity(0.4) }
        return status.ok ? .green : .orange
    }

    private func testBrowser(_ browser: SupportedBrowser) {
        Task {
            let result = await coordinator.browserMonitor.fetchCurrentURLNow(for: browser)
            switch result {
            case .success(let url):
                if url.isEmpty {
                    browserTestResults[browser.bundleIdentifier] = (true, L10n.tr("websites.test_no_tab"))
                } else {
                    browserTestResults[browser.bundleIdentifier] = (true, L10n.tr("websites.test_ok"))
                }
            case .failure:
                browserTestResults[browser.bundleIdentifier] = (false, L10n.tr("websites.test_failed"))
            }
        }
    }

    private func modeLabel(_ mode: URLMatchMode) -> String {
        switch mode {
        case .domain: return L10n.tr("url_mode.domain")
        case .prefix: return L10n.tr("url_mode.prefix")
        case .contains: return L10n.tr("url_mode.contains")
        }
    }
}

private struct URLRuleRow: View {
    let rule: URLRule
    let availableSources: [InputSourceDescriptor]
    let onUpdate: (URLRule) -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var modeTint: Color {
        switch rule.matchMode {
        case .domain: return .teal
        case .prefix: return .blue
        case .contains: return .purple
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(modeBadge(rule.matchMode))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(modeTint)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(modeTint.opacity(0.12))
                )

            Text(rule.pattern)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)

            Spacer(minLength: 8)

            ModernStrategyControls(
                strategy: rule.strategy,
                availableSources: availableSources,
                onChange: { newStrategy in
                    var copy = rule
                    copy.strategy = newStrategy
                    onUpdate(copy)
                }
            )

            Toggle(
                "",
                isOn: Binding(
                    get: { rule.isEnabled },
                    set: { value in
                        var copy = rule
                        copy.isEnabled = value
                        onUpdate(copy)
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)

            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
                    .foregroundStyle(isHovered ? Color.red.opacity(0.85) : .secondary.opacity(0.35))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(isHovered ? Color.primary.opacity(0.025) : .clear)
        .opacity(rule.isEnabled ? 1.0 : 0.5)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private func modeBadge(_ mode: URLMatchMode) -> String {
        switch mode {
        case .domain: return L10n.tr("url_mode.domain")
        case .prefix: return L10n.tr("url_mode.prefix")
        case .contains: return L10n.tr("url_mode.contains")
        }
    }
}

// MARK: - Appearance Pane

private struct AppearanceSettingsPane: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject var inputSourceManager: InputSourceManager

    private var notch: NotchHUDSettings {
        coordinator.config.notchHUD
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.tr("tab.appearance"))
                    .font(.system(size: 19, weight: .semibold))

                // Interactive Notch Live Preview
                NotchLivePreviewCard(
                    settings: notch,
                    descriptor: inputSourceManager.currentInputSource ?? inputSourceManager.availableInputSources.first,
                    availableSources: inputSourceManager.availableInputSources
                ) {
                    coordinator.triggerNotchPeek()
                }

                // Group 1: Notch HUD
                SettingsGroup(title: L10n.tr("appearance.notch_section")) {
                    SettingsToggleRow(
                        title: L10n.tr("general.notch_hud_toggle"),
                        subtitle: L10n.tr("general.notch_hud_desc"),
                        isOn: Binding(
                            get: { notch.isEnabled },
                            set: { enabled in
                                var copy = notch
                                copy.isEnabled = enabled
                                coordinator.updateNotchHUDSettings(copy, preview: enabled)
                            }
                        )
                    )

                    if notch.isEnabled {
                        InsetDivider()

                        // Equal-height visual schematic style selector
                        VStack(alignment: .leading, spacing: 9) {
                            Text(L10n.tr("general.notch_style_label"))
                                .font(.system(size: 13))
                            HStack(spacing: 8) {
                                ForEach(NotchHUDStyle.allCases, id: \.self) { style in
                                    NotchStyleOptionChip(
                                        style: style,
                                        isSelected: notch.style == style
                                    ) {
                                        var copy = notch
                                        copy.style = style
                                        coordinator.updateNotchHUDSettings(copy, preview: true)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)

                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.notch_mode_label")) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { notch.isPersistent },
                                    set: { persistent in
                                        var copy = notch
                                        copy.isPersistent = persistent
                                        coordinator.updateNotchHUDSettings(copy, preview: false)
                                    }
                                )
                            ) {
                                Text(L10n.tr("general.notch_mode_switch")).tag(false)
                                Text(L10n.tr("general.notch_mode_persistent")).tag(true)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 196)
                        }

                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.notch_size_label")) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { notch.size },
                                    set: { size in
                                        var copy = notch
                                        copy.size = size
                                        coordinator.updateNotchHUDSettings(copy, preview: true)
                                    }
                                )
                            ) {
                                Text(L10n.tr("general.notch_size_compact")).tag(NotchIndicatorSize.compact)
                                Text(L10n.tr("general.notch_size_standard")).tag(NotchIndicatorSize.standard)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 196)
                        }

                        if notch.style == .classicWings {
                            InsetDivider()

                            SettingsControlRow(title: L10n.tr("general.notch_side_label")) {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { notch.side },
                                        set: { side in
                                            var copy = notch
                                            copy.side = side
                                            coordinator.updateNotchHUDSettings(copy, preview: true)
                                        }
                                    )
                                ) {
                                    Text(L10n.tr("general.notch_side_left")).tag(NotchDisplaySide.left)
                                    Text(L10n.tr("general.notch_side_both")).tag(NotchDisplaySide.both)
                                    Text(L10n.tr("general.notch_side_right")).tag(NotchDisplaySide.right)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 196)
                            }
                        }

                        if !inputSourceManager.availableInputSources.isEmpty {
                            InsetDivider()

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(L10n.tr("general.notch_colors_title"))
                                        .font(.system(size: 13))
                                    Spacer()
                                    if !notch.customSourceColors.isEmpty {
                                        Button(L10n.tr("general.notch_colors_reset")) {
                                            var copy = notch
                                            copy.customSourceColors = [:]
                                            coordinator.updateNotchHUDSettings(copy, preview: true)
                                        }
                                        .font(.system(size: 11.5))
                                        .buttonStyle(.plain)
                                        .foregroundStyle(Color.accentColor)
                                    }
                                }

                                VStack(spacing: 6) {
                                    ForEach(inputSourceManager.availableInputSources) { source in
                                        NotchSourceColorRow(
                                            source: source,
                                            hexColor: NotchColorPalette.resolvedHex(
                                                for: source,
                                                customColors: notch.customSourceColors
                                            ),
                                            isCustomized: notch.customSourceColors[source.id] != nil,
                                            onChangeHex: { newHex in
                                                var copy = notch
                                                copy.customSourceColors[source.id] = newHex
                                                coordinator.updateNotchHUDSettings(copy, preview: false)
                                                coordinator.notchHUDController.show(descriptor: source, settings: copy)
                                            },
                                            onReset: {
                                                var copy = notch
                                                copy.customSourceColors.removeValue(forKey: source.id)
                                                coordinator.updateNotchHUDSettings(copy, preview: false)
                                                coordinator.notchHUDController.show(descriptor: source, settings: copy)
                                            }
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                }

                // Group 2: Menu Bar
                SettingsGroup(title: L10n.tr("appearance.menubar_section")) {
                    HStack(spacing: 10) {
                        MenuBarStylePreviewCard(
                            style: .dynamicBadge,
                            sampleBadge: inputSourceManager.currentInputSource?.shortBadge ?? "EN",
                            title: L10n.tr("general.menubar_dynamic_title"),
                            description: L10n.tr("general.menubar_dynamic_desc"),
                            isSelected: coordinator.config.menuBarStyle == .dynamicBadge
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                coordinator.setMenuBarStyle(.dynamicBadge)
                            }
                        }

                        MenuBarStylePreviewCard(
                            style: .minimalIcon,
                            sampleBadge: inputSourceManager.currentInputSource?.shortBadge ?? "EN",
                            title: L10n.tr("general.menubar_icon_title"),
                            description: L10n.tr("general.menubar_icon_desc"),
                            isSelected: coordinator.config.menuBarStyle == .minimalIcon
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                coordinator.setMenuBarStyle(.minimalIcon)
                            }
                        }
                    }
                    .padding(12)

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.hide_native_menubar_toggle"),
                        subtitle: L10n.tr("general.hide_native_menubar_desc"),
                        isOn: Binding(
                            get: { coordinator.isNativeMenuBarIndicatorHidden },
                            set: { coordinator.setHideNativeMenuBarInputIndicator($0) }
                        )
                    )
                    .help(L10n.tr("general.menubar_drag_hint"))

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.hide_cursor_bubble_toggle"),
                        subtitle: L10n.tr("general.hide_cursor_bubble_desc"),
                        isOn: Binding(
                            get: { coordinator.config.hideSystemCursorIndicator && coordinator.config.notchHUD.isEnabled },
                            set: { coordinator.setHideSystemCursorIndicator($0) }
                        )
                    )
                }

                // Group 3: Extras (Peek Shortcut & Floating Corner Badge)
                SettingsGroup(title: L10n.tr("appearance.extras_section")) {
                    SettingsToggleRow(
                        title: L10n.tr("general.peek_shortcut_toggle"),
                        subtitle: L10n.tr("general.peek_shortcut_desc"),
                        isOn: Binding(
                            get: { coordinator.config.peekShortcut.isEnabled },
                            set: { enabled in
                                var copy = coordinator.config.peekShortcut
                                copy.isEnabled = enabled
                                coordinator.updatePeekShortcutSettings(copy)
                            }
                        )
                    )

                    if coordinator.config.peekShortcut.isEnabled {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.peek_shortcut_key_label")) {
                            HStack(spacing: 6) {
                                ShortcutRecorderButton(
                                    settings: coordinator.config.peekShortcut,
                                    onRecordingChanged: { recording in
                                        coordinator.setShortcutRecordingActive(recording)
                                    },
                                    onUpdate: { updated in
                                        coordinator.updatePeekShortcutSettings(updated)
                                    }
                                )
                                Button(L10n.tr("general.peek_shortcut_reset")) {
                                    var copy = coordinator.config.peekShortcut
                                    copy.keyCode = PeekShortcutSettings.defaultKeyCode
                                    copy.modifiers = PeekShortcutSettings.defaultModifiers
                                    coordinator.updatePeekShortcutSettings(copy)
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.floating_indicator_toggle"),
                        subtitle: L10n.tr("general.floating_indicator_desc"),
                        isOn: Binding(
                            get: { coordinator.config.floatingIndicator.isEnabled },
                            set: { enabled in
                                var copy = coordinator.config.floatingIndicator
                                copy.isEnabled = enabled
                                coordinator.updateFloatingIndicatorSettings(copy)
                            }
                        )
                    )

                    if coordinator.config.floatingIndicator.isEnabled {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.floating_corner_label")) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { coordinator.config.floatingIndicator.corner },
                                    set: { corner in
                                        var copy = coordinator.config.floatingIndicator
                                        copy.corner = corner
                                        coordinator.updateFloatingIndicatorSettings(copy)
                                    }
                                )
                            ) {
                                Text(L10n.tr("general.floating_corner_top_right")).tag(FloatingIndicatorCorner.topRight)
                                Text(L10n.tr("general.floating_corner_top_left")).tag(FloatingIndicatorCorner.topLeft)
                                Text(L10n.tr("general.floating_corner_bottom_right")).tag(FloatingIndicatorCorner.bottomRight)
                                Text(L10n.tr("general.floating_corner_bottom_left")).tag(FloatingIndicatorCorner.bottomLeft)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 220)
                        }

                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.floating_opacity_label")) {
                            HStack(spacing: 8) {
                                Slider(
                                    value: Binding(
                                        get: { coordinator.config.floatingIndicator.opacity },
                                        set: { value in
                                            var copy = coordinator.config.floatingIndicator
                                            copy.opacity = value
                                            coordinator.updateFloatingIndicatorSettings(copy)
                                        }
                                    ),
                                    in: 0.4...1.0,
                                    step: 0.05
                                )
                                .frame(width: 140)
                                Text("\(Int((coordinator.config.floatingIndicator.opacity * 100).rounded()))%")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 22)
        }
        .onAppear {
            coordinator.refreshNativeMenuBarIndicatorStatus()
            coordinator.inputSourceManager.reloadAvailableSources()
        }
    }
}

// MARK: - Notch Style Selector Chip

struct NotchStyleOptionChip: View {
    let style: NotchHUDStyle
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    private var label: String {
        switch style {
        case .classicWings: return L10n.tr("general.notch_style_classic")
        case .dynamicDrop: return L10n.tr("general.notch_style_drop")
        case .morphSwitcher: return L10n.tr("general.notch_style_morph")
        case .minimalPulse: return L10n.tr("general.notch_style_minimal")
        case .frostedGlass: return L10n.tr("general.notch_style_frosted")
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                NotchStyleMiniSchematic(style: style, isSelected: isSelected)
                    .frame(width: 52, height: 28)

                Text(label)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.82))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 68)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(0.12)
                            : (isHovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(
                                isSelected ? Color.accentColor.opacity(0.68) : Color.primary.opacity(0.08),
                                lineWidth: isSelected ? 1.25 : 0.7
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct NotchStyleMiniSchematic: View {
    let style: NotchHUDStyle
    let isSelected: Bool

    private var accent: Color {
        isSelected ? Color.accentColor : Color.primary.opacity(0.42)
    }

    private var notchBlack: Color {
        Color.black.opacity(0.92)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Mini screen backdrop
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.primary.opacity(isSelected ? 0.08 : 0.06),
                            Color.primary.opacity(isSelected ? 0.04 : 0.025)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

            switch style {
            case .classicWings:
                // Flush symmetrical bilateral wings
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(accent)
                        .frame(width: 6, height: 3)
                        .padding(.leading, 4)
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 7, height: 2.2)
                        .padding(.trailing, 4)
                }
                .frame(width: 42, height: 10)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 3.5,
                        bottomTrailingRadius: 3.5,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(notchBlack)
                )

            case .dynamicDrop:
                // Tall rounded Dynamic Island card with tile + text bars
                HStack(spacing: 3.5) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(accent)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Capsule()
                            .fill(Color.white.opacity(0.75))
                            .frame(width: 14, height: 2)
                        Capsule()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: 9, height: 1.5)
                    }
                    HStack(spacing: 1.2) {
                        Capsule().fill(accent.opacity(0.8)).frame(width: 1.5, height: 3.5)
                        Capsule().fill(accent).frame(width: 1.5, height: 6.5)
                        Capsule().fill(accent.opacity(0.8)).frame(width: 1.5, height: 4.5)
                    }
                }
                .padding(.top, 3)
                .frame(width: 40, height: 20)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 6,
                        bottomTrailingRadius: 6,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(notchBlack)
                )

            case .morphSwitcher:
                // Notch with recessed dual-state sliding track
                VStack(spacing: 0) {
                    Spacer(minLength: 6)
                    HStack(spacing: 2) {
                        Circle()
                            .fill(Color.white.opacity(0.30))
                            .frame(width: 4, height: 4)
                            .frame(maxWidth: .infinity)
                        Capsule()
                            .fill(accent)
                            .frame(width: 13, height: 6)
                    }
                    .padding(.horizontal, 1.5)
                    .frame(width: 28, height: 8.5)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                    )
                    Spacer(minLength: 2.5)
                }
                .frame(width: 34, height: 19)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 5.5,
                        bottomTrailingRadius: 5.5,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(notchBlack)
                )

            case .minimalPulse:
                // Narrow zero-wing notch with glowing bottom U-edge
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Capsule()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: 11, height: 2)
                        .padding(.bottom, 3)
                }
                .frame(width: 24, height: 15)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 4.5,
                        bottomTrailingRadius: 4.5,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(notchBlack)
                )
                .overlay {
                    OpenBottomNotchEdgeShape(bottomRadius: 4.5, sideHeight: 5.5)
                        .stroke(accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .shadow(color: accent.opacity(0.65), radius: 2, y: 1)
                }

            case .frostedGlass:
                // Small black notch + floating translucent pill beneath
                VStack(spacing: 3.5) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 2.5,
                        bottomTrailingRadius: 2.5,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(notchBlack)
                    .frame(width: 18, height: 5.5)

                    HStack(spacing: 3) {
                        Capsule()
                            .fill(accent)
                            .frame(width: 8, height: 4.5)
                        Capsule()
                            .fill(Color.primary.opacity(0.45))
                            .frame(width: 12, height: 2.2)
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 10)
                    .background(
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(
                                Capsule()
                                    .stroke(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.65), Color.white.opacity(0.12)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ),
                                        lineWidth: 0.7
                                    )
                            )
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 2, y: 1)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

struct OpenBottomNotchEdgeShape: Shape {
    let bottomRadius: CGFloat
    let sideHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(bottomRadius, rect.width / 2, rect.height)
        let inset: CGFloat = 0.8
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let maxY = rect.maxY - inset
        let startY = max(rect.minY + 1, maxY - max(sideHeight, r))

        path.move(to: CGPoint(x: minX, y: startY))
        path.addLine(to: CGPoint(x: minX, y: maxY - r))
        path.addQuadCurve(to: CGPoint(x: minX + r, y: maxY), control: CGPoint(x: minX, y: maxY))
        path.addLine(to: CGPoint(x: maxX - r, y: maxY))
        path.addQuadCurve(to: CGPoint(x: maxX, y: maxY - r), control: CGPoint(x: maxX, y: maxY))
        path.addLine(to: CGPoint(x: maxX, y: startY))
        return path
    }
}

// MARK: - Live Notch Preview

struct NotchLivePreviewCard: View {
    let settings: NotchHUDSettings
    let descriptor: InputSourceDescriptor?
    let availableSources: [InputSourceDescriptor]
    let onPreviewTap: () -> Void

    @State private var isHovered = false

    private var accentColor: Color {
        guard let descriptor else { return Color(red: 1.0, green: 0.62, blue: 0.04) }
        let hex = NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors)
        guard let c = NotchColorPalette.rgbComponents(fromHex: hex) else { return .cyan }
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    private var secondaryColor: Color {
        guard let descriptor else { return Color(red: 1.0, green: 0.37, blue: 0.23) }
        let hex = NotchColorPalette.secondaryHex(for: descriptor, customColors: settings.customSourceColors)
        guard let c = NotchColorPalette.rgbComponents(fromHex: hex) else { return .blue }
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    private var badgeText: String {
        descriptor?.shortBadge ?? "EN"
    }

    private var previousBadgeText: String {
        if let alternate = availableSources.first(where: { $0.shortBadge != badgeText }) {
            return alternate.shortBadge
        }
        if badgeText == "EN" || badgeText == "A" {
            switch L10n.resolvedLanguageCode {
            case "zh-Hans": return "\u{4E2D}"
            case "zh-Hant": return "\u{7E41}"
            case "ja": return "\u{3042}"
            case "ko": return "\u{D55C}"
            case "fr": return "FR"
            case "de": return "DE"
            case "es": return "ES"
            case "it": return "IT"
            case "pt": return "PT"
            case "ru": return "RU"
            default: return "A"
            }
        }
        return "EN"
    }

    private var displayName: String {
        let raw = descriptor?.localizedName ?? "ABC"
        if let dash = raw.range(of: " - ") {
            return String(raw[..<dash.lowerBound])
        }
        return raw
    }

    var body: some View {
        Button(action: onPreviewTap) {
            ZStack(alignment: .top) {
                // Simulated sleek macOS wallpaper
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.12, green: 0.15, blue: 0.24),
                                Color(red: 0.18, green: 0.20, blue: 0.32),
                                Color(red: 0.14, green: 0.17, blue: 0.26)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 104)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(isHovered ? 0.22 : 0.10), lineWidth: 0.8)
                    )

                // Subtle simulated menu bar strip with faint left/right system indicators
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "apple.logo")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Finder")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("File")
                            .font(.system(size: 9.5))
                            .opacity(0.75)
                    }
                    Spacer()
                    HStack(spacing: 7) {
                        Image(systemName: "wifi")
                            .font(.system(size: 8.5))
                        Text("12:30")
                            .font(.system(size: 9.0, weight: .medium))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(Color.white.opacity(0.42))
                .padding(.horizontal, 14)
                .frame(height: 24)
                .background(Color.black.opacity(0.16))
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 12,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 12,
                        style: .continuous
                    )
                )

                // Top notch preview matching NotchHUDController 1:1
                if !settings.isEnabled {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 8,
                        bottomTrailingRadius: 8,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.black)
                    .frame(width: 96, height: 24)
                } else {
                    switch settings.style {
                    case .classicWings:
                        classicWingsPreview
                    case .dynamicDrop:
                        dynamicDropPreview
                    case .morphSwitcher:
                        morphSwitcherPreview
                    case .minimalPulse:
                        edgeBladePreview
                    case .frostedGlass:
                        frostedGlassPreview
                    }
                }

                // Bottom hint
                VStack {
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 10.5))
                        Text(L10n.tr("appearance.preview_hint"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(isHovered ? 0.92 : 0.60))
                    .padding(.bottom, 9)
                }
            }
            .frame(height: 104)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: settings)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private var classicWingsPreview: some View {
        let isCompact = (settings.size == .compact)
        let wingWidth: CGFloat = {
            switch settings.side {
            case .both: return isCompact ? 42 : 70
            case .left, .right: return isCompact ? 44 : 104
            }
        }()

        return HStack(spacing: 0) {
            if settings.side == .left || settings.side == .both {
                if settings.side == .left && !isCompact {
                    HStack(spacing: 6) {
                        Text(badgeText)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(accentColor)
                        Text(displayName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.80))
                            .lineLimit(1)
                    }
                    .frame(width: wingWidth, height: 24)
                } else {
                    Text(badgeText)
                        .font(.system(size: isCompact ? 11 : 12, weight: .bold))
                        .foregroundStyle(accentColor)
                        .frame(width: wingWidth, height: 24)
                }
            }

            Rectangle()
                .fill(Color.black)
                .frame(width: 96, height: 24)

            if settings.side == .right || settings.side == .both {
                if settings.side == .both && isCompact {
                    Capsule()
                        .fill(LinearGradient(colors: [accentColor, secondaryColor], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 18, height: 3.5)
                        .shadow(color: accentColor.opacity(0.65), radius: 2.5)
                        .frame(width: wingWidth, height: 24)
                } else if settings.side == .both {
                    Text(displayName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                        .frame(width: wingWidth, height: 24)
                } else if isCompact {
                    Text(badgeText)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(accentColor)
                        .frame(width: wingWidth, height: 24)
                } else {
                    HStack(spacing: 6) {
                        Text(badgeText)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(accentColor)
                        Text(displayName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.80))
                            .lineLimit(1)
                    }
                    .frame(width: wingWidth, height: 24)
                }
            }
        }
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 8.5,
                bottomTrailingRadius: 8.5,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(Color.black)
        )
    }

    private var dynamicDropPreview: some View {
        let isCompact = (settings.size == .compact)
        return VStack(spacing: 0) {
            Spacer().frame(height: 22)
            HStack(spacing: isCompact ? 9 : 11) {
                RoundedRectangle(cornerRadius: isCompact ? 7 : 8.5, style: .continuous)
                    .fill(LinearGradient(colors: [accentColor, secondaryColor], startPoint: .bottomLeading, endPoint: .topTrailing))
                    .frame(width: isCompact ? 24 : 30, height: isCompact ? 24 : 30)
                    .overlay(
                        Text(badgeText)
                            .font(.system(size: isCompact ? 11.5 : 13.5, weight: .bold))
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(displayName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                    if !isCompact {
                        Text("\(previousBadgeText) → \(badgeText)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 2.2) {
                    Capsule().fill(accentColor.opacity(0.75)).frame(width: 2.3, height: 5.5)
                    Capsule().fill(accentColor).frame(width: 2.3, height: 11)
                    Capsule().fill(accentColor.opacity(0.75)).frame(width: 2.3, height: 7.5)
                }
            }
            .padding(.horizontal, 13)
            .padding(.bottom, 8)
        }
        .frame(width: isCompact ? 174 : 216, height: isCompact ? 56 : 66)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 16,
                bottomTrailingRadius: 16,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(Color.black)
        )
    }

    private var morphSwitcherPreview: some View {
        let isCompact = (settings.size == .compact)
        let trackW: CGFloat = isCompact ? 104 : 132
        let trackH: CGFloat = isCompact ? 21 : 25

        return VStack(spacing: 0) {
            Spacer().frame(height: 22)
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.08))
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))

                HStack(spacing: 0) {
                    Text(previousBadgeText)
                        .font(.system(size: isCompact ? 10 : 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.44))
                        .frame(maxWidth: .infinity)

                    Text(badgeText)
                        .font(.system(size: isCompact ? 10.5 : 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            Capsule()
                                .fill(LinearGradient(colors: [accentColor, secondaryColor], startPoint: .leading, endPoint: .trailing))
                                .shadow(color: accentColor.opacity(0.55), radius: 4)
                        )
                }
                .padding(2)
            }
            .frame(width: trackW, height: trackH)
            .padding(.bottom, 6)
        }
        .frame(width: isCompact ? 148 : 182, height: isCompact ? 52 : 58)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 14,
                bottomTrailingRadius: 14,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(Color.black)
        )
    }

    private var edgeBladePreview: some View {
        let isCompact = (settings.size == .compact)
        let notchShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 11,
            bottomTrailingRadius: 11,
            topTrailingRadius: 0,
            style: .continuous
        )

        return VStack(spacing: 0) {
            Spacer().frame(height: 21)
            if isCompact {
                Text(badgeText)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.bottom, 5)
            } else {
                HStack(spacing: 3) {
                    Text(badgeText)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(accentColor)
                    Text("·")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                    Text(displayName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
        }
        .frame(width: 118, height: isCompact ? 40 : 45)
        .background(notchShape.fill(Color.black))
        .overlay {
            OpenBottomNotchEdgeShape(bottomRadius: 11, sideHeight: isCompact ? 14 : 18)
                .stroke(
                    LinearGradient(
                        colors: [.clear, secondaryColor, accentColor, .white.opacity(0.88), accentColor, secondaryColor, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: isCompact ? 1.8 : 2.1, lineCap: .round, lineJoin: .round)
                )
                .shadow(color: accentColor.opacity(0.72), radius: 4, y: 1.5)
        }
    }

    private var frostedGlassPreview: some View {
        let isCompact = (settings.size == .compact)
        return VStack(spacing: 7) {
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 7,
                bottomTrailingRadius: 7,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(Color.black)
            .frame(width: 96, height: 22)

            Group {
                if isCompact {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 7, height: 7)
                        Text(badgeText)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                } else {
                    HStack(spacing: 8) {
                        Text(badgeText)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background(
                                Capsule()
                                    .fill(LinearGradient(colors: [accentColor, secondaryColor], startPoint: .leading, endPoint: .trailing))
                            )
                        Text(displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, 13)
                    .frame(height: 32)
                }
            }
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.50), .white.opacity(0.14)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                    )
            )
            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
        }
    }
}

// MARK: - General Pane

private struct GeneralSettingsPane: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject var permissionManager: PermissionManager
    var onOpenOnboarding: (() -> Void)? = nil
    @State private var showAdvanced = false
    @State private var diagnosticMessage: String?
    @State private var deepCursorMessage: String?
    @State private var isUpdatingDeepCursor = false

    private var docSettings: DocumentLanguageSettings {
        coordinator.config.documentLanguage
    }

    private var groupedLanguages: [(languageCode: String, sources: [InputSourceDescriptor])] {
        LanguageInputSourceMapper.groupedSourcesByLanguage(coordinator.inputSourceManager.availableInputSources)
            .filter { $0.sources.count >= 2 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.tr("tab.general"))
                    .font(.system(size: 19, weight: .semibold))

                // Group 1: Startup & Permissions
                SettingsGroup(title: L10n.tr("general.startup_perm_title")) {
                    SettingsToggleRow(
                        title: L10n.tr("general.launch_at_login"),
                        subtitle: coordinator.launchAtLoginError,
                        isOn: Binding(
                            get: { coordinator.launchAtLoginEnabled },
                            set: { coordinator.setLaunchAtLogin($0) }
                        )
                    )
                    .help(L10n.tr("general.launch_at_login_note"))

                    InsetDivider()

                    SettingsControlRow(
                        title: L10n.tr("general.language_label"),
                        subtitle: coordinator.config.appLanguage == .system
                            ? L10n.tr("general.language_system_auto", AppLanguage.fromCode(L10n.resolvedLanguageCode).nativeDisplayName)
                            : nil
                    ) {
                        Menu {
                            Toggle(
                                isOn: Binding(
                                    get: { coordinator.config.appLanguage == .system },
                                    set: { _ in coordinator.setAppLanguage(.system) }
                                )
                            ) {
                                Text(L10n.tr("general.language_system"))
                            }

                            Divider()

                            ForEach(AppLanguage.primaryLanguages) { lang in
                                Toggle(
                                    isOn: Binding(
                                        get: { coordinator.config.appLanguage == lang },
                                        set: { _ in coordinator.setAppLanguage(lang) }
                                    )
                                ) {
                                    Text(lang.nativeDisplayName)
                                }
                            }

                            Divider()

                            Menu(L10n.tr("general.language_more")) {
                                ForEach(AppLanguage.moreLanguages) { lang in
                                    Toggle(
                                        isOn: Binding(
                                            get: { coordinator.config.appLanguage == lang },
                                            set: { _ in coordinator.setAppLanguage(lang) }
                                        )
                                    ) {
                                        Text(lang.nativeDisplayName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(
                                    coordinator.config.appLanguage == .system
                                        ? L10n.tr("general.language_system")
                                        : coordinator.config.appLanguage.nativeDisplayName
                                )
                                .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .menuIndicator(.hidden)
                        .frame(width: 155)
                    }

                    InsetDivider()

                    HStack(spacing: 9) {
                        Image(systemName: permissionManager.isAccessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(permissionManager.isAccessibilityGranted ? .green : .orange)

                        Text(
                            permissionManager.isAccessibilityGranted
                                ? L10n.tr("perm.granted_label")
                                : L10n.tr("perm.missing_label")
                        )
                        .font(.system(size: 13))

                        Spacer()

                        if !permissionManager.isAccessibilityGranted {
                            Button(L10n.tr("perm.grant_btn")) {
                                permissionManager.requestAccessibilityPrompt()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                    coordinator.reattachMonitorsIfNeeded()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }

                        Button(L10n.tr("perm.open_settings_btn")) {
                            permissionManager.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                // Group 2: Default Behavior
                SettingsGroup(title: L10n.tr("general.fallback_title")) {
                    SettingsControlRow(
                        title: L10n.tr("general.fallback_unmatched_label"),
                        subtitle: fallbackDescription
                    ) {
                        Picker("", selection: fallbackKindBinding) {
                            Text(L10n.tr("fallback.remember_last")).tag(FallbackKind.rememberLast)
                            Text(L10n.tr("fallback.keep_current")).tag(FallbackKind.keepCurrent)
                            Text(L10n.tr("fallback.fixed")).tag(FallbackKind.fixed)
                        }
                        .labelsHidden()
                        .frame(width: 155)
                    }

                    if case .fixed(let id) = coordinator.config.fallbackStrategy {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.fallback_default_source")) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { id },
                                    set: { coordinator.updateFallbackStrategy(.fixed(inputSourceID: $0)) }
                                )
                            ) {
                                ForEach(coordinator.inputSourceManager.availableInputSources) { source in
                                    Text("[\(source.shortBadge)] \(source.localizedName)").tag(source.id)
                                }
                                if !coordinator.inputSourceManager.availableInputSources.contains(where: { $0.id == id }) {
                                    Text(L10n.tr("apps.missing_source", id)).tag(id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 210)
                        }
                    }

                    InsetDivider()

                    SettingsControlRow(
                        title: L10n.tr("general.browser_new_tab_label"),
                        subtitle: browserNewTabDescription
                    ) {
                        Picker("", selection: browserNewTabKindBinding) {
                            Text(L10n.tr("general.browser_new_tab_ignore")).tag(BrowserNewTabKind.ignore)
                            Text(L10n.tr("general.browser_new_tab_fixed")).tag(BrowserNewTabKind.fixed)
                        }
                        .labelsHidden()
                        .frame(width: 155)
                    }

                    if case .fixed(let id) = coordinator.config.browserNewTabStrategy {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.browser_new_tab_source")) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { id },
                                    set: { coordinator.updateBrowserNewTabStrategy(.fixed(inputSourceID: $0)) }
                                )
                            ) {
                                ForEach(coordinator.inputSourceManager.availableInputSources) { source in
                                    Text("[\(source.shortBadge)] \(source.localizedName)").tag(source.id)
                                }
                                if !coordinator.inputSourceManager.availableInputSources.contains(where: { $0.id == id }) {
                                    Text(L10n.tr("apps.missing_source", id)).tag(id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 210)
                        }
                    }

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.ui_auto_detect_toggle"),
                        subtitle: L10n.tr("general.ui_auto_detect_desc"),
                        isOn: Binding(
                            get: { coordinator.config.uiContentAutoDetectEnabled },
                            set: { coordinator.setUIContentAutoDetectEnabled($0) }
                        )
                    )
                }

                // Group 3: Document Intelligence
                SettingsGroup(title: L10n.tr("doc.card_title")) {
                    SettingsToggleRow(
                        title: L10n.tr("doc.per_doc_memory_toggle"),
                        subtitle: L10n.tr("doc.per_doc_memory_desc"),
                        isOn: Binding(
                            get: { docSettings.perDocumentMemoryEnabled },
                            set: { value in
                                var copy = docSettings
                                copy.perDocumentMemoryEnabled = value
                                coordinator.updateDocumentLanguageSettings(copy)
                            }
                        )
                    )

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("doc.auto_detect_toggle"),
                        subtitle: L10n.tr("doc.auto_detect_desc"),
                        isOn: Binding(
                            get: { docSettings.autoDetectEnabled },
                            set: { value in
                                var copy = docSettings
                                copy.autoDetectEnabled = value
                                coordinator.updateDocumentLanguageSettings(copy)
                            }
                        )
                    )

                    if docSettings.autoDetectEnabled && !groupedLanguages.isEmpty {
                        InsetDivider()

                        ForEach(Array(groupedLanguages.enumerated()), id: \.element.languageCode) { index, group in
                            SettingsControlRow(
                                title: L10n.tr(
                                    "doc.preferred_source_for_lang",
                                    LanguageInputSourceMapper.displayName(forLanguageCode: group.languageCode)
                                )
                            ) {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { docSettings.languageInputSourceOverrides[group.languageCode] ?? "" },
                                        set: { newValue in
                                            var copy = docSettings
                                            if newValue.isEmpty {
                                                copy.languageInputSourceOverrides.removeValue(forKey: group.languageCode)
                                            } else {
                                                copy.languageInputSourceOverrides[group.languageCode] = newValue
                                            }
                                            coordinator.updateDocumentLanguageSettings(copy)
                                        }
                                    )
                                ) {
                                    Text(L10n.tr("doc.preferred_source_auto")).tag("")
                                    ForEach(group.sources) { source in
                                        Text("[\(source.shortBadge)] \(source.localizedName)").tag(source.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 175)
                            }

                            if index < groupedLanguages.count - 1 {
                                InsetDivider()
                            }
                        }
                    }
                }

                // Group 4: Collapsible Advanced & Diagnostics
                SettingsCard(padding: 0) {
                    DisclosureGroup(isExpanded: $showAdvanced) {
                        VStack(spacing: 0) {
                            InsetDivider()

                            SettingsToggleRow(
                                title: L10n.tr("general.typing_trigger_toggle"),
                                subtitle: L10n.tr("general.typing_trigger_desc"),
                                isOn: Binding(
                                    get: { coordinator.config.typingKeyTriggerEnabled },
                                    set: { coordinator.setTypingKeyTriggerEnabled($0) }
                                )
                            )

                            InsetDivider()

                            SettingsToggleRow(
                                title: L10n.tr("general.ime_compat_toggle"),
                                subtitle: L10n.tr("general.ime_compat_desc"),
                                isOn: Binding(
                                    get: { coordinator.config.cjkWorkaroundEnabled },
                                    set: { coordinator.setCJKWorkaroundEnabled($0) }
                                )
                            )

                            if coordinator.isDeepCursorIndicatorDisabled || deepCursorMessage != nil {
                                InsetDivider()

                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.tr("general.deep_cursor_disable_title"))
                                            .font(.system(size: 13))
                                        Text(
                                            deepCursorMessage ?? L10n.tr(
                                                coordinator.isDeepCursorIndicatorDisabled
                                                    ? "general.deep_cursor_disable_status_on"
                                                    : "general.deep_cursor_disable_status_off"
                                            )
                                        )
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if coordinator.isDeepCursorIndicatorDisabled {
                                        Button(L10n.tr("general.deep_cursor_restore_btn")) {
                                            isUpdatingDeepCursor = true
                                            Task {
                                                let ok = await coordinator.setDeepCursorIndicatorDisabled(false)
                                                isUpdatingDeepCursor = false
                                                deepCursorMessage = L10n.tr(
                                                    ok
                                                        ? "general.deep_cursor_restored_msg"
                                                        : "general.deep_cursor_cancelled_msg"
                                                )
                                            }
                                        }
                                        .controlSize(.small)
                                        .disabled(isUpdatingDeepCursor)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }

                            if docSettings.autoDetectEnabled {
                                InsetDivider()
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.tr("doc.office_perm_title"))
                                            .font(.system(size: 13))
                                        Text(L10n.tr("doc.office_perm_desc"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(L10n.tr("doc.open_automation_btn")) {
                                        permissionManager.openAutomationSettings()
                                    }
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }

                            if docSettings.autoDetectEnabled && coordinator.browserJavaScriptHintVisible {
                                InsetDivider()
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.orange)
                                    Text(L10n.tr("doc.gdocs_js_blocked_desc"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                            }

                            InsetDivider()

                            HStack(spacing: 8) {
                                Button(L10n.tr("general.test_switch")) {
                                    if let switched = coordinator.runDiagnosticSwitchTest() {
                                        diagnosticMessage = L10n.tr("general.test_switch_result_ok", switched.localizedName)
                                    } else {
                                        diagnosticMessage = L10n.tr("general.test_switch_result_single")
                                    }
                                }
                                .controlSize(.small)

                                if let msg = diagnosticMessage {
                                    Text(msg)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Text(L10n.tr("general.languages_count", coordinator.inputSourceManager.availableInputSources.count))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)

                                Button(L10n.tr("general.reveal_config")) {
                                    let configURL = coordinator.ruleStore.configURL
                                    let fm = FileManager.default
                                    if fm.fileExists(atPath: configURL.path) {
                                        NSWorkspace.shared.activateFileViewerSelecting([configURL])
                                    } else {
                                        let dirURL = configURL.deletingLastPathComponent()
                                        try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
                                        NSWorkspace.shared.open(dirURL)
                                    }
                                }
                                .controlSize(.small)

                                if let onOpenOnboarding {
                                    Button(L10n.tr("general.rerun_onboarding")) {
                                        onOpenOnboarding()
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            if !coordinator.lastDiagnosticEvent.isEmpty {
                                InsetDivider()
                                HStack(spacing: 6) {
                                    Text(L10n.tr("general.last_event"))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Text(coordinator.lastDiagnosticEvent)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(L10n.tr("general.advanced_title"))
                                .font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .disclosureGroupStyle(CleanDisclosureGroupStyle())
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 22)
        }
        .onAppear {
            coordinator.refreshLaunchAtLoginStatus()
            coordinator.refreshCursorIndicatorStatus()
            coordinator.inputSourceManager.reloadAvailableSources()
            permissionManager.refreshStatus()
        }
    }

    private var fallbackDescription: String {
        switch coordinator.config.fallbackStrategy {
        case .keepCurrent: return L10n.tr("fallback.keep_current_desc")
        case .fixed: return L10n.tr("fallback.fixed_desc")
        case .rememberLast: return L10n.tr("fallback.remember_last_desc")
        }
    }

    private var browserNewTabDescription: String {
        switch coordinator.config.browserNewTabStrategy {
        case .ignore: return L10n.tr("general.browser_new_tab_ignore_desc")
        case .fixed: return L10n.tr("general.browser_new_tab_fixed_desc")
        }
    }

    private enum BrowserNewTabKind: Hashable {
        case ignore
        case fixed
    }

    private var browserNewTabKindBinding: Binding<BrowserNewTabKind> {
        Binding(
            get: {
                switch coordinator.config.browserNewTabStrategy {
                case .ignore: return .ignore
                case .fixed: return .fixed
                }
            },
            set: { kind in
                switch kind {
                case .ignore:
                    coordinator.updateBrowserNewTabStrategy(.ignore)
                case .fixed:
                    let defaultID = coordinator.inputSourceManager.currentInputSource?.id
                        ?? coordinator.inputSourceManager.availableInputSources.first?.id
                        ?? "com.apple.keylayout.ABC"
                    coordinator.updateBrowserNewTabStrategy(.fixed(inputSourceID: defaultID))
                }
            }
        )
    }

    private enum FallbackKind: Hashable {
        case keepCurrent
        case fixed
        case rememberLast
    }

    private var fallbackKindBinding: Binding<FallbackKind> {
        Binding(
            get: {
                switch coordinator.config.fallbackStrategy {
                case .keepCurrent: return .keepCurrent
                case .fixed: return .fixed
                case .rememberLast: return .rememberLast
                }
            },
            set: { kind in
                switch kind {
                case .keepCurrent:
                    coordinator.updateFallbackStrategy(.keepCurrent)
                case .rememberLast:
                    coordinator.updateFallbackStrategy(.rememberLast)
                case .fixed:
                    let defaultID = coordinator.inputSourceManager.availableInputSources.first?.id
                        ?? "com.apple.keylayout.ABC"
                    coordinator.updateFallbackStrategy(.fixed(inputSourceID: defaultID))
                }
            }
        )
    }
}

// MARK: - Supporting Controls

private struct ShortcutRecorderButton: View {
    let settings: PeekShortcutSettings
    let onRecordingChanged: (Bool) -> Void
    let onUpdate: (PeekShortcutSettings) -> Void

    @State private var isRecording = false
    @State private var keyMonitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? L10n.tr("general.peek_shortcut_recording") : settings.displayString)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isRecording ? Color.accentColor : Color.primary.opacity(0.16), lineWidth: isRecording ? 1.2 : 0.75)
                )
        }
        .buttonStyle(.plain)
        .onDisappear {
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        onRecordingChanged(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            var mods: ShortcutModifiers = []
            if flags.contains(.command) { mods.insert(.command) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.shift) { mods.insert(.shift) }
            guard !mods.isEmpty else {
                NSSound.beep()
                return nil
            }
            var updated = settings
            updated.keyCode = event.keyCode
            updated.modifiers = mods
            onUpdate(updated)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isRecording {
            isRecording = false
            onRecordingChanged(false)
        }
    }
}

private struct NotchSourceColorRow: View {
    let source: InputSourceDescriptor
    let hexColor: String
    let isCustomized: Bool
    let onChangeHex: (String) -> Void
    let onReset: () -> Void

    private var swiftUIColor: Color {
        guard let c = NotchColorPalette.rgbComponents(fromHex: hexColor) else {
            return .accentColor
        }
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(source.shortBadge)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(swiftUIColor.opacity(0.88))
                )

            Text(source.localizedName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if isCustomized {
                Button {
                    onReset()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("general.notch_colors_reset"))
            }

            ColorPicker(
                "",
                selection: Binding(
                    get: { swiftUIColor },
                    set: { newColor in
                        let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor.systemBlue
                        let hex = NotchColorPalette.hexString(
                            r: Double(ns.redComponent),
                            g: Double(ns.greenComponent),
                            b: Double(ns.blueComponent)
                        )
                        onChangeHex(hex)
                    }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
        }
    }
}

private struct MenuBarStylePreviewCard: View {
    let style: MenuBarDisplayStyle
    let sampleBadge: String
    let title: String
    let description: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "wifi")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                    if style == .dynamicBadge {
                        Text(sampleBadge)
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .stroke(Color.primary, lineWidth: 0.9)
                            )
                            .foregroundStyle(.primary)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    Text("12:30")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(description)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13.5))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.3))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.02))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared Native-Style Components

private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            SettingsCard(padding: 0) {
                VStack(spacing: 0) {
                    content()
                }
            }
        }
    }
}

struct FrostedWindowBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            VisualEffectMaterialView(
                material: .hudWindow,
                blendingMode: .behindWindow,
                state: .active
            )

            // Subtle adaptive atmospheric tint reminiscent of Apple Weather (zero asset bloat)
            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.09, green: 0.14, blue: 0.24).opacity(0.38),
                        Color(red: 0.06, green: 0.10, blue: 0.18).opacity(0.26),
                        Color(red: 0.05, green: 0.08, blue: 0.14).opacity(0.34)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.86, green: 0.92, blue: 0.99).opacity(0.34),
                        Color(red: 0.92, green: 0.96, blue: 1.00).opacity(0.22),
                        Color(red: 0.88, green: 0.92, blue: 0.98).opacity(0.28)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let padding: CGFloat
    @ViewBuilder let content: () -> Content

    init(padding: CGFloat = 14, @ViewBuilder content: @escaping () -> Content) {
        self.padding = padding
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.055)
                            : Color.white.opacity(0.42)
                    )
                }
            )
            .clipShape(shape)
            .overlay(
                shape.stroke(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.22), Color.white.opacity(0.06)]
                            : [Color.white.opacity(0.78), Color.white.opacity(0.26)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06),
                radius: 8,
                y: 3
            )
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct SettingsControlRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

struct InsetDivider: View {
    var leading: CGFloat = 14

    var body: some View {
        Divider()
            .padding(.leading, leading)
            .opacity(0.5)
    }
}

private struct CleanDisclosureGroupStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack {
                    configuration.label
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .padding(.trailing, 14)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

private struct AccessibilityWarningBanner: View {
    @ObservedObject var permissionManager: PermissionManager
    let onAuthorizedCheck: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.tr("perm.banner_title"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L10n.tr("perm.banner_desc"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button(L10n.tr("perm.grant_btn")) {
                permissionManager.requestAccessibilityPrompt()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    onAuthorizedCheck()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)

            Button(L10n.tr("perm.open_settings_btn")) {
                permissionManager.openAccessibilitySettings()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.orange.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.orange.opacity(0.25), lineWidth: 0.75)
        )
    }
}

private struct EmptyStateCard: View {
    let systemImage: String
    let title: String
    let description: String

    var body: some View {
        SettingsCard(padding: 28) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 24))
                    .foregroundStyle(.tertiary)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ModernStrategyControls: View {
    let strategy: RuleStrategy
    let availableSources: [InputSourceDescriptor]
    let onChange: (RuleStrategy) -> Void

    private enum StrategyKind: Hashable {
        case fixed
        case rememberLast
        case ignore
    }

    var body: some View {
        HStack(spacing: 6) {
            Picker("", selection: kindBinding) {
                Text(L10n.tr("strategy.fixed")).tag(StrategyKind.fixed)
                Text(L10n.tr("strategy.remember_last")).tag(StrategyKind.rememberLast)
                Text(L10n.tr("strategy.ignore")).tag(StrategyKind.ignore)
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 86)

            if case .fixed(let id) = strategy {
                Picker("", selection: Binding(get: { id }, set: { onChange(.fixed(inputSourceID: $0)) })) {
                    ForEach(availableSources) { source in
                        Text("[\(source.shortBadge)] \(source.localizedName)").tag(source.id)
                    }
                    if !availableSources.contains(where: { $0.id == id }) {
                        Text(L10n.tr("apps.missing_source", id)).tag(id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 138)
            }
        }
    }

    private var kindBinding: Binding<StrategyKind> {
        Binding(
            get: {
                switch strategy {
                case .fixed: return .fixed
                case .rememberLast: return .rememberLast
                case .ignore: return .ignore
                }
            },
            set: { newKind in
                switch newKind {
                case .fixed:
                    let defaultID = availableSources.first?.id ?? "com.apple.keylayout.ABC"
                    onChange(.fixed(inputSourceID: defaultID))
                case .rememberLast:
                    onChange(.rememberLast)
                case .ignore:
                    onChange(.ignore)
                }
            }
        )
    }
}

struct VisualEffectMaterialView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}
