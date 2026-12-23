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

                    let cocoaMinY = primaryHeight - quartzRect.maxY
                    let cocoaMaxY = primaryHeight - quartzRect.minY
                    let cocoaRect = CGRect(
                        x: quartzRect.minX,
                        y: cocoaMinY,
                        width: quartzRect.width,
                        height: cocoaMaxY - cocoaMinY
                    )

                    guard cocoaRect.maxY >= frame.maxY - 6,
                          cocoaRect.minY <= frame.maxY,
                          cocoaRect.minY >= notchBottomCocoa - 260,
                          cocoaRect.maxX >= scanMinX,
                          cocoaRect.minX <= scanMaxX else {
                        continue
                    }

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

    // Base silhouette & frosted glass
    private let glassView = NSVisualEffectView()
    private let glassBorderLayer = CAShapeLayer()
    private let backgroundLayer = CAShapeLayer()

    // Subtle ambient bottom glow (masked inside silhouette)
    private let ambientContainer = CALayer()
    private let ambientMaskLayer = CAShapeLayer()
    private let ambientGradientLayer = CAGradientLayer()

    // Flowing Aurora contour stroke
    private let auroraGradientLayer = CAGradientLayer()
    private let auroraStrokeMask = CAShapeLayer()

    // Bottom sweep glow
    private let sweepContainer = CALayer()
    private let sweepMaskLayer = CAShapeLayer()
    private let sweepGradientLayer = CAGradientLayer()

    // Luminous accent bar (used by Dynamic Drop & Minimal Pulse)
    private let accentBarLayer = CAGradientLayer()

    // Content subviews
    private let leftIconView = NSImageView()
    private let leftBadgeLabel = NSTextField(labelWithString: "")
    private let leftBadgeBg = NSView()

    private let rightBadgeLabel = NSTextField(labelWithString: "")
    private let rightBadgeBg = NSView()
    private let rightNameLabel = NSTextField(labelWithString: "")

    private let pillIconView = NSImageView()
    private let pillPrevLabel = NSTextField(labelWithString: "")
    private let pillBadgeLabel = NSTextField(labelWithString: "")
    private let pillBadgeBg = NSView()
    private let pillNameLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        // Frosted glass backdrop (shown only in .frostedGlass style)
        glassView.material = .hudWindow
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.wantsLayer = true
        glassView.layer?.masksToBounds = true
        glassView.isHidden = true
        addSubview(glassView)

        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = NSColor.clear.cgColor
        backgroundLayer.lineWidth = 1.0
        layer?.addSublayer(backgroundLayer)

        glassBorderLayer.fillColor = NSColor.clear.cgColor
        glassBorderLayer.strokeColor = NSColor.white.withAlphaComponent(0.22).cgColor
        glassBorderLayer.lineWidth = 0.85
        glassBorderLayer.isHidden = true
        layer?.addSublayer(glassBorderLayer)

        // Ambient bottom inner glow
        ambientContainer.mask = ambientMaskLayer
        ambientGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        ambientGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        ambientGradientLayer.opacity = 0.0
        ambientContainer.addSublayer(ambientGradientLayer)
        layer?.addSublayer(ambientContainer)

        // Aurora flowing contour border
        auroraStrokeMask.fillColor = NSColor.clear.cgColor
        auroraStrokeMask.strokeColor = NSColor.white.cgColor
        auroraStrokeMask.lineWidth = 2.2
        auroraGradientLayer.mask = auroraStrokeMask
        auroraGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        auroraGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        auroraGradientLayer.opacity = 0.0
        layer?.addSublayer(auroraGradientLayer)

        // Sweep glow
        sweepContainer.mask = sweepMaskLayer
        sweepGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        sweepGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        sweepGradientLayer.opacity = 0.0
        sweepContainer.addSublayer(sweepGradientLayer)
        layer?.addSublayer(sweepContainer)

        // Luminous pill accent bar
        accentBarLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        accentBarLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        accentBarLayer.cornerRadius = 1.5
        accentBarLayer.isHidden = true
        layer?.addSublayer(accentBarLayer)

        configureImageView(leftIconView)
        configureImageView(pillIconView)

        configureBadge(container: leftBadgeBg, label: leftBadgeLabel)
        configureBadge(container: rightBadgeBg, label: rightBadgeLabel)
        configureBadge(container: pillBadgeBg, label: pillBadgeLabel)

        configureNameLabel(rightNameLabel)
        configureNameLabel(pillNameLabel)

        pillPrevLabel.textColor = NSColor.white.withAlphaComponent(0.48)
        pillPrevLabel.alignment = .right
        pillPrevLabel.lineBreakMode = .byClipping
        pillPrevLabel.maximumNumberOfLines = 1
        pillPrevLabel.isHidden = true

        let views: [NSView] = [
            leftIconView, leftBadgeBg,
            rightBadgeBg, rightNameLabel,
            pillIconView, pillPrevLabel, pillBadgeBg, pillNameLabel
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
        container.layer?.cornerRadius = 5.0
        container.layer?.cornerCurve = .continuous
        container.layer?.borderWidth = 0.65
        container.layer?.borderColor = NSColor.clear.cgColor
        container.isHidden = true

        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        container.addSubview(label)
    }

    private func configureNameLabel(_ label: NSTextField) {
        label.textColor = NSColor.white.withAlphaComponent(0.93)
        label.alignment = .left
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isHidden = true
    }

    func hideAllSubviews() {
        glassView.isHidden = true
        glassBorderLayer.isHidden = true
        accentBarLayer.isHidden = true
        leftIconView.isHidden = true
        leftBadgeBg.isHidden = true
        rightBadgeBg.isHidden = true
        rightNameLabel.isHidden = true
        pillIconView.isHidden = true
        pillPrevLabel.isHidden = true
        pillBadgeBg.isHidden = true
        pillNameLabel.isHidden = true
    }

    func clearTransientAnimations() {
        layer?.removeAllAnimations()
        backgroundLayer.removeAllAnimations()
        auroraGradientLayer.removeAllAnimations()
        auroraGradientLayer.opacity = 0.0
        ambientGradientLayer.removeAllAnimations()
        sweepGradientLayer.removeAllAnimations()
        sweepGradientLayer.opacity = 0.0
        accentBarLayer.removeAllAnimations()
        for v in subviews {
            v.layer?.removeAllAnimations()
        }
    }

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
        style: NotchHUDStyle,
        dockSide: NotchDisplaySide,
        wingWidth: CGFloat,
        anchorRangeInPanel: ClosedRange<CGFloat>,
        descriptor: InputSourceDescriptor,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        hideAllSubviews()

        let h = panelSize.height
        let w = panelSize.width
        let isFrosted = (style == .frostedGlass)
        let useNotchShape = hasHardwareNotch && !isFrosted
        let ear: CGFloat = useNotchShape ? Self.earRadius : 0

        let path: CGPath
        if useNotchShape {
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
        if isFrosted {
            glassView.frame = CGRect(origin: .zero, size: panelSize)
            glassView.layer?.cornerRadius = h / 2
            glassView.layer?.cornerCurve = .continuous
            glassView.isHidden = false
            backgroundLayer.fillColor = NSColor.black.withAlphaComponent(0.32).cgColor
            backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
            backgroundLayer.path = path
            backgroundLayer.strokeColor = NSColor.clear.cgColor
            glassBorderLayer.frame = CGRect(origin: .zero, size: panelSize)
            glassBorderLayer.path = path
            glassBorderLayer.strokeColor = accentColor.withAlphaComponent(0.42).cgColor
            glassBorderLayer.isHidden = false
        } else {
            backgroundLayer.fillColor = NSColor.black.cgColor
            backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
            backgroundLayer.path = path
            backgroundLayer.strokeColor = useNotchShape ? NSColor.clear.cgColor : accentColor.withAlphaComponent(0.38).cgColor
            backgroundLayer.lineWidth = useNotchShape ? 1.0 : 0.8
        }

        ambientContainer.frame = CGRect(origin: .zero, size: panelSize)
        ambientMaskLayer.frame = CGRect(origin: .zero, size: panelSize)
        ambientMaskLayer.path = path
        ambientGradientLayer.frame = CGRect(origin: .zero, size: panelSize)
        ambientGradientLayer.colors = [
            accentColor.withAlphaComponent(style == .auroraGlow ? 0.24 : 0.14).cgColor,
            NSColor.clear.cgColor
        ]
        ambientGradientLayer.opacity = isFrosted ? 0.0 : 1.0

        sweepContainer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.path = path
        sweepGradientLayer.opacity = 0.0
        auroraGradientLayer.opacity = 0.0
        CATransaction.commit()

        let badgeFont = NSFont.systemFont(ofSize: useNotchShape ? 10.0 : 9.5, weight: .bold)
        let badgeHeight: CGFloat = useNotchShape ? 16 : 15
        let badgeText = descriptor.shortBadge
        let badgeTextWidth = ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeWidth = max(useNotchShape ? 20 : 19, badgeTextWidth + 8)

        let badgeFill = accentColor.withAlphaComponent(0.24).cgColor
        let badgeBorder = accentColor.withAlphaComponent(0.50).cgColor

        if !useNotchShape {
            pillBadgeBg.layer?.backgroundColor = badgeFill
            pillBadgeBg.layer?.borderColor = badgeBorder
            let dotSize: CGFloat = 5.5
            let totalW = dotSize + 5 + badgeWidth
            let startX = max(7, (w - totalW) / 2)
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

        if style == .minimalPulse {
            let barW: CGFloat = max(14, badgeWidth - 2)
            let startX: CGFloat
            if dockSide == .left {
                startX = ear + max(4, (wingWidth - badgeWidth) / 2)
                leftBadgeBg.layer?.backgroundColor = NSColor.clear.cgColor
                leftBadgeBg.layer?.borderColor = NSColor.clear.cgColor
                layoutBadge(
                    container: leftBadgeBg,
                    label: leftBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX, y: (h - badgeHeight) / 2 + 1.5, width: badgeWidth, height: badgeHeight)
                )
            } else {
                let rightOriginX = anchorRangeInPanel.upperBound
                startX = rightOriginX + max(4, (wingWidth - badgeWidth) / 2)
                rightBadgeBg.layer?.backgroundColor = NSColor.clear.cgColor
                rightBadgeBg.layer?.borderColor = NSColor.clear.cgColor
                layoutBadge(
                    container: rightBadgeBg,
                    label: rightBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX, y: (h - badgeHeight) / 2 + 1.5, width: badgeWidth, height: badgeHeight)
                )
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            accentBarLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
            accentBarLayer.frame = CGRect(x: startX + (badgeWidth - barW) / 2, y: 3.0, width: barW, height: 2.5)
            accentBarLayer.cornerRadius = 1.25
            accentBarLayer.isHidden = false
            CATransaction.commit()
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
        let h = panelSize.height
        let w = panelSize.width
        let isFrosted = (style == .frostedGlass)
        let isDynamicDrop = (style == .dynamicDrop)
        let isMinimalPulse = (style == .minimalPulse)
        let isAurora = (style == .auroraGlow)
        let useNotchShape = hasHardwareNotch && !isFrosted
        let ear: CGFloat = useNotchShape ? Self.earRadius : 0

        let path: CGPath
        if useNotchShape {
            let bottomRadius: CGFloat = isDynamicDrop ? min(16.0, h * 0.34) : min(10.5, h * 0.35)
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

        if isFrosted {
            glassView.frame = CGRect(origin: .zero, size: panelSize)
            glassView.layer?.cornerRadius = h / 2
            glassView.layer?.cornerCurve = .continuous
            glassView.isHidden = false
            backgroundLayer.fillColor = NSColor.black.withAlphaComponent(0.28).cgColor
            backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
            backgroundLayer.path = path
            backgroundLayer.strokeColor = NSColor.clear.cgColor
            backgroundLayer.shadowOpacity = 0.0

            glassBorderLayer.frame = CGRect(origin: .zero, size: panelSize)
            glassBorderLayer.path = path
            glassBorderLayer.strokeColor = accentColor.withAlphaComponent(0.45).cgColor
            glassBorderLayer.lineWidth = 0.9
            glassBorderLayer.isHidden = false
        } else {
            backgroundLayer.fillColor = NSColor.black.cgColor
            backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
            backgroundLayer.path = path
            backgroundLayer.strokeColor = NSColor.clear.cgColor
            backgroundLayer.lineWidth = 1.0
            if isAurora {
                backgroundLayer.shadowColor = accentColor.cgColor
                backgroundLayer.shadowRadius = 7.0
                backgroundLayer.shadowOpacity = 0.45
                backgroundLayer.shadowOffset = CGSize(width: 0, height: -1)
            } else {
                backgroundLayer.shadowOpacity = 0.0
            }
        }

        // Subtle ambient gradient inside silhouette (gives depth to Classic Wings, Aurora, Dynamic Drop)
        ambientContainer.frame = CGRect(origin: .zero, size: panelSize)
        ambientMaskLayer.frame = CGRect(origin: .zero, size: panelSize)
        ambientMaskLayer.path = path
        ambientGradientLayer.frame = CGRect(origin: .zero, size: panelSize)
        let ambientAlpha: CGFloat = isAurora ? 0.28 : (isDynamicDrop ? 0.20 : (isMinimalPulse ? 0.14 : 0.16))
        ambientGradientLayer.colors = [
            accentColor.withAlphaComponent(ambientAlpha).cgColor,
            secondaryColor.withAlphaComponent(ambientAlpha * 0.35).cgColor,
            NSColor.clear.cgColor
        ]
        ambientGradientLayer.locations = [0.0, 0.38, 0.85]
        ambientGradientLayer.opacity = isFrosted ? 0.0 : 1.0

        // Aurora contour setup
        auroraGradientLayer.frame = CGRect(origin: .zero, size: panelSize)
        auroraStrokeMask.frame = CGRect(origin: .zero, size: panelSize)
        auroraStrokeMask.path = path
        auroraStrokeMask.lineWidth = isAurora ? 2.4 : 1.6
        auroraGradientLayer.colors = [
            accentColor.cgColor,
            secondaryColor.cgColor,
            NSColor.white.withAlphaComponent(0.85).cgColor,
            accentColor.cgColor
        ]
        auroraGradientLayer.opacity = 0.0

        sweepContainer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.frame = CGRect(origin: .zero, size: panelSize)
        sweepMaskLayer.path = path
        sweepGradientLayer.opacity = 0.0
        CATransaction.commit()

        // Apply per-language semantic accent color
        let iconTint = accentColor.withAlphaComponent(0.95)
        let badgeFill = accentColor.withAlphaComponent(isFrosted ? 0.30 : 0.24).cgColor
        let badgeBorder = accentColor.withAlphaComponent(isAurora ? 0.72 : 0.52).cgColor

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

        // Style 3: Dynamic Drop (expanded vertical Dynamic Island card below the hardware notch)
        if isDynamicDrop {
            let contentBandHeight: CGFloat = hasHardwareNotch ? max(22, h - hardwareNotchHeight + 4) : h
            let contentCenterY: CGFloat = hasHardwareNotch ? (contentBandHeight / 2 + 2) : (h / 2 + 1)

            let dropBadgeFont = NSFont.systemFont(ofSize: isCompact ? 10.5 : 11.5, weight: .bold)
            let dropNameFont = NSFont.systemFont(ofSize: isCompact ? 11.0 : 12.0, weight: .semibold)
            let dropBadgeH: CGFloat = isCompact ? 17 : 19
            let dropBadgeTextW = ceil((badgeText as NSString).size(withAttributes: [.font: dropBadgeFont]).width)
            let dropBadgeW = max(24, dropBadgeTextW + 10)
            let iconSize: CGFloat = isCompact ? 12 : 14

            let showPrevTransition = !isCompact, prevText = (previousBadge != nil && previousBadge != badgeText) ? "\(previousBadge!) →" : nil
            let prevFont = NSFont.systemFont(ofSize: 10.0, weight: .medium)
            let prevW: CGFloat = (showPrevTransition && prevText != nil)
                ? ceil(((prevText!) as NSString).size(withAttributes: [.font: prevFont]).width) + 2
                : 0
            let nameW: CGFloat = isCompact ? 0 : min(100, ceil((nameText as NSString).size(withAttributes: [.font: dropNameFont]).width) + 2)

            var totalContentW = iconSize + 6 + dropBadgeW
            if prevW > 0 { totalContentW += prevW + 5 }
            if nameW > 0 { totalContentW += 7 + nameW }

            var cursorX = max(ear + 10, (w - totalContentW) / 2)
            pillIconView.image = symbolImage
            pillIconView.frame = CGRect(x: cursorX, y: contentCenterY - iconSize / 2, width: iconSize, height: iconSize)
            pillIconView.isHidden = false
            cursorX += iconSize + 6

            if prevW > 0, let prevText {
                let prevH = ceil(prevFont.ascender - prevFont.descender + 1)
                pillPrevLabel.font = prevFont
                pillPrevLabel.stringValue = prevText
                pillPrevLabel.frame = CGRect(x: cursorX, y: contentCenterY - prevH / 2, width: prevW, height: prevH)
                pillPrevLabel.isHidden = false
                cursorX += prevW + 5
            }

            layoutBadge(
                container: pillBadgeBg,
                label: pillBadgeLabel,
                text: badgeText,
                font: dropBadgeFont,
                frame: CGRect(x: cursorX, y: contentCenterY - dropBadgeH / 2, width: dropBadgeW, height: dropBadgeH)
            )
            cursorX += dropBadgeW

            if nameW > 0 {
                cursorX += 7
                let nameH = ceil(dropNameFont.ascender - dropNameFont.descender + 1)
                let avail = max(0, w - ear - 10 - cursorX)
                pillNameLabel.font = dropNameFont
                pillNameLabel.stringValue = nameText
                pillNameLabel.frame = CGRect(x: cursorX, y: contentCenterY - nameH / 2, width: min(nameW, avail), height: nameH)
                pillNameLabel.isHidden = false
            }

            // Centered dual-tone luminous indicator bar at bottom
            let barW: CGFloat = min(44, max(24, w * 0.20))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            accentBarLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
            accentBarLayer.frame = CGRect(x: (w - barW) / 2, y: 2.5, width: barW, height: 2.5)
            accentBarLayer.cornerRadius = 1.25
            accentBarLayer.isHidden = false
            CATransaction.commit()
            return
        }

        // Style 4: Minimal Pulse (ultra-clean badge + luminous breathing light bar, zero text clutter)
        if isMinimalPulse {
            if !useNotchShape {
                let barW: CGFloat = 18
                let dotSize: CGFloat = 6.0
                let totalW = dotSize + 6 + badgeWidth
                let startX = max(8, (w - totalW) / 2)
                let dotConfig = NSImage.SymbolConfiguration(pointSize: dotSize, weight: .bold)
                pillIconView.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(dotConfig)
                pillIconView.contentTintColor = accentColor
                pillIconView.frame = CGRect(x: startX, y: (h - dotSize) / 2 + 1.5, width: dotSize + 1, height: dotSize + 1)
                pillIconView.isHidden = false

                pillBadgeBg.layer?.backgroundColor = NSColor.clear.cgColor
                pillBadgeBg.layer?.borderColor = NSColor.clear.cgColor
                layoutBadge(
                    container: pillBadgeBg,
                    label: pillBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: startX + dotSize + 6, y: (h - badgeHeight) / 2 + 1.5, width: badgeWidth, height: badgeHeight)
                )
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                accentBarLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
                accentBarLayer.frame = CGRect(x: (w - barW) / 2, y: 2.5, width: barW, height: 2.5)
                accentBarLayer.cornerRadius = 1.25
                accentBarLayer.isHidden = false
                CATransaction.commit()
                return
            }

            let effectiveSide = resolvedEffectiveSide(requested: settings.side, leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
            let leftInnerOrigin = ear
            if effectiveSide == .both {
                let dotSize: CGFloat = 7.0
                let dotConfig = NSImage.SymbolConfiguration(pointSize: dotSize, weight: .bold)
                leftIconView.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(dotConfig)
                leftIconView.contentTintColor = accentColor
                leftIconView.frame = CGRect(
                    x: leftInnerOrigin + (leftWingWidth - dotSize) / 2,
                    y: (h - dotSize) / 2,
                    width: dotSize + 1,
                    height: dotSize + 1
                )
                leftIconView.isHidden = false

                let rightOriginX = anchorRangeInPanel.upperBound
                let badgeX = rightOriginX + max(4, (rightWingWidth - badgeWidth) / 2)
                rightBadgeBg.layer?.backgroundColor = NSColor.clear.cgColor
                rightBadgeBg.layer?.borderColor = NSColor.clear.cgColor
                layoutBadge(
                    container: rightBadgeBg,
                    label: rightBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: badgeX, y: (h - badgeHeight) / 2 + 1.5, width: badgeWidth, height: badgeHeight)
                )
                let barW = max(14, badgeWidth - 2)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                accentBarLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
                accentBarLayer.frame = CGRect(x: badgeX + (badgeWidth - barW) / 2, y: 3.0, width: barW, height: 2.5)
                accentBarLayer.cornerRadius = 1.25
                accentBarLayer.isHidden = false
                CATransaction.commit()
            } else if effectiveSide == .left {
                let badgeX = leftInnerOrigin + max(4, (leftWingWidth - badgeWidth) / 2)
                leftBadgeBg.layer?.backgroundColor = NSColor.clear.cgColor
                leftBadgeBg.layer?.borderColor = NSColor.clear.cgColor
                layoutBadge(
                    container: leftBadgeBg,
                    label: leftBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: badgeX, y: (h - badgeHeight) / 2 + 1.5, width: badgeWidth, height: badgeHeight)
                )
                let barW = max(14, badgeWidth - 2)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                accentBarLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
                accentBarLayer.frame = CGRect(x: badgeX + (badgeWidth - barW) / 2, y: 3.0, width: barW, height: 2.5)
                accentBarLayer.cornerRadius = 1.25
                accentBarLayer.isHidden = false
                CATransaction.commit()
            } else {
                let rightOriginX = anchorRangeInPanel.upperBound
                let badgeX = rightOriginX + max(4, (rightWingWidth - badgeWidth) / 2)
                rightBadgeBg.layer?.backgroundColor = NSColor.clear.cgColor
                rightBadgeBg.layer?.borderColor = NSColor.clear.cgColor
                layoutBadge(
                    container: rightBadgeBg,
                    label: rightBadgeLabel,
                    text: badgeText,
                    font: badgeFont,
                    frame: CGRect(x: badgeX, y: (h - badgeHeight) / 2 + 1.5, width: badgeWidth, height: badgeHeight)
                )
                let barW = max(14, badgeWidth - 2)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                accentBarLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
                accentBarLayer.frame = CGRect(x: badgeX + (badgeWidth - barW) / 2, y: 3.0, width: barW, height: 2.5)
                accentBarLayer.cornerRadius = 1.25
                accentBarLayer.isHidden = false
                CATransaction.commit()
            }
            return
        }

        // Style 5 (.frostedGlass) or non-notched pill fallback for Classic Wings / Aurora Glow
        if !useNotchShape {
            var cursorX: CGFloat = 11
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
                let nameAvail = max(0, w - cursorX - 11)
                pillNameLabel.font = nameFont
                pillNameLabel.stringValue = nameText
                let nameHeight: CGFloat = ceil(nameFont.ascender - nameFont.descender + 1)
                pillNameLabel.frame = CGRect(x: cursorX, y: (h - nameHeight) / 2, width: nameAvail, height: nameHeight)
                pillNameLabel.isHidden = false
            }
            return
        }

        // Style 1 (.classicWings) & Style 2 (.auroraGlow) — Hardware notch flush wings layout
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

    func playEntranceAnimation(
        hasHardwareNotch: Bool,
        style: NotchHUDStyle,
        isAlreadyVisible: Bool,
        accentColor: NSColor,
        secondaryColor: NSColor,
        glowEffect: NotchGlowEffect
    ) {
        guard let rootLayer = layer else { return }

        let isFrosted = (style == .frostedGlass)
        let isDynamicDrop = (style == .dynamicDrop)
        let useTopPivot = hasHardwareNotch && !isFrosted

        let pivot = useTopPivot
            ? CGPoint(x: bounds.midX, y: bounds.maxY)
            : CGPoint(x: bounds.midX, y: bounds.midY)

        rootLayer.removeAnimation(forKey: "notchExitTransform")
        rootLayer.removeAnimation(forKey: "notchExitOpacity")

        if !isAlreadyVisible {
            let scaleAnim = CASpringAnimation(keyPath: "transform")
            if isFrosted {
                var fromT = scaleTransform(sx: 0.90, sy: 0.90, around: pivot)
                fromT = CATransform3DTranslate(fromT, 0, 8, 0)
                scaleAnim.fromValue = fromT
                scaleAnim.damping = 18.0
                scaleAnim.stiffness = 320.0
                scaleAnim.mass = 0.85
            } else if isDynamicDrop {
                scaleAnim.fromValue = scaleTransform(sx: 0.88, sy: 0.68, around: pivot)
                scaleAnim.damping = 16.0
                scaleAnim.stiffness = 300.0
                scaleAnim.mass = 0.88
            } else {
                scaleAnim.fromValue = scaleTransform(sx: 0.84, sy: 0.92, around: pivot)
                scaleAnim.damping = 17.5
                scaleAnim.stiffness = 340.0
                scaleAnim.mass = 0.85
            }
            scaleAnim.toValue = CATransform3DIdentity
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

        // Slot-roll transition on badges when switching rapidly while already visible; slide-in on initial open
        if isAlreadyVisible {
            animateSlotRoll(view: leftBadgeBg)
            animateSlotRoll(view: rightBadgeBg)
            animateSlotRoll(view: pillBadgeBg)
            animateSlideIn(view: rightNameLabel, offsetX: -4)
            animateSlideIn(view: pillNameLabel, offsetX: -4)
            animateSlideIn(view: pillPrevLabel, offsetX: 4)
        } else {
            let wingOffset: CGFloat = useTopPivot ? 6 : 0
            animateSlideIn(view: leftIconView, offsetX: wingOffset)
            animateSlideIn(view: leftBadgeBg, offsetX: wingOffset)
            animateSlideIn(view: rightBadgeBg, offsetX: -wingOffset)
            animateSlideIn(view: rightNameLabel, offsetX: -wingOffset)
            animateSlideIn(view: pillIconView, offsetX: 0)
            animateSlideIn(view: pillPrevLabel, offsetX: 0)
            animateSlideIn(view: pillBadgeBg, offsetX: 0)
            animateSlideIn(view: pillNameLabel, offsetX: 0)
        }

        // Style-specific signature effects
        if style == .auroraGlow {
            playAuroraFlowAnimation()
        } else if style == .minimalPulse || style == .dynamicDrop {
            playAccentBarPulse()
        }

        if style != .auroraGlow {
            playGlowEffect(glowEffect, accentColor: accentColor, secondaryColor: secondaryColor)
        }
    }

    func playExitAnimation(hasHardwareNotch: Bool, style: NotchHUDStyle, completion: @escaping @Sendable () -> Void) {
        guard let rootLayer = layer else {
            completion()
            return
        }

        let isFrosted = (style == .frostedGlass)
        let useTopPivot = hasHardwareNotch && !isFrosted
        let pivot = useTopPivot
            ? CGPoint(x: bounds.midX, y: bounds.maxY)
            : CGPoint(x: bounds.midX, y: bounds.midY)

        let targetTransform: CATransform3D
        if isFrosted {
            var t = scaleTransform(sx: 0.92, sy: 0.92, around: pivot)
            t = CATransform3DTranslate(t, 0, 6, 0)
            targetTransform = t
        } else if style == .dynamicDrop {
            targetTransform = scaleTransform(sx: 0.90, sy: 0.72, around: pivot)
        } else {
            targetTransform = scaleTransform(sx: 0.88, sy: 0.92, around: pivot)
        }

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

    private func animateSlotRoll(view: NSView) {
        guard !view.isHidden, let l = view.layer else { return }
        l.removeAnimation(forKey: "wingSlide")
        let slideY = CASpringAnimation(keyPath: "transform.translation.y")
        slideY.fromValue = -7.0
        slideY.toValue = 0.0
        slideY.damping = 16.0
        slideY.stiffness = 380.0
        slideY.mass = 0.7
        slideY.duration = slideY.settlingDuration

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.0
        opacity.toValue = 1.0
        opacity.duration = 0.13
        opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)

        l.add(slideY, forKey: "slotRollY")
        l.add(opacity, forKey: "wingSlide")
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

    private func playAuroraFlowAnimation() {
        auroraGradientLayer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        auroraGradientLayer.opacity = 1.0
        CATransaction.commit()

        let startAnim = CABasicAnimation(keyPath: "startPoint")
        startAnim.fromValue = CGPoint(x: -0.6, y: 0.0)
        startAnim.toValue = CGPoint(x: 0.8, y: 1.0)
        startAnim.duration = 0.82
        startAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        let endAnim = CABasicAnimation(keyPath: "endPoint")
        endAnim.fromValue = CGPoint(x: 0.2, y: 1.0)
        endAnim.toValue = CGPoint(x: 1.6, y: 0.0)
        endAnim.duration = 0.82
        endAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = [0.0, 0.95, 0.72, 0.28]
        opacityAnim.keyTimes = [0.0, 0.20, 0.65, 1.0]
        opacityAnim.duration = 0.85

        let group = CAAnimationGroup()
        group.animations = [startAnim, endAnim, opacityAnim]
        group.duration = 0.85
        auroraGradientLayer.add(group, forKey: "auroraFlow")

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        auroraGradientLayer.opacity = 0.28
        CATransaction.commit()
    }

    private func playAccentBarPulse() {
        guard !accentBarLayer.isHidden else { return }
        accentBarLayer.removeAllAnimations()
        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        pulse.values = [0.35, 1.0, 0.78]
        pulse.keyTimes = [0.0, 0.30, 1.0]
        pulse.duration = 0.55
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        accentBarLayer.add(pulse, forKey: "accentBarPulse")
    }

    private func playGlowEffect(_ effect: NotchGlowEffect, accentColor: NSColor, secondaryColor: NSColor) {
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
            let lineWidth = max(64, w * 0.48)
            let lineHeight: CGFloat = 2.2

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sweepGradientLayer.colors = [
                accentColor.withAlphaComponent(0.0).cgColor,
                secondaryColor.withAlphaComponent(0.90).cgColor,
                accentColor.withAlphaComponent(1.0).cgColor,
                accentColor.withAlphaComponent(0.0).cgColor
            ]
            sweepGradientLayer.frame = CGRect(x: -lineWidth, y: 0, width: lineWidth, height: lineHeight)
            sweepGradientLayer.opacity = 1.0
            CATransaction.commit()

            let moveAnim = CABasicAnimation(keyPath: "position.x")
            moveAnim.fromValue = -lineWidth / 2
            moveAnim.toValue = w + lineWidth / 2
            moveAnim.duration = 0.44
            moveAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.35, 1.0)

            let fadeAnim = CAKeyframeAnimation(keyPath: "opacity")
            fadeAnim.values = [0.0, 1.0, 1.0, 0.0]
            fadeAnim.keyTimes = [0.0, 0.15, 0.72, 1.0]
            fadeAnim.duration = 0.44

            let group = CAAnimationGroup()
            group.animations = [moveAnim, fadeAnim]
            group.duration = 0.44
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

        path.move(to: CGPoint(x: 0, y: h))
        path.addLine(to: CGPoint(x: w, y: h))
        path.addQuadCurve(to: CGPoint(x: w - ear, y: h - ear), control: CGPoint(x: w - ear, y: h))
        path.addLine(to: CGPoint(x: w - ear, y: bot))
        path.addQuadCurve(to: CGPoint(x: w - ear - bot, y: 0), control: CGPoint(x: w - ear, y: 0))
        path.addLine(to: CGPoint(x: ear + bot, y: 0))
        path.addQuadCurve(to: CGPoint(x: ear, y: bot), control: CGPoint(x: ear, y: 0))
        path.addLine(to: CGPoint(x: ear, y: h - ear))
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
    private var lastStyle: NotchHUDStyle = .classicWings
    private var lastDescriptor: InputSourceDescriptor?
    private var previousBadgeForTransition: String?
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
            if let existing = lastDescriptor, existing.id != descriptor.id {
                previousBadgeForTransition = existing.shortBadge
            }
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

        if let existing = lastDescriptor, existing.id != descriptor.id {
            previousBadgeForTransition = existing.shortBadge
        }

        let anchor = NotchGeometryResolver.resolveAnchor(for: screen)
        let style = settings.style
        let ear = (anchor.hasHardwareNotch && style != .frostedGlass) ? NotchCanvasView.earRadius : 0

        let expandedFrame: CGRect
        let anchorRangeInPanel: ClosedRange<CGFloat>
        var leftWing: CGFloat = 0
        var rightWing: CGFloat = 0

        if style == .frostedGlass {
            let pillH: CGFloat = (settings.size == .compact) ? 26 : 30
            let pillW = computePillWidth(descriptor: descriptor, settings: settings)
            let topOffset: CGFloat = anchor.hasHardwareNotch ? (anchor.height + 6) : 8
            let pillY = anchor.screenFrame.maxY - topOffset - pillH
            expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
            anchorRangeInPanel = 0...0
        } else if style == .dynamicDrop {
            let isCompact = (settings.size == .compact)
            if anchor.hasHardwareNotch {
                let extraDrop: CGFloat = isCompact ? 20 : 28
                let totalH = anchor.height + extraDrop
                let desiredWidth = max(
                    (anchor.anchorMaxX - anchor.anchorMinX) + (isCompact ? 28 : 48),
                    computeDynamicDropWidth(descriptor: descriptor, previousBadge: previousBadgeForTransition, settings: settings)
                )
                let maxPanelW = anchor.screenFrame.width - 24
                let panelW = min(maxPanelW, desiredWidth)
                let midX = (anchor.anchorMinX + anchor.anchorMaxX) / 2
                let panelMinX = midX - panelW / 2
                let panelY = anchor.screenFrame.maxY - totalH
                expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelW, height: totalH)
                let anchorStartInPanel = anchor.anchorMinX - panelMinX
                anchorRangeInPanel = anchorStartInPanel...(anchorStartInPanel + (anchor.anchorMaxX - anchor.anchorMinX))
            } else {
                let pillH: CGFloat = isCompact ? 28 : 34
                let pillW = computeDynamicDropWidth(descriptor: descriptor, previousBadge: previousBadgeForTransition, settings: settings)
                let pillY = anchor.screenFrame.maxY - 6 - pillH
                expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
                anchorRangeInPanel = 0...0
            }
        } else if anchor.hasHardwareNotch {
            (leftWing, rightWing) = computeWingWidths(anchor: anchor, descriptor: descriptor, settings: settings)
            let panelMinX = anchor.anchorMinX - leftWing - ear
            let panelMaxX = anchor.anchorMaxX + rightWing + ear
            let panelY = anchor.screenFrame.maxY - anchor.height
            expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelMaxX - panelMinX, height: anchor.height)
            let anchorStartInPanel = ear + leftWing
            anchorRangeInPanel = anchorStartInPanel...(anchorStartInPanel + (anchor.anchorMaxX - anchor.anchorMinX))
        } else {
            let pillH: CGFloat = (style == .minimalPulse) ? 24 : anchor.height
            let pillWidth = computePillWidth(descriptor: descriptor, settings: settings)
            let pillY = anchor.screenFrame.maxY - 6 - pillH
            expandedFrame = CGRect(x: anchor.screenFrame.midX - pillWidth / 2, y: pillY, width: pillWidth, height: pillH)
            anchorRangeInPanel = 0...0
        }

        let primaryHex = NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors)
        let secondaryHex = NotchColorPalette.secondaryHex(for: descriptor, customColors: settings.customSourceColors)
        let accentColor = NSColor.fromNotchHex(primaryHex)
        let secondaryColor = NSColor.fromNotchHex(secondaryHex)

        let (panel, canvas) = ensurePanel()
        let wasVisible = (mode != .hidden && panel.alphaValue > 0.01 && lastStyle == style)
        lastHasHardwareNotch = anchor.hasHardwareNotch
        lastStyle = style
        lastDescriptor = descriptor
        lastSettings = settings
        exitGeneration &+= 1
        dismissTask?.cancel()
        exitWatchdogTask?.cancel()

        canvas.prepareForFrameResize()
        canvas.isHidden = false
        if panel.frame != expandedFrame {
            panel.setFrame(expandedFrame, display: true)
        }
        canvas.frame = CGRect(origin: .zero, size: expandedFrame.size)
        canvas.layoutNotch(
            panelSize: expandedFrame.size,
            hasHardwareNotch: anchor.hasHardwareNotch,
            hardwareNotchHeight: anchor.height,
            anchorRangeInPanel: anchorRangeInPanel,
            leftWingWidth: leftWing,
            rightWingWidth: rightWing,
            descriptor: descriptor,
            previousBadge: previousBadgeForTransition,
            settings: settings,
            accentColor: accentColor,
            secondaryColor: secondaryColor
        )

        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        mode = .transientExpanded

        Self.logger.info("NotchHUD show: style=\(style.rawValue, privacy: .public) badge=\(descriptor.shortBadge, privacy: .public) notch=\(anchor.hasHardwareNotch)")

        canvas.playEntranceAnimation(
            hasHardwareNotch: anchor.hasHardwareNotch,
            style: style,
            isAlreadyVisible: wasVisible,
            accentColor: accentColor,
            secondaryColor: secondaryColor,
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
        let style = settings.style
        let isFrosted = (style == .frostedGlass)
        let useNotchShape = anchor.hasHardwareNotch && !isFrosted
        let ear = useNotchShape ? NotchCanvasView.earRadius : 0
        let badgeFont = NSFont.systemFont(ofSize: useNotchShape ? 10.0 : 9.5, weight: .bold)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeW = max(useNotchShape ? 20 : 19, badgeTextW + 8)

        let dockSide: NotchDisplaySide = (settings.side == .left) ? .left : .right
        let dockedFrame: CGRect
        let anchorRangeInPanel: ClosedRange<CGFloat>
        let wingWidth: CGFloat

        if useNotchShape {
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
            let topOffset: CGFloat = (anchor.hasHardwareNotch && isFrosted) ? (anchor.height + 4) : 4
            let pillY = anchor.screenFrame.maxY - topOffset - pillH
            dockedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
            anchorRangeInPanel = 0...0
        }

        let primaryHex = NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors)
        let secondaryHex = NotchColorPalette.secondaryHex(for: descriptor, customColors: settings.customSourceColors)
        let accentColor = NSColor.fromNotchHex(primaryHex)
        let secondaryColor = NSColor.fromNotchHex(secondaryHex)

        let (panel, canvas) = ensurePanel()
        lastHasHardwareNotch = anchor.hasHardwareNotch
        lastStyle = style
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
            style: style,
            dockSide: dockSide,
            wingWidth: wingWidth,
            anchorRangeInPanel: anchorRangeInPanel,
            descriptor: descriptor,
            accentColor: accentColor,
            secondaryColor: secondaryColor
        )

        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
        let targetAlpha: CGFloat = useNotchShape ? 1.0 : 0.90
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
        let style = lastStyle

        exitWatchdogTask?.cancel()
        exitWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !Task.isCancelled, self.exitGeneration == generation else { return }
            self.canvasView?.clearTransientAnimations()
            self.canvasView?.isHidden = true
            panel.alphaValue = 0.0
            self.mode = .hidden
        }

        canvas.playExitAnimation(hasHardwareNotch: hasNotch, style: style) { [weak self] in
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

        if settings.style == .minimalPulse {
            let rawLeft: CGFloat
            let rawRight: CGFloat
            switch settings.side {
            case .both:
                rawLeft = 26
                rawRight = max(34, badgeW + 14)
            case .left:
                rawLeft = max(36, badgeW + 16)
                rawRight = 0
            case .right:
                rawLeft = 0
                rawRight = max(36, badgeW + 16)
            }
            return (min(rawLeft, availableLeft), min(rawRight, availableRight))
        }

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

        return (min(rawLeft, availableLeft), min(rawRight, availableRight))
    }

    private func computeDynamicDropWidth(
        descriptor: InputSourceDescriptor,
        previousBadge: String?,
        settings: NotchHUDSettings
    ) -> CGFloat {
        let isCompact = (settings.size == .compact)
        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 10.5 : 11.5, weight: .bold)
        let nameFont = NSFont.systemFont(ofSize: isCompact ? 11.0 : 12.0, weight: .semibold)
        let badgeW = max(24, ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width) + 10)
        if isCompact {
            return max(100, 18 + 12 + 6 + badgeW + 18)
        }
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let nameW = min(100, ceil((shortName as NSString).size(withAttributes: [.font: nameFont]).width) + 2)
        var prevW: CGFloat = 0
        if let prev = previousBadge, prev != descriptor.shortBadge {
            let prevFont = NSFont.systemFont(ofSize: 10.0, weight: .medium)
            prevW = ceil(("\(prev) →" as NSString).size(withAttributes: [.font: prevFont]).width) + 7
        }
        return min(260, max(168, 28 + 14 + 6 + prevW + badgeW + 7 + nameW + 28))
    }

    private func computePillWidth(descriptor: InputSourceDescriptor, settings: NotchHUDSettings) -> CGFloat {
        let isCompact = (settings.size == .compact)
        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 10.0 : 11.0, weight: .bold)
        let nameFont = NSFont.systemFont(ofSize: isCompact ? 10.5 : 11.5, weight: .medium)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)
        let badgeW = max(isCompact ? 20 : 22, badgeTextW + (isCompact ? 8 : 10))
        if settings.style == .minimalPulse {
            return max(52, 10 + 6 + 6 + badgeW + 10)
        }
        if isCompact {
            return 11 + 12 + 6 + badgeW + 11
        }
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let nameTextW = ceil((shortName as NSString).size(withAttributes: [.font: nameFont]).width)
        return min(228, 11 + 14 + 6 + badgeW + 6 + nameTextW + 13)
    }
}
