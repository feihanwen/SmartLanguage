// Per-style layout routines for NotchCanvasView (persistent docked + 5 transient styles).
import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import QuartzCore

extension NotchCanvasView {
    func layoutPersistentDocked(
        panelSize: NSSize,
        hasHardwareNotch: Bool,
        hardwareNotchHeight: CGFloat,
        style: NotchHUDStyle,
        dockSide: NotchDisplaySide,
        wingWidth: CGFloat,
        anchorRangeInPanel: ClosedRange<CGFloat>,
        descriptor: InputSourceDescriptor,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        hideAllSubviews()

        let w = panelSize.width
        let h = panelSize.height
        let badgeText = descriptor.shortBadge

        // 1. Frosted glass persistent pill
        if style == .frostedGlass {
            configureFrostedGlassSurface(size: panelSize, rimLineWidth: 0.9)

            let dotSize: CGFloat = 6.5
            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let textW = measuredTextWidth(badgeText, font: font)
            let totalW = dotSize + 5.5 + textW
            let startX = max(8, (w - totalW) / 2)

            withoutImplicitAnimations {
                glassDotLayer.frame = CGRect(x: startX, y: (h - dotSize) / 2, width: dotSize, height: dotSize)
                glassDotLayer.cornerRadius = dotSize / 2
                glassDotLayer.backgroundColor = accentColor.cgColor
                glassDotLayer.isHidden = false
            }

            placeText(
                glassNameLabel,
                text: badgeText,
                font: font,
                color: .labelColor,
                frame: CGRect(x: startX + dotSize + 5.5, y: 0, width: textW + 2, height: h),
                centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
            )
            return
        }

        // 2. Edge persistent zero-wing lip beneath hardware notch
        if style == .minimalPulse && hasHardwareNotch {
            let ear = Self.edgeEarRadius
            let bot: CGFloat = 9.0
            let rimPath = Self.openBottomRimPath(width: w, height: h, bottomCornerRadius: bot, topEarRadius: ear, inset: 1.0, sideHeight: max(10, h - hardwareNotchHeight))
            configureNotchBackground(size: panelSize, hasHardwareNotch: true, bottomRadius: bot, topEarRadius: ear)
            configureEdgeRim(
                size: panelSize,
                rimPath: rimPath,
                lineWidth: 1.6,
                accentColor: accentColor,
                secondaryColor: secondaryColor,
                shadowRadius: 3.5,
                shadowOpacity: 0.45,
                opacity: 0.65
            )

            let dropBandH = max(14, h - hardwareNotchHeight)
            let font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
            let textW = measuredTextWidth(badgeText, font: font)
            placeText(
                centerEdgeLabel,
                text: badgeText,
                font: font,
                color: NSColor.white.withAlphaComponent(0.92),
                frame: CGRect(x: (w - textW - 4) / 2, y: 0, width: textW + 4, height: dropBandH),
                centerVerticallyIn: CGRect(x: 0, y: 2.0, width: w, height: dropBandH)
            )
            return
        }

        // 3. Non-notched fallback (pure black compact pill)
        if !hasHardwareNotch {
            configureNotchBackground(
                size: panelSize,
                hasHardwareNotch: false,
                bottomRadius: h / 2,
                topEarRadius: 0,
                nonNotchStrokeAlpha: 0.14
            )

            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let textW = measuredTextWidth(badgeText, font: font)
            placeText(
                singleBadgeLabel,
                text: badgeText,
                font: font,
                color: accentColor,
                frame: CGRect(x: (w - textW - 4) / 2, y: 0, width: textW + 4, height: h),
                centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
            )
            return
        }

        // 4. Flush pure-black single wing (.classicWings, .dynamicDrop, .morphSwitcher)
        let ear = Self.defaultEarRadius
        configureNotchBackground(
            size: panelSize,
            hasHardwareNotch: true,
            bottomRadius: min(10.0, h * 0.34),
            topEarRadius: ear
        )

        let font = NSFont.systemFont(ofSize: 11.5, weight: .bold)
        let wingOriginX: CGFloat = (dockSide == .left) ? ear : anchorRangeInPanel.upperBound
        let textW = min(max(14, wingWidth - 4), measuredTextWidth(badgeText, font: font) + 4)
        placeText(
            singleBadgeLabel,
            text: badgeText,
            font: font,
            color: accentColor,
            frame: CGRect(x: wingOriginX + (wingWidth - textW) / 2, y: 0, width: textW, height: h),
            centerVerticallyIn: CGRect(x: wingOriginX, y: 0, width: wingWidth, height: h)
        )
    }

