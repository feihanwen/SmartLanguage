import CoreFoundation
import Foundation

@MainActor
public final class SystemCursorIndicatorManager {
    private static let key = "TSMLanguageIndicatorEnabled" as CFString
    private static let featureFlagPlistPath = "/Library/Preferences/FeatureFlags/Domain/UIKit.plist"
    private static let featureFlagKey = "redesigned_text_cursor"
    private static let textInputMenuDomain = "com.apple.TextInputMenu" as CFString
    private static let textInputMenuVisibleKey = "visible" as CFString

    /// Reads whether the native macOS menu bar input source icon is hidden (`com.apple.TextInputMenu` -> `visible`).
    public static func isNativeMenuBarInputIndicatorHidden() -> Bool {
        guard let value = CFPreferencesCopyValue(
            textInputMenuVisibleKey,
            textInputMenuDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            return false
        }

        if CFGetTypeID(value) == CFBooleanGetTypeID() {
            return !CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
        }
        if let number = value as? NSNumber {
            return number.intValue == 0
        }
        return false
    }

    /// Updates `com.apple.TextInputMenu` `visible` and restarts `TextInputMenuAgent`
    /// so macOS immediately hides or restores the native menu bar language indicator without reboot.
    public static func setNativeMenuBarInputIndicatorHidden(_ hidden: Bool) {
        let cfValue: CFPropertyList = hidden ? kCFBooleanFalse : kCFBooleanTrue
        CFPreferencesSetValue(
            textInputMenuVisibleKey,
            cfValue,
            textInputMenuDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            textInputMenuDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        restartTextInputMenuAgent()
    }

    public static func restartTextInputMenuAgent() {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            process.arguments = ["TextInputMenuAgent"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }

    public static func isSystemIndicatorDisabled() -> Bool {
        guard let value = CFPreferencesCopyValue(
            key,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            return false
        }

        if CFGetTypeID(value) == CFBooleanGetTypeID() {
            return !CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
        }
        if let number = value as? NSNumber {
            return number.intValue == 0
        }
        return false
    }

    public static func setSystemIndicatorHidden(_ hidden: Bool) {
        let cfValue: CFPropertyList? = hidden ? kCFBooleanFalse : nil
        CFPreferencesSetValue(
            key,
            cfValue,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        restartCursorUIViewService()
    }

    /// Restarts CursorUIViewService asynchronously (SIGKILL, since it ignores SIGTERM)
    /// so macOS immediately reloads `TSMLanguageIndicatorEnabled` without sudo or reboot.
    public static func restartCursorUIViewService() {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            process.arguments = ["-9", "CursorUIViewService"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }

    /// Reads the macOS 14+ system feature flag controlling the redesigned text cursor bubble.
    public static func isRedesignedCursorFeatureFlagDisabled() -> Bool {
        guard let dict = NSDictionary(contentsOfFile: featureFlagPlistPath) as? [String: Any],
              let feature = dict[featureFlagKey] as? [String: Any],
              let enabled = feature["Enabled"] as? Bool else {
            return false
        }
        return !enabled
    }

    /// Updates `/Library/Preferences/FeatureFlags/Domain/UIKit.plist` via the native macOS
    /// administrator authorization dialog (AppleScript `with administrator privileges`).
    /// Requires a reboot to take full effect.
    public static func setRedesignedCursorFeatureFlagDisabled(_ disabled: Bool) async -> Bool {
        let shellCommand: String
        if disabled {
            shellCommand = "mkdir -p /Library/Preferences/FeatureFlags/Domain && defaults write \(featureFlagPlistPath) \(featureFlagKey) -dict-add Enabled -bool NO"
        } else {
            shellCommand = "defaults write \(featureFlagPlistPath) \(featureFlagKey) -dict-add Enabled -bool YES"
        }
        let scriptSource = "do shell script \"\(shellCommand)\" with administrator privileges"

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let script = NSAppleScript(source: scriptSource) else {
                    continuation.resume(returning: false)
                    return
                }
                var errorInfo: NSDictionary?
                script.executeAndReturnError(&errorInfo)
                continuation.resume(returning: errorInfo == nil)
            }
        }
    }
}
