import ApplicationServices
import Foundation
import LangFlowCore

public final class UIContentExtractor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.langflow.ui-extract", qos: .utility)

    private static let browserTextRoles: Set<String> = ["AXStaticText", "AXHeading", "AXLink", "AXTextArea", "AXButton", "AXCell"]
    private static let appTextRoles: Set<String> = ["AXStaticText", "AXHeading", "AXTextArea", "AXTextField", "AXCell", "AXLink", "AXButton"]
    private static let webAreaSkipRoles: Set<String> = ["AXTabGroup", "AXToolbar", "AXMenuBar", "AXMenu", "AXTitleBar", "AXSheet", "AXPopUpButton", "AXButton", "AXImage", "AXStaticText"]
    private static let browserSkipRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXToolbar", "AXTabGroup", "AXScrollBar", "AXImage", "AXSplitter"]
    private static let appSkipRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXTitleBar", "AXToolbar", "AXScrollBar", "AXImage", "AXSplitter"]

    public init() {}

    @MainActor
    public func extractVisibleText(pid: pid_t, isBrowser: Bool, focusedElement: AXUIElement? = nil) async -> String {
        guard AccessibilityTrust.isFullyTrusted() else { return "" }
        let focusedBox = UncheckedSendableBox(value: focusedElement)
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.extractSync(pid: pid, isBrowser: isBrowser, focusedElement: focusedBox.value))
            }
        }
    }

    private static func extractSync(pid: pid_t, isBrowser: Bool, focusedElement: AXUIElement?) -> String {
        let deadline = CFAbsoluteTimeGetCurrent() + 0.12
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.10)
        AXElementHelper.enableAccessibilityTree(on: appEl, enableEnhanced: isBrowser)

        let root: AXUIElement
        if isBrowser {
            if let area = findWebAreaUpward(from: focusedElement)
                ?? findWebAreaUpward(from: AXElementHelper.copyElement(from: appEl, attribute: kAXFocusedUIElementAttribute as String)) {
                root = area
            } else if let win = AXElementHelper.focusedOrMainWindow(of: appEl),
                      let area = AXTreeWalker.findWebArea(in: win, maxNodes: 200, maxDepth: 12, deadline: deadline, skipRoles: webAreaSkipRoles) {
                root = area
            } else {
                return ""
            }
        } else {
            guard let win = AXElementHelper.focusedOrMainWindow(of: appEl) else { return "" }
            root = win
        }

        let maxNodes = isBrowser ? 300 : 140
        let maxDepth = isBrowser ? 16 : 10
        let textRoles = isBrowser ? browserTextRoles : appTextRoles
        let skipRoles = isBrowser ? browserSkipRoles : appSkipRoles

        var collected: [String] = []
        var seenShort = Set<String>()
        var totalChars = 0
        var bfs: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        var visited = 0

        while head < bfs.count && visited < maxNodes && totalChars < 1500 {
            if visited & 0x0F == 0, CFAbsoluteTimeGetCurrent() >= deadline { break }
            let (node, depth) = bfs[head]
            head += 1
            visited += 1
            let role = AXElementHelper.stringAttribute(node, key: kAXRoleAttribute as String)
            if depth > 0, let role, skipRoles.contains(role) { continue }

            if let role, textRoles.contains(role),
               AXElementHelper.stringAttribute(node, key: kAXSubroleAttribute as String) != "AXSecureTextField" {
                let raw = (role == "AXButton" || role == "AXLink")
                    ? (AXElementHelper.stringAttribute(node, key: kAXTitleAttribute as String)
                        ?? AXElementHelper.stringAttribute(node, key: kAXDescriptionAttribute as String)
                        ?? AXElementHelper.stringAttribute(node, key: kAXValueAttribute as String))
                    : (AXElementHelper.stringAttribute(node, key: kAXValueAttribute as String)
                        ?? AXElementHelper.stringAttribute(node, key: kAXTitleAttribute as String))
                if let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), trimmed.count >= 2,
                   trimmed.count > 24 || seenShort.insert(trimmed.lowercased()).inserted {
                    collected.append(trimmed)
                    totalChars += trimmed.count
                }
            }
            guard depth < maxDepth, role != "AXStaticText", role != "AXImage" else { continue }
            if let children = AXElementHelper.copyChildren(of: node) {
                for child in children.prefix(40) { bfs.append((child, depth + 1)) }
            }
        }
        return collected.joined(separator: "\n")
    }

    private static func findWebAreaUpward(from start: AXUIElement?) -> AXUIElement? {
        var current = start
        for _ in 0..<24 {
            guard let node = current else { break }
            if AXElementHelper.stringAttribute(node, key: kAXRoleAttribute as String) == "AXWebArea" { return node }
            current = AXElementHelper.copyElement(from: node, attribute: kAXParentAttribute as String)
        }
        return nil
    }
}