    func layoutNotch(
        panelSize: NSSize,
        hasHardwareNotch: Bool,
        hardwareNotchHeight: CGFloat,
        anchorRangeInPanel: ClosedRange<CGFloat>,
        leftWingWidth: CGFloat,
        rightWingWidth: CGFloat,
        descriptor: InputSourceDescriptor,
        previousBadge: String?,
        settings: NotchHUDSettings,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        hideAllSubviews()

        let style = settings.style
        let isCompact = (settings.size == .compact)
        let w = panelSize.width
        let h = panelSize.height
        let badgeText = descriptor.shortBadge
        let nameText = shortInputSourceDisplayName(descriptor.localizedName)

        switch style {
        case .classicWings:
            layoutClassicWings(
                w: w, h: h,
                hasHardwareNotch: hasHardwareNotch,
                anchorRangeInPanel: anchorRangeInPanel,
                leftWingWidth: leftWingWidth,
                rightWingWidth: rightWingWidth,
                side: settings.side,
                isCompact: isCompact,
                badgeText: badgeText,
                nameText: nameText,
                accentColor: accentColor,
                secondaryColor: secondaryColor
            )
        case .dynamicDrop:
            layoutDynamicDrop(
                w: w, h: h,
                hasHardwareNotch: hasHardwareNotch,
                hardwareNotchHeight: hardwareNotchHeight,
                isCompact: isCompact,
                badgeText: badgeText,
                previousBadge: previousBadge,
                nameText: nameText,
                accentColor: accentColor,
                secondaryColor: secondaryColor
            )
        case .morphSwitcher:
            layoutMorphSwitcher(
                w: w, h: h,
                hasHardwareNotch: hasHardwareNotch,
                hardwareNotchHeight: hardwareNotchHeight,
                isCompact: isCompact,
                badgeText: badgeText,
                previousBadge: previousBadge,
                accentColor: accentColor,
                secondaryColor: secondaryColor
            )
        case .minimalPulse:
            layoutNotchEdge(
                w: w, h: h,
                hasHardwareNotch: hasHardwareNotch,
                hardwareNotchHeight: hardwareNotchHeight,
                isCompact: isCompact,
                badgeText: badgeText,
                nameText: nameText,
                accentColor: accentColor,
                secondaryColor: secondaryColor
            )
        case .frostedGlass:
            layoutFrostedGlass(
                w: w, h: h,
                isCompact: isCompact,
                badgeText: badgeText,
                nameText: nameText,
                accentColor: accentColor,
                secondaryColor: secondaryColor
            )
        }
    }

    // MARK: - Style 1: Symmetry Wings (.classicWings)

