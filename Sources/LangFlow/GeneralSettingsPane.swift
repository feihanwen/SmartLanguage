// General settings pane (startup, language, defaults, document detection, and diagnostics).
import AppKit
import LangFlowCore
import SwiftUI

struct GeneralSettingsPane: View {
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

    private func updateDocSettings(_ mutate: (inout DocumentLanguageSettings) -> Void) {
        var copy = docSettings
        mutate(&copy)
        coordinator.updateDocumentLanguageSettings(copy)
    }

    private func docBinding(_ keyPath: WritableKeyPath<DocumentLanguageSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { docSettings[keyPath: keyPath] },
            set: { value in updateDocSettings { $0[keyPath: keyPath] = value } }
        )
    }

    @ViewBuilder
    private func languageMenuItem(_ language: AppLanguage, title: String) -> some View {
        Toggle(
            isOn: Binding(
                get: { coordinator.config.appLanguage == language },
                set: { _ in coordinator.setAppLanguage(language) }
            )
        ) {
            Text(title)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.tr("tab.general"))
                    .font(.system(size: 19, weight: .semibold))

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
                            languageMenuItem(.system, title: L10n.tr("general.language_system"))

                            Divider()

                            ForEach(AppLanguage.primaryLanguages) { lang in
                                languageMenuItem(lang, title: lang.nativeDisplayName)
                            }

                            Divider()

                            Menu(L10n.tr("general.language_more")) {
                                ForEach(AppLanguage.moreLanguages) { lang in
                                    languageMenuItem(lang, title: lang.nativeDisplayName)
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
                            InputSourcePicker(
                                selectedID: id,
                                availableSources: coordinator.inputSourceManager.availableInputSources
                            ) {
                                coordinator.updateFallbackStrategy(.fixed(inputSourceID: $0))
                            }
                            .frame(maxWidth: 210)
                        }
                    }

                    InsetDivider()

                    SettingsControlRow(
                        title: L10n.tr("general.browser_new_tab_label"),
                        subtitle: BrowserNewTabPickerKind.localizedDescription(for: coordinator.config.browserNewTabStrategy)
                    ) {
                        Picker("", selection: browserNewTabKindBinding) {
                            Text(L10n.tr("general.browser_new_tab_ignore")).tag(BrowserNewTabPickerKind.ignore)
                            Text(L10n.tr("general.browser_new_tab_fixed")).tag(BrowserNewTabPickerKind.fixed)
                        }
                        .labelsHidden()
                        .frame(width: 155)
                    }

                    if case .fixed(let id) = coordinator.config.browserNewTabStrategy {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.browser_new_tab_source")) {
                            InputSourcePicker(
                                selectedID: id,
                                availableSources: coordinator.inputSourceManager.availableInputSources
                            ) {
                                coordinator.updateBrowserNewTabStrategy(.fixed(inputSourceID: $0))
                            }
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

                SettingsGroup(title: L10n.tr("doc.card_title")) {
                    SettingsToggleRow(
                        title: L10n.tr("doc.per_doc_memory_toggle"),
                        subtitle: L10n.tr("doc.per_doc_memory_desc"),
                        isOn: docBinding(\.perDocumentMemoryEnabled)
                    )

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("doc.auto_detect_toggle"),
                        subtitle: L10n.tr("doc.auto_detect_desc"),
                        isOn: docBinding(\.autoDetectEnabled)
                    )

                    if docSettings.autoDetectEnabled && !groupedLanguages.isEmpty {
                        InsetDivider()

                        let lastLangCode = groupedLanguages.last?.languageCode
                        ForEach(groupedLanguages, id: \.languageCode) { group in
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
                                            updateDocSettings {
                                                if newValue.isEmpty {
                                                    $0.languageInputSourceOverrides.removeValue(forKey: group.languageCode)
                                                } else {
                                                    $0.languageInputSourceOverrides[group.languageCode] = newValue
                                                }
                                            }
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

                            if group.languageCode != lastLangCode {
                                InsetDivider()
                            }
                        }
                    }
                }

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

    private var browserNewTabKindBinding: Binding<BrowserNewTabPickerKind> {
        Binding(
            get: { BrowserNewTabPickerKind.from(coordinator.config.browserNewTabStrategy) },
            set: { kind in
                switch kind {
                case .ignore:
                    coordinator.updateBrowserNewTabStrategy(.ignore)
                case .fixed:
                    coordinator.updateBrowserNewTabStrategy(.fixed(inputSourceID: coordinator.inputSourceManager.defaultInputSourceID))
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
                    let defaultID = coordinator.inputSourceManager.defaultFirstAvailableInputSourceID
                    coordinator.updateFallbackStrategy(.fixed(inputSourceID: defaultID))
                }
            }
        )
    }
}
