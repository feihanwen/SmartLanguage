// Creates and shows the first-launch onboarding wizard window with frosted glass and Dock visibility.
import AppKit
import Combine
import LangFlowCore
import SwiftUI

@MainActor
public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let coordinator: SwitchCoordinator
    private var window: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    public var onVisibilityChanged: (() -> Void)?

    public private(set) var isShowing: Bool = false

    public var isVisible: Bool {
        isShowing || (window?.isVisible == true)
    }

    public init(coordinator: SwitchCoordinator, onVisibilityChanged: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.onVisibilityChanged = onVisibilityChanged
        super.init()

        coordinator.$config
            .map(\.appLanguage)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.window?.title = L10n.tr("onboarding.window_title")
                }
            }
            .store(in: &cancellables)
    }

    public func showOnboarding() {
        if window == nil {
            let rootView = OnboardingView(coordinator: coordinator) { [weak self] in
                self?.finishAndClose()
            }
            let hostingController = NSHostingController(rootView: rootView)

            let win = NSWindow(contentViewController: hostingController)
            win.title = L10n.tr("onboarding.window_title")
            win.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.setContentSize(NSSize(width: 660, height: 580))
            win.contentMinSize = NSSize(width: 640, height: 540)
            win.isReleasedWhenClosed = false
            win.center()
            win.delegate = self

            self.window = win
        }

        isShowing = true
        window?.title = L10n.tr("onboarding.window_title")
        coordinator.permissionManager.refreshStatus()
        coordinator.inputSourceManager.reloadAvailableSources()
        coordinator.refreshLaunchAtLoginStatus()

        // Switch activation policy to .regular BEFORE presenting so Dock icon appears immediately and key focus succeeds
        onVisibilityChanged?()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func finishAndClose() {
        guard isShowing || window != nil else { return }
        isShowing = false
        coordinator.completeOnboarding()
        let closingWindow = window
        window = nil
        closingWindow?.delegate = nil
        closingWindow?.orderOut(nil)
        closingWindow?.contentViewController = nil
        onVisibilityChanged?()
    }

    public func windowWillClose(_ notification: Notification) {
        isShowing = false
        coordinator.completeOnboarding()
        window?.contentViewController = nil
        window = nil
        onVisibilityChanged?()
    }
}