    func layoutClassicWings(
        w: CGFloat,
        h: CGFloat,
        hasHardwareNotch: Bool,
        anchorRangeInPanel: ClosedRange<CGFloat>,
        leftWingWidth: CGFloat,
        rightWingWidth: CGFloat,
        side: NotchDisplaySide,
        isCompact: Bool,
        badgeText: String,
        nameText: String,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        let size = CGSize(width: w, height: h)
        let ear = hasHardwareNotch ? Self.defaultEarRadius : 0
        let bottomRadius = hasHardwareNotch ? min(10.5, h * 0.35) : (h / 2)
        let path = configureNotchBackground(
            size: size,
            hasHardwareNotch: hasHardwareNotch,
            bottomRadius: bottomRadius,
            topEarRadius: ear,
            nonNotchStrokeAlpha: 0.12
        )

        withoutImplicitAnimations {
            sweepContainer.frame = CGRect(origin: .zero, size: size)
            sweepMaskLayer.frame = CGRect(origin: .zero, size: size)
            sweepMaskLayer.path = path
            sweepGradientLayer.opacity = 0.0
        }

        // Non-notched capsule fallback
        if !hasHardwareNotch {
            let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)
            let nameFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            let badgeW = measuredTextWidth(badgeText, font: badgeFont) + 2
            if isCompact {
                placeText(
                    singleBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    color: accentColor,
                    frame: CGRect(x: (w - badgeW) / 2, y: 0, width: badgeW, height: h),
                    centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
                )
            } else {
                let sepText = " · " + nameText
                let maxNameW = max(24, w - 28 - badgeW)
                let nameW = min(maxNameW, measuredTextWidth(sepText, font: nameFont) + 2)
                let totalW = badgeW + nameW
                let startX = max(12, (w - totalW) / 2)
                placeText(
                    singleBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    color: accentColor,
                    frame: CGRect(x: startX, y: 0, width: badgeW, height: h),
                    centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
                )
                placeText(
                    singleNameLabel,
                    text: sepText,
                    font: nameFont,
                    color: NSColor.white.withAlphaComponent(0.78),
                    frame: CGRect(x: startX + badgeW, y: 0, width: nameW, height: h),
                    centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
                )
            }
            return
        }

        let effectiveSide = resolvedEffectiveSide(requested: side, leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)

        if effectiveSide == .both {
            // Left wing: pure bold accentColor shortBadge
            let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.5, weight: .bold)
            let badgeW = min(max(14, leftWingWidth - 8), measuredTextWidth(badgeText, font: badgeFont) + 4)
            placeText(
                leftBadgeLabel,
                text: badgeText,
                font: badgeFont,
                color: accentColor,
                frame: CGRect(x: ear + (leftWingWidth - badgeW) / 2, y: 0, width: badgeW, height: h),
                centerVerticallyIn: CGRect(x: ear, y: 0, width: leftWingWidth, height: h)
            )

