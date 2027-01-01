import AppKit
import CoreGraphics
import Foundation
import LangFlowCore

private final class FloatingIndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FloatingIndicatorPillView: NSView {
    private let dotView = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private let badgeFont = NSFont.systemFont(ofSize: 11.0, weight: .bold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7.0
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
        layer?.borderWidth = 0.8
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
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func preferredSize(for badge: String) -> NSSize {
        NSSize(width: max(46, 31 + ceil((badge as NSString).size(withAttributes: [.font: badgeFont]).width)), height: 24)
    }

    func configure(badge: String, accentHex: String) {
        let color = NSColor.fromNotchHex(accentHex)
        layer?.borderColor = color.withAlphaComponent(0.55).cgColor
        dotView.layer?.backgroundColor = color.cgColor
        badgeLabel.font = badgeFont
        badgeLabel.stringValue = badge
        let h = bounds.height
        dotView.frame = CGRect(x: 9, y: (h - 6) / 2, width: 6, height: 6)
        let textH = ceil(badgeFont.ascender - badgeFont.descender + 1)
        badgeLabel.frame = CGRect(x: 20, y: (h - textH) / 2 + 0.3, width: max(12, bounds.width - 28), height: textH)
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

    public func update(descriptor: InputSourceDescriptor?, settings: FloatingIndicatorSettings, customColors: [String: String]) {
        lastSettings = settings
        lastCustomColors = customColors
        if let descriptor { lastDescriptor = descriptor }
        guard settings.isEnabled, let active = descriptor ?? lastDescriptor else { hide(); return }
        guard let screen = ActiveScreenResolver.resolveActiveScreen(fallbackToMouseLocation: false) else { return }

        let (panel, view) = ensurePanel()
        let size = view.preferredSize(for: active.shortBadge)
        let v = screen.visibleFrame
        let origin: CGPoint = switch settings.corner {
        case .topRight: CGPoint(x: v.maxX - size.width - 12, y: v.maxY - size.height - 8)
        case .topLeft: CGPoint(x: v.minX + 12, y: v.maxY - size.height - 8)
        case .bottomRight: CGPoint(x: v.maxX - size.width - 12, y: v.minY + 12)
        case .bottomLeft: CGPoint(x: v.minX + 12, y: v.minY + 12)
        }
        let targetFrame = CGRect(origin: origin, size: size)
        if panel.frame != targetFrame { panel.setFrame(targetFrame, display: true) }
        view.frame = CGRect(origin: .zero, size: size)
        view.configure(badge: active.shortBadge, accentHex: NotchColorPalette.resolvedHex(for: active, customColors: customColors))
        panel.level = Self.indicatorLevel
        panel.alphaValue = CGFloat(min(1.0, max(0.4, settings.opacity)))
        panel.orderFrontRegardless()
    }

    public func hide() { panel?.orderOut(nil) }

    public func handleScreenOrWakeChange() {
        guard let settings = lastSettings, settings.isEnabled else { hide(); return }
        update(descriptor: lastDescriptor, settings: settings, customColors: lastCustomColors)
    }

    private func ensurePanel() -> (FloatingIndicatorPanel, FloatingIndicatorPillView) {
        if let panel, let pillView { return (panel, pillView) }
        let p = FloatingIndicatorPanel(contentRect: CGRect(x: 0, y: 0, width: 48, height: 24), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = Self.indicatorLevel
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let v = FloatingIndicatorPillView(frame: CGRect(x: 0, y: 0, width: 48, height: 24))
        p.contentView = v
        panel = p
        pillView = v
        return (p, v)
    }
}
