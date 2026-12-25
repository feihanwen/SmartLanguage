// Shared native-style frosted-glass layout components used across settings and onboarding.
import AppKit
import LangFlowCore
import SwiftUI

struct SettingsGroup<Content: View>: View {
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
            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color(red: 0.09, green: 0.14, blue: 0.24).opacity(0.38),
                        Color(red: 0.06, green: 0.10, blue: 0.18).opacity(0.26),
                        Color(red: 0.05, green: 0.08, blue: 0.14).opacity(0.34)
                    ]
                    : [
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
        SettingsControlRow(title: title, subtitle: subtitle, verticalPadding: 10) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

struct SettingsControlRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    var verticalPadding: CGFloat = 9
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
        .padding(.vertical, verticalPadding)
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

struct CleanDisclosureGroupStyle: DisclosureGroupStyle {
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

struct AccessibilityWarningBanner: View {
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

struct EmptyStateCard: View {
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

struct ModernStrategyControls: View {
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
                InputSourcePicker(
                    selectedID: id,
                    availableSources: availableSources
                ) {
                    onChange(.fixed(inputSourceID: $0))
                }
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
                    let defaultID = availableSources.first?.id ?? InputSourceManager.fallbackASCIIInputSourceID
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
