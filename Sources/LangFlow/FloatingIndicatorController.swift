// Shows a small floating language badge in a chosen corner of the screen.
import AppKit
import CoreGraphics
import Foundation
import LangFlowCore

/// Non-focusable floating window so it never steals focus from the active app.
private final class FloatingIndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FloatingIndicatorPillView: NSView {
    private let dotView = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private let pillHeight: CGFloat = 24

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7.0
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
        layer?.borderWidth = 0.8
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.0
        addSubview(dotView)

        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badgeLabel.lineBreakMode = .byClipping
        badgeLabel.maximumNumberOfLines = 1
        addSubview(badgeLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func preferredSize(for badge: String) -> NSSize {
        let font = NSFont.systemFont(ofSize: 11.0, weight: .bold)
        let textW = ceil((badge as NSString).size(withAttributes: [.font: font]).width)
        let width = max(46, 9 + 6 + 6 + textW + 10)
        return NSSize(width: width, height: pillHeight)
    }

    func configure(badge: String, accentHex: String) {
        let color: NSColor
        if let c = NotchColorPalette.rgbComponents(fromHex: accentHex) {
            color = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1.0)
        } else {
            color = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
        }

        layer?.borderColor = color.withAlphaComponent(0.55).cgColor
        dotView.layer?.backgroundColor = color.cgColor

        let font = NSFont.systemFont(ofSize: 11.0, weight: .bold)
        badgeLabel.font = font
        badgeLabel.stringValue = badge

        let h = bounds.height
        let dotSize: CGFloat = 6.0
        dotView.frame = CGRect(x: 9, y: (h - dotSize) / 2, width: dotSize, height: dotSize)

        let textX = 9 + dotSize + 5
        let textH = ceil(font.ascender - font.descender + 1)
        let availW = max(12, bounds.width - textX - 8)
        badgeLabel.frame = CGRect(x: textX, y: (h - textH) / 2 + 0.3, width: availW, height: textH)
    }
}

@MainActor
public final class FloatingIndicatorController {
    private var panel: FloatingIndicatorPanel?
    private var pillView: FloatingIndicatorPillView?
    private var lastDescriptor: InputSourceDescriptor?
    private var lastSettings: FloatingIndicatorSettings?
    private var lastCustomColors: [String: String] = [:]
    private static let indicatorLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)

    public init() {}

    public func update(
        descriptor: InputSourceDescriptor?,
        settings: FloatingIndicatorSettings,
        customColors: [String: String]
    ) {
        lastSettings = settings
        lastCustomColors = customColors
        if let descriptor {
            lastDescriptor = descriptor
        }

        guard settings.isEnabled, let activeDescriptor = descriptor ?? lastDescriptor else {
            hide()
            return
        }

        guard let screen = resolveScreen() else { return }
        let (panel, view) = ensurePanel()

        let size = view.preferredSize(for: activeDescriptor.shortBadge)
        let visible = screen.visibleFrame
        let origin: CGPoint
        switch settings.corner {
        case .topRight:
            origin = CGPoint(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 8)
        case .topLeft:
            origin = CGPoint(x: visible.minX + 12, y: visible.maxY - size.height - 8)
        case .bottomRight:
            origin = CGPoint(x: visible.maxX - size.width - 12, y: visible.minY + 12)
        case .bottomLeft:
            origin = CGPoint(x: visible.minX + 12, y: visible.minY + 12)
        }

        let targetFrame = CGRect(origin: origin, size: size)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
        }
        view.frame = CGRect(origin: .zero, size: size)

        let hex = NotchColorPalette.resolvedHex(for: activeDescriptor, customColors: customColors)
        view.configure(badge: activeDescriptor.shortBadge, accentHex: hex)

        panel.level = Self.indicatorLevel
        panel.alphaValue = CGFloat(min(1.0, max(0.4, settings.opacity)))
        panel.orderFrontRegardless()
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    public func handleScreenOrWakeChange() {
        guard let settings = lastSettings, settings.isEnabled else {
            hide()
            return
        }
        update(descriptor: lastDescriptor, settings: settings, customColors: lastCustomColors)
    }

    private func resolveScreen() -> NSScreen? {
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
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func ensurePanel() -> (FloatingIndicatorPanel, FloatingIndicatorPillView) {
        if let panel, let pillView {
            return (panel, pillView)
        }
        let newPanel = FloatingIndicatorPanel(
            contentRect: CGRect(x: 0, y: 0, width: 48, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.level = Self.indicatorLevel
        newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let newView = FloatingIndicatorPillView(frame: CGRect(x: 0, y: 0, width: 48, height: 24))
        newPanel.contentView = newView

        self.panel = newPanel
        self.pillView = newView
        return (newPanel, newView)
    }
}
