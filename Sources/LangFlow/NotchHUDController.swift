import AppKit
import CoreGraphics
import Foundation
import LangFlowCore

@MainActor
public final class NotchHUDController {
    private enum PresentationMode { case hidden, transientExpanded, persistentDocked }

    private var panel: NotchOverlayPanel?
    private var canvasView: NotchCanvasView?
    private let tasks = TaskBag()
    private var mode: PresentationMode = .hidden
    private var lastHasHardwareNotch = true
    private var lastStyle: NotchHUDStyle = .classicWings
    private var lastDescriptor: InputSourceDescriptor?
    private var previousBadgeForTransition: String?
    private var lastSettings: NotchHUDSettings?
    private var exitGeneration: UInt64 = 0
    private let holdDurationSeconds: TimeInterval = 1.05
    private static let hudWindowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
    private static let hudCollectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

    public init() {}

    public func handleActiveSpaceChanged() {
        NotchGeometryResolver.invalidateCache()
        if mode == .persistentDocked, let desc = lastDescriptor, let settings = lastSettings, settings.isEnabled, settings.isPersistent {
            showPersistentDocked(descriptor: desc, settings: settings, animated: false)
        }
    }

    public func handleScreenOrWakeChange() {
        NotchGeometryResolver.invalidateCache()
        if mode == .persistentDocked, let desc = lastDescriptor, let settings = lastSettings, settings.isEnabled, settings.isPersistent {
            showPersistentDocked(descriptor: desc, settings: settings, animated: false)
        } else if mode == .transientExpanded {
            hideImmediately()
        }
    }

    public func syncPersistentDisplay(descriptor: InputSourceDescriptor?, settings: NotchHUDSettings) {
        lastSettings = settings
        if let descriptor {
            if let existing = lastDescriptor, existing.id != descriptor.id { previousBadgeForTransition = existing.shortBadge }
            lastDescriptor = descriptor
        }
        guard settings.isEnabled, settings.isPersistent else {
            if mode == .persistentDocked { hideImmediately() }
            return
        }
        guard let target = descriptor ?? lastDescriptor else { return }
        if mode != .transientExpanded { showPersistentDocked(descriptor: target, settings: settings, animated: false) }
    }

