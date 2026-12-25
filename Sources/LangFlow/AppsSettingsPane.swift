// Apps rule list and add/edit controls for SettingsView.
import AppKit
import LangFlowCore
import SwiftUI

struct AppsSettingsPane: View {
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
                    RunningAppsMenu(apps: coordinator.runningRegularApps()) { app in
                        coordinator.setAppRule(
                            bundleID: app.bundleIdentifier,
                            appName: app.name,
                            appPath: app.path,
                            strategy: .fixed(inputSourceID: coordinator.inputSourceManager.defaultInputSourceID)
                        )
                    }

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
                            let lastID = filteredRules.last?.id
                            ForEach(filteredRules) { rule in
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
                                if rule.id != lastID {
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
        let panel = AppPickerPanelHelper.makePanel()
        guard panel.runModal() == .OK,
              let url = panel.url,
              let picked = AppPickerPanelHelper.extractApp(from: url) else {
            return
        }
        coordinator.setAppRule(
            bundleID: picked.bundleID,
            appName: picked.name,
            appPath: picked.path,
            strategy: .fixed(inputSourceID: coordinator.inputSourceManager.defaultInputSourceID)
        )
    }
}

struct RuleRowContainer<Leading: View>: View {
    let spacing: CGFloat
    let strategy: RuleStrategy
    let availableSources: [InputSourceDescriptor]
    let isEnabled: Bool
    let onUpdateStrategy: (RuleStrategy) -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let leading: () -> Leading

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: spacing) {
            leading()

            Spacer(minLength: 8)

            ModernStrategyControls(
                strategy: strategy,
                availableSources: availableSources,
                onChange: onUpdateStrategy
            )

            Toggle("", isOn: Binding(get: { isEnabled }, set: { _ in onToggle() }))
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
        .opacity(isEnabled ? 1.0 : 0.5)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct AppRuleRow: View {
    let rule: AppRule
    let availableSources: [InputSourceDescriptor]
    let onToggle: () -> Void
    let onUpdateStrategy: (RuleStrategy) -> Void
    let onDelete: () -> Void

    var body: some View {
        RuleRowContainer(
            spacing: 11,
            strategy: rule.strategy,
            availableSources: availableSources,
            isEnabled: rule.isEnabled,
            onUpdateStrategy: onUpdateStrategy,
            onToggle: onToggle,
            onDelete: onDelete
        ) {
            Image(nsImage: AppIconResolver.icon(path: rule.appPath, bundleID: rule.bundleIdentifier))
                .resizable()
                .frame(width: 28, height: 28)

            Text(rule.appName)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .help(rule.bundleIdentifier)
        }
    }
}
