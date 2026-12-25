// Entrance, exit, morph, blade, waveform, and sweep animations for NotchCanvasView.
import AppKit
import Foundation
import LangFlowCore
import QuartzCore

extension NotchCanvasView {
    // MARK: - Animations

    func animationPivot(hasHardwareNotch: Bool, style: NotchHUDStyle) -> CGPoint {
        let useTopPivot = hasHardwareNotch && style != .frostedGlass
        return useTopPivot
            ? CGPoint(x: bounds.midX, y: bounds.maxY)
            : CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func playEntranceAnimation(
        hasHardwareNotch: Bool,
        style: NotchHUDStyle,
        isAlreadyVisible: Bool,
        accentColor: NSColor,
        secondaryColor: NSColor
    ) {
        guard let rootLayer = layer else { return }
        let pivot = animationPivot(hasHardwareNotch: hasHardwareNotch, style: style)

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

            withoutImplicitAnimations {
                rootLayer.transform = CATransform3DIdentity
                rootLayer.opacity = 1.0
            }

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

            withoutImplicitAnimations {
                rootLayer.transform = CATransform3DIdentity
                rootLayer.opacity = 1.0
            }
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
            animateEdgeBlade(
                fromStart: 0.5, toStart: 0.0,
                fromEnd: 0.5, toEnd: 1.0,
                duration: 0.30,
                timing: CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0),
                key: "edgeExpand"
            )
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

        let pivot = animationPivot(hasHardwareNotch: hasHardwareNotch, style: style)

        if style == .minimalPulse {
            animateEdgeBlade(
                fromStart: 0.0, toStart: 0.5,
                fromEnd: 1.0, toEnd: 0.5,
                duration: 0.17,
                timing: CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0),
                key: "edgeCollapse"
            )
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

    func playMorphThumbSlide() {
        morphThumbLayer.removeAnimation(forKey: "morphSlide")
        let slide = CASpringAnimation(keyPath: "position.x")
        slide.fromValue = morphThumbStartX
        slide.toValue = morphThumbEndX
        slide.damping = 16.0
        slide.stiffness = 310.0
        slide.mass = 0.85
        slide.duration = slide.settlingDuration

        withoutImplicitAnimations {
            morphThumbLayer.position.x = morphThumbEndX
        }
        morphThumbLayer.add(slide, forKey: "morphSlide")

        animateSlideIn(view: morphActiveLabel, offsetX: -12)
    }

    func animateEdgeBlade(
        fromStart: CGFloat,
        toStart: CGFloat,
        fromEnd: CGFloat,
        toEnd: CGFloat,
        duration: CFTimeInterval,
        timing: CAMediaTimingFunction,
        key: String
    ) {
        edgeRimMask.removeAllAnimations()
        let startAnim = CABasicAnimation(keyPath: "strokeStart")
        startAnim.fromValue = fromStart
        startAnim.toValue = toStart

        let endAnim = CABasicAnimation(keyPath: "strokeEnd")
        endAnim.fromValue = fromEnd
        endAnim.toValue = toEnd

        let group = CAAnimationGroup()
        group.animations = [startAnim, endAnim]
        group.duration = duration
        group.timingFunction = timing

        withoutImplicitAnimations {
            edgeRimMask.strokeStart = toStart
            edgeRimMask.strokeEnd = toEnd
        }
        edgeRimMask.add(group, forKey: key)
    }

    func animateWaveformPulse() {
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

    func playBottomSweep(accentColor: NSColor, secondaryColor: NSColor) {
        sweepGradientLayer.removeAllAnimations()
        let w = bounds.width
        let lineWidth = max(56, w * 0.42)
        let lineHeight: CGFloat = 1.5

        withoutImplicitAnimations {
            sweepGradientLayer.colors = [
                accentColor.withAlphaComponent(0.0).cgColor,
                secondaryColor.withAlphaComponent(0.85).cgColor,
                accentColor.cgColor,
                accentColor.withAlphaComponent(0.0).cgColor
            ]
            sweepGradientLayer.frame = CGRect(x: -lineWidth, y: 0, width: lineWidth, height: lineHeight)
            sweepGradientLayer.opacity = 1.0
        }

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

        withoutImplicitAnimations {
            sweepGradientLayer.opacity = 0.0
        }
    }

    func animateSlotRoll(view: NSView) {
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

    func animateSlideIn(view: NSView, offsetX: CGFloat) {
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
}
