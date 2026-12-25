// 4-step first-launch setup wizard with Apple Weather-style frosted glass UI.
import AppKit
import LangFlowCore
import SwiftUI
import UniformTypeIdentifiers

private enum OnboardingStep: Int, CaseIterable, Identifiable {
    case permission = 0
    case presets = 1
    case notch = 2
    case general = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .permission: return L10n.tr("onboarding.step_perm")
        case .presets: return L10n.tr("onboarding.step_presets")
        case .notch: return L10n.tr("onboarding.step_notch")
        case .general: return L10n.tr("onboarding.step_general")
        }
    }
}

private struct DisplayedPresetApp: Identifiable {
    let bundleID: String
    let displayName: String
    let appPath: String?
    let prefersASCII: Bool
    let isCustomRule: Bool

    var id: String { bundleID }

    var icon: NSImage {
        if let appPath, FileManager.default.fileExists(atPath: appPath) {
            return NSWorkspace.shared.icon(forFile: appPath)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }
}

private struct DisplayedPresetSite: Identifiable {
    let domain: String
    let prefersASCII: Bool
    let isCustomRule: Bool

    var id: String { domain.lowercased() }
}

public struct OnboardingView: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject private var permissionManager: PermissionManager
    @ObservedObject private var inputSourceManager: InputSourceManager
    @Environment(\.colorScheme) private var colorScheme
    private let onFinish: () -> Void

    @State private var currentStep: OnboardingStep = .permission
    @State private var detectedPresetApps: [DisplayedPresetApp] = []
    @State private var customSiteDomain: String = ""

    private static let presetAppCatalog: [(bundleID: String, fallbackName: String, prefersASCII: Bool)] = [
        ("com.apple.Terminal", "Terminal", true),
        ("com.googlecode.iterm2", "iTerm2", true),
        ("com.microsoft.VSCode", "VS Code", true),
        ("com.todesktop.230313mzl4w4u92", "Cursor", true),
        ("dev.zed.Zed", "Zed", true),
        ("com.apple.dt.Xcode", "Xcode", true),
        ("com.tencent.xinWeChat", "WeChat", false),
        ("com.tencent.qq", "QQ", false),
        ("com.bytedance.macos.feishu", "Feishu", false),
        ("com.electron.lark", "Lark", false),
        ("com.tinyspeck.slackmacgap", "Slack", true),
        ("notion.id", "Notion", true),
        ("md.obsidian", "Obsidian", false)
    ]

    private static let presetSiteCatalog: [(domain: String, prefersASCII: Bool)] = [
        ("github.com", true),
        ("google.com", true),
        ("stackoverflow.com", true),
        ("zhihu.com", false),
        ("bilibili.com", false),
        ("xiaohongshu.com", false)
    ]

    public init(coordinator: SwitchCoordinator, onFinish: @escaping () -> Void) {
        self.coordinator = coordinator
        self.permissionManager = coordinator.permissionManager
        self.inputSourceManager = coordinator.inputSourceManager
        self.onFinish = onFinish
    }

    /// Combines auto-detected recommended apps with any custom apps added by the user (e.g. Gemini).
    private var displayedApps: [DisplayedPresetApp] {
        var result = detectedPresetApps
        let knownIDs = Set(result.map(\.bundleID))
        for rule in coordinator.config.appRules where !knownIDs.contains(rule.bundleIdentifier) {
            result.append(
                DisplayedPresetApp(
                    bundleID: rule.bundleIdentifier,
                    displayName: rule.appName,
                    appPath: rule.appPath,
                    prefersASCII: true,
                    isCustomRule: true
                )
            )
        }
        return result
    }

    /// Combines curated websites with any custom domains added by the user (e.g. douyin.com).
    private var displayedSites: [DisplayedPresetSite] {
        var result = Self.presetSiteCatalog.map {
            DisplayedPresetSite(domain: $0.domain, prefersASCII: $0.prefersASCII, isCustomRule: false)
        }
        var seen = Set(result.map { $0.domain.lowercased() })
        for rule in coordinator.config.urlRules where rule.matchMode == .domain {
            let clean = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            result.append(
                DisplayedPresetSite(domain: rule.pattern, prefersASCII: false, isCustomRule: true)
            )
        }
        return result
    }

