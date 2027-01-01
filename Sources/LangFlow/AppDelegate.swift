import AppKit
import Darwin
import Foundation
import LangFlowCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: SwitchCoordinator?
    private var menuBarController: MenuBarController?
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var activityToken: NSObjectProtocol?
    private var terminationSignalSources: [DispatchSourceSignal] = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let isolated = RuntimeIsolation.isIsolatedVerification
        if !isolated,
           let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
               .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApplication.shared.terminate(nil)
            return
        }

        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "SmartLanguage input focus monitoring"
        )

        NSApplication.shared.setActivationPolicy(.accessory)
        installMinimalEditMenu()

        let store: RuleStore
        if isolated {
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SmartLanguageVerify-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            store = RuleStore(configURL: tempDir.appendingPathComponent("config.json"))
        } else {
            store = RuleStore()
        }

        let coordinator = SwitchCoordinator(ruleStore: store)
        let onboardingController = OnboardingWindowController(coordinator: coordinator)
        let settingsController = SettingsWindowController(coordinator: coordinator) { [weak onboardingController] in
            onboardingController?.showOnboarding()
        }
        onboardingController.onVisibilityChanged = { [weak self] in self?.updateDockVisibility() }
        settingsController.onVisibilityChanged = { [weak self] in self?.updateDockVisibility() }

        self.coordinator = coordinator
        self.onboardingWindowController = onboardingController
        self.settingsWindowController = settingsController
        if !isolated {
            self.menuBarController = MenuBarController(coordinator: coordinator) { [weak settingsController] in
                settingsController?.showSettings()
            }
        }
        installTerminationSignalHandlers()

        if !isolated && !coordinator.config.hasCompletedOnboarding {
            onboardingController.showOnboarding()
        }
    }

    private func updateDockVisibility() {
        let shouldShow = (onboardingWindowController?.isVisible == true) || (settingsWindowController?.isVisible == true)
        let target: NSApplication.ActivationPolicy = shouldShow ? .regular : .accessory
        if NSApp.activationPolicy() != target { NSApp.setActivationPolicy(target) }
        if shouldShow { NSApp.activate(ignoringOtherApps: true) }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        performTerminationCleanup()
    }

    private func performTerminationCleanup() {
        coordinator?.prepareForTermination()
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.performTerminationCleanup()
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
