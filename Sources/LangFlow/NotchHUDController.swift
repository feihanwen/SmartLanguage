import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import os
import QuartzCore

private final class NotchOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private struct NotchAnchorGeometry {
    let screenFrame: CGRect
    let hasHardwareNotch: Bool
    let anchorMinX: CGFloat
    let anchorMaxX: CGFloat
    let height: CGFloat
    let maxLeftSpace: CGFloat
    let maxRightSpace: CGFloat
}

private extension NSColor {
    static func fromNotchHex(_ hex: String) -> NSColor {
        guard let c = NotchColorPalette.rgbComponents(fromHex: hex) else {
            return NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
        }
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1.0)
    }
}

private enum NotchGeometryResolver {
    private static let ignoredOwnerNames: Set<String> = [
        "Window Server",
        "Control Center",
        "控制中心",
        "SystemUIServer",
        "Dock",
        "程序坞",
        "Finder",
        "访达",
        "Notification Center",
        "通知中心",
        "Spotlight",
        "聚焦",
        "TextInputMenuAgent",
        "CursorUIViewService",
        "LangFlow"
    ]

    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.dock",
        "com.apple.finder",
        "com.apple.Spotlight",
        "com.apple.notificationcenterui",
        "com.apple.TextInputMenuAgent",
        "com.apple.CursorUIViewService",
        "com.apple.WindowManager"
    ]

    private struct CachedAnchor {
        let screenFrame: CGRect
        let minX: CGFloat
        let maxX: CGFloat
        let timestamp: TimeInterval
    }

    @MainActor private static var cachedOverlayAnchor: CachedAnchor?
    @MainActor private static var isRefreshingOverlay: Bool = false
    private static let cacheTTL: TimeInterval = 4.0
    private static let scanQueue = DispatchQueue(label: "com.langflow.notch.scan", qos: .utility)

    @MainActor
    static func invalidateCache() {
        cachedOverlayAnchor = nil
        isRefreshingOverlay = false
    }

    static func resolveActiveScreen() -> NSScreen? {
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let windowList = CGWindowListCopyWindowInfo(
               [.optionOnScreenOnly, .excludeDesktopElements],
               kCGNullWindowID
           ) as? [[String: Any]] {
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            for info in windowList {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                      ownerPID == frontPID else {
                    continue
                }
                let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
                guard layer == 0 else { continue }
                if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                    continue
                }
                guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let quartzRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                      quartzRect.width >= 100,
                      quartzRect.height >= 60 else {
                    continue
                }
                let cocoaCenter = CGPoint(x: quartzRect.midX, y: primaryHeight - quartzRect.midY)
                if let matched = NSScreen.screens.first(where: { $0.frame.contains(cocoaCenter) }) {
                    return matched
                }
                break
            }
        }
        if let main = NSScreen.main {
            return main
        }
        let mouseLocation = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return underMouse
        }
        return NSScreen.screens.first
    }

    @MainActor
    static func resolveAnchor(for screen: NSScreen) -> NotchAnchorGeometry {
        let frame = screen.frame
        let topInset = screen.safeAreaInsets.top

        guard topInset > 0,
              let auxLeft = screen.auxiliaryTopLeftArea,
              let auxRight = screen.auxiliaryTopRightArea,
              auxRight.minX > auxLeft.maxX else {
            let pillHeight: CGFloat = 28
            return NotchAnchorGeometry(
                screenFrame: frame,
                hasHardwareNotch: false,
                anchorMinX: frame.midX,
                anchorMaxX: frame.midX,
                height: pillHeight,
                maxLeftSpace: max(120, frame.width * 0.4),
                maxRightSpace: max(120, frame.width * 0.4)
            )
        }

        var effectiveMinX = auxLeft.maxX
        var effectiveMaxX = auxRight.minX
        let screenSafetyMargin: CGFloat = 12
        let now = ProcessInfo.processInfo.systemUptime

        // Always return immediately (0ms) on the main thread; refresh overlay cache asynchronously.
        if let cached = cachedOverlayAnchor, cached.screenFrame == frame {
            effectiveMinX = min(effectiveMinX, cached.minX)
            effectiveMaxX = max(effectiveMaxX, cached.maxX)
            if (now - cached.timestamp) >= cacheTTL {
                refreshOverlayAnchorAsync(
                    screenFrame: frame,
                    topInset: topInset,
                    baseMinX: auxLeft.maxX,
                    baseMaxX: auxRight.minX
                )
            }
        } else {
            refreshOverlayAnchorAsync(
                screenFrame: frame,
                topInset: topInset,
                baseMinX: auxLeft.maxX,
                baseMaxX: auxRight.minX
            )
        }

        // Clamp so third-party status windows can never crush usable wing space to zero
        let clamped = NotchAnchorClamper.clampOverlayExpansion(
            screenMinX: frame.minX,
            screenMaxX: frame.maxX,
            baseMinX: auxLeft.maxX,
            baseMaxX: auxRight.minX,
            candidateMinX: effectiveMinX,
            candidateMaxX: effectiveMaxX,
            safetyMargin: screenSafetyMargin,
            minWingSpace: 90,
            maxExpansionFraction: 0.18
        )
        effectiveMinX = clamped.minX
        effectiveMaxX = clamped.maxX

        return NotchAnchorGeometry(
            screenFrame: frame,
            hasHardwareNotch: true,
            anchorMinX: effectiveMinX,
            anchorMaxX: effectiveMaxX,
            height: topInset,
            maxLeftSpace: max(0, effectiveMinX - (frame.minX + screenSafetyMargin)),
            maxRightSpace: max(0, (frame.maxX - screenSafetyMargin) - effectiveMaxX)
        )
    }

    @MainActor
    private static func refreshOverlayAnchorAsync(
        screenFrame frame: CGRect,
        topInset: CGFloat,
        baseMinX: CGFloat,
        baseMaxX: CGFloat
    ) {
        guard !isRefreshingOverlay else { return }
        isRefreshingOverlay = true

        let ignored = ignoredOwnerNames
        let ignoredBundles = ignoredBundleIDs
        scanQueue.async {
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            let selfPID = ProcessInfo.processInfo.processIdentifier
            let statusLevel = Int(CGWindowLevelForKey(.statusWindow))

            var effectiveMinX = baseMinX
            var effectiveMaxX = baseMaxX

            if let windowList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]] {
                let scanMinX = effectiveMinX - 180
                let scanMaxX = effectiveMaxX + 180
                let notchBottomCocoa = frame.maxY - topInset

                for info in windowList {
                    guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                          ownerPID != selfPID else {
                        continue
                    }
                    if let ownerName = info[kCGWindowOwnerName as String] as? String,
                       ignored.contains(ownerName) {
                        continue
                    }
                    if let bundleID = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier,
                       ignoredBundles.contains(bundleID) {
                        continue
                    }
                    let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
                    guard layer >= statusLevel else { continue }

                    if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                        continue
                    }

                    guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                          let quartzRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                          quartzRect.width > 12,
                          quartzRect.height > 12,
                          quartzRect.width < frame.width * 0.7 else {
                        continue
                    }

                    // Convert Quartz top-left rect into Cocoa bottom-left rect
                    let cocoaMinY = primaryHeight - quartzRect.maxY
                    let cocoaMaxY = primaryHeight - quartzRect.minY
                    let cocoaRect = CGRect(
                        x: quartzRect.minX,
                        y: cocoaMinY,
                        width: quartzRect.width,
                        height: cocoaMaxY - cocoaMinY
                    )

                    // Must live on this screen's top notch strip
                    guard cocoaRect.maxY >= frame.maxY - 6,
                          cocoaRect.minY <= frame.maxY,
                          cocoaRect.minY >= notchBottomCocoa - 260,
                          cocoaRect.maxX >= scanMinX,
                          cocoaRect.minX <= scanMaxX else {
                        continue
                    }

                    // Only expand if the overlay actually touches or extends past the notch edge
                    if cocoaRect.minX < effectiveMaxX && cocoaRect.maxX > effectiveMinX {
                        effectiveMinX = min(effectiveMinX, cocoaRect.minX)
                        effectiveMaxX = max(effectiveMaxX, cocoaRect.maxX)
                    }
                }
            }

            let resolvedMinX = effectiveMinX
            let resolvedMaxX = effectiveMaxX
            Task { @MainActor in
                cachedOverlayAnchor = CachedAnchor(
                    screenFrame: frame,
                    minX: resolvedMinX,
                    maxX: resolvedMaxX,
                    timestamp: ProcessInfo.processInfo.systemUptime
                )
                isRefreshingOverlay = false
            }
        }
    }
}

