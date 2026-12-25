// Creates and shows the native macOS frosted-glass window that hosts SettingsView.
import AppKit
import Combine
import LangFlowCore
import SwiftUI

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let coordinator: SwitchCoordinator
    private let onOpenOnboarding: (() -> Void)?
    private var window: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    public var onVisibilityChanged: (() -> Void)?

    public private(set) var isShowing: Bool = false

    public var isVisible: Bool {
        isShowing || (window?.isVisible == true)
    }

    public init(
        coordinator: SwitchCoordinator,
        onVisibilityChanged: (() -> Void)? = nil,
        onOpenOnboarding: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.onVisibilityChanged = onVisibilityChanged
        self.onOpenOnboarding = onOpenOnboarding
        super.init()

        coordinator.$config
            .map(\.appLanguage)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.window?.title = L10n.tr("settings.window_title")
                }
            }
            .store(in: &cancellables)
    }

    public func showSettings() {
        if window == nil {
            let rootView = SettingsView(coordinator: coordinator, onOpenOnboarding: onOpenOnboarding)
            let hostingController = NSHostingController(rootView: rootView)

            let win = NSWindow(contentViewController: hostingController)
            win.title = L10n.tr("settings.window_title")
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.setContentSize(NSSize(width: 740, height: 540))
            win.contentMinSize = NSSize(width: 660, height: 480)
            win.isReleasedWhenClosed = false
            win.center()
            win.delegate = self

            self.window = win
        }

        isShowing = true
        window?.title = L10n.tr("settings.window_title")
        coordinator.permissionManager.refreshStatus()
        coordinator.inputSourceManager.reloadAvailableSources()

        // Show Dock icon while Settings window is open
        onVisibilityChanged?()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func windowWillClose(_ notification: Notification) {
        isShowing = false
        onVisibilityChanged?()
    }
}
