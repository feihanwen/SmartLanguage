import AppKit
import LangFlowCore
import SwiftUI
import UniformTypeIdentifiers

extension InputSourceManager {
    static let fallbackASCIIInputSourceID = "com.apple.keylayout.ABC"
    var defaultInputSourceID: String { currentInputSource?.id ?? availableInputSources.first?.id ?? Self.fallbackASCIIInputSourceID }
    var defaultFirstAvailableInputSourceID: String { availableInputSources.first?.id ?? Self.fallbackASCIIInputSourceID }
}

@MainActor
enum AppIconResolver {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    static func icon(path: String?, bundleID: String) -> NSImage {
        let key = (path ?? bundleID) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image: NSImage
        if let path, FileManager.default.fileExists(atPath: path) {
            image = NSWorkspace.shared.icon(forFile: path)
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSWorkspace.shared.icon(for: .application)
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

enum AppPickerPanelHelper {
    struct PickedApp { let bundleID: String; let name: String; let path: String }

    @MainActor
    static func makePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        return panel
    }

    static func extractApp(from url: URL) -> PickedApp? {
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return PickedApp(bundleID: bundleID, name: name, path: url.path)
    }
}

func shortInputSourceDisplayName(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if let dash = trimmed.range(of: " - ") { return String(trimmed[..<dash.lowerBound]) }
    return trimmed
}

extension Color {
    init(hex: String, fallback: Color) {
        if let c = NotchColorPalette.rgbComponents(fromHex: hex) { self.init(red: c.r, green: c.g, blue: c.b) }
        else { self = fallback }
    }
}

extension UnevenRoundedRectangle {
    static func notch(bottomRadius: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: bottomRadius, bottomTrailingRadius: bottomRadius, topTrailingRadius: 0, style: .continuous)
    }
}

struct InputSourcePicker: View {
    let selectedID: String
    let availableSources: [InputSourceDescriptor]
    let onSelect: (String) -> Void

    var body: some View {
        Picker("", selection: Binding(get: { selectedID }, set: { onSelect($0) })) {
            ForEach(availableSources) { source in Text("[\(source.shortBadge)] \(source.localizedName)").tag(source.id) }
            if !availableSources.contains(where: { $0.id == selectedID }) {
                Text(L10n.tr("apps.missing_source", selectedID)).tag(selectedID)
            }
        }
        .labelsHidden()
    }
}

struct RunningAppsMenu: View {
    let apps: [ActiveAppInfo]
    let onSelect: (ActiveAppInfo) -> Void

    var body: some View {
        Menu {
            if apps.isEmpty { Text(L10n.tr("apps.no_running_apps")) }
            else { ForEach(apps, id: \.bundleIdentifier) { app in Button(app.name) { onSelect(app) } } }
        } label: {
            Label(L10n.tr("apps.running_apps"), systemImage: "plus.circle")
        }
        .controlSize(.small)
        .fixedSize()
    }
}

enum BrowserNewTabPickerKind: Hashable {
    case ignore, fixed
    static func from(_ strategy: BrowserNewTabStrategy) -> Self { if case .fixed = strategy { .fixed } else { .ignore } }
    static func localizedDescription(for strategy: BrowserNewTabStrategy) -> String {
        if case .fixed = strategy { L10n.tr("general.browser_new_tab_fixed_desc") } else { L10n.tr("general.browser_new_tab_ignore_desc") }
    }
}

struct NotchStyleSelectorRow: View {
    let selectedStyle: NotchHUDStyle
    let onSelect: (NotchHUDStyle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(L10n.tr("general.notch_style_label")).font(.system(size: 13))
            HStack(spacing: 8) {
                ForEach(NotchHUDStyle.allCases, id: \.self) { style in
                    NotchStyleOptionChip(style: style, isSelected: selectedStyle == style) { onSelect(style) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
