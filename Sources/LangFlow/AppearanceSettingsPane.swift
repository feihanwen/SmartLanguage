// Appearance settings pane (notch HUD, menu bar badge, peek shortcut, and floating indicator).
import AppKit
import LangFlowCore
import SwiftUI

struct AppearanceSettingsPane: View {
    @ObservedObject var coordinator: SwitchCoordinator
    @ObservedObject var inputSourceManager: InputSourceManager

    private var notch: NotchHUDSettings {
        coordinator.config.notchHUD
    }

    private func updateNotch(preview: Bool, _ mutate: (inout NotchHUDSettings) -> Void) {
        var copy = notch
        mutate(&copy)
        coordinator.updateNotchHUDSettings(copy, preview: preview)
    }

    private func notchBinding<T>(_ keyPath: WritableKeyPath<NotchHUDSettings, T>, preview: Bool = true) -> Binding<T> {
        Binding(
            get: { notch[keyPath: keyPath] },
            set: { value in updateNotch(preview: preview) { $0[keyPath: keyPath] = value } }
        )
    }

    private func floatingBinding<T>(_ keyPath: WritableKeyPath<FloatingIndicatorSettings, T>) -> Binding<T> {
        Binding(
            get: { coordinator.config.floatingIndicator[keyPath: keyPath] },
            set: { value in
                var copy = coordinator.config.floatingIndicator
                copy[keyPath: keyPath] = value
                coordinator.updateFloatingIndicatorSettings(copy)
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.tr("tab.appearance"))
                    .font(.system(size: 19, weight: .semibold))

                NotchLivePreviewCard(
                    settings: notch,
                    descriptor: inputSourceManager.currentInputSource ?? inputSourceManager.availableInputSources.first,
                    availableSources: inputSourceManager.availableInputSources
                ) {
                    coordinator.triggerNotchPeek()
                }

                SettingsGroup(title: L10n.tr("appearance.notch_section")) {
                    SettingsToggleRow(
                        title: L10n.tr("general.notch_hud_toggle"),
                        subtitle: L10n.tr("general.notch_hud_desc"),
                        isOn: Binding(
                            get: { notch.isEnabled },
                            set: { enabled in updateNotch(preview: enabled) { $0.isEnabled = enabled } }
                        )
                    )

                    if notch.isEnabled {
                        InsetDivider()

                        NotchStyleSelectorRow(selectedStyle: notch.style) { style in
                            updateNotch(preview: true) { $0.style = style }
                        }

                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.notch_mode_label")) {
                            Picker("", selection: notchBinding(\.isPersistent, preview: false)) {
                                Text(L10n.tr("general.notch_mode_switch")).tag(false)
                                Text(L10n.tr("general.notch_mode_persistent")).tag(true)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 196)
                        }

                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.notch_size_label")) {
                            Picker("", selection: notchBinding(\.size)) {
                                Text(L10n.tr("general.notch_size_compact")).tag(NotchIndicatorSize.compact)
                                Text(L10n.tr("general.notch_size_standard")).tag(NotchIndicatorSize.standard)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 196)
                        }

                        if notch.style == .classicWings {
                            InsetDivider()

                            SettingsControlRow(title: L10n.tr("general.notch_side_label")) {
                                Picker("", selection: notchBinding(\.side)) {
                                    Text(L10n.tr("general.notch_side_left")).tag(NotchDisplaySide.left)
                                    Text(L10n.tr("general.notch_side_both")).tag(NotchDisplaySide.both)
                                    Text(L10n.tr("general.notch_side_right")).tag(NotchDisplaySide.right)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 196)
                            }
                        }

                        if !inputSourceManager.availableInputSources.isEmpty {
                            InsetDivider()

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(L10n.tr("general.notch_colors_title"))
                                        .font(.system(size: 13))
                                    Spacer()
                                    if !notch.customSourceColors.isEmpty {
                                        Button(L10n.tr("general.notch_colors_reset")) {
                                            updateNotch(preview: true) { $0.customSourceColors = [:] }
                                        }
                                        .font(.system(size: 11.5))
                                        .buttonStyle(.plain)
                                        .foregroundStyle(Color.accentColor)
                                    }
                                }

                                VStack(spacing: 6) {
                                    ForEach(inputSourceManager.availableInputSources) { source in
                                        NotchSourceColorRow(
                                            source: source,
                                            hexColor: NotchColorPalette.resolvedHex(
                                                for: source,
                                                customColors: notch.customSourceColors
                                            ),
                                            isCustomized: notch.customSourceColors[source.id] != nil,
                                            onChangeHex: { newHex in
                                                var copy = notch
                                                copy.customSourceColors[source.id] = newHex
                                                coordinator.updateNotchHUDSettings(copy, preview: false)
                                                coordinator.notchHUDController.show(descriptor: source, settings: copy)
                                            },
                                            onReset: {
                                                var copy = notch
                                                copy.customSourceColors.removeValue(forKey: source.id)
                                                coordinator.updateNotchHUDSettings(copy, preview: false)
                                                coordinator.notchHUDController.show(descriptor: source, settings: copy)
                                            }
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                }

                SettingsGroup(title: L10n.tr("appearance.menubar_section")) {
                    HStack(spacing: 10) {
                        MenuBarStylePreviewCard(
                            style: .dynamicBadge,
                            sampleBadge: inputSourceManager.currentInputSource?.shortBadge ?? "EN",
                            title: L10n.tr("general.menubar_dynamic_title"),
                            description: L10n.tr("general.menubar_dynamic_desc"),
                            isSelected: coordinator.config.menuBarStyle == .dynamicBadge
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                coordinator.setMenuBarStyle(.dynamicBadge)
                            }
                        }

                        MenuBarStylePreviewCard(
                            style: .minimalIcon,
                            sampleBadge: inputSourceManager.currentInputSource?.shortBadge ?? "EN",
                            title: L10n.tr("general.menubar_icon_title"),
                            description: L10n.tr("general.menubar_icon_desc"),
                            isSelected: coordinator.config.menuBarStyle == .minimalIcon
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                coordinator.setMenuBarStyle(.minimalIcon)
                            }
                        }
                    }
                    .padding(12)

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.hide_native_menubar_toggle"),
                        subtitle: L10n.tr("general.hide_native_menubar_desc"),
                        isOn: Binding(
                            get: { coordinator.isNativeMenuBarIndicatorHidden },
                            set: { coordinator.setHideNativeMenuBarInputIndicator($0) }
                        )
                    )
                    .help(L10n.tr("general.menubar_drag_hint"))

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.hide_cursor_bubble_toggle"),
                        subtitle: L10n.tr("general.hide_cursor_bubble_desc"),
                        isOn: Binding(
                            get: { coordinator.config.hideSystemCursorIndicator && coordinator.config.notchHUD.isEnabled },
                            set: { coordinator.setHideSystemCursorIndicator($0) }
                        )
                    )
                }