private final class NotchCanvasView: NSView {
    static let earRadius: CGFloat = 7.0

    private let backgroundLayer = CAShapeLayer()
    private let sweepContainer = CALayer()
    private let sweepMaskLayer = CAShapeLayer()
    private let sweepGradientLayer = CAGradientLayer()

    private let leftIconView = NSImageView()
    private let leftBadgeLabel = NSTextField(labelWithString: "")
    private let leftBadgeBg = NSView()

    private let rightBadgeLabel = NSTextField(labelWithString: "")
    private let rightBadgeBg = NSView()
    private let rightNameLabel = NSTextField(labelWithString: "")

    private let pillIconView = NSImageView()
    private let pillBadgeLabel = NSTextField(labelWithString: "")
    private let pillBadgeBg = NSView()
    private let pillNameLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = NSColor.clear.cgColor
        backgroundLayer.lineWidth = 1.0
        layer?.addSublayer(backgroundLayer)

        sweepContainer.mask = sweepMaskLayer
        sweepGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        sweepGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        sweepGradientLayer.opacity = 0.0
        sweepContainer.addSublayer(sweepGradientLayer)
        layer?.addSublayer(sweepContainer)

        configureImageView(leftIconView)
        configureImageView(pillIconView)

        configureBadge(container: leftBadgeBg, label: leftBadgeLabel)
        configureBadge(container: rightBadgeBg, label: rightBadgeLabel)
        configureBadge(container: pillBadgeBg, label: pillBadgeLabel)

        configureNameLabel(rightNameLabel)
        configureNameLabel(pillNameLabel)

