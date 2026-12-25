// Draws and animates the language indicator HUD around the MacBook notch or top bar.
import AppKit
import CoreGraphics
import Foundation
import LangFlowCore
import os
import QuartzCore

/// Borderless overlay panel that stays above other windows without taking keyboard focus.
final class NotchOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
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

    @MainActor
    static func resolveActiveScreen() -> NSScreen? {
        ActiveScreenResolver.resolveActiveScreen(fallbackToMouseLocation: true)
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

        let needsRefresh: Bool
        if let cached = cachedOverlayAnchor, cached.screenFrame == frame {
            effectiveMinX = min(effectiveMinX, cached.minX)
            effectiveMaxX = max(effectiveMaxX, cached.maxX)
            needsRefresh = (now - cached.timestamp) >= cacheTTL
        } else {
            needsRefresh = true
        }
        if needsRefresh {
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
