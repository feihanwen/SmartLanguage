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
    public private(set) var isShowing = false
    public var isVisible: Bool { isShowing || (window?.isVisible == true) }

    public init(coordinator: SwitchCoordinator, onVisibilityChanged: (() -> Void)? = nil, onOpenOnboarding: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.onVisibilityChanged = onVisibilityChanged
        self.onOpenOnboarding = onOpenOnboarding
        super.init()
        coordinator.$config.map(\.appLanguage).removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.window?.title = L10n.tr("settings.window_title") }
        }.store(in: &cancellables)
    }

    public func showSettings() {
        if window == nil {
            window = makeFrostedWindow(
                rootView: SettingsView(coordinator: coordinator, onOpenOnboarding: onOpenOnboarding),
                title: L10n.tr("settings.window_title"),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                contentSize: NSSize(width: 740, height: 540),
                minSize: NSSize(width: 660, height: 480),
                delegate: self
            )
        }
        isShowing = true
        window?.title = L10n.tr("settings.window_title")
        coordinator.permissionManager.refreshStatus()
        coordinator.inputSourceManager.reloadAvailableSources()
        onVisibilityChanged?()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func updateTitle() {
        window?.title = L10n.tr("settings.window_title")
    }

    public func windowWillClose(_ notification: Notification) {
        isShowing = false
        let closing = window
        window = nil
        closing?.delegate = nil
        closing?.contentViewController = nil
        onVisibilityChanged?()
    }
}
