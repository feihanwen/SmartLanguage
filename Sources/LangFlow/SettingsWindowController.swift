import AppKit
import Combine
import LangFlowCore
import SwiftUI

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let coordinator: SwitchCoordinator
    private var window: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    public init(coordinator: SwitchCoordinator) {
        self.coordinator = coordinator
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
            let rootView = SettingsView(coordinator: coordinator)
            let hostingController = NSHostingController(rootView: rootView)

            let win = NSWindow(contentViewController: hostingController)
            win.title = L10n.tr("settings.window_title")
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = true
            win.backgroundColor = .windowBackgroundColor
            win.setContentSize(NSSize(width: 720, height: 520))
            win.contentMinSize = NSSize(width: 640, height: 460)
            win.isReleasedWhenClosed = false
            win.center()
            win.delegate = self

            self.window = win
        }

        window?.title = L10n.tr("settings.window_title")
        coordinator.permissionManager.refreshStatus()
        coordinator.inputSourceManager.reloadAvailableSources()

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
