import AppKit
import ApplicationServices
import Carbon
import Foundation
import LangFlowCore
import os
import SwiftUI

struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

enum RuntimeIsolation {
    static let isIsolatedVerification: Bool = {
        ProcessInfo.processInfo.environment["SMARTLANGUAGE_VERIFY_ISOLATED"] == "1"
    }()
}

final class TaskBag: Sendable {
    private let tasks = OSAllocatedUnfairLock<[String: Task<Void, Never>]>(initialState: [:])

    deinit {
        cancelAll()
    }

    func set(_ task: Task<Void, Never>, forKey key: String) {
        let previous = tasks.withLock { map -> Task<Void, Never>? in
            let prev = map[key]
            map[key] = task
            return prev
        }
        previous?.cancel()
    }

    func cancel(forKey key: String) {
        let removed = tasks.withLock { $0.removeValue(forKey: key) }
        removed?.cancel()
    }

    func cancelAll() {
        let all = tasks.withLock { map -> [Task<Void, Never>] in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for task in all { task.cancel() }
    }

    func contains(_ key: String) -> Bool {
        tasks.withLock { $0[key] != nil }
    }
}

final class ObserverBag: Sendable {
    private struct Storage: @unchecked Sendable {
        var workspace: [NSObjectProtocol] = []
        var app: [NSObjectProtocol] = []
        var distributed: [NSObjectProtocol] = []
        var eventMonitors: [Any] = []
    }

    private let storage = OSAllocatedUnfairLock(initialState: Storage())

    deinit {
        removeAll()
    }

    func addWorkspace(_ observer: NSObjectProtocol) {
        let box = UncheckedSendableBox(value: observer)
        storage.withLock { $0.workspace.append(box.value) }
    }

    func addApp(_ observer: NSObjectProtocol) {
        let box = UncheckedSendableBox(value: observer)
        storage.withLock { $0.app.append(box.value) }
    }

    func addDistributed(_ observer: NSObjectProtocol) {
        let box = UncheckedSendableBox(value: observer)
        storage.withLock { $0.distributed.append(box.value) }
    }

    func addEventMonitor(_ monitor: Any) {
        let box = UncheckedSendableBox(value: monitor)
        storage.withLock { $0.eventMonitors.append(box.value) }
    }

    func removeDistributed() {
        let list = storage.withLock { s -> UncheckedSendableBox<[NSObjectProtocol]> in
            let items = s.distributed
            s.distributed.removeAll()
            return UncheckedSendableBox(value: items)
        }.value
        let dnc = DistributedNotificationCenter.default()
        for item in list { dnc.removeObserver(item) }
    }

    func removeEventMonitors() {
        let list = storage.withLock { s -> UncheckedSendableBox<[Any]> in
            let items = s.eventMonitors
            s.eventMonitors.removeAll()
            return UncheckedSendableBox(value: items)
        }.value
        for item in list { NSEvent.removeMonitor(item) }
    }

    func removeAll() {
        let snapshot = storage.withLock { s -> Storage in
            let copy = s
            s = Storage()
            return copy
        }
        let wsNC = NSWorkspace.shared.notificationCenter
        for item in snapshot.workspace { wsNC.removeObserver(item) }
        for item in snapshot.app { NotificationCenter.default.removeObserver(item) }
        let dnc = DistributedNotificationCenter.default()
        for item in snapshot.distributed { dnc.removeObserver(item) }
        for item in snapshot.eventMonitors { NSEvent.removeMonitor(item) }
    }
}

final class AXObserverSession: Sendable {
    private final class CallbackBox: Sendable {
        let handler: @Sendable (String) -> Void
        init(_ handler: @escaping @Sendable (String) -> Void) { self.handler = handler }
    }

    private struct State: @unchecked Sendable {
        var observer: AXObserver?
        var appElement: AXUIElement?
        var windowElement: AXUIElement?
        var appNotifications: [String] = []
        var windowNotifications: [String] = []
        var callbackBox: Unmanaged<CallbackBox>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    deinit {
        detach()
    }

    var isAttached: Bool { state.withLock { $0.observer != nil } }

    var appElement: AXUIElement? { state.withLock { UncheckedSendableBox(value: $0.appElement) }.value }