    public func show(descriptor: InputSourceDescriptor, settings: NotchHUDSettings, forceShow: Bool = false) {
        guard settings.isEnabled || forceShow else { hideImmediately(); return }
        guard let screen = NotchGeometryResolver.resolveActiveScreen() else { return }
        if let existing = lastDescriptor, existing.id != descriptor.id { previousBadgeForTransition = existing.shortBadge }

        let anchor = NotchGeometryResolver.resolveAnchor(for: screen)
        let style = settings.style
        let isCompact = (settings.size == .compact)
        let notchWidth = max(0, anchor.anchorMaxX - anchor.anchorMinX)

        let expandedFrame: CGRect
        var anchorRange: ClosedRange<CGFloat> = 0...0
        var leftWing: CGFloat = 0
        var rightWing: CGFloat = 0

        switch style {
        case .frostedGlass:
            let pillH: CGFloat = isCompact ? 28 : 34
            expandedFrame = centeredTopFrame(anchor.screenFrame, width: computeGlassWidth(descriptor, isCompact: isCompact), height: pillH, topOffset: anchor.hasHardwareNotch ? anchor.height + 8 : 10)
        case .dynamicDrop:
            expandedFrame = anchor.hasHardwareNotch
                ? centeredDropFrame(anchor, notchWidth: notchWidth, extraDrop: isCompact ? 34 : 46, minPad: 28, minWidth: isCompact ? 186 : 244)
                : centeredTopFrame(anchor.screenFrame, width: isCompact ? 176 : 236, height: isCompact ? 42 : 52, topOffset: 8)
        case .morphSwitcher:
            expandedFrame = anchor.hasHardwareNotch
                ? centeredDropFrame(anchor, notchWidth: notchWidth, extraDrop: isCompact ? 30 : 36, minPad: 16, minWidth: isCompact ? 156 : 196)
                : centeredTopFrame(anchor.screenFrame, width: isCompact ? 132 : 162, height: isCompact ? 34 : 40, topOffset: 8)
        case .minimalPulse:
            expandedFrame = anchor.hasHardwareNotch
                ? edgeDropFrame(anchor, notchWidth: notchWidth, extraDrop: isCompact ? 18 : 24)
                : centeredTopFrame(anchor.screenFrame, width: isCompact ? 68 : 112, height: isCompact ? 22 : 26, topOffset: 4)
        case .classicWings:
            if anchor.hasHardwareNotch {
                let ear = NotchCanvasView.defaultEarRadius
                (leftWing, rightWing) = computeSymmetricWingWidths(anchor, descriptor: descriptor, settings: settings)
                let minX = anchor.anchorMinX - leftWing - ear
                let maxX = anchor.anchorMaxX + rightWing + ear
                expandedFrame = CGRect(x: minX, y: anchor.screenFrame.maxY - anchor.height, width: maxX - minX, height: anchor.height)
                anchorRange = (ear + leftWing)...(ear + leftWing + notchWidth)
            } else {
                expandedFrame = centeredTopFrame(anchor.screenFrame, width: computeClassicPillWidth(descriptor, isCompact: isCompact), height: isCompact ? 28 : 32, topOffset: 8)
            }
        }

        let (panel, canvas, accent, secondary, wasVisible) = preparePanel(frame: expandedFrame, anchor: anchor, descriptor: descriptor, settings: settings, checkVisible: true)
        canvas.layoutNotch(
            panelSize: expandedFrame.size,
            hasHardwareNotch: anchor.hasHardwareNotch,
            hardwareNotchHeight: anchor.height,
            anchorRangeInPanel: anchorRange,
            leftWingWidth: leftWing,
            rightWingWidth: rightWing,
            descriptor: descriptor,
            previousBadge: previousBadgeForTransition,
            settings: settings,
            accentColor: accent,
            secondaryColor: secondary
        )
        finalizePanel(panel, style: style)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        mode = .transientExpanded

        canvas.playEntranceAnimation(hasHardwareNotch: anchor.hasHardwareNotch, style: style, isAlreadyVisible: wasVisible, accentColor: accent, secondaryColor: secondary)

        tasks.set(Task { @MainActor [weak self] in
            let holdMs = Int(((self?.holdDurationSeconds ?? 1.05) * 1000.0).rounded())
            try? await Task.sleep(for: .milliseconds(holdMs))
            guard let self, !Task.isCancelled else { return }
            if settings.isEnabled && settings.isPersistent {
                self.showPersistentDocked(descriptor: self.lastDescriptor ?? descriptor, settings: settings, animated: true)
            } else {
                self.animateOut()
            }
        }, forKey: "dismiss")
    }