                SettingsGroup(title: L10n.tr("appearance.extras_section")) {
                    SettingsToggleRow(
                        title: L10n.tr("general.peek_shortcut_toggle"),
                        subtitle: L10n.tr("general.peek_shortcut_desc"),
                        isOn: Binding(
                            get: { coordinator.config.peekShortcut.isEnabled },
                            set: { enabled in
                                var copy = coordinator.config.peekShortcut
                                copy.isEnabled = enabled
                                coordinator.updatePeekShortcutSettings(copy)
                            }
                        )
                    )

                    if coordinator.config.peekShortcut.isEnabled {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.peek_shortcut_key_label")) {
                            HStack(spacing: 6) {
                                ShortcutRecorderButton(
                                    settings: coordinator.config.peekShortcut,
                                    onRecordingChanged: { recording in
                                        coordinator.setShortcutRecordingActive(recording)
                                    },
                                    onUpdate: { updated in
                                        coordinator.updatePeekShortcutSettings(updated)
                                    }
                                )
                                Button(L10n.tr("general.peek_shortcut_reset")) {
                                    var copy = coordinator.config.peekShortcut
                                    copy.keyCode = PeekShortcutSettings.defaultKeyCode
                                    copy.modifiers = PeekShortcutSettings.defaultModifiers
                                    coordinator.updatePeekShortcutSettings(copy)
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    InsetDivider()

                    SettingsToggleRow(
                        title: L10n.tr("general.floating_indicator_toggle"),
                        subtitle: L10n.tr("general.floating_indicator_desc"),
                        isOn: floatingBinding(\.isEnabled)
                    )

                    if coordinator.config.floatingIndicator.isEnabled {
                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.floating_corner_label")) {
                            Picker("", selection: floatingBinding(\.corner)) {
                                Text(L10n.tr("general.floating_corner_top_right")).tag(FloatingIndicatorCorner.topRight)
                                Text(L10n.tr("general.floating_corner_top_left")).tag(FloatingIndicatorCorner.topLeft)
                                Text(L10n.tr("general.floating_corner_bottom_right")).tag(FloatingIndicatorCorner.bottomRight)
                                Text(L10n.tr("general.floating_corner_bottom_left")).tag(FloatingIndicatorCorner.bottomLeft)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 220)
                        }

                        InsetDivider()

                        SettingsControlRow(title: L10n.tr("general.floating_opacity_label")) {
                            HStack(spacing: 8) {
                                Slider(value: floatingBinding(\.opacity), in: 0.4...1.0, step: 0.05)
                                    .frame(width: 140)
                                Text("\(Int((coordinator.config.floatingIndicator.opacity * 100).rounded()))%")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 22)
        }
        .onAppear {
            coordinator.refreshNativeMenuBarIndicatorStatus()
            coordinator.inputSourceManager.reloadAvailableSources()
        }
    }
}


// MARK: - Supporting Controls

private struct ShortcutRecorderButton: View {
    let settings: PeekShortcutSettings
    let onRecordingChanged: (Bool) -> Void
    let onUpdate: (PeekShortcutSettings) -> Void

    @State private var isRecording = false
    @State private var keyMonitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? L10n.tr("general.peek_shortcut_recording") : settings.displayString)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isRecording ? Color.accentColor : Color.primary.opacity(0.16), lineWidth: isRecording ? 1.2 : 0.75)
                )
        }
        .buttonStyle(.plain)
        .onDisappear {
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        onRecordingChanged(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            var mods: ShortcutModifiers = []
            if flags.contains(.command) { mods.insert(.command) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.shift) { mods.insert(.shift) }
            guard !mods.isEmpty else {
                NSSound.beep()
                return nil
            }
            var updated = settings
            updated.keyCode = event.keyCode
            updated.modifiers = mods
            onUpdate(updated)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isRecording {
            isRecording = false
            onRecordingChanged(false)
        }
    }
}

