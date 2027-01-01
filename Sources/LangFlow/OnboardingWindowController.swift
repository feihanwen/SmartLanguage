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
    public private(set) var isShowing = false
    public var isVisible: Bool { isShowing || (window?.isVisible == true) }

    public init(coordinator: SwitchCoordinator, onVisibilityChanged: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.onVisibilityChanged = onVisibilityChanged
        super.init()
        coordinator.$config.map(\.appLanguage).removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.window?.title = L10n.tr("onboarding.window_title") }
        }.store(in: &cancellables)
    }

    public func showOnboarding() {
        if window == nil {
            window = makeFrostedWindow(
                rootView: OnboardingView(coordinator: coordinator) { [weak self] in self?.finishAndClose() },
                title: L10n.tr("onboarding.window_title"),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                contentSize: NSSize(width: 660, height: 580),
                minSize: NSSize(width: 640, height: 540),
                delegate: self
            )
        }
        isShowing = true
        window?.title = L10n.tr("onboarding.window_title")
        coordinator.permissionManager.refreshStatus()
        coordinator.inputSourceManager.reloadAvailableSources()
        coordinator.refreshLaunchAtLoginStatus()
        onVisibilityChanged?()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func finishAndClose() {
        guard isShowing || window != nil else { return }
        isShowing = false
        coordinator.completeOnboarding()
        let closing = window
        window = nil
        closing?.delegate = nil
        closing?.orderOut(nil)
        closing?.contentViewController = nil
        onVisibilityChanged?()
    }

    public func windowWillClose(_ notification: Notification) {
        isShowing = false
        coordinator.completeOnboarding()
        let closing = window
        window = nil
        closing?.delegate = nil
        closing?.contentViewController = nil
        onVisibilityChanged?()
    }
}
