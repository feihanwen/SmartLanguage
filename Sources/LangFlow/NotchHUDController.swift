// Coordinates notch HUD window presentation, persistent docking, and dismissal lifecycle.
import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import os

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
        var anchorRangeInPanel: ClosedRange<CGFloat> = 0...0
        var leftWing: CGFloat = 0
        var rightWing: CGFloat = 0

        switch style {
        case .frostedGlass:
            let pillH: CGFloat = isCompact ? 28 : 34
            let pillW = computeGlassWidth(descriptor: descriptor, isCompact: isCompact)
            let topOffset: CGFloat = anchor.hasHardwareNotch ? (anchor.height + 8) : 10
            expandedFrame = centeredTopFrame(screenFrame: anchor.screenFrame, width: pillW, height: pillH, topOffset: topOffset)

        case .dynamicDrop:
            expandedFrame = anchor.hasHardwareNotch
                ? centeredDropFrame(anchor: anchor, notchWidth: notchWidth, extraDrop: isCompact ? 34 : 46, minPad: 28, minWidth: isCompact ? 186 : 244)
                : centeredTopFrame(screenFrame: anchor.screenFrame, width: isCompact ? 176 : 236, height: isCompact ? 42 : 52, topOffset: 8)

        case .morphSwitcher:
            expandedFrame = anchor.hasHardwareNotch
                ? centeredDropFrame(anchor: anchor, notchWidth: notchWidth, extraDrop: isCompact ? 30 : 36, minPad: 16, minWidth: isCompact ? 156 : 196)
                : centeredTopFrame(screenFrame: anchor.screenFrame, width: isCompact ? 132 : 162, height: isCompact ? 34 : 40, topOffset: 8)

        case .minimalPulse:
            expandedFrame = anchor.hasHardwareNotch
                ? edgeDropFrame(anchor: anchor, notchWidth: notchWidth, extraDrop: isCompact ? 18 : 24)
                : centeredTopFrame(screenFrame: anchor.screenFrame, width: isCompact ? 68 : 112, height: isCompact ? 22 : 26, topOffset: 4)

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
                expandedFrame = centeredTopFrame(screenFrame: anchor.screenFrame, width: pillW, height: pillH, topOffset: 8)
            }
        }

        let (panel, canvas, accentColor, secondaryColor, wasVisible) = preparePanelForDisplay(
            frame: expandedFrame,
            anchor: anchor,
            descriptor: descriptor,
            settings: settings,
            checkWasVisible: true
        )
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
        finalizePanelPresentation(panel, style: style)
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
        let badgeTextW = measuredTextWidth(descriptor.shortBadge, font: NSFont.systemFont(ofSize: 11.0, weight: .bold))

        let dockSide: NotchDisplaySide = (settings.side == .left) ? .left : .right
        let dockedFrame: CGRect
        var anchorRangeInPanel: ClosedRange<CGFloat> = 0...0
        var wingWidth: CGFloat = 0

        if style == .frostedGlass {
            let pillW = max(52, 10 + 6.5 + 5.5 + badgeTextW + 10)
            let topOffset: CGFloat = anchor.hasHardwareNotch ? (anchor.height + 6) : 6
            dockedFrame = centeredTopFrame(screenFrame: anchor.screenFrame, width: pillW, height: 24, topOffset: topOffset)
        } else if style == .minimalPulse && anchor.hasHardwareNotch {
            dockedFrame = edgeDropFrame(anchor: anchor, notchWidth: notchWidth, extraDrop: 16)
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
            let pillW = max(44, badgeTextW + 20)
            dockedFrame = centeredTopFrame(screenFrame: anchor.screenFrame, width: pillW, height: 24, topOffset: 6)
        }

        let (panel, canvas, accentColor, secondaryColor, _) = preparePanelForDisplay(
            frame: dockedFrame,
            anchor: anchor,
            descriptor: descriptor,
            settings: settings,
            checkWasVisible: false
        )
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
        finalizePanelPresentation(panel, style: style)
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

    private func preparePanelForDisplay(
        frame: CGRect,
        anchor: NotchAnchorGeometry,
        descriptor: InputSourceDescriptor,
        settings: NotchHUDSettings,
        checkWasVisible: Bool
    ) -> (NotchOverlayPanel, NotchCanvasView, NSColor, NSColor, Bool) {
        let primaryHex = NotchColorPalette.resolvedHex(for: descriptor, customColors: settings.customSourceColors)
        let secondaryHex = NotchColorPalette.secondaryHex(for: descriptor, customColors: settings.customSourceColors)
        let accentColor = NSColor.fromNotchHex(primaryHex)
        let secondaryColor = NSColor.fromNotchHex(secondaryHex)

        let (panel, canvas) = ensurePanel()
        let wasVisible = checkWasVisible && (mode != .hidden && panel.alphaValue > 0.01 && lastStyle == settings.style)
        lastHasHardwareNotch = anchor.hasHardwareNotch
        lastStyle = settings.style
        lastDescriptor = descriptor
        lastSettings = settings
        exitGeneration &+= 1
        dismissTask?.cancel()
        dismissTask = nil
        exitWatchdogTask?.cancel()
        exitWatchdogTask = nil

        panel.hasShadow = (settings.style == .frostedGlass)
        canvas.prepareForFrameResize()
        canvas.isHidden = false
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        canvas.frame = CGRect(origin: .zero, size: frame.size)
        return (panel, canvas, accentColor, secondaryColor, wasVisible)
    }

    private func finalizePanelPresentation(_ panel: NotchOverlayPanel, style: NotchHUDStyle) {
        if style == .frostedGlass {
            panel.invalidateShadow()
        }
        panel.collectionBehavior = Self.hudCollectionBehavior
        panel.level = Self.hudWindowLevel
        panel.ignoresMouseEvents = true
    }

    private func centeredTopFrame(screenFrame: CGRect, width: CGFloat, height: CGFloat, topOffset: CGFloat) -> CGRect {
        CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - topOffset - height, width: width, height: height)
    }

    private func centeredDropFrame(anchor: NotchAnchorGeometry, notchWidth: CGFloat, extraDrop: CGFloat, minPad: CGFloat, minWidth: CGFloat) -> CGRect {
        let totalH = anchor.height + extraDrop
        let panelW = min(anchor.screenFrame.width - 24, max(notchWidth + minPad, minWidth))
        let midX = (anchor.anchorMinX + anchor.anchorMaxX) / 2
        return CGRect(x: midX - panelW / 2, y: anchor.screenFrame.maxY - totalH, width: panelW, height: totalH)
    }

    private func edgeDropFrame(anchor: NotchAnchorGeometry, notchWidth: CGFloat, extraDrop: CGFloat) -> CGRect {
        let ear = NotchCanvasView.edgeEarRadius
        let totalH = anchor.height + extraDrop
        return CGRect(x: anchor.anchorMinX - ear, y: anchor.screenFrame.maxY - totalH, width: notchWidth + ear * 2, height: totalH)
    }

    private func resetToHiddenState() {
        canvasView?.clearTransientAnimations()
        canvasView?.isHidden = true
        panel?.alphaValue = 0.0
        mode = .hidden
    }

    public func hideImmediately() {
        dismissTask?.cancel()
        dismissTask = nil
        exitWatchdogTask?.cancel()
        exitWatchdogTask = nil
        exitGeneration &+= 1
        resetToHiddenState()
    }

    private func animateOut() {
        guard let canvas = canvasView, mode != .hidden else { return }
        let generation = exitGeneration
        let hasNotch = lastHasHardwareNotch
        let style = lastStyle

        exitWatchdogTask?.cancel()
        exitWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled, self.exitGeneration == generation else { return }
            self.resetToHiddenState()
        }

        canvas.playExitAnimation(hasHardwareNotch: hasNotch, style: style) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.exitGeneration == generation else { return }
                self.exitWatchdogTask?.cancel()
                self.exitWatchdogTask = nil
                self.resetToHiddenState()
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
        let badgeW = measuredTextWidth(descriptor.shortBadge, font: badgeFont) + 2
        let shortName = shortInputSourceDisplayName(descriptor.localizedName)
        let nameTextW = measuredTextWidth(shortName, font: nameFont)

        func clampedSingleWing(available: CGFloat) -> CGFloat {
            isCompact
                ? min(available, 44)
                : min(available, min(132, max(82, badgeW + 6 + nameTextW + 24)))
        }

        switch settings.side {
        case .both:
            let commonAvail = min(availableLeft, availableRight)
            let desired = isCompact ? 42 : max(56, min(86, nameTextW + 24))
            let w = min(commonAvail, desired)
            return (w, w)
        case .left:
            return (clampedSingleWing(available: availableLeft), 0)
        case .right:
            return (0, clampedSingleWing(available: availableRight))
        }
    }

    private func computeClassicPillWidth(descriptor: InputSourceDescriptor, isCompact: Bool) -> CGFloat {
        let badgeFont = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12.0, weight: .bold)
        let badgeW = measuredTextWidth(descriptor.shortBadge, font: badgeFont) + 2
        if isCompact {
            return max(52, badgeW + 24)
        }
        let nameFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let shortName = shortInputSourceDisplayName(descriptor.localizedName)
        let sepW = measuredTextWidth(" · " + shortName, font: nameFont) + 2
        return min(220, max(96, 14 + badgeW + sepW + 14))
    }

    private func computeGlassWidth(descriptor: InputSourceDescriptor, isCompact: Bool) -> CGFloat {
        let badgeFont = NSFont.systemFont(ofSize: 11.0, weight: .bold)
        let badgeTextW = measuredTextWidth(descriptor.shortBadge, font: badgeFont)
        if isCompact {
            return max(58, 12 + 7 + 6 + badgeTextW + 12)
        }
        let nameFont = NSFont.systemFont(ofSize: 12.0, weight: .medium)
        let shortName = shortInputSourceDisplayName(descriptor.localizedName)
        let nameTextW = measuredTextWidth(shortName, font: nameFont)
        let pillW = max(28, badgeTextW + 14)
        return min(216, max(112, 8 + pillW + 8 + nameTextW + 14))
    }
}