        let views: [NSView] = [
            leftIconView, leftBadgeBg,
            rightBadgeBg, rightNameLabel,
            pillIconView, pillBadgeBg, pillNameLabel
        ]
        for v in views {
            v.wantsLayer = true
            addSubview(v)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureImageView(_ iv: NSImageView) {
        iv.imageScaling = .scaleProportionallyDown
        iv.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        iv.isHidden = true
    }

    private func configureBadge(container: NSView, label: NSTextField) {
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        container.layer?.cornerRadius = 4.5
        container.layer?.cornerCurve = .continuous
        container.layer?.borderWidth = 0.6
        container.layer?.borderColor = NSColor.clear.cgColor
        container.isHidden = true

        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        container.addSubview(label)
    }

    private func configureNameLabel(_ label: NSTextField) {
        label.textColor = NSColor.white.withAlphaComponent(0.92)
        label.alignment = .left
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isHidden = true
    }

    func hideAllSubviews() {
        leftIconView.isHidden = true
        leftBadgeBg.isHidden = true
        rightBadgeBg.isHidden = true
        rightNameLabel.isHidden = true
        pillIconView.isHidden = true
        pillBadgeBg.isHidden = true
        pillNameLabel.isHidden = true
    }

    func clearTransientAnimations() {
        layer?.removeAllAnimations()
        backgroundLayer.removeAllAnimations()
        sweepGradientLayer.removeAllAnimations()
        sweepGradientLayer.opacity = 0.0
        for v in subviews {
            v.layer?.removeAllAnimations()
        }
    }

    /// Resets transient animations and transform before resizing the hosting panel/view.
    /// Never mutates layer-backed NSView rootLayer anchorPoint/position to avoid AppKit coordinate drift.
    func prepareForFrameResize() {
        guard let rootLayer = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clearTransientAnimations()
        rootLayer.transform = CATransform3DIdentity
        rootLayer.opacity = 1.0
        CATransaction.commit()
    }

    func layoutPersistentDocked(
        panelSize: NSSize,
        hasHardwareNotch: Bool,
        dockSide: NotchDisplaySide,
        wingWidth: CGFloat,
        anchorRangeInPanel: ClosedRange<CGFloat>,
        descriptor: InputSourceDescriptor,
        accentColor: NSColor
    ) {
        hideAllSubviews()

        let h = panelSize.height
        let w = panelSize.width
        let ear: CGFloat = hasHardwareNotch ? Self.earRadius : 0
        let path: CGPath
        if hasHardwareNotch {
            let bottomRadius: CGFloat = min(9.5, h * 0.34)
            path = Self.flushNotchPathWithEars(
                width: w,
                height: h,
                bottomCornerRadius: bottomRadius,
                topEarRadius: ear
            )
        } else {
            let radius = h / 2
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1.0), height: max(1, h - 1.0)),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
        backgroundLayer.path = path
        backgroundLayer.strokeColor = hasHardwareNotch ? NSColor.clear.cgColor : accentColor.withAlphaComponent(0.38).cgColor
        backgroundLayer.lineWidth = hasHardwareNotch ? 1.0 : 0.8

        sweepContainer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.path = path
        sweepGradientLayer.opacity = 0.0
        CATransaction.commit()

        let badgeFont = NSFont.systemFont(ofSize: hasHardwareNotch ? 10.0 : 9.5, weight: .bold)
        let badgeHeight: CGFloat = hasHardwareNotch ? 16 : 15
        let badgeText = descriptor.shortBadge
        let badgeTextWidth = ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeWidth = max(hasHardwareNotch ? 20 : 19, badgeTextWidth + 8)

        let badgeFill = accentColor.withAlphaComponent(0.24).cgColor
        let badgeBorder = accentColor.withAlphaComponent(0.50).cgColor

        if !hasHardwareNotch {
            pillBadgeBg.layer?.backgroundColor = badgeFill
            pillBadgeBg.layer?.borderColor = badgeBorder
            let dotSize: CGFloat = 5.5
            let totalW = dotSize + 5 + badgeWidth
            let startX = max(7, (w - totalW) / 2)
            // Reuse pillIconView as a crisp colored dot via SF symbol
            let dotConfig = NSImage.SymbolConfiguration(pointSize: dotSize, weight: .bold)
            pillIconView.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(dotConfig)
            pillIconView.contentTintColor = accentColor
            pillIconView.frame = CGRect(x: startX, y: (h - dotSize - 1) / 2, width: dotSize + 1, height: dotSize + 1)
            pillIconView.isHidden = false
            layoutBadge(
                container: pillBadgeBg,
                label: pillBadgeLabel,
                text: badgeText,
                font: badgeFont,
                frame: CGRect(x: startX + dotSize + 5, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
            )
            return
        }

        if dockSide == .left {
            leftBadgeBg.layer?.backgroundColor = badgeFill
            leftBadgeBg.layer?.borderColor = badgeBorder
            let startX = ear + max(4, (wingWidth - badgeWidth) / 2)
            layoutBadge(
                container: leftBadgeBg,
                label: leftBadgeLabel,
                text: badgeText,
                font: badgeFont,
                frame: CGRect(x: startX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
            )
        } else {
            rightBadgeBg.layer?.backgroundColor = badgeFill
            rightBadgeBg.layer?.borderColor = badgeBorder
            let rightOriginX = anchorRangeInPanel.upperBound
            let startX = rightOriginX + max(4, (wingWidth - badgeWidth) / 2)
            layoutBadge(
                container: rightBadgeBg,
                label: rightBadgeLabel,
                text: badgeText,
                font: badgeFont,
                frame: CGRect(x: startX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
            )
        }
    }

    func layoutNotch(
        panelSize: NSSize,
        hasHardwareNotch: Bool,
        anchorRangeInPanel: ClosedRange<CGFloat>,
        leftWingWidth: CGFloat,
        rightWingWidth: CGFloat,
        descriptor: InputSourceDescriptor,
        settings: NotchHUDSettings,
        accentColor: NSColor
    ) {
        hideAllSubviews()

        let h = panelSize.height
        let w = panelSize.width
        let ear: CGFloat = hasHardwareNotch ? Self.earRadius : 0
        let path: CGPath
        if hasHardwareNotch {
            let bottomRadius: CGFloat = min(10.5, h * 0.35)
            path = Self.flushNotchPathWithEars(
                width: w,
                height: h,
                bottomCornerRadius: bottomRadius,
                topEarRadius: ear
            )
        } else {
            let radius = h / 2
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1.0), height: max(1, h - 1.0)),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
        backgroundLayer.path = path
        backgroundLayer.strokeColor = NSColor.clear.cgColor
        backgroundLayer.lineWidth = 1.0

        sweepContainer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.path = path
        sweepGradientLayer.opacity = 0.0
        CATransaction.commit()

        // Apply per-language semantic accent color
        let iconTint = accentColor.withAlphaComponent(0.95)
        let badgeFill = accentColor.withAlphaComponent(0.24).cgColor
        let badgeBorder = accentColor.withAlphaComponent(0.50).cgColor

        leftIconView.contentTintColor = iconTint
        pillIconView.contentTintColor = iconTint
        for badge in [leftBadgeBg, rightBadgeBg, pillBadgeBg] {
            badge.layer?.backgroundColor = badgeFill
            badge.layer?.borderColor = badgeBorder
        }

        let isCompact = (settings.size == .compact)
        let symbolPointSize: CGFloat = isCompact ? 10.5 : 12.0
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .semibold)
        let symbolName = descriptor.isIME ? "character.bubble.fill" : "globe"
        let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)

        let badgeFontSize: CGFloat = isCompact ? 10.0 : 11.0
        let nameFontSize: CGFloat = isCompact ? 10.5 : 11.5
        let badgeFont = NSFont.systemFont(ofSize: badgeFontSize, weight: .bold)
        let nameFont = NSFont.systemFont(ofSize: nameFontSize, weight: .medium)
        let badgeHeight: CGFloat = isCompact ? 16 : 18

        let badgeText = descriptor.shortBadge
        let badgeTextWidth = ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeWidth = max(isCompact ? 20 : 22, badgeTextWidth + (isCompact ? 8 : 10))
        let nameText = Self.shortDisplayName(from: descriptor.localizedName)

        if !hasHardwareNotch {
            // Centered floating pill layout on non-notched display
            var cursorX: CGFloat = 10
            let iconSize: CGFloat = isCompact ? 12 : 14
            pillIconView.image = symbolImage
            pillIconView.frame = CGRect(x: cursorX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
            pillIconView.isHidden = false
            cursorX += iconSize + 6

            layoutBadge(
                container: pillBadgeBg,
                label: pillBadgeLabel,
                text: badgeText,
                font: badgeFont,
                frame: CGRect(x: cursorX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
            )
            cursorX += badgeWidth

            if !isCompact {
                cursorX += 6
                let nameAvail = max(0, w - cursorX - 10)
                pillNameLabel.font = nameFont
                pillNameLabel.stringValue = nameText
                let nameHeight: CGFloat = ceil(nameFont.ascender - nameFont.descender + 1)
                pillNameLabel.frame = CGRect(x: cursorX, y: (h - nameHeight) / 2, width: nameAvail, height: nameHeight)
                pillNameLabel.isHidden = false
            }
            return
        }

        // Hardware notch flush wings layout (shifted inward past concave ear)
        let effectiveSide = resolvedEffectiveSide(requested: settings.side, leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
        let leftInnerOrigin = ear

        if effectiveSide == .both {
            if isCompact {
                let iconSize: CGFloat = 12
                let leftCenter = leftInnerOrigin + leftWingWidth / 2
                leftIconView.image = symbolImage
                leftIconView.frame = CGRect(x: leftCenter - iconSize / 2, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
                leftIconView.isHidden = false
            } else {
                let iconSize: CGFloat = 13
                let contentW = iconSize + 6 + badgeWidth
                let startX = leftInnerOrigin + max(8, (leftWingWidth - contentW) / 2)
                leftIconView.image = symbolImage
                leftIconView.frame = CGRect(x: startX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
                leftIconView.isHidden = false
                layoutBadge(
                    container: leftBadgeBg,
                    label: leftBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX + iconSize + 6, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
                )
            }

            let rightOriginX = anchorRangeInPanel.upperBound
            if isCompact {
                let startX = rightOriginX + max(6, (rightWingWidth - badgeWidth) / 2)
                layoutBadge(
                    container: rightBadgeBg,
                    label: rightBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
                )
            } else {
                let nameHeight: CGFloat = ceil(nameFont.ascender - nameFont.descender + 1)
                let startX = rightOriginX + 10
                let avail = max(0, rightWingWidth - 20)
                rightNameLabel.font = nameFont
                rightNameLabel.stringValue = nameText
                rightNameLabel.frame = CGRect(x: startX, y: (h - nameHeight) / 2, width: avail, height: nameHeight)
                rightNameLabel.isHidden = false
            }
        } else if effectiveSide == .left {
            if isCompact {
                let startX = leftInnerOrigin + max(8, (leftWingWidth - badgeWidth) / 2)
                layoutBadge(
                    container: leftBadgeBg,
                    label: leftBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
                )
            } else {
                let iconSize: CGFloat = 13
                var cursorX: CGFloat = leftInnerOrigin + 10
                leftIconView.image = symbolImage
                leftIconView.frame = CGRect(x: cursorX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
                leftIconView.isHidden = false
                cursorX += iconSize + 6
                layoutBadge(
                    container: leftBadgeBg,
                    label: leftBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: cursorX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
                )
                cursorX += badgeWidth + 6
                let nameHeight: CGFloat = ceil(nameFont.ascender - nameFont.descender + 1)
                let avail = max(0, leftInnerOrigin + leftWingWidth - cursorX - 8)
                if avail > 18 {
                    rightNameLabel.font = nameFont
                    rightNameLabel.stringValue = nameText
                    rightNameLabel.frame = CGRect(x: cursorX, y: (h - nameHeight) / 2, width: avail, height: nameHeight)
                    rightNameLabel.isHidden = false
                }
            }
        } else {
            let rightOriginX = anchorRangeInPanel.upperBound
            if isCompact {
                let startX = rightOriginX + max(6, (rightWingWidth - badgeWidth) / 2)
                layoutBadge(
                    container: rightBadgeBg,
                    label: rightBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
                )
            } else {
                let iconSize: CGFloat = 13
                var cursorX = rightOriginX + 10
                leftIconView.image = symbolImage
                leftIconView.frame = CGRect(x: cursorX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
                leftIconView.isHidden = false
                cursorX += iconSize + 6
                layoutBadge(
                    container: rightBadgeBg,
                    label: rightBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: cursorX, y: (h - badgeHeight) / 2, width: badgeWidth, height: badgeHeight)
                )
                cursorX += badgeWidth + 6
                let nameHeight: CGFloat = ceil(nameFont.ascender - nameFont.descender + 1)
                let avail = max(0, rightOriginX + rightWingWidth - cursorX - 10)
                if avail > 18 {
                    rightNameLabel.font = nameFont
                    rightNameLabel.stringValue = nameText
                    rightNameLabel.frame = CGRect(x: cursorX, y: (h - nameHeight) / 2, width: avail, height: nameHeight)
                    rightNameLabel.isHidden = false
                }
            }
        }
    }

    func playEntranceAnimation(hasHardwareNotch: Bool, isAlreadyVisible: Bool, accentColor: NSColor, glowEffect: NotchGlowEffect) {
        guard let rootLayer = layer else { return }

        // Pivot scale around top-center on hardware notch so it expands flush from the bezel
        let pivot = hasHardwareNotch
            ? CGPoint(x: bounds.midX, y: bounds.maxY)
            : CGPoint(x: bounds.midX, y: bounds.midY)

        rootLayer.removeAnimation(forKey: "notchExitTransform")
        rootLayer.removeAnimation(forKey: "notchExitOpacity")

        if !isAlreadyVisible {
            let scaleAnim = CASpringAnimation(keyPath: "transform")
            scaleAnim.fromValue = scaleTransform(sx: 0.84, sy: 0.90, around: pivot)
            scaleAnim.toValue = CATransform3DIdentity
            scaleAnim.damping = 17.5
            scaleAnim.stiffness = 340.0
            scaleAnim.mass = 0.85
            scaleAnim.duration = scaleAnim.settlingDuration

            let fadeAnim = CABasicAnimation(keyPath: "opacity")
            fadeAnim.fromValue = 0.0
            fadeAnim.toValue = 1.0
            fadeAnim.duration = 0.14
            fadeAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.transform = CATransform3DIdentity
            rootLayer.opacity = 1.0
            CATransaction.commit()

            rootLayer.add(scaleAnim, forKey: "notchEnterTransform")
            rootLayer.add(fadeAnim, forKey: "notchEnterOpacity")
        } else {
            // Subtle pop when rapidly switching languages while already visible or interrupting an exit animation
            let currentOpacity = rootLayer.presentation()?.opacity ?? rootLayer.opacity

            let pop = CASpringAnimation(keyPath: "transform")
            pop.fromValue = scaleTransform(sx: 0.96, sy: 0.96, around: pivot)
            pop.toValue = CATransform3DIdentity
            pop.damping = 18.0
            pop.stiffness = 420.0
            pop.mass = 0.7
            pop.duration = pop.settlingDuration

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.transform = CATransform3DIdentity
            rootLayer.opacity = 1.0
            CATransaction.commit()

            rootLayer.add(pop, forKey: "notchPopScale")

            if currentOpacity < 0.99 {
                let fadeBack = CABasicAnimation(keyPath: "opacity")
                fadeBack.fromValue = currentOpacity
                fadeBack.toValue = 1.0
                fadeBack.duration = 0.10
                fadeBack.timingFunction = CAMediaTimingFunction(name: .easeOut)
                rootLayer.add(fadeBack, forKey: "notchEnterOpacity")
            }
        }

        // Subtle wing content slide-in
        animateSlideIn(view: leftIconView, offsetX: hasHardwareNotch ? 6 : 0)
        animateSlideIn(view: leftBadgeBg, offsetX: hasHardwareNotch ? 6 : 0)
        animateSlideIn(view: rightBadgeBg, offsetX: hasHardwareNotch ? -6 : 0)
        animateSlideIn(view: rightNameLabel, offsetX: hasHardwareNotch ? -6 : 0)
        animateSlideIn(view: pillIconView, offsetX: 0)
        animateSlideIn(view: pillBadgeBg, offsetX: 0)
        animateSlideIn(view: pillNameLabel, offsetX: 0)

        playGlowEffect(glowEffect, accentColor: accentColor)
    }

    func playExitAnimation(hasHardwareNotch: Bool, completion: @escaping @Sendable () -> Void) {
        guard let rootLayer = layer else {
            completion()
            return
        }

        let pivot = hasHardwareNotch
            ? CGPoint(x: bounds.midX, y: bounds.maxY)
            : CGPoint(x: bounds.midX, y: bounds.midY)
        let targetTransform = scaleTransform(sx: 0.88, sy: 0.92, around: pivot)

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)

        let scaleOut = CABasicAnimation(keyPath: "transform")
        scaleOut.fromValue = CATransform3DIdentity
        scaleOut.toValue = targetTransform
        scaleOut.duration = 0.18
        scaleOut.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)

        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = rootLayer.opacity
        fadeOut.toValue = 0.0
        fadeOut.duration = 0.17
        fadeOut.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)

        rootLayer.transform = targetTransform
        rootLayer.opacity = 0.0

        rootLayer.add(scaleOut, forKey: "notchExitTransform")
        rootLayer.add(fadeOut, forKey: "notchExitOpacity")
        CATransaction.commit()
    }

    private func animateSlideIn(view: NSView, offsetX: CGFloat) {
        guard !view.isHidden, let l = view.layer else { return }
        l.removeAnimation(forKey: "wingSlide")
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.0
        opacity.toValue = 1.0
        opacity.duration = 0.16
        opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)

        if abs(offsetX) > 0.1 {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = offsetX
            slide.toValue = 0.0
            slide.duration = 0.22
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            let group = CAAnimationGroup()
            group.animations = [opacity, slide]
            group.duration = 0.22
            l.add(group, forKey: "wingSlide")
        } else {
            l.add(opacity, forKey: "wingSlide")
        }
    }

    private func playGlowEffect(_ effect: NotchGlowEffect, accentColor: NSColor) {
        backgroundLayer.removeAnimation(forKey: "borderFlashColor")
        sweepGradientLayer.removeAllAnimations()

        if effect == .borderFlash || effect == .both {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundLayer.lineWidth = 1.25
            backgroundLayer.strokeColor = NSColor.clear.cgColor
            CATransaction.commit()

            let colorAnim = CAKeyframeAnimation(keyPath: "strokeColor")
            colorAnim.values = [
                accentColor.withAlphaComponent(0.0).cgColor,
                accentColor.withAlphaComponent(0.85).cgColor,
                accentColor.withAlphaComponent(0.0).cgColor
            ]
            colorAnim.keyTimes = [0.0, 0.22, 1.0]
            colorAnim.duration = 0.52
            colorAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            backgroundLayer.add(colorAnim, forKey: "borderFlashColor")
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundLayer.strokeColor = NSColor.clear.cgColor
            CATransaction.commit()
        }

        if effect == .bottomSweep || effect == .both {
            let w = bounds.width
            let lineWidth = max(60, w * 0.45)
            let lineHeight: CGFloat = 2.0

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sweepGradientLayer.colors = [
                accentColor.withAlphaComponent(0.0).cgColor,
                accentColor.withAlphaComponent(0.95).cgColor,
                accentColor.withAlphaComponent(0.0).cgColor
            ]
            sweepGradientLayer.frame = CGRect(x: -lineWidth, y: 0, width: lineWidth, height: lineHeight)
            sweepGradientLayer.opacity = 1.0
            CATransaction.commit()

            let moveAnim = CABasicAnimation(keyPath: "position.x")
            moveAnim.fromValue = -lineWidth / 2
            moveAnim.toValue = w + lineWidth / 2
            moveAnim.duration = 0.42
            moveAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.35, 1.0)

            let fadeAnim = CAKeyframeAnimation(keyPath: "opacity")
            fadeAnim.values = [0.0, 1.0, 1.0, 0.0]
            fadeAnim.keyTimes = [0.0, 0.15, 0.72, 1.0]
            fadeAnim.duration = 0.42

            let group = CAAnimationGroup()
            group.animations = [moveAnim, fadeAnim]
            group.duration = 0.42
            group.isRemovedOnCompletion = true
            sweepGradientLayer.add(group, forKey: "bottomSweepAnim")

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sweepGradientLayer.opacity = 0.0
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sweepGradientLayer.opacity = 0.0
            CATransaction.commit()
        }
    }

    private func scaleTransform(sx: CGFloat, sy: CGFloat, around point: CGPoint) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, point.x, point.y, 0)
        t = CATransform3DScale(t, sx, sy, 1.0)
        t = CATransform3DTranslate(t, -point.x, -point.y, 0)
        return t
    }

    private func resolvedEffectiveSide(requested: NotchDisplaySide, leftWingWidth: CGFloat, rightWingWidth: CGFloat) -> NotchDisplaySide {
        switch requested {
        case .both:
            if leftWingWidth > 1 && rightWingWidth > 1 { return .both }
            return leftWingWidth >= rightWingWidth ? .left : .right
        case .left:
            return leftWingWidth > 1 ? .left : .right
        case .right:
            return rightWingWidth > 1 ? .right : .left
        }
    }

    private func layoutBadge(container: NSView, label: NSTextField, text: String, font: NSFont, frame: CGRect) {
        container.frame = frame
        container.isHidden = false
        label.font = font
        label.stringValue = text
        let textH = ceil(font.ascender - font.descender + 1)
        label.frame = CGRect(x: 0, y: (frame.height - textH) / 2 + 0.3, width: frame.width, height: textH)
    }

    static func shortDisplayName(from localizedName: String) -> String {
        let trimmed = localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dashRange = trimmed.range(of: " - ") {
            return String(trimmed[..<dashRange.lowerBound])
        }
        return trimmed
    }

    /// Flush bezel shape with Dynamic-Island-style concave top ears curving into the screen top edge.
    /// Coordinate space is AppKit bottom-left: y = 0 is bottom edge, y = h is top screen edge.
    private static func flushNotchPathWithEars(
        width w: CGFloat,
        height h: CGFloat,
        bottomCornerRadius br: CGFloat,
        topEarRadius er: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        let ear = min(er, h * 0.35, w * 0.12)
        let innerW = max(2, w - ear * 2)
        let bot = min(br, h - ear, innerW / 2)

        // Start at top-left outer ear tip on the top screen edge
        path.move(to: CGPoint(x: 0, y: h))
        // Flat top edge across the whole panel
        path.addLine(to: CGPoint(x: w, y: h))
        // Right concave ear curving inward & down
        path.addQuadCurve(to: CGPoint(x: w - ear, y: h - ear), control: CGPoint(x: w - ear, y: h))
        // Right vertical edge
        path.addLine(to: CGPoint(x: w - ear, y: bot))
        // Bottom-right rounded corner
        path.addQuadCurve(to: CGPoint(x: w - ear - bot, y: 0), control: CGPoint(x: w - ear, y: 0))
        // Bottom horizontal edge
        path.addLine(to: CGPoint(x: ear + bot, y: 0))
        // Bottom-left rounded corner
        path.addQuadCurve(to: CGPoint(x: ear, y: bot), control: CGPoint(x: ear, y: 0))
        // Left vertical edge
        path.addLine(to: CGPoint(x: ear, y: h - ear))
        // Left concave ear curving outward & up back to top edge
        path.addQuadCurve(to: CGPoint(x: 0, y: h), control: CGPoint(x: ear, y: h))
        path.closeSubpath()
        return path
    }
}