private struct NotchSourceColorRow: View {
    let source: InputSourceDescriptor
    let hexColor: String
    let isCustomized: Bool
    let onChangeHex: (String) -> Void
    let onReset: () -> Void

    private var swiftUIColor: Color {
        Color(hex: hexColor, fallback: .accentColor)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(source.shortBadge)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(swiftUIColor.opacity(0.88))
                )

            Text(source.localizedName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if isCustomized {
                Button {
                    onReset()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("general.notch_colors_reset"))
            }

            ColorPicker(
                "",
                selection: Binding(
                    get: { swiftUIColor },
                    set: { newColor in
                        let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor.systemBlue
                        let hex = NotchColorPalette.hexString(
                            r: Double(ns.redComponent),
                            g: Double(ns.greenComponent),
                            b: Double(ns.blueComponent)
                        )
                        onChangeHex(hex)
                    }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
        }
    }
}

private struct MenuBarStylePreviewCard: View {
    let style: MenuBarDisplayStyle
    let sampleBadge: String
    let title: String
    let description: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "wifi")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                    if style == .dynamicBadge {
                        Text(sampleBadge)
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .stroke(Color.primary, lineWidth: 0.9)
                            )
                            .foregroundStyle(.primary)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    Text("12:30")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(description)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13.5))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.3))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.02))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}
