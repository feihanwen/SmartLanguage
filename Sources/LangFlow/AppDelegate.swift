// Starts the menu-bar app, keeps only one copy running, and cleans up on quit.
import AppKit
import Darwin
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: SwitchCoordinator?
    private var menuBarController: MenuBarController?
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var activityToken: NSObjectProtocol?
    private var terminationSignalSources: [DispatchSourceSignal] = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance guard
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                NSApplication.shared.terminate(nil)
                return
            }
        }

        // Prevent macOS App Nap from throttling background event monitors and notifications
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "SmartLanguage input focus monitoring and HUD"
        )

        // Menu-bar-only app (no Dock icon)
        NSApplication.shared.setActivationPolicy(.accessory)
        installMinimalEditMenu()

        let coordinator = SwitchCoordinator()
        let onboardingController = OnboardingWindowController(coordinator: coordinator)
        let settingsController = SettingsWindowController(coordinator: coordinator) { [weak onboardingController] in
            onboardingController?.showOnboarding()
        }
        onboardingController.onVisibilityChanged = { [weak self] in
            self?.updateDockVisibility()
        }
        settingsController.onVisibilityChanged = { [weak self] in
            self?.updateDockVisibility()
        }
        let menuBarController = MenuBarController(coordinator: coordinator) { [weak settingsController] in
            settingsController?.showSettings()
        }

        self.coordinator = coordinator
        self.onboardingWindowController = onboardingController
        self.settingsWindowController = settingsController
        self.menuBarController = menuBarController
        installTerminationSignalHandlers()

        if !coordinator.config.hasCompletedOnboarding {
            onboardingController.showOnboarding()
        }
    }

    private func updateDockVisibility() {
        let shouldShowInDock = (onboardingWindowController?.isVisible == true)
            || (settingsWindowController?.isVisible == true)
        let targetPolicy: NSApplication.ActivationPolicy = shouldShowInDock ? .regular : .accessory
        if NSApp.activationPolicy() != targetPolicy {
            NSApp.setActivationPolicy(targetPolicy)
        }
        if shouldShowInDock {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        coordinator?.prepareForTermination()
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.coordinator?.prepareForTermination()
                    if let token = self?.activityToken {
                        ProcessInfo.processInfo.endActivity(token)
                        self?.activityToken = nil
                    }
                    Darwin.exit(0)
                }
            }
            source.resume()
            terminationSignalSources.append(source)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if onboardingWindowController?.isVisible == true {
            onboardingWindowController?.showOnboarding()
        } else {
            settingsWindowController?.showSettings()
        }
        return true
    }

    /// Provides standard Cmd+C/V/X/A/Z shortcuts inside SwiftUI TextFields for LSUIElement apps.
    private func installMinimalEditMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit SmartLanguage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }
}
