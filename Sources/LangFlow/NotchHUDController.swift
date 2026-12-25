// Draws and animates the language indicator HUD around the MacBook notch or top bar.
import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import os
import QuartzCore

/// Borderless overlay panel that stays above other windows without taking keyboard focus.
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
        "SmartLanguage"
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
    static let defaultEarRadius: CGFloat = 7.0
    static let islandEarRadius: CGFloat = 9.0
    static let morphEarRadius: CGFloat = 8.0
    static let edgeEarRadius: CGFloat = 6.0

    // Base silhouette & frosted glass
    private let glassView = NSVisualEffectView()
    private let glassRimContainer = CALayer()
    private let glassRimGradient = CAGradientLayer()
    private let glassRimMask = CAShapeLayer()
    private let backgroundLayer = CAShapeLayer()

    // Bottom-only sweep glow (used by .classicWings)
    private let sweepContainer = CALayer()
    private let sweepMaskLayer = CAShapeLayer()
    private let sweepGradientLayer = CAGradientLayer()

    // Open U-shaped bottom blade (used by .minimalPulse)
    private let edgeRimContainer = CALayer()
    private let edgeRimGradient = CAGradientLayer()
    private let edgeRimMask = CAShapeLayer()

    // Accent capsule pill (used by .classicWings compact right wing)
    private let wingCapsuleLayer = CAGradientLayer()

    // Dynamic Island squircle tile + 3-bar waveform (used by .dynamicDrop)
    private let islandTileView = NSView()
    private let islandTileGradient = CAGradientLayer()
    private let islandTileLabel = NSTextField(labelWithString: "")
    private let islandTitleLabel = NSTextField(labelWithString: "")
    private let islandSubtitleLabel = NSTextField(labelWithString: "")
    private let waveformContainer = CALayer()
    private let waveformBars: [CALayer] = [CALayer(), CALayer(), CALayer()]

    // Morph Switcher track + sliding thumb (used by .morphSwitcher)
    private let morphTrackLayer = CALayer()
    private let morphThumbLayer = CAGradientLayer()
    private let morphPrevLabel = NSTextField(labelWithString: "")
    private let morphPrevIconView = NSImageView()
    private let morphActiveLabel = NSTextField(labelWithString: "")
    private var morphThumbStartX: CGFloat = 0
    private var morphThumbEndX: CGFloat = 0

    // Classic Wings & Edge labels
    private let leftBadgeLabel = NSTextField(labelWithString: "")
    private let rightNameLabel = NSTextField(labelWithString: "")
    private let singleBadgeLabel = NSTextField(labelWithString: "")
    private let singleNameLabel = NSTextField(labelWithString: "")
    private let centerEdgeLabel = NSTextField(labelWithString: "")

    // Frosted Glass content
    private let glassDotLayer = CALayer()
    private let glassBadgeContainer = NSView()
    private let glassBadgeGradient = CAGradientLayer()
    private let glassBadgeLabel = NSTextField(labelWithString: "")
    private let glassNameLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        // 1. Frosted glass backdrop (shown only in .frostedGlass)
        glassView.material = .hudWindow
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.wantsLayer = true
        glassView.layer?.masksToBounds = true
        glassView.isHidden = true
        addSubview(glassView)

        // 2. True-black hardware-matched silhouette
        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = NSColor.clear.cgColor
        backgroundLayer.lineWidth = 0.0
        layer?.addSublayer(backgroundLayer)

        // 3. Glass vertical specular catchlight rim
        glassRimGradient.startPoint = CGPoint(x: 0.5, y: 1.0)
        glassRimGradient.endPoint = CGPoint(x: 0.5, y: 0.0)
        glassRimGradient.colors = [
            NSColor.white.withAlphaComponent(0.52).cgColor,
            NSColor.white.withAlphaComponent(0.18).cgColor,
            NSColor.white.withAlphaComponent(0.10).cgColor
        ]
        glassRimGradient.locations = [0.0, 0.45, 1.0]
        glassRimMask.fillColor = NSColor.clear.cgColor
        glassRimMask.strokeColor = NSColor.white.cgColor
        glassRimMask.lineWidth = 1.0
        glassRimContainer.mask = glassRimMask
        glassRimContainer.addSublayer(glassRimGradient)
        glassRimContainer.isHidden = true
        layer?.addSublayer(glassRimContainer)

        // 4. Bottom-only sweep glow (.classicWings)
        sweepContainer.mask = sweepMaskLayer
        sweepGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        sweepGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        sweepGradientLayer.opacity = 0.0
        sweepContainer.addSublayer(sweepGradientLayer)
        layer?.addSublayer(sweepContainer)

        // 5. Open U-shaped bottom blade (.minimalPulse)
        edgeRimGradient.startPoint = CGPoint(x: 0.0, y: 0.5)
        edgeRimGradient.endPoint = CGPoint(x: 1.0, y: 0.5)
        edgeRimMask.fillColor = NSColor.clear.cgColor
        edgeRimMask.strokeColor = NSColor.white.cgColor
        edgeRimMask.lineCap = .round
        edgeRimMask.lineJoin = .round
        edgeRimMask.lineWidth = 2.0
        edgeRimContainer.mask = edgeRimMask
        edgeRimContainer.addSublayer(edgeRimGradient)
        edgeRimContainer.isHidden = true
        layer?.addSublayer(edgeRimContainer)

        // 6. Compact right-wing accent capsule (.classicWings compact .both)
        wingCapsuleLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        wingCapsuleLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        wingCapsuleLayer.isHidden = true
        layer?.addSublayer(wingCapsuleLayer)

        // 7. Dynamic Island waveform bars (.dynamicDrop)
        waveformContainer.isHidden = true
        for bar in waveformBars {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            waveformContainer.addSublayer(bar)
        }
        layer?.addSublayer(waveformContainer)

        // 8. Morph Switcher track + thumb (.morphSwitcher)
        morphTrackLayer.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        morphTrackLayer.borderWidth = 0.5
        morphTrackLayer.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        morphTrackLayer.isHidden = true
        morphThumbLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        morphThumbLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        morphThumbLayer.shadowOpacity = 0.55
        morphThumbLayer.shadowRadius = 5.0
        morphThumbLayer.shadowOffset = .zero
        morphTrackLayer.addSublayer(morphThumbLayer)
        layer?.addSublayer(morphTrackLayer)

        // 9. Frosted Glass compact dot
        glassDotLayer.isHidden = true
        layer?.addSublayer(glassDotLayer)

        // 10. Subviews
        islandTileView.wantsLayer = true
        islandTileView.layer?.masksToBounds = true
        islandTileView.layer?.cornerCurve = .continuous
        islandTileGradient.startPoint = CGPoint(x: 0.0, y: 1.0)
        islandTileGradient.endPoint = CGPoint(x: 1.0, y: 0.0)
        islandTileView.layer?.addSublayer(islandTileGradient)
        configureLabel(islandTileLabel, alignment: .center, color: .white)
        islandTileView.addSubview(islandTileLabel)
        islandTileView.isHidden = true

        configureLabel(islandTitleLabel, alignment: .left, color: NSColor.white.withAlphaComponent(0.95), lineBreak: .byTruncatingTail)
        configureLabel(islandSubtitleLabel, alignment: .left, color: NSColor.white.withAlphaComponent(0.48), lineBreak: .byClipping)

        configureLabel(morphPrevLabel, alignment: .center, color: NSColor.white.withAlphaComponent(0.44))
        morphPrevIconView.imageScaling = .scaleProportionallyDown
        morphPrevIconView.contentTintColor = NSColor.white.withAlphaComponent(0.36)
        morphPrevIconView.isHidden = true
        configureLabel(morphActiveLabel, alignment: .center, color: .white)

        configureLabel(leftBadgeLabel, alignment: .center, color: .white)
        configureLabel(rightNameLabel, alignment: .center, color: NSColor.white.withAlphaComponent(0.78), lineBreak: .byTruncatingTail)
        configureLabel(singleBadgeLabel, alignment: .center, color: .white)
        configureLabel(singleNameLabel, alignment: .left, color: NSColor.white.withAlphaComponent(0.80), lineBreak: .byTruncatingTail)
        configureLabel(centerEdgeLabel, alignment: .center, color: .white)

        glassBadgeContainer.wantsLayer = true
        glassBadgeContainer.layer?.masksToBounds = true
        glassBadgeContainer.layer?.cornerCurve = .continuous
        glassBadgeGradient.startPoint = CGPoint(x: 0.0, y: 0.5)
        glassBadgeGradient.endPoint = CGPoint(x: 1.0, y: 0.5)
        glassBadgeContainer.layer?.addSublayer(glassBadgeGradient)
        configureLabel(glassBadgeLabel, alignment: .center, color: .white)
        glassBadgeContainer.addSubview(glassBadgeLabel)
        glassBadgeContainer.isHidden = true

        configureLabel(glassNameLabel, alignment: .left, color: .labelColor, lineBreak: .byTruncatingTail)

        let addedViews: [NSView] = [
            islandTileView, islandTitleLabel, islandSubtitleLabel,
            morphPrevLabel, morphPrevIconView, morphActiveLabel,
            leftBadgeLabel, rightNameLabel, singleBadgeLabel, singleNameLabel,
            centerEdgeLabel,
            glassBadgeContainer, glassNameLabel
        ]
        for v in addedViews {
            v.wantsLayer = true
            addSubview(v)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureLabel(
        _ label: NSTextField,
        alignment: NSTextAlignment,
        color: NSColor,
        lineBreak: NSLineBreakMode = .byClipping
    ) {
        label.textColor = color
        label.alignment = alignment
        label.lineBreakMode = lineBreak
        label.maximumNumberOfLines = 1
        label.isHidden = true
    }

    func hideAllSubviews() {
        glassView.isHidden = true
        glassRimContainer.isHidden = true
        sweepGradientLayer.opacity = 0.0
        edgeRimContainer.isHidden = true
        wingCapsuleLayer.isHidden = true
        waveformContainer.isHidden = true
        morphTrackLayer.isHidden = true
        glassDotLayer.isHidden = true

        islandTileView.isHidden = true
        islandTileLabel.isHidden = true
        islandTitleLabel.isHidden = true
        islandSubtitleLabel.isHidden = true

        morphPrevLabel.isHidden = true
        morphPrevIconView.isHidden = true
        morphActiveLabel.isHidden = true

        leftBadgeLabel.isHidden = true
        rightNameLabel.isHidden = true
        singleBadgeLabel.isHidden = true
        singleNameLabel.isHidden = true
        centerEdgeLabel.isHidden = true

        glassBadgeContainer.isHidden = true
        glassBadgeLabel.isHidden = true
        glassNameLabel.isHidden = true
    }

    func clearTransientAnimations() {
        layer?.removeAllAnimations()
        backgroundLayer.removeAllAnimations()
        glassRimContainer.removeAllAnimations()
        sweepGradientLayer.removeAllAnimations()
        sweepGradientLayer.opacity = 0.0
        edgeRimMask.removeAllAnimations()
        edgeRimContainer.removeAllAnimations()
        wingCapsuleLayer.removeAllAnimations()
        morphThumbLayer.removeAllAnimations()
        morphTrackLayer.removeAllAnimations()
        waveformContainer.removeAllAnimations()
        for bar in waveformBars {
            bar.removeAllAnimations()
            bar.transform = CATransform3DIdentity
        }
        glassDotLayer.removeAllAnimations()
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
            let radius = h / 2
            let capsulePath = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundLayer.isHidden = true
            glassView.frame = CGRect(origin: .zero, size: panelSize)
            glassView.layer?.cornerRadius = radius
            glassView.layer?.cornerCurve = .continuous
            glassView.isHidden = false

            glassRimContainer.frame = CGRect(origin: .zero, size: panelSize)
            glassRimGradient.frame = CGRect(origin: .zero, size: panelSize)
            glassRimMask.frame = CGRect(origin: .zero, size: panelSize)
            glassRimMask.path = capsulePath
            glassRimMask.lineWidth = 0.9
            glassRimContainer.isHidden = false

            let dotSize: CGFloat = 6.5
            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let textW = ceil((badgeText as NSString).size(withAttributes: [.font: font]).width)
            let totalW = dotSize + 5.5 + textW
            let startX = max(8, (w - totalW) / 2)

            glassDotLayer.frame = CGRect(x: startX, y: (h - dotSize) / 2, width: dotSize, height: dotSize)
            glassDotLayer.cornerRadius = dotSize / 2
            glassDotLayer.backgroundColor = accentColor.cgColor
            glassDotLayer.isHidden = false
            CATransaction.commit()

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
            let path = Self.flushNotchPathWithEars(width: w, height: h, bottomCornerRadius: bot, topEarRadius: ear)
            let rimPath = Self.openBottomRimPath(width: w, height: h, bottomCornerRadius: bot, topEarRadius: ear, inset: 1.0, sideHeight: max(10, h - hardwareNotchHeight))

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundLayer.isHidden = false
            backgroundLayer.fillColor = NSColor.black.cgColor
            backgroundLayer.strokeColor = NSColor.clear.cgColor
            backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
            backgroundLayer.path = path

            edgeRimContainer.frame = CGRect(origin: .zero, size: panelSize)
            edgeRimGradient.frame = CGRect(origin: .zero, size: panelSize)
            edgeRimGradient.colors = edgeBladeColors(accent: accentColor, secondary: secondaryColor)
            edgeRimGradient.locations = edgeBladeLocations
            edgeRimMask.frame = CGRect(origin: .zero, size: panelSize)
            edgeRimMask.path = rimPath
            edgeRimMask.lineWidth = 1.6
            edgeRimMask.strokeStart = 0.0
            edgeRimMask.strokeEnd = 1.0
            edgeRimContainer.shadowColor = accentColor.cgColor
            edgeRimContainer.shadowRadius = 3.5
            edgeRimContainer.shadowOpacity = 0.45
            edgeRimContainer.shadowOffset = CGSize(width: 0, height: -1.5)
            edgeRimContainer.opacity = 0.65
            edgeRimContainer.isHidden = false
            CATransaction.commit()

            let dropBandH = max(14, h - hardwareNotchHeight)
            let font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
            let textW = ceil((badgeText as NSString).size(withAttributes: [.font: font]).width)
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
            let radius = h / 2
            let pillPath = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundLayer.isHidden = false
            backgroundLayer.fillColor = NSColor.black.cgColor
            backgroundLayer.strokeColor = NSColor.white.withAlphaComponent(0.14).cgColor
            backgroundLayer.lineWidth = 0.75
            backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
            backgroundLayer.path = pillPath
            CATransaction.commit()

            let font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
            let textW = ceil((badgeText as NSString).size(withAttributes: [.font: font]).width)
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
        let bottomRadius = min(10.0, h * 0.34)
        let path = Self.flushNotchPathWithEars(width: w, height: h, bottomCornerRadius: bottomRadius, topEarRadius: ear)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.isHidden = false
        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = NSColor.clear.cgColor
        backgroundLayer.frame = CGRect(origin: .zero, size: panelSize)
        backgroundLayer.path = path
        CATransaction.commit()

        let font = NSFont.systemFont(ofSize: 11.5, weight: .bold)
        let wingOriginX: CGFloat = (dockSide == .left) ? ear : anchorRangeInPanel.upperBound
        let textW = min(max(14, wingWidth - 4), ceil((badgeText as NSString).size(withAttributes: [.font: font]).width) + 4)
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
        let nameText = Self.shortDisplayName(from: descriptor.localizedName)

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

    private func layoutClassicWings(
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
        let path: CGPath
        if hasHardwareNotch {
            path = Self.flushNotchPathWithEars(
                width: w,
                height: h,
                bottomCornerRadius: min(10.5, h * 0.35),
                topEarRadius: ear
            )
        } else {
            let radius = h / 2
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.isHidden = false
        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = hasHardwareNotch ? NSColor.clear.cgColor : NSColor.white.withAlphaComponent(0.12).cgColor
        backgroundLayer.lineWidth = hasHardwareNotch ? 0.0 : 0.75
        backgroundLayer.frame = CGRect(origin: .zero, size: size)
        backgroundLayer.path = path

        sweepContainer.frame = CGRect(origin: .zero, size: size)
        sweepMaskLayer.frame = CGRect(origin: .zero, size: size)
        sweepMaskLayer.path = path
        sweepGradientLayer.opacity = 0.0
        CATransaction.commit()

        // Non-notched capsule fallback
        if !hasHardwareNotch {
            let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)
            let nameFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            let badgeW = ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width) + 2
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
                let nameW = min(maxNameW, ceil((sepText as NSString).size(withAttributes: [.font: nameFont]).width) + 2)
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
            let badgeW = min(max(14, leftWingWidth - 8), ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width) + 4)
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
                CATransaction.begin()
                CATransaction.setDisableActions(true)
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
                CATransaction.commit()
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
            let badgeW = ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width) + 2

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
                let rawNameW = ceil((nameText as NSString).size(withAttributes: [.font: nameFont]).width) + 2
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

    private func layoutDynamicDrop(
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
        let bottomRadius: CGFloat = 18.0
        let path: CGPath
        if hasHardwareNotch {
            path = Self.flushNotchPathWithEars(width: w, height: h, bottomCornerRadius: bottomRadius, topEarRadius: ear)
        } else {
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
                cornerWidth: bottomRadius,
                cornerHeight: bottomRadius,
                transform: nil
            )
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.isHidden = false
        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = hasHardwareNotch ? NSColor.clear.cgColor : NSColor.white.withAlphaComponent(0.12).cgColor
        backgroundLayer.lineWidth = hasHardwareNotch ? 0.0 : 0.75
        backgroundLayer.frame = CGRect(origin: .zero, size: size)
        backgroundLayer.path = path
        CATransaction.commit()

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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        islandTileGradient.frame = CGRect(origin: .zero, size: tileFrame.size)
        islandTileGradient.colors = [accentColor.cgColor, secondaryColor.cgColor]
        CATransaction.commit()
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

        CATransaction.begin()
        CATransaction.setDisableActions(true)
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
        CATransaction.commit()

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

    private func layoutMorphSwitcher(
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
        let bottomRadius: CGFloat = hasHardwareNotch ? 15.0 : (h / 2)
        let path: CGPath
        if hasHardwareNotch {
            path = Self.flushNotchPathWithEars(width: w, height: h, bottomCornerRadius: bottomRadius, topEarRadius: ear)
        } else {
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
                cornerWidth: bottomRadius,
                cornerHeight: bottomRadius,
                transform: nil
            )
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.isHidden = false
        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = hasHardwareNotch ? NSColor.clear.cgColor : NSColor.white.withAlphaComponent(0.12).cgColor
        backgroundLayer.lineWidth = hasHardwareNotch ? 0.0 : 0.75
        backgroundLayer.frame = CGRect(origin: .zero, size: size)
        backgroundLayer.path = path
        CATransaction.commit()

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

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        morphTrackLayer.frame = trackFrame
        morphTrackLayer.cornerRadius = trackH / 2
        morphTrackLayer.isHidden = false

        morphThumbLayer.bounds = CGRect(x: 0, y: 0, width: slotW, height: slotH)
        morphThumbLayer.position = CGPoint(x: morphThumbEndX, y: trackH / 2)
        morphThumbLayer.cornerRadius = slotH / 2
        morphThumbLayer.colors = [accentColor.cgColor, secondaryColor.cgColor]
        morphThumbLayer.shadowColor = accentColor.cgColor
        CATransaction.commit()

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

    private func layoutNotchEdge(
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
        let path: CGPath
        let rimPath: CGPath

        if hasHardwareNotch {
            path = Self.flushNotchPathWithEars(width: w, height: h, bottomCornerRadius: bottomRadius, topEarRadius: ear)
            rimPath = Self.openBottomRimPath(
                width: w,
                height: h,
                bottomCornerRadius: bottomRadius,
                topEarRadius: ear,
                inset: 1.0,
                sideHeight: max(10, h - hardwareNotchHeight)
            )
        } else {
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
                cornerWidth: bottomRadius,
                cornerHeight: bottomRadius,
                transform: nil
            )
            rimPath = Self.openBottomArcPath(width: w, height: h, inset: 1.0)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.isHidden = false
        backgroundLayer.fillColor = NSColor.black.cgColor
        backgroundLayer.strokeColor = NSColor.clear.cgColor
        backgroundLayer.frame = CGRect(origin: .zero, size: size)
        backgroundLayer.path = path

        edgeRimContainer.frame = CGRect(origin: .zero, size: size)
        edgeRimGradient.frame = CGRect(origin: .zero, size: size)
        edgeRimGradient.colors = edgeBladeColors(accent: accentColor, secondary: secondaryColor)
        edgeRimGradient.locations = edgeBladeLocations
        edgeRimMask.frame = CGRect(origin: .zero, size: size)
        edgeRimMask.path = rimPath
        edgeRimMask.lineWidth = isCompact ? 1.8 : 2.2
        edgeRimMask.strokeStart = 0.0
        edgeRimMask.strokeEnd = 1.0
        edgeRimContainer.shadowColor = accentColor.cgColor
        edgeRimContainer.shadowRadius = 4.5
        edgeRimContainer.shadowOpacity = 0.72
        edgeRimContainer.shadowOffset = CGSize(width: 0, height: -1.5)
        edgeRimContainer.opacity = 1.0
        edgeRimContainer.isHidden = false
        CATransaction.commit()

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

    private func layoutFrostedGlass(
        w: CGFloat,
        h: CGFloat,
        isCompact: Bool,
        badgeText: String,
        nameText: String,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        let size = CGSize(width: w, height: h)
        let radius = h / 2
        let capsulePath = CGPath(
            roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, w - 1), height: max(1, h - 1)),
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.isHidden = true
        glassView.frame = CGRect(origin: .zero, size: size)
        glassView.layer?.cornerRadius = radius
        glassView.layer?.cornerCurve = .continuous
        glassView.isHidden = false

        glassRimContainer.frame = CGRect(origin: .zero, size: size)
        glassRimGradient.frame = CGRect(origin: .zero, size: size)
        glassRimMask.frame = CGRect(origin: .zero, size: size)
        glassRimMask.path = capsulePath
        glassRimMask.lineWidth = 1.0
        glassRimContainer.isHidden = false
        CATransaction.commit()

        if isCompact {
            let dotSize: CGFloat = 7.0
            let font = NSFont.systemFont(ofSize: 11.0, weight: .bold)
            let textW = ceil((badgeText as NSString).size(withAttributes: [.font: font]).width) + 2
            let totalW = dotSize + 6 + textW
            let startX = max(10, (w - totalW) / 2)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glassDotLayer.frame = CGRect(x: startX, y: (h - dotSize) / 2, width: dotSize, height: dotSize)
            glassDotLayer.cornerRadius = dotSize / 2
            glassDotLayer.backgroundColor = accentColor.cgColor
            glassDotLayer.isHidden = false
            CATransaction.commit()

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
            let badgeTextW = ceil((badgeText as NSString).size(withAttributes: [.font: badgeFont]).width)
            let pillW = max(28, badgeTextW + 14)

            let pillFrame = CGRect(x: 8, y: (h - pillH) / 2, width: pillW, height: pillH)
            glassBadgeContainer.frame = pillFrame
            glassBadgeContainer.layer?.cornerRadius = pillH / 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glassBadgeGradient.frame = CGRect(origin: .zero, size: pillFrame.size)
            glassBadgeGradient.colors = [accentColor.cgColor, secondaryColor.cgColor]
            CATransaction.commit()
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

    // MARK: - Animations

    func playEntranceAnimation(
        hasHardwareNotch: Bool,
        style: NotchHUDStyle,
        isAlreadyVisible: Bool,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        guard let rootLayer = layer else { return }

        let isFrosted = (style == .frostedGlass)
        let useTopPivot = hasHardwareNotch && !isFrosted
        let pivot = useTopPivot
            ? CGPoint(x: bounds.midX, y: bounds.maxY)
            : CGPoint(x: bounds.midX, y: bounds.midY)

        rootLayer.removeAnimation(forKey: "notchExitTransform")
        rootLayer.removeAnimation(forKey: "notchExitOpacity")

        if !isAlreadyVisible {
            let scaleAnim = CASpringAnimation(keyPath: "transform")
            switch style {
            case .frostedGlass:
                var fromT = scaleTransform(sx: 0.92, sy: 0.92, around: pivot)
                fromT = CATransform3DTranslate(fromT, 0, 6, 0)
                scaleAnim.fromValue = fromT
                scaleAnim.damping = 18.0
                scaleAnim.stiffness = 340.0
                scaleAnim.mass = 0.82
            case .dynamicDrop:
                scaleAnim.fromValue = scaleTransform(sx: 0.84, sy: 0.56, around: pivot)
                scaleAnim.damping = 15.5
                scaleAnim.stiffness = 290.0
                scaleAnim.mass = 0.88
            case .morphSwitcher:
                scaleAnim.fromValue = scaleTransform(sx: 0.88, sy: 0.72, around: pivot)
                scaleAnim.damping = 16.5
                scaleAnim.stiffness = 310.0
                scaleAnim.mass = 0.85
            case .minimalPulse:
                scaleAnim.fromValue = scaleTransform(sx: 0.96, sy: 0.74, around: pivot)
                scaleAnim.damping = 18.0
                scaleAnim.stiffness = 360.0
                scaleAnim.mass = 0.80
            case .classicWings:
                scaleAnim.fromValue = scaleTransform(sx: 0.82, sy: 0.94, around: pivot)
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
            pop.fromValue = scaleTransform(sx: 0.965, sy: 0.965, around: pivot)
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

        // Signature per-style motion
        switch style {
        case .classicWings:
            if isAlreadyVisible {
                animateSlotRoll(view: leftBadgeLabel)
                animateSlotRoll(view: singleBadgeLabel)
                animateSlideIn(view: rightNameLabel, offsetX: -4)
                animateSlideIn(view: singleNameLabel, offsetX: -4)
            } else {
                animateSlideIn(view: leftBadgeLabel, offsetX: 5)
                animateSlideIn(view: rightNameLabel, offsetX: -5)
                animateSlideIn(view: singleBadgeLabel, offsetX: 0)
                animateSlideIn(view: singleNameLabel, offsetX: 0)
            }
            playBottomSweep(accentColor: accentColor, secondaryColor: secondaryColor)

        case .dynamicDrop:
            animateWaveformPulse()
            if isAlreadyVisible {
                animateSlotRoll(view: islandTileLabel)
                animateSlideIn(view: islandTitleLabel, offsetX: -4)
                animateSlideIn(view: islandSubtitleLabel, offsetX: -4)
            }

        case .morphSwitcher:
            playMorphThumbSlide()

        case .minimalPulse:
            playEdgeBladeExpand()
            animateSlideIn(view: centerEdgeLabel, offsetX: 0)

        case .frostedGlass:
            if isAlreadyVisible {
                animateSlotRoll(view: glassBadgeLabel)
                animateSlideIn(view: glassNameLabel, offsetX: -4)
            }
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

        if style == .minimalPulse {
            playEdgeBladeCollapse()
        }

        let targetTransform: CATransform3D
        switch style {
        case .frostedGlass:
            var t = scaleTransform(sx: 0.93, sy: 0.93, around: pivot)
            t = CATransform3DTranslate(t, 0, 5, 0)
            targetTransform = t
        case .dynamicDrop:
            targetTransform = scaleTransform(sx: 0.88, sy: 0.64, around: pivot)
        case .morphSwitcher:
            targetTransform = scaleTransform(sx: 0.90, sy: 0.78, around: pivot)
        case .minimalPulse:
            targetTransform = scaleTransform(sx: 0.96, sy: 0.80, around: pivot)
        case .classicWings:
            targetTransform = scaleTransform(sx: 0.86, sy: 0.94, around: pivot)
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)

        let scaleOut = CABasicAnimation(keyPath: "transform")
        scaleOut.fromValue = CATransform3DIdentity
        scaleOut.toValue = targetTransform
        scaleOut.duration = 0.19
        scaleOut.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)

        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = rootLayer.opacity
        fadeOut.toValue = 0.0
        fadeOut.duration = 0.18
        fadeOut.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)

        rootLayer.transform = targetTransform
        rootLayer.opacity = 0.0

        rootLayer.add(scaleOut, forKey: "notchExitTransform")
        rootLayer.add(fadeOut, forKey: "notchExitOpacity")
        CATransaction.commit()
    }

    private func playMorphThumbSlide() {
        morphThumbLayer.removeAnimation(forKey: "morphSlide")
        let slide = CASpringAnimation(keyPath: "position.x")
        slide.fromValue = morphThumbStartX
        slide.toValue = morphThumbEndX
        slide.damping = 16.0
        slide.stiffness = 310.0
        slide.mass = 0.85
        slide.duration = slide.settlingDuration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        morphThumbLayer.position.x = morphThumbEndX
        CATransaction.commit()
        morphThumbLayer.add(slide, forKey: "morphSlide")

        animateSlideIn(view: morphActiveLabel, offsetX: -12)
    }

    private func playEdgeBladeExpand() {
        edgeRimMask.removeAllAnimations()
        let startAnim = CABasicAnimation(keyPath: "strokeStart")
        startAnim.fromValue = 0.5
        startAnim.toValue = 0.0

        let endAnim = CABasicAnimation(keyPath: "strokeEnd")
        endAnim.fromValue = 0.5
        endAnim.toValue = 1.0

        let group = CAAnimationGroup()
        group.animations = [startAnim, endAnim]
        group.duration = 0.30
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeRimMask.strokeStart = 0.0
        edgeRimMask.strokeEnd = 1.0
        CATransaction.commit()
        edgeRimMask.add(group, forKey: "edgeExpand")
    }

    private func playEdgeBladeCollapse() {
        edgeRimMask.removeAllAnimations()
        let startAnim = CABasicAnimation(keyPath: "strokeStart")
        startAnim.fromValue = 0.0
        startAnim.toValue = 0.5

        let endAnim = CABasicAnimation(keyPath: "strokeEnd")
        endAnim.fromValue = 1.0
        endAnim.toValue = 0.5

        let group = CAAnimationGroup()
        group.animations = [startAnim, endAnim]
        group.duration = 0.17
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeRimMask.strokeStart = 0.5
        edgeRimMask.strokeEnd = 0.5
        CATransaction.commit()
        edgeRimMask.add(group, forKey: "edgeCollapse")
    }

    private func animateWaveformPulse() {
        let targets: [[CGFloat]] = [
            [0.45, 1.35, 0.85, 1.0],
            [0.55, 1.18, 0.72, 1.0],
            [0.40, 1.28, 0.80, 1.0]
        ]
        for (idx, bar) in waveformBars.enumerated() {
            bar.removeAllAnimations()
            let pulse = CAKeyframeAnimation(keyPath: "transform.scale.y")
            pulse.values = targets[idx]
            pulse.keyTimes = [0.0, 0.32, 0.68, 1.0]
            pulse.duration = 0.48
            pulse.beginTime = CACurrentMediaTime() + Double(idx) * 0.055
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.add(pulse, forKey: "wavePulse")
        }
    }

    private func playBottomSweep(accentColor: NSColor, secondaryColor: NSColor) {
        sweepGradientLayer.removeAllAnimations()
        let w = bounds.width
        let lineWidth = max(56, w * 0.42)
        let lineHeight: CGFloat = 1.5

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sweepGradientLayer.colors = [
            accentColor.withAlphaComponent(0.0).cgColor,
            secondaryColor.withAlphaComponent(0.85).cgColor,
            accentColor.withAlphaComponent(1.0).cgColor,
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
        fadeAnim.values = [0.0, 0.95, 0.95, 0.0]
        fadeAnim.keyTimes = [0.0, 0.16, 0.72, 1.0]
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
    }

    private func animateSlotRoll(view: NSView) {
        guard !view.isHidden, let l = view.layer else { return }
        l.removeAnimation(forKey: "slotRollY")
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

    // MARK: - Helpers

    private func placeText(
        _ label: NSTextField,
        text: String,
        font: NSFont,
        color: NSColor,
        frame: CGRect,
        centerVerticallyIn container: CGRect
    ) {
        label.font = font
        label.textColor = color
        label.stringValue = text
        let textH = ceil(font.ascender - font.descender + 1)
        label.frame = CGRect(
            x: frame.minX,
            y: container.midY - textH / 2 + 0.3,
            width: frame.width,
            height: textH
        )
        label.isHidden = false
    }

    private func edgeBladeColors(accent: NSColor, secondary: NSColor) -> [CGColor] {
        [
            accent.withAlphaComponent(0.0).cgColor,
            secondary.withAlphaComponent(0.75).cgColor,
            accent.cgColor,
            NSColor.white.withAlphaComponent(0.88).cgColor,
            accent.cgColor,
            secondary.withAlphaComponent(0.75).cgColor,
            accent.withAlphaComponent(0.0).cgColor
        ]
    }

    private let edgeBladeLocations: [NSNumber] = [0.0, 0.14, 0.34, 0.50, 0.66, 0.86, 1.0]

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
        let ear = min(er, h * 0.38, w * 0.12)
        let innerW = max(2, w - ear * 2)
        let bot = min(br, h - ear, innerW / 2)
        let earC = ear * 0.58
        let botC = bot * 0.56

        path.move(to: CGPoint(x: 0, y: h))
        path.addLine(to: CGPoint(x: w, y: h))
        path.addCurve(
            to: CGPoint(x: w - ear, y: h - ear),
            control1: CGPoint(x: w - earC, y: h),
            control2: CGPoint(x: w - ear, y: h - earC)
        )
        path.addLine(to: CGPoint(x: w - ear, y: bot))
        path.addCurve(
            to: CGPoint(x: w - ear - bot, y: 0),
            control1: CGPoint(x: w - ear, y: bot - botC),
            control2: CGPoint(x: w - ear - bot + botC, y: 0)
        )
        path.addLine(to: CGPoint(x: ear + bot, y: 0))
        path.addCurve(
            to: CGPoint(x: ear, y: bot),
            control1: CGPoint(x: ear + bot - botC, y: 0),
            control2: CGPoint(x: ear, y: bot - botC)
        )
        path.addLine(to: CGPoint(x: ear, y: h - ear))
        path.addCurve(
            to: CGPoint(x: 0, y: h),
            control1: CGPoint(x: ear, y: h - earC),
            control2: CGPoint(x: earC, y: h)
        )
        path.closeSubpath()
        return path
    }

    private static func openBottomRimPath(
        width w: CGFloat,
        height h: CGFloat,
        bottomCornerRadius br: CGFloat,
        topEarRadius er: CGFloat,
        inset: CGFloat,
        sideHeight: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        let ear = min(er, h * 0.38, w * 0.12)
        let innerW = max(2, w - (ear + inset) * 2)
        let bot = min(br - inset, innerW / 2)
        let safeBot = max(2, bot)
        let topY = min(h - ear, max(safeBot + 2, sideHeight))
        let botC = safeBot * 0.56

        path.move(to: CGPoint(x: ear + inset, y: topY))
        path.addLine(to: CGPoint(x: ear + inset, y: safeBot + inset))
        path.addCurve(
            to: CGPoint(x: ear + inset + safeBot, y: inset),
            control1: CGPoint(x: ear + inset, y: inset + safeBot - botC),
            control2: CGPoint(x: ear + inset + safeBot - botC, y: inset)
        )
        path.addLine(to: CGPoint(x: w - ear - inset - safeBot, y: inset))
        path.addCurve(
            to: CGPoint(x: w - ear - inset, y: safeBot + inset),
            control1: CGPoint(x: w - ear - inset - safeBot + botC, y: inset),
            control2: CGPoint(x: w - ear - inset, y: inset + safeBot - botC)
        )
        path.addLine(to: CGPoint(x: w - ear - inset, y: topY))
        return path
    }

    private static func openBottomArcPath(width w: CGFloat, height h: CGFloat, inset: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let r = max(2, (h - inset * 2) / 2)
        let midY = h / 2
        path.move(to: CGPoint(x: inset, y: midY))
        path.addArc(
            center: CGPoint(x: inset + r, y: midY),
            radius: r,
            startAngle: .pi,
            endAngle: .pi * 1.5,
            clockwise: false
        )
        path.addLine(to: CGPoint(x: w - inset - r, y: inset))
        path.addArc(
            center: CGPoint(x: w - inset - r, y: midY),
            radius: r,
            startAngle: .pi * 1.5,
            endAngle: 0,
            clockwise: false
        )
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
    private let holdDurationSeconds: TimeInterval = 1.05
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
        let isCompact = (settings.size == .compact)
        let notchWidth = max(0, anchor.anchorMaxX - anchor.anchorMinX)

        let expandedFrame: CGRect
        let anchorRangeInPanel: ClosedRange<CGFloat>
        var leftWing: CGFloat = 0
        var rightWing: CGFloat = 0

        switch style {
        case .frostedGlass:
            let pillH: CGFloat = isCompact ? 28 : 34
            let pillW = computeGlassWidth(descriptor: descriptor, isCompact: isCompact)
            let topOffset: CGFloat = anchor.hasHardwareNotch ? (anchor.height + 8) : 10
            let pillY = anchor.screenFrame.maxY - topOffset - pillH
            expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
            anchorRangeInPanel = 0...0

        case .dynamicDrop:
            if anchor.hasHardwareNotch {
                let extraDrop: CGFloat = isCompact ? 34 : 46
                let totalH = anchor.height + extraDrop
                let desiredW = max(notchWidth + 28, isCompact ? 186 : 244)
                let panelW = min(anchor.screenFrame.width - 24, desiredW)
                let midX = (anchor.anchorMinX + anchor.anchorMaxX) / 2
                let panelMinX = midX - panelW / 2
                let panelY = anchor.screenFrame.maxY - totalH
                expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelW, height: totalH)
                let startInPanel = anchor.anchorMinX - panelMinX
                anchorRangeInPanel = startInPanel...(startInPanel + notchWidth)
            } else {
                let pillH: CGFloat = isCompact ? 42 : 52
                let pillW: CGFloat = isCompact ? 176 : 236
                let pillY = anchor.screenFrame.maxY - 8 - pillH
                expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
                anchorRangeInPanel = 0...0
            }

        case .morphSwitcher:
            if anchor.hasHardwareNotch {
                let extraDrop: CGFloat = isCompact ? 30 : 36
                let totalH = anchor.height + extraDrop
                let desiredW = max(notchWidth + 16, isCompact ? 156 : 196)
                let panelW = min(anchor.screenFrame.width - 24, desiredW)
                let midX = (anchor.anchorMinX + anchor.anchorMaxX) / 2
                let panelMinX = midX - panelW / 2
                let panelY = anchor.screenFrame.maxY - totalH
                expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelW, height: totalH)
                let startInPanel = anchor.anchorMinX - panelMinX
                anchorRangeInPanel = startInPanel...(startInPanel + notchWidth)
            } else {
                let pillH: CGFloat = isCompact ? 34 : 40
                let pillW: CGFloat = isCompact ? 132 : 162
                let pillY = anchor.screenFrame.maxY - 8 - pillH
                expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
                anchorRangeInPanel = 0...0
            }

        case .minimalPulse:
            if anchor.hasHardwareNotch {
                let ear = NotchCanvasView.edgeEarRadius
                let extraDrop: CGFloat = isCompact ? 18 : 24
                let totalH = anchor.height + extraDrop
                let panelW = notchWidth + ear * 2
                let panelMinX = anchor.anchorMinX - ear
                let panelY = anchor.screenFrame.maxY - totalH
                expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelW, height: totalH)
                anchorRangeInPanel = ear...(ear + notchWidth)
            } else {
                let pillH: CGFloat = isCompact ? 22 : 26
                let pillW: CGFloat = isCompact ? 68 : 112
                let pillY = anchor.screenFrame.maxY - 4 - pillH
                expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
                anchorRangeInPanel = 0...0
            }

        case .classicWings:
            if anchor.hasHardwareNotch {
                let ear = NotchCanvasView.defaultEarRadius
                (leftWing, rightWing) = computeSymmetricWingWidths(anchor: anchor, descriptor: descriptor, settings: settings)
                let panelMinX = anchor.anchorMinX - leftWing - ear
                let panelMaxX = anchor.anchorMaxX + rightWing + ear
                let panelY = anchor.screenFrame.maxY - anchor.height
                expandedFrame = CGRect(x: panelMinX, y: panelY, width: panelMaxX - panelMinX, height: anchor.height)
                let startInPanel = ear + leftWing
                anchorRangeInPanel = startInPanel...(startInPanel + notchWidth)
            } else {
                let pillH: CGFloat = isCompact ? 28 : 32
                let pillW = computeClassicPillWidth(descriptor: descriptor, isCompact: isCompact)
                let pillY = anchor.screenFrame.maxY - 8 - pillH
                expandedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
                anchorRangeInPanel = 0...0
            }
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

        let shouldCastShadow = (style == .frostedGlass)
        panel.hasShadow = shouldCastShadow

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

        if shouldCastShadow {
            panel.invalidateShadow()
        }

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
            secondaryColor: secondaryColor
        )

        dismissTask = Task { @MainActor [weak self] in
            let holdMs = Int(((self?.holdDurationSeconds ?? 1.05) * 1000.0).rounded())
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
        let notchWidth = max(0, anchor.anchorMaxX - anchor.anchorMinX)
        let badgeFont = NSFont.systemFont(ofSize: 11.0, weight: .bold)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)

        let dockSide: NotchDisplaySide = (settings.side == .left) ? .left : .right
        let dockedFrame: CGRect
        let anchorRangeInPanel: ClosedRange<CGFloat>
        let wingWidth: CGFloat

        if style == .frostedGlass {
            wingWidth = 0
            let pillH: CGFloat = 24
            let pillW = max(52, 10 + 6.5 + 5.5 + badgeTextW + 10)
            let topOffset: CGFloat = anchor.hasHardwareNotch ? (anchor.height + 6) : 6
            let pillY = anchor.screenFrame.maxY - topOffset - pillH
            dockedFrame = CGRect(x: anchor.screenFrame.midX - pillW / 2, y: pillY, width: pillW, height: pillH)
            anchorRangeInPanel = 0...0
        } else if style == .minimalPulse && anchor.hasHardwareNotch {
            wingWidth = 0
            let ear = NotchCanvasView.edgeEarRadius
            let extraDrop: CGFloat = 16
            let totalH = anchor.height + extraDrop
            let panelW = notchWidth + ear * 2
            let panelMinX = anchor.anchorMinX - ear
            let panelY = anchor.screenFrame.maxY - totalH
            dockedFrame = CGRect(x: panelMinX, y: panelY, width: panelW, height: totalH)
            anchorRangeInPanel = ear...(ear + notchWidth)
        } else if anchor.hasHardwareNotch {
            let ear = NotchCanvasView.defaultEarRadius
            let desiredWing = min(44, max(38, badgeTextW + 20))
            let avail = (dockSide == .left)
                ? max(0, anchor.maxLeftSpace - ear)
                : max(0, anchor.maxRightSpace - ear)
            wingWidth = min(desiredWing, avail)
            let leftW: CGFloat = (dockSide == .left) ? wingWidth : 0
            let rightW: CGFloat = (dockSide == .right) ? wingWidth : 0
            let panelMinX = anchor.anchorMinX - leftW - ear
            let panelMaxX = anchor.anchorMaxX + rightW + ear
            let panelY = anchor.screenFrame.maxY - anchor.height
            dockedFrame = CGRect(x: panelMinX, y: panelY, width: panelMaxX - panelMinX, height: anchor.height)
            let startInPanel = ear + leftW
            anchorRangeInPanel = startInPanel...(startInPanel + notchWidth)
        } else {
            wingWidth = 0
            let pillH: CGFloat = 24
            let pillW = max(44, badgeTextW + 20)
            let pillY = anchor.screenFrame.maxY - 6 - pillH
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

        let shouldCastShadow = (style == .frostedGlass)
        panel.hasShadow = shouldCastShadow

        canvas.prepareForFrameResize()
        canvas.isHidden = false
        if panel.frame != dockedFrame {
            panel.setFrame(dockedFrame, display: true)
        }
        canvas.frame = CGRect(origin: .zero, size: dockedFrame.size)
        canvas.layoutPersistentDocked(
            panelSize: dockedFrame.size,
            hasHardwareNotch: anchor.hasHardwareNotch,
            hardwareNotchHeight: anchor.height,
            style: style,
            dockSide: dockSide,
            wingWidth: wingWidth,
            anchorRangeInPanel: anchorRangeInPanel,
            descriptor: descriptor,
            accentColor: accentColor,
            secondaryColor: secondaryColor
        )

        if shouldCastShadow {
            panel.invalidateShadow()
        }

        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
        let targetAlpha: CGFloat = (anchor.hasHardwareNotch && style != .frostedGlass) ? 1.0 : 0.94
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
            try? await Task.sleep(for: .milliseconds(280))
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

    private func computeSymmetricWingWidths(
        anchor: NotchAnchorGeometry,
        descriptor: InputSourceDescriptor,
        settings: NotchHUDSettings
    ) -> (CGFloat, CGFloat) {
        guard anchor.hasHardwareNotch else { return (0, 0) }
        let ear = NotchCanvasView.defaultEarRadius
        let availableLeft = max(0, anchor.maxLeftSpace - ear)
        let availableRight = max(0, anchor.maxRightSpace - ear)
        let isCompact = (settings.size == .compact)

        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)
        let nameFont = NSFont.systemFont(ofSize: 11.0, weight: .medium)
        let badgeW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width) + 2
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let nameTextW = ceil((shortName as NSString).size(withAttributes: [.font: nameFont]).width)

        switch settings.side {
        case .both:
            let commonAvail = min(availableLeft, availableRight)
            if isCompact {
                let w = min(commonAvail, 42)
                return (w, w)
            } else {
                let desired = max(56, min(86, nameTextW + 24))
                let w = min(commonAvail, desired)
                return (w, w)
            }
        case .left:
            let w = isCompact
                ? min(availableLeft, 44)
                : min(availableLeft, min(132, max(82, badgeW + 6 + nameTextW + 24)))
            return (w, 0)
        case .right:
            let w = isCompact
                ? min(availableRight, 44)
                : min(availableRight, min(132, max(82, badgeW + 6 + nameTextW + 24)))
            return (0, w)
        }
    }

    private func computeClassicPillWidth(descriptor: InputSourceDescriptor, isCompact: Bool) -> CGFloat {
        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)
        let badgeW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width) + 2
        if isCompact {
            return max(52, badgeW + 24)
        }
        let nameFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let sepW = ceil((" · " + shortName as NSString).size(withAttributes: [.font: nameFont]).width) + 2
        return min(220, max(96, 14 + badgeW + sepW + 14))
    }

    private func computeGlassWidth(descriptor: InputSourceDescriptor, isCompact: Bool) -> CGFloat {
        let badgeFont = NSFont.systemFont(ofSize: 11.0, weight: .bold)
        let badgeTextW = ceil((descriptor.shortBadge as NSString).size(withAttributes: [.font: badgeFont]).width)
        if isCompact {
            return max(58, 12 + 7 + 6 + badgeTextW + 12)
        }
        let nameFont = NSFont.systemFont(ofSize: 12.0, weight: .medium)
        let shortName = NotchCanvasView.shortDisplayName(from: descriptor.localizedName)
        let nameTextW = ceil((shortName as NSString).size(withAttributes: [.font: nameFont]).width)
        let pillW = max(28, badgeTextW + 14)
        return min(216, max(112, 8 + pillW + 8 + nameTextW + 14))
    }
}
