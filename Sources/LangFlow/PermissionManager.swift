// Checks, monitors in real time, and requests macOS Accessibility permissions and lists installed browsers.
import AppKit
import ApplicationServices
import Foundation
import LangFlowCore

@MainActor
public final class PermissionManager: ObservableObject {
    @Published public private(set) var isAccessibilityGranted: Bool = false

    /// Invoked whenever Accessibility trust transitions between granted and revoked.
    public var onPermissionChanged: ((Bool) -> Void)?

    nonisolated(unsafe) private var distributedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var pollTask: Task<Void, Never>?
    nonisolated(unsafe) private var delayedRefreshTask: Task<Void, Never>?

    public init() {
        isAccessibilityGranted = AccessibilityTrust.isFullyTrusted()
        startMonitoring()
    }

    deinit {
        if let observer = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        pollTask?.cancel()
        delayedRefreshTask?.cancel()
    }

    private func startMonitoring() {
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshStatus()
                // TCC state may settle shortly after the distributed notification fires
                self.delayedRefreshTask?.cancel()
                self.delayedRefreshTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard let self, !Task.isCancelled else { return }
                    self.refreshStatus()
                }
            }
        }

        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                self.refreshStatus()
            }
        }
    }

    public func refreshStatus() {
        let granted = AccessibilityTrust.isFullyTrusted()
        if granted != isAccessibilityGranted {
            isAccessibilityGranted = granted
            onPermissionChanged?(granted)
        }
    }

    public func requestAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options) && CGPreflightPostEventAccess()
        if trusted != isAccessibilityGranted {
            isAccessibilityGranted = trusted
            onPermissionChanged?(trusted)
        }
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
