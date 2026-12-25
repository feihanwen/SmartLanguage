// Reads visible text from app windows or web pages in the background using Accessibility.
import ApplicationServices
import Foundation
import LangFlowCore

private struct SendableAXBox: @unchecked Sendable {
    let element: AXUIElement?
}

/// Extracts visible UI / webpage text via bounded Accessibility traversal on a background utility queue
/// so first-open language detection for `.rememberLast` contexts never blocks the main thread or CGEventTap.
public final class UIContentExtractor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.langflow.ui-extract", qos: .utility)

    private static let browserTextRoles: Set<String> = [
        "AXStaticText",
        "AXHeading",
        "AXLink",
        "AXTextArea",
        "AXButton",
        "AXCell"
    ]

    private static let appTextRoles: Set<String> = [
        "AXStaticText",
        "AXHeading",
        "AXTextArea",
        "AXTextField",
        "AXCell",
        "AXLink",
        "AXButton"
    ]

    private static let webAreaSearchSkipRoles: Set<String> = [
        "AXTabGroup",
        "AXToolbar",
        "AXMenuBar",
        "AXMenu",
        "AXTitleBar",
        "AXSheet",
        "AXPopUpButton",
        "AXButton",
        "AXImage",
        "AXStaticText"
    ]

    private static let browserSkipSubtreeRoles: Set<String> = [
        "AXMenuBar",
        "AXMenu",
        "AXToolbar",
        "AXTabGroup",
        "AXScrollBar",
        "AXImage",
        "AXSplitter"
    ]

    private static let appSkipSubtreeRoles: Set<String> = [
        "AXMenuBar",
        "AXMenu",
        "AXTitleBar",
        "AXToolbar",
        "AXScrollBar",
        "AXImage",
        "AXSplitter"
    ]

    public init() {}

    /// Extracts a bounded sample of visible text from the active webpage (`AXWebArea`) or app window.
    /// Returns an empty string when the page/window has no readable text (never guesses from app name or URL).
    @MainActor
    public func extractVisibleText(
        pid: pid_t,
        isBrowser: Bool,
        focusedElement: AXUIElement? = nil
    ) async -> String {
        guard AXIsProcessTrusted() else { return "" }
        let focusedBox = SendableAXBox(element: focusedElement)
        return await withCheckedContinuation { continuation in
            queue.async {
                let sample = Self.extractSynchronously(
                    pid: pid,
                    isBrowser: isBrowser,
                    focusedElement: focusedBox.element
                )
                continuation.resume(returning: sample)
            }
        }
    }

    private static func extractSynchronously(
        pid: pid_t,
        isBrowser: Bool,
        focusedElement: AXUIElement?
    ) -> String {
        let deadline = CFAbsoluteTimeGetCurrent() + 0.12
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.10)

        // Ensure DOM / accessibility trees are materialized for Chromium, Electron, and Safari
        _ = AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
        if isBrowser {
            _ = AXUIElementSetAttributeValue(
                appElement,
                "AXEnhancedUserInterface" as CFString,
                kCFBooleanTrue
            )
        }

        let root: AXUIElement
        if isBrowser {
            if let focusedWebArea = findWebAreaUpward(from: focusedElement)
                ?? findWebAreaUpward(from: copyAXElement(from: appElement, attribute: kAXFocusedUIElementAttribute as String)) {
                root = focusedWebArea
            } else if let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
                ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String),
                      let webArea = findWebAreaInWindow(window, deadline: deadline) {
                root = webArea
            } else {
                return ""
            }
        } else {
            guard let window = copyAXElement(from: appElement, attribute: kAXFocusedWindowAttribute as String)
                ?? copyAXElement(from: appElement, attribute: kAXMainWindowAttribute as String) else {
                return ""
            }
            root = window
        }

        var collected: [String] = []
        var seenShortTokens = Set<String>()
        var totalChars = 0

        let maxNodes = isBrowser ? 300 : 140
        let maxDepth = isBrowser ? 16 : 10
        let maxChars = 1500
        let textRoles = isBrowser ? browserTextRoles : appTextRoles
        let skipRoles = isBrowser ? browserSkipSubtreeRoles : appSkipSubtreeRoles

        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        var visited = 0

        while head < queue.count && visited < maxNodes && totalChars < maxChars {
            if visited & 0x0F == 0, CFAbsoluteTimeGetCurrent() >= deadline {
                break
            }
            let (node, depth) = queue[head]
            head += 1
            visited += 1

            let role = stringAttribute(node, key: kAXRoleAttribute as String)

            if depth > 0, let role, skipRoles.contains(role) {
                continue
            }

            if let role, textRoles.contains(role) {
                let subrole = stringAttribute(node, key: kAXSubroleAttribute as String)
                if subrole != "AXSecureTextField" {
                    if let raw = extractNodeText(node, role: role) {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.count >= 2 {
                            let dedupKey = trimmed.count <= 24 ? trimmed.lowercased() : nil
                            if dedupKey == nil || seenShortTokens.insert(dedupKey!).inserted {
                                collected.append(trimmed)
                                totalChars += trimmed.count
                            }
                        }
                    }
                }
            }

            guard depth < maxDepth else { continue }
            if role == "AXStaticText" || role == "AXImage" {
                continue
            }
            if let children = copyChildren(of: node) {
                let cap = min(children.count, 40)
                for idx in 0..<cap {
                    queue.append((children[idx], depth + 1))
                }
            }
        }

        return collected.joined(separator: "\n")
    }

    private static func extractNodeText(_ node: AXUIElement, role: String) -> String? {
        if role == "AXButton" || role == "AXLink" {
            return stringAttribute(node, key: kAXTitleAttribute as String)
                ?? stringAttribute(node, key: kAXDescriptionAttribute as String)
                ?? stringAttribute(node, key: kAXValueAttribute as String)
        }
        return stringAttribute(node, key: kAXValueAttribute as String)
            ?? stringAttribute(node, key: kAXTitleAttribute as String)
    }

    /// Walks UP `kAXParentAttribute` from a focused element to locate its enclosing `AXWebArea` in O(depth).
    private static func findWebAreaUpward(from start: AXUIElement?) -> AXUIElement? {
        var current = start
        for _ in 0..<24 {
            guard let node = current else { break }
            if stringAttribute(node, key: kAXRoleAttribute as String) == "AXWebArea" {
                return node
            }
            current = copyAXElement(from: node, attribute: kAXParentAttribute as String)
        }
        return nil
    }

    /// Searches downward from a browser window skipping tab strips, toolbars, and menu chrome
    /// so Chrome/Arc/Edge/Safari `AXWebArea` is reliably located even with many open tabs.
    private static func findWebAreaInWindow(_ window: AXUIElement, deadline: CFAbsoluteTime) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        var visited = 0
        let maxNodes = 200
        let maxDepth = 12

        while head < queue.count && visited < maxNodes {
            if visited & 0x0F == 0, CFAbsoluteTimeGetCurrent() >= deadline {
                break
            }
            let (node, depth) = queue[head]
            head += 1
            visited += 1

            let role = stringAttribute(node, key: kAXRoleAttribute as String)
            if role == "AXWebArea" {
                return node
            }
            guard depth < maxDepth else { continue }
            if let role, webAreaSearchSkipRoles.contains(role) {
                continue
            }
            if let children = copyChildren(of: node) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private static func stringAttribute(_ element: AXUIElement, key: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success,
              let string = value as? String else {
            return nil
        }
        return string
    }

    private static func copyAXElement(from element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func copyChildren(of element: AXUIElement) -> [AXUIElement]? {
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
}