    func attach(
        pid: pid_t,
        appElement: AXUIElement,
        notifications: [String],
        handler: @escaping @Sendable (String) -> Void
    ) -> AXError {
        detach()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(refcon).takeUnretainedValue()
            box.handler(notification as String)
        }
        let createStatus = AXObserverCreate(pid, callback, &observer)
        guard createStatus == .success, let observer else { return createStatus }

        let retainedBox = Unmanaged.passRetained(CallbackBox(handler))
        let selfPtr = retainedBox.toOpaque()
        var registered: [String] = []
        for name in notifications {
            let status = AXObserverAddNotification(observer, appElement, name as CFString, selfPtr)
            if status == .apiDisabled {
                for added in registered {
                    AXObserverRemoveNotification(observer, appElement, added as CFString)
                }
                retainedBox.release()
                return .apiDisabled
            }
            if status == .success || status == .notificationAlreadyRegistered {
                registered.append(name)
            }
        }
        guard !registered.isEmpty else {
            retainedBox.release()
            return .failure
        }

        let runLoopSource = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)

        let obsBox = UncheckedSendableBox(value: observer)
        let appBox = UncheckedSendableBox(value: appElement)
        let regCopy = registered
        state.withLock { s in
            s.observer = obsBox.value
            s.appElement = appBox.value
            s.appNotifications = regCopy
            s.callbackBox = retainedBox
        }
        return .success
    }

    func bindWindow(_ window: AXUIElement, notifications: [String]) {
        unbindWindow()
        let context = state.withLock { s -> UncheckedSendableBox<(AXObserver, UnsafeMutableRawPointer)>? in
            guard let obs = s.observer, let box = s.callbackBox else { return nil }
            return UncheckedSendableBox(value: (obs, box.toOpaque()))
        }
        guard let context else { return }
        let (observer, refcon) = context.value
        var registered: [String] = []
        for name in notifications {
            let status = AXObserverAddNotification(observer, window, name as CFString, refcon)
            if status == .apiDisabled { break }
            if status == .success || status == .notificationAlreadyRegistered {
                registered.append(name)
            }
        }
        let obsBox = UncheckedSendableBox(value: observer)
        let winBox = UncheckedSendableBox(value: window)
        let regCopy = registered
        state.withLock { s in
            if s.observer === obsBox.value {
                s.windowElement = winBox.value
                s.windowNotifications = regCopy
            }
        }
    }

    func unbindWindow() {
        let snapshot = state.withLock { s -> UncheckedSendableBox<(AXObserver, AXUIElement, [String])>? in
            guard let obs = s.observer, let win = s.windowElement else {
                s.windowElement = nil
                s.windowNotifications.removeAll()
                return nil
            }
            let copy = (obs, win, s.windowNotifications)
            s.windowElement = nil
            s.windowNotifications.removeAll()
            return UncheckedSendableBox(value: copy)
        }
        guard let (observer, window, notes) = snapshot?.value else { return }
        for name in notes {
            AXObserverRemoveNotification(observer, window, name as CFString)
        }
    }

    func detach() {
        let snapshot = state.withLock { s -> State in
            let copy = s
            s = State()
            return copy
        }
        if let observer = snapshot.observer {
            if let win = snapshot.windowElement {
                for name in snapshot.windowNotifications {
                    AXObserverRemoveNotification(observer, win, name as CFString)
                }
            }
            if let app = snapshot.appElement {
                for name in snapshot.appNotifications {
                    AXObserverRemoveNotification(observer, app, name as CFString)
                }
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        snapshot.callbackBox?.release()
    }
}

enum AccessibilityTrust {
    static func isFullyTrusted() -> Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }
}

enum AXElementHelper {
    static func copyElement(from element: AXUIElement, attribute: String, timeout: Float? = nil) -> AXUIElement? {
        if let timeout { AXUIElementSetMessagingTimeout(element, timeout) }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func copyChildren(of element: AXUIElement, timeout: Float? = nil) -> [AXUIElement]? {
        if let timeout { AXUIElementSetMessagingTimeout(element, timeout) }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? NSArray else { return nil }
        return array.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(ref, to: AXUIElement.self)
        }
    }

    static func focusedOrMainWindow(of appElement: AXUIElement, timeout: Float? = nil) -> AXUIElement? {
        copyElement(from: appElement, attribute: kAXFocusedWindowAttribute as String, timeout: timeout)
            ?? copyElement(from: appElement, attribute: kAXMainWindowAttribute as String, timeout: timeout)
    }

