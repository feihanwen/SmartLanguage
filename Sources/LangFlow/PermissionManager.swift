import AppKit
import ApplicationServices
import Foundation
import LangFlowCore

@MainActor
public final class PermissionManager: ObservableObject {
    @Published public private(set) var isAccessibilityGranted: Bool = false

    public init() {
        refreshStatus()
    }

    public func refreshStatus() {
        isAccessibilityGranted = AXIsProcessTrusted()
    }

    public func requestAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        isAccessibilityGranted = trusted
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    public func installedSupportedBrowsers() -> [SupportedBrowser] {
        SupportedBrowser.all.filter { browser in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleIdentifier) != nil
        }
    }
}
