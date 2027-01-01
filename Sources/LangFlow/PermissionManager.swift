import AppKit
import ApplicationServices
import Foundation
import LangFlowCore

@MainActor
public final class PermissionManager: ObservableObject {
    @Published public private(set) var isAccessibilityGranted: Bool = false
    public var onPermissionChanged: ((Bool) -> Void)?

    private let observers = ObserverBag()
    private let tasks = TaskBag()

    public init() {
        isAccessibilityGranted = AccessibilityTrust.isFullyTrusted()
        observers.addDistributed(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshStatus()
                self.tasks.set(Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard let self, !Task.isCancelled else { return }
                    self.refreshStatus()
                }, forKey: "delayedRefresh")
            }
        })
        syncPollingState()
    }

    private func syncPollingState() {
        if isAccessibilityGranted {
            tasks.cancel(forKey: "poll")
            return
        }
        guard !tasks.contains("poll") else { return }
        tasks.set(Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                self.refreshStatus()
                if self.isAccessibilityGranted { return }
            }
        }, forKey: "poll")
    }

    public func refreshStatus() {
        let granted = AccessibilityTrust.isFullyTrusted()
        if granted != isAccessibilityGranted {
            isAccessibilityGranted = granted
            syncPollingState()
            onPermissionChanged?(granted)
        } else if !granted {
            syncPollingState()
        }
    }

    public func requestAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options) && CGPreflightPostEventAccess()
        if trusted != isAccessibilityGranted {
            isAccessibilityGranted = trusted
            syncPollingState()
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
        SupportedBrowser.all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleIdentifier) != nil }
    }
}