    static func stringAttribute(_ element: AXUIElement, key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value else { return nil }
        return value as? String
    }

    static func urlAttribute(_ element: AXUIElement, key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value else { return nil }
        if let url = value as? URL { return url.absoluteString }
        if let nsURL = value as? NSURL { return nsURL.absoluteString }
        return value as? String
    }

    static func boolAttribute(_ element: AXUIElement, key: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
    }

    static func enableAccessibilityTree(on appElement: AXUIElement, timeout: Float? = nil, enableEnhanced: Bool) {
        if let timeout { AXUIElementSetMessagingTimeout(appElement, timeout) }
        _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if enableEnhanced {
            _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}

enum AXTreeWalker {
    static func findWebArea(
        in window: AXUIElement,
        maxNodes: Int,
        maxDepth: Int,
        deadline: CFAbsoluteTime,
        skipRoles: Set<String>,
        timeout: Float? = nil
    ) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        var visited = 0
        while head < queue.count && visited < maxNodes {
            if visited & 0x0F == 0, CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = queue[head]
            head += 1
            visited += 1
            if let timeout { AXUIElementSetMessagingTimeout(node, timeout) }
            let role = AXElementHelper.stringAttribute(node, key: kAXRoleAttribute as String)
            if role == "AXWebArea" { return node }
            guard depth < maxDepth else { continue }
            if let role, skipRoles.contains(role) { continue }
            if let children = AXElementHelper.copyChildren(of: node, timeout: timeout) {
                for child in children { queue.append((child, depth + 1)) }
            }
        }
        return nil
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
                    continuation.resume(returning: .failure(NSError(domain: "LangFlow.AppleScript", code: -2)))
                    return
                }
                let script: NSAppleScript
                if let cached = self.compiledScripts[key] {
                    script = cached
                } else {
                    guard let created = NSAppleScript(source: source) else {
                        continuation.resume(returning: .failure(self.makeError(code: -1, message: "Create failed")))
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
                    continuation.resume(returning: .failure(NSError(domain: "LangFlow.AppleScript", code: -2)))
                    return
                }
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: .failure(self.makeError(code: -1, message: "Create failed")))
                    return
                }
                continuation.resume(returning: self.execute(script).map { $0.stringValue ?? "" })
            }
        }
    }

    private func execute(_ script: NSAppleScript) -> Result<NSAppleEventDescriptor, Error> {
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo { return .failure(makeError(from: errorInfo, fallback: "AppleScript error")) }
        return .success(result)
    }

    private func makeError(from info: NSDictionary?, fallback: String) -> NSError {
        makeError(code: (info?[NSAppleScript.errorNumber] as? Int) ?? -1, message: (info?[NSAppleScript.errorMessage] as? String) ?? fallback)
    }

    private func makeError(code: Int, message: String) -> NSError {
        NSError(domain: errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

enum AutomationPermissionChecker {
    static func isAuthorizedSilently(bundleID: String) -> Bool {
        var target = AEAddressDesc()
        let status = bundleID.withCString { cStr -> OSErr in
            AECreateDesc(typeApplicationBundleID, cStr, strlen(cStr), &target)
        }
        guard status == noErr else { return false }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) == noErr
    }
}

@MainActor
enum ActiveScreenResolver {
    static func resolveActiveScreen(fallbackToMouseLocation: Bool = false) -> NSScreen? {
        let screens = NSScreen.screens
        if screens.count <= 1 { return screens.first }

        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            for info in windowList {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == frontPID,
                      (info[kCGWindowLayer as String] as? Int) == 0 else { continue }
                if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
                guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let quartzRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                      quartzRect.width >= 100, quartzRect.height >= 60 else { continue }
                let cocoaCenter = CGPoint(x: quartzRect.midX, y: primaryHeight - quartzRect.midY)
                if let matched = screens.first(where: { $0.frame.contains(cocoaCenter) }) { return matched }
                break
            }
        }
        if fallbackToMouseLocation {
            let mouse = NSEvent.mouseLocation
            if let screenUnderMouse = screens.first(where: { $0.frame.contains(mouse) }) { return screenUnderMouse }
        }
        return NSScreen.main ?? screens.first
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
