import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import QuartzCore

final class NotchOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

struct NotchAnchorGeometry {
    let screenFrame: CGRect
    let hasHardwareNotch: Bool
    let anchorMinX: CGFloat
    let anchorMaxX: CGFloat
    let height: CGFloat
    let maxLeftSpace: CGFloat
    let maxRightSpace: CGFloat
}

func measuredTextWidth(_ text: String, font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
}

func withoutImplicitAnimations(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

enum NotchGeometryResolver {
    private static let ignoredOwnerNames: Set<String> = [
        "Window Server", "Control Center", "控制中心", "SystemUIServer",
        "Dock", "程序坞", "Finder", "访达", "Notification Center", "通知中心",
        "Spotlight", "聚焦", "TextInputMenuAgent", "CursorUIViewService", "SmartLanguage"
    ]
    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.dock",
        "com.apple.finder", "com.apple.Spotlight", "com.apple.notificationcenterui",
        "com.apple.TextInputMenuAgent", "com.apple.CursorUIViewService", "com.apple.WindowManager"
    ]
    private struct CachedAnchor { let screenFrame: CGRect; let minX: CGFloat; let maxX: CGFloat; let timestamp: TimeInterval }
    @MainActor private static var cachedOverlayAnchor: CachedAnchor?
    @MainActor private static var isRefreshingOverlay = false
    private static let cacheTTL: TimeInterval = 4.0
    private static let scanQueue = DispatchQueue(label: "com.langflow.notch.scan", qos: .utility)

    @MainActor static func invalidateCache() { cachedOverlayAnchor = nil; isRefreshingOverlay = false }
    @MainActor static func resolveActiveScreen() -> NSScreen? { ActiveScreenResolver.resolveActiveScreen(fallbackToMouseLocation: true) }

    @MainActor
    static func resolveAnchor(for screen: NSScreen) -> NotchAnchorGeometry {
        let frame = screen.frame
        let topInset = screen.safeAreaInsets.top
        guard topInset > 0, let auxLeft = screen.auxiliaryTopLeftArea, let auxRight = screen.auxiliaryTopRightArea, auxRight.minX > auxLeft.maxX else {
            return NotchAnchorGeometry(screenFrame: frame, hasHardwareNotch: false, anchorMinX: frame.midX, anchorMaxX: frame.midX, height: 28, maxLeftSpace: max(120, frame.width * 0.4), maxRightSpace: max(120, frame.width * 0.4))
        }

        var effMinX = auxLeft.maxX
        var effMaxX = auxRight.minX
        let now = ProcessInfo.processInfo.systemUptime
        let needsRefresh: Bool
        if let cached = cachedOverlayAnchor, cached.screenFrame == frame {
            effMinX = min(effMinX, cached.minX)
            effMaxX = max(effMaxX, cached.maxX)
            needsRefresh = (now - cached.timestamp) >= cacheTTL
        } else {
            needsRefresh = true
        }
        if needsRefresh {
            refreshOverlayAnchorAsync(screenFrame: frame, topInset: topInset, baseMinX: auxLeft.maxX, baseMaxX: auxRight.minX)
        }
        let clamped = NotchAnchorClamper.clampOverlayExpansion(screenMinX: frame.minX, screenMaxX: frame.maxX, baseMinX: auxLeft.maxX, baseMaxX: auxRight.minX, candidateMinX: effMinX, candidateMaxX: effMaxX)
        return NotchAnchorGeometry(screenFrame: frame, hasHardwareNotch: true, anchorMinX: clamped.minX, anchorMaxX: clamped.maxX, height: topInset, maxLeftSpace: max(0, clamped.minX - (frame.minX + 12)), maxRightSpace: max(0, (frame.maxX - 12) - clamped.maxX))
    }

    @MainActor
    private static func refreshOverlayAnchorAsync(screenFrame frame: CGRect, topInset: CGFloat, baseMinX: CGFloat, baseMaxX: CGFloat) {
        guard !isRefreshingOverlay else { return }
        isRefreshingOverlay = true
        let ignored = ignoredOwnerNames
        let ignoredBundles = ignoredBundleIDs
        scanQueue.async {
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            let selfPID = ProcessInfo.processInfo.processIdentifier
            let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
            var minX = baseMinX
            var maxX = baseMaxX

            if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
                let scanMinX = minX - 180
                let scanMaxX = maxX + 180
                let notchBottom = frame.maxY - topInset
                for info in list {
                    guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID != selfPID else { continue }
                    if let name = info[kCGWindowOwnerName as String] as? String, ignored.contains(name) { continue }
                    if let bundleID = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier, ignoredBundles.contains(bundleID) { continue }
                    guard ((info[kCGWindowLayer as String] as? Int) ?? 0) >= statusLevel else { continue }
                    if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
                    guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                          let q = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                          q.width > 12, q.height > 12, q.width < frame.width * 0.7 else { continue }
                    let cocoa = CGRect(x: q.minX, y: primaryHeight - q.maxY, width: q.width, height: q.height)
                    guard cocoa.maxY >= frame.maxY - 6, cocoa.minY <= frame.maxY, cocoa.minY >= notchBottom - 260,
                          cocoa.maxX >= scanMinX, cocoa.minX <= scanMaxX else { continue }
                    if cocoa.minX < maxX && cocoa.maxX > minX {
                        minX = min(minX, cocoa.minX)
                        maxX = max(maxX, cocoa.maxX)
                    }
                }
            }
            let rMin = minX
            let rMax = maxX
            Task { @MainActor in
                cachedOverlayAnchor = CachedAnchor(screenFrame: frame, minX: rMin, maxX: rMax, timestamp: ProcessInfo.processInfo.systemUptime)
                isRefreshingOverlay = false
            }
        }
    }
}
