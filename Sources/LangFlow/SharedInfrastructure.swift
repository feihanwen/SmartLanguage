// Shared internal helpers for Accessibility, Automation, caches, screen resolution, and frosted windows.
import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import SwiftUI

struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

enum AccessibilityTrust {
    /// Returns true only when BOTH Accessibility API trust and PostEvent (CGEventTap) access are granted.
    /// Catches stale ad-hoc code-signature (cdhash mismatch) states where `AXIsProcessTrusted()` still
    /// reports true even though `tccd` denies `kTCCServicePostEvent`.
    static func isFullyTrusted() -> Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }
}

enum AXElementHelper {
    static func copyElement(
        from element: AXUIElement,
        attribute: String,
        timeout: Float? = nil
    ) -> AXUIElement? {
        if let timeout {
            AXUIElementSetMessagingTimeout(element, timeout)
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func copyChildren(
        of element: AXUIElement,
        timeout: Float? = nil
    ) -> [AXUIElement]? {
        if let timeout {
            AXUIElementSetMessagingTimeout(element, timeout)
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? NSArray else {
            return nil
        }
        return array.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(ref, to: AXUIElement.self)
        }
    }

    static func focusedOrMainWindow(
        of appElement: AXUIElement,
        timeout: Float? = nil
    ) -> AXUIElement? {
        copyElement(from: appElement, attribute: kAXFocusedWindowAttribute as String, timeout: timeout)
            ?? copyElement(from: appElement, attribute: kAXMainWindowAttribute as String, timeout: timeout)
    }

    static func stringAttribute(_ element: AXUIElement, key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value else {
            return nil
        }
        return value as? String
    }

    static func enableAccessibilityTree(
        on appElement: AXUIElement,
        timeout: Float? = nil,
        enableEnhanced: Bool
    ) {
        if let timeout {
            AXUIElementSetMessagingTimeout(appElement, timeout)
        }
        _ = AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
        if enableEnhanced {
            _ = AXUIElementSetAttributeValue(
                appElement,
                "AXEnhancedUserInterface" as CFString,
                kCFBooleanTrue
            )
        }
    }
}

final class AppleScriptRunner: @unchecked Sendable {
    private let queue: DispatchQueue
    private let errorDomain: String
    private var compiledScripts: [String: NSAppleScript] = [:]

    init(queueLabel: String, qos: DispatchQoS, errorDomain: String) {
        self.queue = DispatchQueue(label: queueLabel, qos: qos)
        self.errorDomain = errorDomain
    }

    func runCachedDescriptor(key: String, source: String) async -> Result<NSAppleEventDescriptor, Error> {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .failure(NSError(
                        domain: "LangFlow.AppleScript",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Script runner released"]
                    )))
                    return
                }

                let script: NSAppleScript
                if let cached = self.compiledScripts[key] {
                    script = cached
                } else {
                    guard let created = NSAppleScript(source: source) else {
                        continuation.resume(returning: .failure(self.makeError(code: -1, message: "Failed to create AppleScript")))
                        return
                    }
                    var compileError: NSDictionary?
                    guard created.compileAndReturnError(&compileError) else {
                        continuation.resume(returning: .failure(self.makeError(from: compileError, fallback: "Compile failed")))
                        return
                    }
                    self.compiledScripts[key] = created
                    script = created
                }

                continuation.resume(returning: self.execute(script))
            }
        }
    }

    func runCachedString(key: String, source: String) async -> Result<String, Error> {
        await runCachedDescriptor(key: key, source: source).map { $0.stringValue ?? "" }
    }

    func runUncachedString(source: String) async -> Result<String, Error> {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .failure(NSError(
                        domain: "LangFlow.AppleScript",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Script runner released"]
                    )))
                    return
                }
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: .failure(self.makeError(code: -1, message: "Failed to create script")))
                    return
                }
                continuation.resume(returning: self.execute(script).map { $0.stringValue ?? "" })
            }
        }
    }

    private func execute(_ script: NSAppleScript) -> Result<NSAppleEventDescriptor, Error> {
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            return .failure(makeError(from: errorInfo, fallback: "AppleScript error"))
        }
        return .success(result)
    }

    private func makeError(from info: NSDictionary?, fallback: String) -> NSError {
        let message = (info?[NSAppleScript.errorMessage] as? String) ?? fallback
        let code = (info?[NSAppleScript.errorNumber] as? Int) ?? -1
        return makeError(code: code, message: message)
    }

    private func makeError(code: Int, message: String) -> NSError {
        NSError(domain: errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

enum AutomationPermissionChecker {
    /// Silently checks Automation permission without ever displaying a prompt to the user.
    static func isAuthorizedSilently(bundleID: String) -> Bool {
        var target = AEAddressDesc()
        let createStatus = bundleID.withCString { cStr -> OSErr in
            AECreateDesc(typeApplicationBundleID, cStr, strlen(cStr), &target)
        }
        guard createStatus == noErr else { return false }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) == noErr
    }
}

@MainActor
enum ActiveScreenResolver {
    static func resolveActiveScreen(fallbackToMouseLocation: Bool = false) -> NSScreen? {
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
        if fallbackToMouseLocation {
            let mouseLocation = NSEvent.mouseLocation
            if let screenUnderMouse = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
                return screenUnderMouse
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}

extension NSColor {
    static func fromNotchHex(_ hex: String) -> NSColor {
        if let c = NotchColorPalette.rgbComponents(fromHex: hex) {
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    }
}

@MainActor
func makeFrostedWindow<Content: View>(
    rootView: Content,
    title: String,
    styleMask: NSWindow.StyleMask,
    contentSize: NSSize,
    minSize: NSSize,
    delegate: NSWindowDelegate
) -> NSWindow {
    let win = NSWindow(contentViewController: NSHostingController(rootView: rootView))
    win.title = title
    win.styleMask = styleMask
    win.titlebarAppearsTransparent = true
    win.titleVisibility = .hidden
    win.isMovableByWindowBackground = true
    win.isOpaque = false
    win.backgroundColor = .clear
    win.setContentSize(contentSize)
    win.contentMinSize = minSize
    win.isReleasedWhenClosed = false
    win.center()
    win.delegate = delegate
    return win
}