    private func showPersistentDocked(descriptor: InputSourceDescriptor, settings: NotchHUDSettings, animated: Bool) {
        guard let screen = NotchGeometryResolver.resolveActiveScreen() else { return }
        let anchor = NotchGeometryResolver.resolveAnchor(for: screen)
        let style = settings.style
        let notchWidth = max(0, anchor.anchorMaxX - anchor.anchorMinX)
        let badgeW = measuredTextWidth(descriptor.shortBadge, font: .systemFont(ofSize: 11.0, weight: .bold))
        let dockSide: NotchDisplaySide = (settings.side == .left) ? .left : .right

        let frame: CGRect
        var anchorRange: ClosedRange<CGFloat> = 0...0
        var wingWidth: CGFloat = 0

        if style == .frostedGlass {
            frame = centeredTopFrame(anchor.screenFrame, width: max(52, 22 + badgeW + 10), height: 24, topOffset: anchor.hasHardwareNotch ? anchor.height + 6 : 6)
        } else if style == .minimalPulse && anchor.hasHardwareNotch {
            frame = edgeDropFrame(anchor, notchWidth: notchWidth, extraDrop: 16)
        } else if anchor.hasHardwareNotch {
            let ear = NotchCanvasView.defaultEarRadius
            let avail = (dockSide == .left) ? max(0, anchor.maxLeftSpace - ear) : max(0, anchor.maxRightSpace - ear)
            wingWidth = min(min(44, max(38, badgeW + 20)), avail)
            let leftW: CGFloat = (dockSide == .left) ? wingWidth : 0
            let rightW: CGFloat = (dockSide == .right) ? wingWidth : 0
            let minX = anchor.anchorMinX - leftW - ear
            let maxX = anchor.anchorMaxX + rightW + ear
            frame = CGRect(x: minX, y: anchor.screenFrame.maxY - anchor.height, width: maxX - minX, height: anchor.height)
            anchorRange = (ear + leftW)...(ear + leftW + notchWidth)
        } else {
            frame = centeredTopFrame(anchor.screenFrame, width: max(44, badgeW + 20), height: 24, topOffset: 6)
        }

        let (panel, canvas, accent, secondary, _) = preparePanel(frame: frame, anchor: anchor, descriptor: descriptor, settings: settings, checkVisible: false)
        canvas.layoutPersistentDocked(
            panelSize: frame.size,
            hasHardwareNotch: anchor.hasHardwareNotch,
            hardwareNotchHeight: anchor.height,
            style: style,
            dockSide: dockSide,
            wingWidth: wingWidth,
            anchorRangeInPanel: anchorRange,
            descriptor: descriptor,
            accentColor: accent,
            secondaryColor: secondary
        )
        finalizePanel(panel, style: style)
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

    private func preparePanel(
        frame: CGRect,
        anchor: NotchAnchorGeometry,
        descriptor: InputSourceDescriptor,
        settings: NotchHUDSettings,
        checkVisible: Bool
    ) -> (NotchOverlayPanel, NotchCanvasView, NSColor, NSColor, Bool) {
        let accent = NSColor.fromNotchHex(NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors))
        let secondary = NSColor.fromNotchHex(NotchColorPalette.secondaryHex(for: descriptor, customColors: settings.customSourceColors))
        let (panel, canvas) = ensurePanel()
        let wasVisible = checkVisible && mode != .hidden && panel.alphaValue > 0.01 && lastStyle == settings.style
        lastHasHardwareNotch = anchor.hasHardwareNotch
        lastStyle = settings.style
        lastDescriptor = descriptor
        lastSettings = settings
        exitGeneration &+= 1
        tasks.cancel(forKey: "dismiss")
        tasks.cancel(forKey: "watchdog")

        panel.hasShadow = (settings.style == .frostedGlass)
        canvas.prepareForFrameResize()
        canvas.isHidden = false
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        canvas.frame = CGRect(origin: .zero, size: frame.size)
        return (panel, canvas, accent, secondary, wasVisible)
    }

    private func finalizePanel(_ panel: NotchOverlayPanel, style: NotchHUDStyle) {
        if style == .frostedGlass { panel.invalidateShadow() }
        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
    }

    private func centeredTopFrame(_ screen: CGRect, width: CGFloat, height: CGFloat, topOffset: CGFloat) -> CGRect {
        CGRect(x: screen.midX - width / 2, y: screen.maxY - topOffset - height, width: width, height: height)
    }

    private func centeredDropFrame(_ anchor: NotchAnchorGeometry, notchWidth: CGFloat, extraDrop: CGFloat, minPad: CGFloat, minWidth: CGFloat) -> CGRect {
        let totalH = anchor.height + extraDrop
        let panelW = min(anchor.screenFrame.width - 24, max(notchWidth + minPad, minWidth))
        return CGRect(x: (anchor.anchorMinX + anchor.anchorMaxX) / 2 - panelW / 2, y: anchor.screenFrame.maxY - totalH, width: panelW, height: totalH)
    }