@MainActor
public final class NotchHUDController {
    private enum PresentationMode {
        case hidden
        case transientExpanded
        case persistentDocked
    }

    private var panel: NotchOverlayPanel?
    private var canvasView: NotchCanvasView?
    private var dismissTask: Task<Void, Never>?
    private var exitWatchdogTask: Task<Void, Never>?
    private var mode: PresentationMode = .hidden
    private var lastHasHardwareNotch: Bool = true
    private var lastDescriptor: InputSourceDescriptor?
    private var lastSettings: NotchHUDSettings?
    private var exitGeneration: UInt64 = 0
    private let holdDurationSeconds: TimeInterval = 0.95
    private static let logger = Logger(subsystem: "com.langflow.app", category: "notch")
    private static let hudWindowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
    private static let hudCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces,
        .fullScreenAuxiliary,
        .ignoresCycle
    ]

    public init() {
        Task { @MainActor [weak self] in
            self?.warmUp()
        }
    }

    public func warmUp() {
        let (panel, canvas) = ensurePanel()
        if let screen = NotchGeometryResolver.resolveActiveScreen() {
            let anchor = NotchGeometryResolver.resolveAnchor(for: screen)
            if mode == .hidden {
                let initialRect = CGRect(
                    x: anchor.screenFrame.midX - 50,
                    y: anchor.screenFrame.maxY - max(28, anchor.height),
                    width: 100,
                    height: max(28, anchor.height)
                )
                panel.setFrame(initialRect, display: false)
                canvas.isHidden = true
                panel.alphaValue = 0.0
                panel.orderFrontRegardless()
            }
        }
    }

    public func handleActiveSpaceChanged() {
        NotchGeometryResolver.invalidateCache()
        if mode == .persistentDocked,
           let descriptor = lastDescriptor,
           let settings = lastSettings,
           settings.isEnabled,
           settings.isPersistent {
            showPersistentDocked(descriptor: descriptor, settings: settings, animated: false)
        } else if let panel, mode == .hidden {
            // Keep the transparent overlay panel alive in the newly active Space / full-screen Space
            panel.collectionBehavior = Self.hudCollectionBehavior
            panel.level = Self.hudWindowLevel
            panel.alphaValue = 0.0
            panel.orderFrontRegardless()
        }
    }

    public func handleScreenOrWakeChange() {
        NotchGeometryResolver.invalidateCache()
        if mode == .persistentDocked,
           let descriptor = lastDescriptor,
           let settings = lastSettings,
           settings.isEnabled,
           settings.isPersistent {
            showPersistentDocked(descriptor: descriptor, settings: settings, animated: false)
        } else if mode == .transientExpanded {
            hideImmediately()
        }
    }

    public func syncPersistentDisplay(descriptor: InputSourceDescriptor?, settings: NotchHUDSettings) {
        lastSettings = settings
        if let descriptor {
            lastDescriptor = descriptor
        }
        guard settings.isEnabled, settings.isPersistent else {
            if mode == .persistentDocked {
                hideImmediately()
            }
            return
        }
        guard let targetDescriptor = descriptor ?? lastDescriptor else { return }
        if mode != .transientExpanded {
            showPersistentDocked(descriptor: targetDescriptor, settings: settings, animated: false)
        }
    }

    public func show(descriptor: InputSourceDescriptor, settings: NotchHUDSettings, forceShow: Bool = false) {
        guard settings.isEnabled || forceShow else {
            hideImmediately()
            return
        }
        guard let screen = NotchGeometryResolver.resolveActiveScreen() else { return }

        let anchor = NotchGeometryResolver.resolveAnchor(for: screen)
        let (leftWing, rightWing) = computeWingWidths(anchor: anchor, descriptor: descriptor, settings: settings)
        let ear = anchor.hasHardwareNotch ? NotchCanvasView.earRadius : 0

        let expandedFrame: CGRect
        let anchorRangeInPanel: ClosedRange<CGFloat>

        if anchor.hasHardwareNotch {
            let panelMinX = anchor.anchorMinX - leftWing - ear
            let panelMaxX = anchor.anchorMaxX + rightWing + ear
            let panelY = anchor.screenFrame.maxY - anchor.height
            expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelMaxX - panelMinX, height: anchor.height)
            let anchorStartInPanel = ear + leftWing
            anchorRangeInPanel = anchorStartInPanel...(anchorStartInPanel + (anchor.anchorMaxX - anchor.anchorMinX))
        } else {
            let pillWidth = computePillWidth(descriptor: descriptor, settings: settings)
            let pillY = anchor.screenFrame.maxY - 6 - anchor.height
            expandedFrame = CGRect(x: anchor.screenFrame.midX - pillWidth / 2, y: pillY, width: pillWidth, height: anchor.height)
            anchorRangeInPanel = 0...0
        }

        let hex = NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors)
        let accentColor = NSColor.fromNotchHex(hex)

        let (panel, canvas) = ensurePanel()
        let wasVisible = (mode != .hidden && panel.alphaValue > 0.01)
        lastHasHardwareNotch = anchor.hasHardwareNotch
        lastDescriptor = descriptor
        lastSettings = settings
        exitGeneration &+= 1
        dismissTask?.cancel()
        exitWatchdogTask?.cancel()

        // Reset transform and animations before resizing to avoid coordinate drift after width changes
        canvas.prepareForFrameResize()
        canvas.isHidden = false
        if panel.frame != expandedFrame {
            panel.setFrame(expandedFrame, display: true)
        }
        canvas.frame = CGRect(origin: .zero, size: expandedFrame.size)
        canvas.layoutNotch(
            panelSize: expandedFrame.size,
            hasHardwareNotch: anchor.hasHardwareNotch,
            anchorRangeInPanel: anchorRangeInPanel,
            leftWingWidth: leftWing,
            rightWingWidth: rightWing,
            descriptor: descriptor,
            settings: settings,
            accentColor: accentColor
        )

        // Always re-assert collectionBehavior, level & front order to survive Space switches & full-screen apps
        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        mode = .transientExpanded

        Self.logger.info("NotchHUD show: badge=\(descriptor.shortBadge, privacy: .public) notch=\(anchor.hasHardwareNotch) frame=\(Int(expandedFrame.minX)),\(Int(expandedFrame.minY)),\(Int(expandedFrame.width))x\(Int(expandedFrame.height))")

        canvas.playEntranceAnimation(
            hasHardwareNotch: anchor.hasHardwareNotch,
            isAlreadyVisible: wasVisible,
            accentColor: accentColor,
            glowEffect: settings.glowEffect
        )

        dismissTask = Task { @MainActor [weak self] in
            let holdMs = Int(((self?.holdDurationSeconds ?? 0.95) * 1000.0).rounded())
            try? await Task.sleep(for: .milliseconds(holdMs))
            guard let self, !Task.isCancelled else { return }
            if settings.isEnabled && settings.isPersistent {
                let currentDesc = self.lastDescriptor ?? descriptor
                self.showPersistentDocked(descriptor: currentDesc, settings: settings, animated: true)
            } else {
                self.animateOut()
            }
        }
    }

    private func showPersistentDocked(descriptor: InputSourceDescriptor, settings: NotchHUDSettings, animated: Bool) {
        guard let screen = NotchGeometryResolver.resolveActiveScreen() else { return }

        let anchor = NotchGeometryResolver.resolveAnchor(for: screen)
        let ear = anchor.hasHardwareNotch ? NotchCanvasView.earRadius : 0
        let badgeFont = NSFont.systemFont(ofSize: anchor.hasHardwareNotch ? 10.0 : 9.5, weight: .bold)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeW = max(anchor.hasHardwareNotch ? 20 : 19, badgeTextW + 8)

        let dockSide: NotchDisplaySide = (settings.side == .left) ? .left : .right
        let dockedFrame: CGRect
        let anchorRangeInPanel: ClosedRange<CGFloat>
        let wingWidth: CGFloat

        if anchor.hasHardwareNotch {
            let desiredWing = max(34, badgeW + 14)
            let avail = dockSide == .left
                ? max(0, anchor.maxLeftSpace - ear)
                : max(0, anchor.maxRightSpace - ear)
            wingWidth = min(desiredWing, avail)
            let leftW: CGFloat = (dockSide == .left) ? wingWidth : 0
            let rightW: CGFloat = (dockSide == .right) ? wingWidth : 0
            let panelMinX = anchor.anchorMinX - leftW - ear
            let panelMaxX = anchor.anchorMaxX + rightW + ear
            let panelY = anchor.screenFrame.maxY - anchor.height
            dockedFrame = CGRect(x: panelMinX, y: panelY, width: panelMaxX - panelMinX, height: anchor.height)
            let anchorStartInPanel = ear + leftW
            anchorRangeInPanel = anchorStartInPanel...(anchorStartInPanel + (anchor.anchorMaxX - anchor.anchorMinX))
        } else {
            wingWidth = 0
            let pillH: CGFloat = 22
            let pillW = max(44, 7 + 6 + 5 + badgeW + 8)
            let pillY = anchor.screenFrame.maxY - 4 - pillH
            dockedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
            anchorRangeInPanel = 0...0
        }

        let hex = NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors)
        let accentColor = NSColor.fromNotchHex(hex)

        let (panel, canvas) = ensurePanel()
        lastHasHardwareNotch = anchor.hasHardwareNotch
        lastDescriptor = descriptor
        lastSettings = settings
        exitGeneration &+= 1
        dismissTask?.cancel()
        dismissTask = nil
        exitWatchdogTask?.cancel()
        exitWatchdogTask = nil

        canvas.prepareForFrameResize()
        canvas.isHidden = false
        if panel.frame != dockedFrame {
            panel.setFrame(dockedFrame, display: true)
        }
        canvas.frame = CGRect(origin: .zero, size: dockedFrame.size)
        canvas.layoutPersistentDocked(
            panelSize: dockedFrame.size,
            hasHardwareNotch: anchor.hasHardwareNotch,
            dockSide: dockSide,
            wingWidth: wingWidth,
            anchorRangeInPanel: anchorRangeInPanel,
            descriptor: descriptor,
            accentColor: accentColor
        )

        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
        let targetAlpha: CGFloat = anchor.hasHardwareNotch ? 1.0 : 0.88
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = targetAlpha
            }
        } else {
            panel.alphaValue = targetAlpha
        }
        panel.orderFrontRegardless()
        mode = .persistentDocked
    }

    public func hideImmediately() {
        dismissTask?.cancel()
        dismissTask = nil
        exitWatchdogTask?.cancel()
        exitWatchdogTask = nil
        exitGeneration &+= 1
        canvasView?.clearTransientAnimations()
        canvasView?.isHidden = true
        panel?.alphaValue = 0.0
        mode = .hidden
    }

    private func animateOut() {
        guard let panel, let canvas = canvasView, mode != .hidden else { return }
        let generation = exitGeneration
        let hasNotch = lastHasHardwareNotch

        exitWatchdogTask?.cancel()
        exitWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !Task.isCancelled, self.exitGeneration == generation else { return }
            self.canvasView?.clearTransientAnimations()
            self.canvasView?.isHidden = true
            panel.alphaValue = 0.0
            self.mode = .hidden
        }

        canvas.playExitAnimation(hasHardwareNotch: hasNotch) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.exitGeneration == generation else { return }
                self.exitWatchdogTask?.cancel()
                self.exitWatchdogTask = nil
                self.canvasView?.clearTransientAnimations()
                self.canvasView?.isHidden = true
                panel.alphaValue = 0.0
                self.mode = .hidden
            }
        }
    }

    private func ensurePanel() -> (NotchOverlayPanel, NotchCanvasView) {
        if let panel, let canvasView {
            return (panel, canvasView)
        }
        let newPanel = NotchOverlayPanel(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.level = Self.hudWindowLevel
        newPanel.collectionBehavior = Self.hudCollectionBehavior
        newPanel.alphaValue = 0.0

        let newCanvas = NotchCanvasView(frame: CGRect(x: 0, y: 0, width: 100, height: 32))
        newCanvas.isHidden = true
        newPanel.contentView = newCanvas

        self.panel = newPanel
        self.canvasView = newCanvas
        return (newPanel, newCanvas)
    }

    private func computeWingWidths(
        anchor: NotchAnchorGeometry,
        descriptor: InputSourceDescriptor,
        settings: NotchHUDSettings
    ) -> (CGFloat, CGFloat) {
        guard anchor.hasHardwareNotch else { return (0, 0) }

        let ear = NotchCanvasView.earRadius
        let availableLeft = max(0, anchor.maxLeftSpace - ear)
        let availableRight = max(0, anchor.maxRightSpace - ear)

        let isCompact = (settings.size == .compact)
        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 10.0 : 11.0, weight: .bold)
        let nameFont = NSFont.systemFont(ofSize: isCompact ? 10.5 : 11.5, weight: .medium)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeW = max(isCompact ? 20 : 22, badgeTextW + (isCompact ? 8 : 10))
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let nameTextW = ceil((shortName as NSString).size(withAttributes: [.font: nameFont]).width)

        let rawLeft: CGFloat
        let rawRight: CGFloat

        switch settings.side {
        case .both:
            if isCompact {
                rawLeft = 38
                rawRight = max(40, badgeW + 16)
            } else {
                rawLeft = max(56, 10 + 13 + 6 + badgeW + 10)
                rawRight = min(115, max(52, nameTextW + 20))
            }
        case .left:
            rawRight = 0
            if isCompact {
                rawLeft = max(46, badgeW + 18)
            } else {
                rawLeft = min(145, max(78, 10 + 13 + 6 + badgeW + 6 + nameTextW + 12))
            }
        case .right:
            rawLeft = 0
            if isCompact {
                rawRight = max(46, badgeW + 18)
            } else {
                rawRight = min(145, max(78, 10 + 13 + 6 + badgeW + 6 + nameTextW + 12))
            }
        }

        let clampedLeft = min(rawLeft, availableLeft)
        let clampedRight = min(rawRight, availableRight)
        return (clampedLeft, clampedRight)
    }

    private func computePillWidth(descriptor: InputSourceDescriptor, settings: NotchHUDSettings) -> CGFloat {
        let isCompact = (settings.size == .compact)
        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 10.0 : 11.0, weight: .bold)
        let nameFont = NSFont.systemFont(ofSize: isCompact ? 10.5 : 11.5, weight: .medium)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeW = max(isCompact ? 20 : 22, badgeTextW + (isCompact ? 8 : 10))
        if isCompact {
            return 10 + 12 + 6 + badgeW + 10
        }
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let nameTextW = ceil((shortName as NSString).size(withAttributes: [.font: nameFont]).width)
        return min(220, 10 + 14 + 6 + badgeW + 6 + nameTextW + 12)
    }
}
