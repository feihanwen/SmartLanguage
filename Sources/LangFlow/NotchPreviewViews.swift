// Visual style chips, mini schematics, and live interactive notch preview card.
import LangFlowCore
import SwiftUI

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
                .background(UnevenRoundedRectangle.notch(bottomRadius: 3.5).fill(notchBlack))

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
                .background(UnevenRoundedRectangle.notch(bottomRadius: 6).fill(notchBlack))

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
                .background(UnevenRoundedRectangle.notch(bottomRadius: 5.5).fill(notchBlack))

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
                .background(UnevenRoundedRectangle.notch(bottomRadius: 4.5).fill(notchBlack))
                .overlay {
                    OpenBottomNotchEdgeShape(bottomRadius: 4.5, sideHeight: 5.5)
                        .stroke(accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .shadow(color: accent.opacity(0.65), radius: 2, y: 1)
                }

            case .frostedGlass:
                // Small black notch + floating translucent pill beneath
                VStack(spacing: 3.5) {
                    UnevenRoundedRectangle.notch(bottomRadius: 2.5)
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
        return Color(
            hex: NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors),
            fallback: .cyan
        )
    }

    private var secondaryColor: Color {
        guard let descriptor else { return Color(red: 1.0, green: 0.37, blue: 0.23) }
        return Color(
            hex: NotchColorPalette.secondaryHex(for: descriptor, customColors: settings.customSourceColors),
            fallback: .blue
        )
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
        shortInputSourceDisplayName(descriptor?.localizedName ?? "ABC")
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
                    UnevenRoundedRectangle.notch(bottomRadius: 8)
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
                    classicWingBadgeAndName(width: wingWidth)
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
                    classicWingBadgeAndName(width: wingWidth)
                }
            }
        }
        .background(UnevenRoundedRectangle.notch(bottomRadius: 8.5).fill(Color.black))
    }

    @ViewBuilder
    private func classicWingBadgeAndName(width: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(badgeText)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(accentColor)
            Text(displayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.80))
                .lineLimit(1)
        }
        .frame(width: width, height: 24)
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
        .background(UnevenRoundedRectangle.notch(bottomRadius: 16).fill(Color.black))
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
        .background(UnevenRoundedRectangle.notch(bottomRadius: 14).fill(Color.black))
    }

    private var edgeBladePreview: some View {
        let isCompact = (settings.size == .compact)
        let notchShape = UnevenRoundedRectangle.notch(bottomRadius: 11)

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
            UnevenRoundedRectangle.notch(bottomRadius: 7)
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