    private func edgeDropFrame(_ anchor: NotchAnchorGeometry, notchWidth: CGFloat, extraDrop: CGFloat) -> CGRect {
        let ear = NotchCanvasView.edgeEarRadius
        let totalH = anchor.height + extraDrop
        return CGRect(x: anchor.anchorMinX - ear, y: anchor.screenFrame.maxY - totalH, width: notchWidth + ear * 2, height: totalH)
    }

    private func resetToHiddenState() {
        canvasView?.clearTransientAnimations()
        canvasView?.releaseGlassBackdrop()
        canvasView?.isHidden = true
        panel?.alphaValue = 0.0
        panel?.orderOut(nil)
        mode = .hidden
    }

    public func hideImmediately() {
        tasks.cancelAll()
        exitGeneration &+= 1
        resetToHiddenState()
    }

    private func animateOut() {
        guard let canvas = canvasView, mode != .hidden else { return }
        let generation = exitGeneration
        tasks.set(Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled, self.exitGeneration == generation else { return }
            self.resetToHiddenState()
        }, forKey: "watchdog")

        canvas.playExitAnimation(hasHardwareNotch: lastHasHardwareNotch, style: lastStyle) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.exitGeneration == generation else { return }
                self.tasks.cancel(forKey: "watchdog")
                self.resetToHiddenState()
            }
        }
    }

    private func ensurePanel() -> (NotchOverlayPanel, NotchCanvasView) {
        if let panel, let canvasView { return (panel, canvasView) }
        let newPanel = NotchOverlayPanel(contentRect: CGRect(x: 0, y: 0, width: 100, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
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

    private func computeSymmetricWingWidths(_ anchor: NotchAnchorGeometry, descriptor: InputSourceDescriptor, settings: NotchHUDSettings) -> (CGFloat, CGFloat) {
        guard anchor.hasHardwareNotch else { return (0, 0) }
        let ear = NotchCanvasView.defaultEarRadius
        let availL = max(0, anchor.maxLeftSpace - ear)
        let availR = max(0, anchor.maxRightSpace - ear)
        let isCompact = (settings.size == .compact)
        let badgeW = measuredTextWidth(descriptor.shortBadge, font: .systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)) + 2
        let nameW = measuredTextWidth(shortInputSourceDisplayName(descriptor.localizedName), font: .systemFont(ofSize: 11.0, weight: .medium))
        let clamped: (CGFloat) -> CGFloat = { isCompact ? min($0, 44) : min($0, min(132, max(82, badgeW + 6 + nameW + 24))) }
        switch settings.side {
        case .both:
            let w = min(min(availL, availR), isCompact ? 42 : max(56, min(86, nameW + 24)))
            return (w, w)
        case .left: return (clamped(availL), 0)
        case .right: return (0, clamped(availR))
        }
    }

    private func computeClassicPillWidth(_ descriptor: InputSourceDescriptor, isCompact: Bool) -> CGFloat {
        let badgeW = measuredTextWidth(descriptor.shortBadge, font: .systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)) + 2
        if isCompact { return max(52, badgeW + 24) }
        let sepW = measuredTextWidth(" · " + shortInputSourceDisplayName(descriptor.localizedName), font: .systemFont(ofSize: 11.5, weight: .medium)) + 2
        return min(220, max(96, 14 + badgeW + sepW + 14))
    }

    private func computeGlassWidth(_ descriptor: InputSourceDescriptor, isCompact: Bool) -> CGFloat {
        let badgeW = measuredTextWidth(descriptor.shortBadge, font: .systemFont(ofSize: 11.0, weight: .bold))
        if isCompact { return max(58, 25 + badgeW + 12) }
        let nameW = measuredTextWidth(shortInputSourceDisplayName(descriptor.localizedName), font: .systemFont(ofSize: 12.0, weight: .medium))
        return min(216, max(112, 8 + max(28, badgeW + 14) + 8 + nameW + 14))
    }
}
