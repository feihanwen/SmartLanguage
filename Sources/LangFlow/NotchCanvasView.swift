// Core AppKit/CoreAnimation canvas view hosting all notch HUD sublayers and path helpers.
import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import QuartzCore

final class NotchCanvasView: NSView {
    static let defaultEarRadius: CGFloat = 7.0
    static let islandEarRadius: CGFloat = 9.0
    static let morphEarRadius: CGFloat = 8.0
    static let edgeEarRadius: CGFloat = 6.0

    // Base silhouette & frosted glass
    let glassView = NSVisualEffectView()
    let glassRimContainer = CALayer()
    let glassRimGradient = CAGradientLayer()
    let glassRimMask = CAShapeLayer()
    let backgroundLayer = CAShapeLayer()

    // Bottom-only sweep glow (used by .classicWings)
    let sweepContainer = CALayer()
    let sweepMaskLayer = CAShapeLayer()
    let sweepGradientLayer = CAGradientLayer()

    // Open U-shaped bottom blade (used by .minimalPulse)
    let edgeRimContainer = CALayer()
    let edgeRimGradient = CAGradientLayer()
    let edgeRimMask = CAShapeLayer()

    // Accent capsule pill (used by .classicWings compact right wing)
    let wingCapsuleLayer = CAGradientLayer()

    // Dynamic Island squircle tile + 3-bar waveform (used by .dynamicDrop)
    let islandTileView = NSView()
    let islandTileGradient = CAGradientLayer()
    let islandTileLabel = NSTextField(labelWithString: "")
    let islandTitleLabel = NSTextField(labelWithString: "")
    let islandSubtitleLabel = NSTextField(labelWithString: "")
    let waveformContainer = CALayer()
    let waveformBars: [CALayer] = [CALayer(), CALayer(), CALayer()]

    // Morph Switcher track + sliding thumb (used by .morphSwitcher)
    let morphTrackLayer = CALayer()
    let morphThumbLayer = CAGradientLayer()
    let morphPrevLabel = NSTextField(labelWithString: "")
    let morphPrevIconView = NSImageView()
    let morphActiveLabel = NSTextField(labelWithString: "")
    var morphThumbStartX: CGFloat = 0
    var morphThumbEndX: CGFloat = 0

    // Classic Wings & Edge labels
    let leftBadgeLabel = NSTextField(labelWithString: "")
    let rightNameLabel = NSTextField(labelWithString: "")
    let singleBadgeLabel = NSTextField(labelWithString: "")
    let singleNameLabel = NSTextField(labelWithString: "")
    let centerEdgeLabel = NSTextField(labelWithString: "")

    // Frosted Glass content
    let glassDotLayer = CALayer()
    let glassBadgeContainer = NSView()
    let glassBadgeGradient = CAGradientLayer()
    let glassBadgeLabel = NSTextField(labelWithString: "")
    let glassNameLabel = NSTextField(labelWithString: "")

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
        withoutImplicitAnimations {
            clearTransientAnimations()
            rootLayer.transform = CATransform3DIdentity
            rootLayer.opacity = 1.0
        }
    }

    func configureFrostedGlassSurface(size: CGSize, rimLineWidth: CGFloat) {
        let radius = size.height / 2
        let capsulePath = CGPath(
            roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, size.width - 1), height: max(1, size.height - 1)),
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        withoutImplicitAnimations {
            backgroundLayer.isHidden = true
            glassView.frame = CGRect(origin: .zero, size: size)
            glassView.layer?.cornerRadius = radius
            glassView.layer?.cornerCurve = .continuous
            glassView.isHidden = false

            glassRimContainer.frame = CGRect(origin: .zero, size: size)
            glassRimGradient.frame = CGRect(origin: .zero, size: size)
            glassRimMask.frame = CGRect(origin: .zero, size: size)
            glassRimMask.path = capsulePath
            glassRimMask.lineWidth = rimLineWidth
            glassRimContainer.isHidden = false
        }
    }

    @discardableResult
    func configureNotchBackground(
        size: CGSize,
        hasHardwareNotch: Bool,
        bottomRadius: CGFloat,
        topEarRadius: CGFloat,
        nonNotchStrokeAlpha: CGFloat = 0.0
    ) -> CGPath {
        let path: CGPath
        if hasHardwareNotch {
            path = Self.flushNotchPathWithEars(
                width: size.width,
                height: size.height,
                bottomCornerRadius: bottomRadius,
                topEarRadius: topEarRadius
            )
        } else {
            path = CGPath(
                roundedRect: CGRect(x: 0.5, y: 0.5, width: max(1, size.width - 1), height: max(1, size.height - 1)),
                cornerWidth: bottomRadius,
                cornerHeight: bottomRadius,
                transform: nil
            )
        }
        withoutImplicitAnimations {
            backgroundLayer.isHidden = false
            backgroundLayer.fillColor = NSColor.black.cgColor
            let useStroke = !hasHardwareNotch && nonNotchStrokeAlpha > 0
            backgroundLayer.strokeColor = useStroke ? NSColor.white.withAlphaComponent(nonNotchStrokeAlpha).cgColor : NSColor.clear.cgColor
            backgroundLayer.lineWidth = useStroke ? 0.75 : 0.0
            backgroundLayer.frame = CGRect(origin: .zero, size: size)
            backgroundLayer.path = path
        }
        return path
    }

    func configureEdgeRim(
        size: CGSize,
        rimPath: CGPath,
        lineWidth: CGFloat,
        accentColor: NSColor,
        secondaryColor: NSColor,
        shadowRadius: CGFloat,
        shadowOpacity: Float,
        opacity: Float
    ) {
        withoutImplicitAnimations {
            edgeRimContainer.frame = CGRect(origin: .zero, size: size)
            edgeRimGradient.frame = CGRect(origin: .zero, size: size)
            edgeRimGradient.colors = edgeBladeColors(accent: accentColor, secondary: secondaryColor)
            edgeRimGradient.locations = edgeBladeLocations
            edgeRimMask.frame = CGRect(origin: .zero, size: size)
            edgeRimMask.path = rimPath
            edgeRimMask.lineWidth = lineWidth
            edgeRimMask.strokeStart = 0.0
            edgeRimMask.strokeEnd = 1.0
            edgeRimContainer.shadowColor = accentColor.cgColor
            edgeRimContainer.shadowRadius = shadowRadius
            edgeRimContainer.shadowOpacity = shadowOpacity
            edgeRimContainer.shadowOffset = CGSize(width: 0, height: -1.5)
            edgeRimContainer.opacity = opacity
            edgeRimContainer.isHidden = false
        }
    }

    // MARK: - Helpers

    func placeText(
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

    func edgeBladeColors(accent: NSColor, secondary: NSColor) -> [CGColor] {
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

    let edgeBladeLocations: [NSNumber] = [0.0, 0.14, 0.34, 0.50, 0.66, 0.86, 1.0]

    func scaleTransform(sx: CGFloat, sy: CGFloat, around point: CGPoint) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, point.x, point.y, 0)
        t = CATransform3DScale(t, sx, sy, 1.0)
        t = CATransform3DTranslate(t, -point.x, -point.y, 0)
        return t
    }

    func resolvedEffectiveSide(requested: NotchDisplaySide, leftWingWidth: CGFloat, rightWingWidth: CGFloat) -> NotchDisplaySide {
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

    static func flushNotchPathWithEars(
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

    static func openBottomRimPath(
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

    static func openBottomArcPath(width w: CGFloat, height h: CGFloat, inset: CGFloat) -> CGPath {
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
