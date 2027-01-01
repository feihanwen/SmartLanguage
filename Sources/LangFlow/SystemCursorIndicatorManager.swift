import CoreFoundation
import Foundation

@MainActor
public final class SystemCursorIndicatorManager {
    private static let key = "TSMLanguageIndicatorEnabled" as CFString
    private static let featureFlagPlistPath = "/Library/Preferences/FeatureFlags/Domain/UIKit.plist"
    private static let featureFlagKey = "redesigned_text_cursor"
    private static let textInputMenuDomain = "com.apple.TextInputMenu" as CFString
    private static let textInputMenuVisibleKey = "visible" as CFString
    private static let managedCursorDefaultsKey = "SmartLanguage.managedCursorHidden"
    private static let managedMenuBarDefaultsKey = "SmartLanguage.managedMenuBarHidden"

    public static func isNativeMenuBarInputIndicatorHidden() -> Bool {
        isPreferenceFalse(key: textInputMenuVisibleKey, applicationID: textInputMenuDomain)
    }

    public static func setNativeMenuBarInputIndicatorHidden(_ hidden: Bool, synchronous: Bool = false) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        writePreference(hidden ? kCFBooleanFalse : kCFBooleanTrue, key: textInputMenuVisibleKey, applicationID: textInputMenuDomain)
        restartTextInputMenuAgent(synchronous: synchronous)
    }

    public static func restartTextInputMenuAgent(synchronous: Bool = false) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        runKillall(arguments: ["TextInputMenuAgent"], synchronous: synchronous)
    }

    public static func isSystemIndicatorDisabled() -> Bool {
        isPreferenceFalse(key: key, applicationID: kCFPreferencesAnyApplication)
    }

    public static func setSystemIndicatorHidden(_ hidden: Bool, synchronous: Bool = false) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        writePreference(hidden ? kCFBooleanFalse : nil, key: key, applicationID: kCFPreferencesAnyApplication)
        restartCursorUIViewService(synchronous: synchronous)
    }

    public static func restartCursorUIViewService(synchronous: Bool = false) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        runKillall(arguments: ["-9", "CursorUIViewService", "TextInputSwitcher"], synchronous: synchronous)
    }

    public static func updateRestoreGuard(restoreCursorIndicator: Bool, restoreNativeMenuBarIndicator: Bool) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        let defaults = UserDefaults.standard
        defaults.set(restoreCursorIndicator, forKey: managedCursorDefaultsKey)
        defaults.set(restoreNativeMenuBarIndicator, forKey: managedMenuBarDefaultsKey)
    }

    public static func reconcileStaleOverridesIfNeeded(keepCursorHidden: Bool, keepMenuBarHidden: Bool) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: managedCursorDefaultsKey), !keepCursorHidden {
            setSystemIndicatorHidden(false)
            defaults.set(false, forKey: managedCursorDefaultsKey)
        }
        if defaults.bool(forKey: managedMenuBarDefaultsKey), !keepMenuBarHidden {
            setNativeMenuBarInputIndicatorHidden(false)
            defaults.set(false, forKey: managedMenuBarDefaultsKey)
        }
    }

    public static func restoreManagedOverridesSynchronously(
        restoreCursorIndicator: Bool,
        restoreNativeMenuBarIndicator: Bool
    ) {
        guard !RuntimeIsolation.isIsolatedVerification else { return }
        if restoreCursorIndicator { setSystemIndicatorHidden(false, synchronous: true) }
        if restoreNativeMenuBarIndicator { setNativeMenuBarInputIndicatorHidden(false, synchronous: true) }
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: managedCursorDefaultsKey)
        defaults.set(false, forKey: managedMenuBarDefaultsKey)
    }

    public static func isRedesignedCursorFeatureFlagDisabled() -> Bool {
        guard let dict = NSDictionary(contentsOfFile: featureFlagPlistPath) as? [String: Any],
              let feature = dict[featureFlagKey] as? [String: Any],
              let enabled = feature["Enabled"] as? Bool else {
            return false
        }
        return !enabled
    }

    public static func setRedesignedCursorFeatureFlagDisabled(_ disabled: Bool) async -> Bool {
        guard !RuntimeIsolation.isIsolatedVerification else { return false }
        let shellCommand = disabled
            ? "mkdir -p /Library/Preferences/FeatureFlags/Domain && defaults write \(featureFlagPlistPath) \(featureFlagKey) -dict-add Enabled -bool NO"
            : "defaults delete \(featureFlagPlistPath) \(featureFlagKey) 2>/dev/null || true; if [ -f \(featureFlagPlistPath) ] && [ $(defaults read \(featureFlagPlistPath) 2>/dev/null | tr -d '[:space:]{}()' | wc -c) -eq 0 ]; then rm -f \(featureFlagPlistPath); fi"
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

    private static func isPreferenceFalse(key: CFString, applicationID: CFString) -> Bool {
        guard let value = CFPreferencesCopyValue(key, applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            return false
        }
        if CFGetTypeID(value) == CFBooleanGetTypeID() {
            return !CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
        }
        return (value as? NSNumber)?.intValue == 0
    }

    private static func writePreference(_ value: CFPropertyList?, key: CFString, applicationID: CFString) {
        CFPreferencesSetValue(key, value, applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func runKillall(arguments: [String], synchronous: Bool) {
        let execute: @Sendable () -> Void = {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
        if synchronous {
            execute()
        } else {
            DispatchQueue.global(qos: .utility).async(execute: execute)
        }
    }
}
