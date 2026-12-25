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
                        Text("\(current.shortBadge) · \(shortInputSourceDisplayName(current.localizedName))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 38)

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