            let rightOriginX = anchorRangeInPanel.upperBound
            if isCompact {
                // Right wing compact: glowing horizontal accent capsule
                let capW: CGFloat = min(18, max(10, rightWingWidth - 16))
                let capH: CGFloat = 3.5
                withoutImplicitAnimations {
                    wingCapsuleLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
                    wingCapsuleLayer.frame = CGRect(
                        x: rightOriginX + (rightWingWidth - capW) / 2,
                        y: (h - capH) / 2,
                        width: capW,
                        height: capH
                    )
                    wingCapsuleLayer.cornerRadius = capH / 2
                    wingCapsuleLayer.shadowColor = accentColor.cgColor
                    wingCapsuleLayer.shadowRadius = 3.0
                    wingCapsuleLayer.shadowOpacity = 0.65
                    wingCapsuleLayer.shadowOffset = .zero
                    wingCapsuleLayer.isHidden = false
                }
            } else {
                // Right wing standard: subtle centered shortDisplayName
                let nameFont = NSFont.systemFont(ofSize: 11.0, weight: .medium)
                let availW = max(16, rightWingWidth - 12)
                placeText(
                    rightNameLabel,
                    text: nameText,
                    font: nameFont,
                    color: NSColor.white.withAlphaComponent(0.78),
                    frame: CGRect(x: rightOriginX + 6, y: 0, width: availW, height: h),
                    centerVerticallyIn: CGRect(x: rightOriginX, y: 0, width: rightWingWidth, height: h)
                )
            }
        } else {
            let wingOriginX: CGFloat = (effectiveSide == .left) ? ear : anchorRangeInPanel.upperBound
            let wingW: CGFloat = (effectiveSide == .left) ? leftWingWidth : rightWingWidth
            let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)
            let badgeW = measuredTextWidth(badgeText, font: badgeFont) + 2

            if isCompact {
                let drawW = min(max(14, wingW - 8), badgeW)
                placeText(
                    singleBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    color: accentColor,
                    frame: CGRect(x: wingOriginX + (wingW - drawW) / 2, y: 0, width: drawW, height: h),
                    centerVerticallyIn: CGRect(x: wingOriginX, y: 0, width: wingW, height: h)
                )
            } else {
                let nameFont = NSFont.systemFont(ofSize: 11.0, weight: .medium)
                let rawNameW = measuredTextWidth(nameText, font: nameFont) + 2
                let maxNameW = max(0, wingW - 20 - badgeW - 6)
                let nameW = min(rawNameW, maxNameW)
                let totalW = badgeW + (nameW > 12 ? (6 + nameW) : 0)
                let startX = wingOriginX + max(8, (wingW - totalW) / 2)
                placeText(
                    singleBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    color: accentColor,
                    frame: CGRect(x: startX, y: 0, width: badgeW, height: h),
                    centerVerticallyIn: CGRect(x: wingOriginX, y: 0, width: wingW, height: h)
                )
                if nameW > 12 {
                    placeText(
                        singleNameLabel,
                        text: nameText,
                        font: nameFont,
                        color: NSColor.white.withAlphaComponent(0.80),
                        frame: CGRect(x: startX + badgeW + 6, y: 0, width: nameW, height: h),
                        centerVerticallyIn: CGRect(x: wingOriginX, y: 0, width: wingW, height: h)
                    )
                }
            }
        }
    }

    // MARK: - Style 2: Dynamic Island Card (.dynamicDrop)

    func layoutDynamicDrop(
        w: CGFloat,
        h: CGFloat,
        hasHardwareNotch: Bool,
        hardwareNotchHeight: CGFloat,
        isCompact: Bool,
        badgeText: String,
        previousBadge: String?,
        nameText: String,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        let size = CGSize(width: w, height: h)
        let ear = hasHardwareNotch ? Self.islandEarRadius : 0
        configureNotchBackground(
            size: size,
            hasHardwareNotch: hasHardwareNotch,
            bottomRadius: 18.0,
            topEarRadius: ear,
            nonNotchStrokeAlpha: 0.12
        )

        let extraDrop = hasHardwareNotch ? max(28, h - hardwareNotchHeight) : h
        let bandRect: CGRect = hasHardwareNotch
            ? CGRect(x: ear + 14, y: 6, width: max(60, w - (ear + 14) * 2), height: max(20, extraDrop - 8))
            : CGRect(x: 12, y: 0, width: max(60, w - 24), height: h)

        // Left: squircle accent tile
        let tileSize: CGFloat = isCompact ? 26 : 32
        let tileRadius: CGFloat = isCompact ? 8.0 : 9.5
        let tileFrame = CGRect(
            x: bandRect.minX,
            y: bandRect.midY - tileSize / 2,
            width: tileSize,
            height: tileSize
        )
        islandTileView.frame = tileFrame
        islandTileView.layer?.cornerRadius = tileRadius
        withoutImplicitAnimations {
            islandTileGradient.frame = CGRect(origin: .zero, size: tileFrame.size)
            islandTileGradient.colors = [accentColor.cgColor, secondaryColor.cgColor]
        }
        islandTileView.isHidden = false

        let tileFont = NSFont.systemFont(ofSize: isCompact ? 12.5 : 14.5, weight: .bold)
        placeText(
            islandTileLabel,
            text: badgeText,
            font: tileFont,
            color: .white,
            frame: CGRect(x: 0, y: 0, width: tileSize, height: tileSize),
            centerVerticallyIn: CGRect(x: 0, y: 0, width: tileSize, height: tileSize)
        )

        // Right: 3-bar vertical waveform indicator
        let barW: CGFloat = 2.5
        let barSpacing: CGFloat = 2.5
        let barHeights: [CGFloat] = [6.0, 12.0, 8.0]
        let waveW = barW * 3 + barSpacing * 2
        let waveH: CGFloat = 14.0
        let waveX = bandRect.maxX - waveW
        let waveY = bandRect.midY - waveH / 2

        withoutImplicitAnimations {
            waveformContainer.frame = CGRect(x: waveX, y: waveY, width: waveW, height: waveH)
            waveformContainer.isHidden = false
            for (idx, bar) in waveformBars.enumerated() {
                let bh = barHeights[idx]
                bar.backgroundColor = (idx == 1 ? accentColor : accentColor.withAlphaComponent(0.75)).cgColor
                bar.cornerRadius = barW / 2
                bar.bounds = CGRect(x: 0, y: 0, width: barW, height: bh)
                bar.position = CGPoint(x: CGFloat(idx) * (barW + barSpacing) + barW / 2, y: waveH / 2)
                bar.transform = CATransform3DIdentity
            }
        }

        // Center: title (+ optional transition subtitle in standard mode)
        let textLeading = tileFrame.maxX + (isCompact ? 9 : 11)
        let textTrailing = waveX - 8
        let textWidth = max(24, textTrailing - textLeading)

        let titleFont = NSFont.systemFont(ofSize: isCompact ? 12.0 : 12.5, weight: .semibold)
        let showSubtitle = !isCompact && previousBadge != nil && previousBadge != badgeText

        if showSubtitle, let prev = previousBadge {
            let subFont = NSFont.systemFont(ofSize: 10.0, weight: .medium)
            let titleH = ceil(titleFont.ascender - titleFont.descender + 1)
            let subH = ceil(subFont.ascender - subFont.descender + 1)
            let gap: CGFloat = 1.5
            let stackH = titleH + gap + subH
            let stackBottomY = bandRect.midY - stackH / 2

            islandTitleLabel.font = titleFont
            islandTitleLabel.textColor = NSColor.white.withAlphaComponent(0.95)
            islandTitleLabel.stringValue = nameText
            islandTitleLabel.frame = CGRect(x: textLeading, y: stackBottomY + subH + gap, width: textWidth, height: titleH)
            islandTitleLabel.isHidden = false

            islandSubtitleLabel.font = subFont
            islandSubtitleLabel.textColor = NSColor.white.withAlphaComponent(0.48)
            islandSubtitleLabel.stringValue = "\(prev) → \(badgeText)"
            islandSubtitleLabel.frame = CGRect(x: textLeading, y: stackBottomY, width: textWidth, height: subH)
            islandSubtitleLabel.isHidden = false
        } else {
            placeText(
                islandTitleLabel,
                text: nameText,
                font: titleFont,
                color: NSColor.white.withAlphaComponent(isCompact ? 0.94 : 0.95),
                frame: CGRect(x: textLeading, y: 0, width: textWidth, height: bandRect.height),
                centerVerticallyIn: bandRect
            )
        }
    }

    // MARK: - Style 3: Morph Switcher (.morphSwitcher)

    func layoutMorphSwitcher(
        w: CGFloat,
        h: CGFloat,
        hasHardwareNotch: Bool,
        hardwareNotchHeight: CGFloat,
        isCompact: Bool,
        badgeText: String,
        previousBadge: String?,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        let size = CGSize(width: w, height: h)
        let ear = hasHardwareNotch ? Self.morphEarRadius : 0
        configureNotchBackground(
            size: size,
            hasHardwareNotch: hasHardwareNotch,
            bottomRadius: hasHardwareNotch ? 15.0 : (h / 2),
            topEarRadius: ear,
            nonNotchStrokeAlpha: 0.12
        )

        let trackW: CGFloat = isCompact ? 108 : 138
        let trackH: CGFloat = isCompact ? 22 : 26
        let extraDrop = hasHardwareNotch ? max(24, h - hardwareNotchHeight) : h
        let bandMidY: CGFloat = hasHardwareNotch ? (extraDrop / 2 + 1.5) : (h / 2)
        let trackFrame = CGRect(x: (w - trackW) / 2, y: bandMidY - trackH / 2, width: trackW, height: trackH)

        let inset: CGFloat = 2.0
        let slotW = (trackW - inset * 2) / 2
        let slotH = trackH - inset * 2
        let leftSlotFrameInView = CGRect(x: trackFrame.minX + inset, y: trackFrame.minY + inset, width: slotW, height: slotH)
        let rightSlotFrameInView = CGRect(x: trackFrame.minX + inset + slotW, y: trackFrame.minY + inset, width: slotW, height: slotH)

        morphThumbStartX = inset + slotW / 2
        morphThumbEndX = inset + slotW + slotW / 2

        withoutImplicitAnimations {
            morphTrackLayer.frame = trackFrame
            morphTrackLayer.cornerRadius = trackH / 2
            morphTrackLayer.isHidden = false

            morphThumbLayer.bounds = CGRect(x: 0, y: 0, width: slotW, height: slotH)
            morphThumbLayer.position = CGPoint(x: morphThumbEndX, y: trackH / 2)
            morphThumbLayer.cornerRadius = slotH / 2
            morphThumbLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
            morphThumbLayer.shadowColor = accentColor.cgColor
        }

        // Left slot (previous language or subtle globe icon)
        if let prev = previousBadge, prev != badgeText {
            let prevFont = NSFont.systemFont(ofSize: isCompact ? 10.5 : 11.5, weight: .medium)
            placeText(
                morphPrevLabel,
                text: prev,
                font: prevFont,
                color: NSColor.white.withAlphaComponent(0.44),
                frame: leftSlotFrameInView,
                centerVerticallyIn: leftSlotFrameInView
            )
        } else {
            let iconSize: CGFloat = isCompact ? 10.0 : 11.0
            let cfg = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            morphPrevIconView.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
            morphPrevIconView.frame = CGRect(
                x: leftSlotFrameInView.midX - (iconSize + 2) / 2,
                y: leftSlotFrameInView.midY - (iconSize + 2) / 2,
                width: iconSize + 2,
                height: iconSize + 2
            )
            morphPrevIconView.isHidden = false
        }

        // Right slot (active language badge above glowing thumb)
        let activeFont = NSFont.systemFont(ofSize: isCompact ? 11.0 : 12.0, weight: .bold)
        placeText(
            morphActiveLabel,
            text: badgeText,
            font: activeFont,
            color: .white,
            frame: rightSlotFrameInView,
            centerVerticallyIn: rightSlotFrameInView
        )
    }

    // MARK: - Style 4: Notch Edge (.minimalPulse)

    func layoutNotchEdge(
        w: CGFloat,
        h: CGFloat,
        hasHardwareNotch: Bool,
        hardwareNotchHeight: CGFloat,
        isCompact: Bool,
        badgeText: String,
        nameText: String,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        let size = CGSize(width: w, height: h)
        let ear = hasHardwareNotch ? Self.edgeEarRadius : 0
        let bottomRadius: CGFloat = hasHardwareNotch ? 11.0 : (h / 2)
        let rimPath: CGPath = hasHardwareNotch
            ? Self.openBottomRimPath(
                width: w,
                height: h,
                bottomCornerRadius: bottomRadius,
                topEarRadius: ear,
                inset: 1.0,
                sideHeight: max(10, h - hardwareNotchHeight)
            )
            : Self.openBottomArcPath(width: w, height: h, inset: 1.0)

        configureNotchBackground(
            size: size,
            hasHardwareNotch: hasHardwareNotch,
            bottomRadius: bottomRadius,
            topEarRadius: ear
        )
        configureEdgeRim(
            size: size,
            rimPath: rimPath,
            lineWidth: isCompact ? 1.8 : 2.2,
            accentColor: accentColor,
            secondaryColor: secondaryColor,
            shadowRadius: 4.5,
            shadowOpacity: 0.72,
            opacity: 1.0
        )

        let dropBandH = hasHardwareNotch ? max(16, h - hardwareNotchHeight) : h
        let bandRect = CGRect(
            x: hasHardwareNotch ? (ear + 10) : 10,
            y: hasHardwareNotch ? 2.5 : 1.5,
            width: max(30, w - (hasHardwareNotch ? (ear + 10) * 2 : 20)),
            height: dropBandH
        )

        if isCompact {
            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            placeText(
                centerEdgeLabel,
                text: badgeText,
                font: font,
                color: .white,
                frame: bandRect,
                centerVerticallyIn: bandRect
            )
        } else {
            let boldFont = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let medFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: badgeText, attributes: [.font: boldFont, .foregroundColor: accentColor]))
            attr.append(NSAttributedString(string: " · ", attributes: [.font: medFont, .foregroundColor: NSColor.white.withAlphaComponent(0.35)]))
            attr.append(NSAttributedString(string: nameText, attributes: [.font: medFont, .foregroundColor: NSColor.white.withAlphaComponent(0.84)]))

            let textH = ceil(medFont.ascender - medFont.descender + 1)
            centerEdgeLabel.attributedStringValue = attr
            centerEdgeLabel.alignment = .center
            centerEdgeLabel.lineBreakMode = .byTruncatingTail
            centerEdgeLabel.frame = CGRect(x: bandRect.minX, y: bandRect.midY - textH / 2, width: bandRect.width, height: textH)
            centerEdgeLabel.isHidden = false
        }
    }

    // MARK: - Style 5: Liquid Glass (.frostedGlass)

    func layoutFrostedGlass(
        w: CGFloat,
        h: CGFloat,
        isCompact: Bool,
        badgeText: String,
        nameText: String,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        configureFrostedGlassSurface(size: CGSize(width: w, height: h), rimLineWidth: 1.0)

        if isCompact {
            let dotSize: CGFloat = 7.0
            let font = NSFont.systemFont(ofSize: 11.0, weight: .bold)
            let textW = measuredTextWidth(badgeText, font: font) + 2
            let totalW = dotSize + 6 + textW
            let startX = max(10, (w - totalW) / 2)

            withoutImplicitAnimations {
                glassDotLayer.frame = CGRect(x: startX, y: (h - dotSize) / 2, width: dotSize, height: dotSize)
                glassDotLayer.cornerRadius = dotSize / 2
                glassDotLayer.backgroundColor = accentColor.cgColor
                glassDotLayer.isHidden = false
            }

            placeText(
                glassNameLabel,
                text: badgeText,
                font: font,
                color: .labelColor,
                frame: CGRect(x: startX + dotSize + 6, y: 0, width: textW, height: h),
                centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
            )
        } else {
            let badgeFont = NSFont.systemFont(ofSize: 11.0, weight: .bold)
            let nameFont = NSFont.systemFont(ofSize: 12.0, weight: .medium)
            let pillH: CGFloat = 22.0
            let pillW = max(28, measuredTextWidth(badgeText, font: badgeFont) + 14)

            let pillFrame = CGRect(x: 8, y: (h - pillH) / 2, width: pillW, height: pillH)
            glassBadgeContainer.frame = pillFrame
            glassBadgeContainer.layer?.cornerRadius = pillH / 2
            withoutImplicitAnimations {
                glassBadgeGradient.frame = CGRect(origin: .zero, size: pillFrame.size)
                glassBadgeGradient.colors = [accentColor.cgColor, secondaryColor.cgColor]
            }
            glassBadgeContainer.isHidden = false

            placeText(
                glassBadgeLabel,
                text: badgeText,
                font: badgeFont,
                color: .white,
                frame: CGRect(x: 0, y: 0, width: pillW, height: pillH),
                centerVerticallyIn: CGRect(x: 0, y: 0, width: pillW, height: pillH)
            )

            let nameX = pillFrame.maxX + 8
            let nameW = max(20, w - nameX - 14)
            placeText(
                glassNameLabel,
                text: nameText,
                font: nameFont,
                color: .labelColor,
                frame: CGRect(x: nameX, y: 0, width: nameW, height: h),
                centerVerticallyIn: CGRect(x: 0, y: 0, width: w, height: h)
            )
        }
    }
}