    public var body: some View {
        ZStack {
            FrostedWindowBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 26)
                    .padding(.top, 34)
                    .padding(.bottom, 12)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.75)

                Group {
                    switch currentStep {
                    case .permission:
                        permissionStepView
                    case .presets:
                        presetsStepView
                    case .notch:
                        notchStepView
                    case .general:
                        generalStepView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(.easeInOut(duration: 0.16), value: currentStep)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.75)

                footerBar
                    .padding(.horizontal, 26)
                    .padding(.vertical, 13)
                    .background(
                        (colorScheme == .dark ? Color.black : Color.white)
                            .opacity(colorScheme == .dark ? 0.10 : 0.16)
                    )
            }
        }
        .frame(minWidth: 640, idealWidth: 660, maxWidth: .infinity, minHeight: 540, idealHeight: 580, maxHeight: .infinity)
        .onAppear {
            permissionManager.refreshStatus()
            inputSourceManager.reloadAvailableSources()
            coordinator.refreshLaunchAtLoginStatus()
            detectedPresetApps = Self.discoverInstalledPresetApps()
        }
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.teal],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 30, height: 30)
                        .shadow(color: Color.accentColor.opacity(0.28), radius: 5, y: 2)
                    Image(systemName: "keyboard.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("onboarding.header_title"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L10n.tr("onboarding.header_subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                ForEach(OnboardingStep.allCases) { step in
                    let isActive = (step == currentStep)
                    let isDone = (step.rawValue < currentStep.rawValue)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            currentStep = step
                        }
                    } label: {
                        HStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(
                                        isActive
                                            ? Color.accentColor
                                            : (isDone ? Color.green.opacity(0.88) : Color.primary.opacity(0.14))
                                    )
                                    .frame(width: 18, height: 18)
                                if isDone {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                } else {
                                    Text("\(step.rawValue + 1)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(isActive ? .white : .secondary)
                                }
                            }
                            Text(step.title)
                                .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                                .foregroundStyle(isActive ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isActive ? Color.white.opacity(colorScheme == .dark ? 0.14 : 0.58) : Color.white.opacity(colorScheme == .dark ? 0.04 : 0.22))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(isActive ? Color.white.opacity(colorScheme == .dark ? 0.26 : 0.80) : Color.white.opacity(0.08), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Button(L10n.tr("onboarding.skip")) {
                onFinish()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

            Spacer()

            if currentStep != .permission {
                Button(L10n.tr("onboarding.back")) {
                    if let prev = OnboardingStep(rawValue: currentStep.rawValue - 1) {
                        currentStep = prev
                    }
                }
                .controlSize(.regular)
            }

            if currentStep == .general {
                Button(L10n.tr("onboarding.finish")) {
                    onFinish()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            } else {
                Button(L10n.tr("onboarding.next")) {
                    if let next = OnboardingStep(rawValue: currentStep.rawValue + 1) {
                        currentStep = next
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
    }

    // MARK: - Step 1: Accessibility Permission

    private var permissionStepView: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)

            ZStack {
                Circle()
                    .fill((permissionManager.isAccessibilityGranted ? Color.green : Color.orange).opacity(0.16))
                    .frame(width: 72, height: 72)
                Image(systemName: permissionManager.isAccessibilityGranted ? "checkmark.shield.fill" : "hand.raised.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(permissionManager.isAccessibilityGranted ? .green : .orange)
            }

            VStack(spacing: 6) {
                Text(L10n.tr("onboarding.perm_title"))
                    .font(.system(size: 19, weight: .semibold))
                Text(L10n.tr("onboarding.perm_desc"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }

            SettingsCard(padding: 15) {
                HStack(spacing: 12) {
                    Image(systemName: permissionManager.isAccessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(permissionManager.isAccessibilityGranted ? .green : .orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            permissionManager.isAccessibilityGranted
                                ? L10n.tr("perm.granted_label")
                                : L10n.tr("perm.missing_label")
                        )
                        .font(.system(size: 13, weight: .medium))
                        Text(L10n.tr("onboarding.perm_privacy_note"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !permissionManager.isAccessibilityGranted {
                        Button(L10n.tr("perm.grant_btn")) {
                            permissionManager.requestAccessibilityPrompt()
                            permissionManager.openAccessibilitySettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button(L10n.tr("perm.open_settings_btn")) {
                        permissionManager.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: 520)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
    }

    // MARK: - Step 2: Preset Apps & Websites

    private var presetsStepView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("onboarding.presets_title"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L10n.tr("onboarding.presets_desc"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                // Apps section
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("onboarding.presets_apps_title"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()

                        Menu {
                            let apps = coordinator.runningRegularApps()
                            if apps.isEmpty {
                                Text(L10n.tr("apps.no_running_apps"))
                            } else {
                                ForEach(apps, id: \.bundleIdentifier) { app in
                                    Button(app.name) {
                                        let sourceID = defaultSourceID(prefersASCII: true)
                                        coordinator.setAppRule(
                                            bundleID: app.bundleIdentifier,
                                            appName: app.name,
                                            appPath: app.path,
                                            strategy: .fixed(inputSourceID: sourceID)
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
                            Label(L10n.tr("onboarding.presets_add_other_app"), systemImage: "plus")
                        }
                        .controlSize(.small)
                    }

                    SettingsCard(padding: 0) {
                        let apps = displayedApps
                        if apps.isEmpty {
                            Text(L10n.tr("onboarding.presets_no_detected_apps"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(14)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(apps.enumerated()), id: \.element.id) { index, candidate in
                                    let existingRule = coordinator.appRule(for: candidate.bundleID)
                                    let isEnabled = existingRule?.isEnabled == true
                                    HStack(spacing: 10) {
                                        Toggle(
                                            "",
                                            isOn: Binding(
                                                get: { isEnabled },
                                                set: { checked in
                                                    if checked {
                                                        let sourceID = defaultSourceID(prefersASCII: candidate.prefersASCII)
                                                        coordinator.setAppRule(
                                                            bundleID: candidate.bundleID,
                                                            appName: candidate.displayName,
                                                            appPath: candidate.appPath,
                                                            strategy: .fixed(inputSourceID: sourceID)
                                                        )
                                                    } else {
                                                        coordinator.removeAppRule(bundleID: candidate.bundleID)
                                                    }
                                                }
                                            )
                                        )
                                        .labelsHidden()
                                        .toggleStyle(.checkbox)

                                        Image(nsImage: candidate.icon)
                                            .resizable()
                                            .frame(width: 22, height: 22)

                                        Text(candidate.displayName)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)

                                        Spacer()

                                        if case .fixed(let currentID) = existingRule?.strategy, isEnabled {
                                            sourcePicker(selectedID: currentID) { newID in
                                                coordinator.setAppRule(
                                                    bundleID: candidate.bundleID,
                                                    appName: candidate.displayName,
                                                    appPath: candidate.appPath,
                                                    strategy: .fixed(inputSourceID: newID)
                                                )
                                            }
                                        }

                                        if candidate.isCustomRule {
                                            Button {
                                                coordinator.removeAppRule(bundleID: candidate.bundleID)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(.secondary.opacity(0.65))
                                            }
                                            .buttonStyle(.plain)
                                            .help(L10n.tr("apps.delete"))
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)

                                    if index < apps.count - 1 {
                                        InsetDivider(leading: 40)
                                    }
                                }
                            }
                        }
                    }
                }

                // Websites section
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.tr("onboarding.presets_sites_title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    SettingsCard(padding: 0) {
                        VStack(spacing: 0) {
                            let sites = displayedSites
                            ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                                let existingRule = coordinator.urlRule(forDomain: site.domain)
                                let isEnabled = existingRule?.isEnabled == true
                                HStack(spacing: 10) {
                                    Toggle(
                                        "",
                                        isOn: Binding(
                                            get: { isEnabled },
                                            set: { checked in
                                                if checked {
                                                    let sourceID = defaultSourceID(prefersASCII: site.prefersASCII)
                                                    coordinator.setSiteRule(domain: site.domain, strategy: .fixed(inputSourceID: sourceID))
                                                } else {
                                                    coordinator.clearSiteRule(domain: site.domain)
                                                }
                                            }
                                        )
                                    )
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)

                                    Text(site.domain)
                                        .font(.system(size: 12.5, weight: .medium))

                                    Spacer()

                                    if case .fixed(let currentID) = existingRule?.strategy, isEnabled {
                                        sourcePicker(selectedID: currentID) { newID in
                                            coordinator.setSiteRule(domain: site.domain, strategy: .fixed(inputSourceID: newID))
                                        }
                                    }

                                    if site.isCustomRule {
                                        Button {
                                            coordinator.clearSiteRule(domain: site.domain)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 13))
                                                .foregroundStyle(.secondary.opacity(0.65))
                                        }
                                        .buttonStyle(.plain)
                                        .help(L10n.tr("apps.delete"))
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)

                                InsetDivider(leading: 36)
                            }

                            HStack(spacing: 8) {
                                TextField(L10n.tr("websites.pattern_placeholder"), text: $customSiteDomain)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit { addCustomSite() }
                                Button(L10n.tr("websites.add_rule")) {
                                    addCustomSite()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(customSiteDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Step 3: Notch HUD Effect

    private var notchStepView: some View {
        let notch = coordinator.config.notchHUD
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("onboarding.notch_title"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L10n.tr("onboarding.notch_desc"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                NotchLivePreviewCard(
                    settings: notch,
                    descriptor: inputSourceManager.currentInputSource ?? inputSourceManager.availableInputSources.first,
                    availableSources: inputSourceManager.availableInputSources
                ) {
                    coordinator.triggerNotchPeek()
                }

                SettingsCard(padding: 0) {
                    VStack(spacing: 0) {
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
                        }
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Step 4: General Behavior Defaults

    private var generalStepView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("onboarding.general_title"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L10n.tr("onboarding.general_desc"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                SettingsCard(padding: 0) {
                    VStack(spacing: 0) {
                        SettingsControlRow(
                            title: L10n.tr("general.fallback_unmatched_label"),
                            subtitle: onboardingFallbackSubtitle
                        ) {
                            Picker("", selection: fallbackModeBinding) {
                                Text(L10n.tr("onboarding.fallback_remember")).tag(FallbackMode.rememberLast)
                                Text(L10n.tr("onboarding.fallback_ignore")).tag(FallbackMode.keepCurrent)
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }

                        InsetDivider()

                        SettingsControlRow(
                            title: L10n.tr("general.browser_new_tab_label"),
                            subtitle: onboardingNewTabSubtitle
                        ) {
                            Picker("", selection: newTabModeBinding) {
                                Text(L10n.tr("general.browser_new_tab_ignore")).tag(NewTabMode.ignore)
                                Text(L10n.tr("general.browser_new_tab_fixed")).tag(NewTabMode.fixed)
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }

                        if case .fixed(let id) = coordinator.config.browserNewTabStrategy {
                            InsetDivider()
                            SettingsControlRow(title: L10n.tr("general.browser_new_tab_source")) {
                                sourcePicker(selectedID: id, width: 170) { newID in
                                    coordinator.updateBrowserNewTabStrategy(.fixed(inputSourceID: newID))
                                }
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

                        InsetDivider()

                        SettingsToggleRow(
                            title: L10n.tr("general.launch_at_login"),
                            subtitle: L10n.tr("onboarding.launch_at_login_desc"),
                            isOn: Binding(
                                get: { coordinator.launchAtLoginEnabled },
                                set: { coordinator.setLaunchAtLogin($0) }
                            )
                        )
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Helpers

    private func sourcePicker(selectedID: String, width: CGFloat = 155, onSelect: @escaping (String) -> Void) -> some View {
        Picker(
            "",
            selection: Binding(get: { selectedID }, set: { onSelect($0) })
        ) {
            ForEach(inputSourceManager.availableInputSources) { source in
                Text("[\(source.shortBadge)] \(source.localizedName)").tag(source.id)
            }
            if !inputSourceManager.availableInputSources.contains(where: { $0.id == selectedID }) {
                Text(L10n.tr("apps.missing_source", selectedID)).tag(selectedID)
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(width: width)
    }

    private func defaultSourceID(prefersASCII: Bool) -> String {
        let sources = inputSourceManager.availableInputSources
        if prefersASCII {
            if let ascii = sources.first(where: { !$0.isIME && ($0.languages.first?.lowercased().hasPrefix("en") == true || $0.id.lowercased().contains("abc") || $0.id.lowercased().contains(".us")) }) {
                return ascii.id
            }
            if let nonIME = sources.first(where: { !$0.isIME }) {
                return nonIME.id
            }
        } else {
            if let zh = sources.first(where: { $0.languages.first?.lowercased().hasPrefix("zh") == true || $0.id.lowercased().contains("scim") || $0.id.lowercased().contains("rime") || $0.id.lowercased().contains("sogou") }) {
                return zh.id
            }
            if let ime = sources.first(where: { $0.isIME }) {
                return ime.id
            }
        }
        return inputSourceManager.currentInputSource?.id ?? sources.first?.id ?? "com.apple.keylayout.ABC"
    }

    private static func discoverInstalledPresetApps() -> [DisplayedPresetApp] {
        presetAppCatalog.compactMap { entry in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) else {
                return nil
            }
            let name: String
            if let bundle = Bundle(url: url) {
                name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? entry.fallbackName
            } else {
                name = entry.fallbackName
            }
            return DisplayedPresetApp(
                bundleID: entry.bundleID,
                displayName: name,
                appPath: url.path,
                prefersASCII: entry.prefersASCII,
                isCustomRule: false
            )
        }
    }

    private func chooseAppFromPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        let handleURL: (URL) -> Void = { url in
            guard let bundle = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier else {
                return
            }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let sourceID = defaultSourceID(prefersASCII: true)
            coordinator.setAppRule(
                bundleID: bundleID,
                appName: name,
                appPath: url.path,
                strategy: .fixed(inputSourceID: sourceID)
            )
        }

        if let hostWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.title == L10n.tr("onboarding.window_title") }) {
            panel.beginSheetModal(for: hostWindow) { response in
                guard response == .OK, let url = panel.url else { return }
                handleURL(url)
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            handleURL(url)
        }
    }

    private func addCustomSite() {
        let trimmed = customSiteDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let cleaned = URLRuleMatcher.extractHost(from: trimmed) ?? trimmed.lowercased()
        guard !cleaned.isEmpty else { return }
        let sourceID = inputSourceManager.currentInputSource?.id
            ?? inputSourceManager.availableInputSources.first?.id
            ?? "com.apple.keylayout.ABC"
        coordinator.setSiteRule(domain: cleaned, strategy: .fixed(inputSourceID: sourceID))
        customSiteDomain = ""
    }

    private enum FallbackMode: Hashable {
        case rememberLast
        case keepCurrent
    }

    private var fallbackModeBinding: Binding<FallbackMode> {
        Binding(
            get: {
                if case .keepCurrent = coordinator.config.fallbackStrategy {
                    return .keepCurrent
                }
                return .rememberLast
            },
            set: { mode in
                switch mode {
                case .rememberLast: coordinator.updateFallbackStrategy(.rememberLast)
                case .keepCurrent: coordinator.updateFallbackStrategy(.keepCurrent)
                }
            }
        )
    }

    private var onboardingFallbackSubtitle: String {
        if case .keepCurrent = coordinator.config.fallbackStrategy {
            return L10n.tr("fallback.keep_current_desc")
        }
        return L10n.tr("fallback.remember_last_desc")
    }

    private enum NewTabMode: Hashable {
        case ignore
        case fixed
    }

    private var newTabModeBinding: Binding<NewTabMode> {
        Binding(
            get: {
                if case .fixed = coordinator.config.browserNewTabStrategy {
                    return .fixed
                }
                return .ignore
            },
            set: { mode in
                switch mode {
                case .ignore:
                    coordinator.updateBrowserNewTabStrategy(.ignore)
                case .fixed:
                    let id = defaultSourceID(prefersASCII: true)
                    coordinator.updateBrowserNewTabStrategy(.fixed(inputSourceID: id))
                }
            }
        )
    }

    private var onboardingNewTabSubtitle: String {
        if case .fixed = coordinator.config.browserNewTabStrategy {
            return L10n.tr("general.browser_new_tab_fixed_desc")
        }
        return L10n.tr("general.browser_new_tab_ignore_desc")
    }
}
