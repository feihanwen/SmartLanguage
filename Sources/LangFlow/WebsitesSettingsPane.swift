// Website URL rule list, quick-add bar, and browser connectivity checks for SettingsView.
import LangFlowCore
import SwiftUI

struct WebsitesSettingsPane: View {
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
                                Text(mode.localizedLabel).tag(mode)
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
                            let lastID = coordinator.config.urlRules.last?.id
                            ForEach(coordinator.config.urlRules) { rule in
                                URLRuleRow(
                                    rule: rule,
                                    availableSources: coordinator.inputSourceManager.availableInputSources,
                                    onUpdate: { coordinator.updateURLRule($0) },
                                    onDelete: { coordinator.removeURLRule(id: rule.id) }
                                )
                                if rule.id != lastID {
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
                browserTestResults[browser.bundleIdentifier] = (true, L10n.tr(url.isEmpty ? "websites.test_no_tab" : "websites.test_ok"))
            case .failure:
                browserTestResults[browser.bundleIdentifier] = (false, L10n.tr("websites.test_failed"))
            }
        }
    }
}

extension URLMatchMode {
    var localizedLabel: String {
        switch self {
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

    private var modeTint: Color {
        switch rule.matchMode {
        case .domain: return .teal
        case .prefix: return .blue
        case .contains: return .purple
        }
    }

    var body: some View {
        RuleRowContainer(
            spacing: 10,
            strategy: rule.strategy,
            availableSources: availableSources,
            isEnabled: rule.isEnabled,
            onUpdateStrategy: { newStrategy in
                var copy = rule
                copy.strategy = newStrategy
                onUpdate(copy)
            },
            onToggle: {
                var copy = rule
                copy.isEnabled.toggle()
                onUpdate(copy)
            },
            onDelete: onDelete
        ) {
            Text(rule.matchMode.localizedLabel)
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
        }
    }
}
