// Hides or restores macOS built-in cursor language bubble and menu bar input icon.
import CoreFoundation
import Darwin
import Foundation

@MainActor
public final class SystemCursorIndicatorManager {
    private static let key = "TSMLanguageIndicatorEnabled" as CFString
    private static let featureFlagPlistPath = "/Library/Preferences/FeatureFlags/Domain/UIKit.plist"
    private static let featureFlagKey = "redesigned_text_cursor"
    private static let textInputMenuDomain = "com.apple.TextInputMenu" as CFString
    private static let textInputMenuVisibleKey = "visible" as CFString
    private static var guardProcess: Process?
    private static var guardWriteHandle: FileHandle?
    private static var didInstallSigPipeIgnore = false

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
    public static func setNativeMenuBarInputIndicatorHidden(_ hidden: Bool, synchronous: Bool = false) {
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
        restartTextInputMenuAgent(synchronous: synchronous)
    }

    public static func restartTextInputMenuAgent(synchronous: Bool = false) {
        runKillall(arguments: ["TextInputMenuAgent"], synchronous: synchronous)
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

    public static func setSystemIndicatorHidden(_ hidden: Bool, synchronous: Bool = false) {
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
        restartCursorUIViewService(synchronous: synchronous)
    }

    /// Restarts CursorUIViewService and TextInputSwitcher (SIGKILL, since CursorUIViewService ignores SIGTERM)
    /// so macOS reloads `TSMLanguageIndicatorEnabled` immediately without sudo or reboot.
    public static func restartCursorUIViewService(synchronous: Bool = false) {
        runKillall(arguments: ["-9", "CursorUIViewService", "TextInputSwitcher"], synchronous: synchronous)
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

    /// Maintains a lightweight pipe-bound helper process while LangFlow is hiding native macOS
    /// indicators so that even an abrupt exit (Force Quit / SIGKILL / crash) restores stock defaults.
    public static func updateRestoreGuard(restoreCursorIndicator: Bool, restoreNativeMenuBarIndicator: Bool) {
        guard restoreCursorIndicator || restoreNativeMenuBarIndicator else {
            disarmRestoreGuard(synchronous: false)
            return
        }

        if !didInstallSigPipeIgnore {
            signal(SIGPIPE, SIG_IGN)
            didInstallSigPipeIgnore = true
        }

        if guardProcess == nil || guardProcess?.isRunning == false {
            let script = """
            trap '' INT TERM HUP
            cursor=0
            menubar=0
            clean=0
            while IFS= read -r line; do
              case "$line" in
                CURSOR=*) cursor="${line#CURSOR=}" ;;
                MENUBAR=*) menubar="${line#MENUBAR=}" ;;
                CLEAN) clean=1; break ;;
              esac
            done
            if [ "$clean" -eq 0 ]; then
              if [ "$cursor" -eq 1 ]; then
                /usr/bin/defaults delete -g TSMLanguageIndicatorEnabled 2>/dev/null || true
                /usr/bin/killall -9 CursorUIViewService 2>/dev/null || true
                /usr/bin/killall -9 TextInputSwitcher 2>/dev/null || true
              fi
              if [ "$menubar" -eq 1 ]; then
                /usr/bin/defaults write com.apple.TextInputMenu visible -bool true 2>/dev/null || true
                /usr/bin/killall TextInputMenuAgent 2>/dev/null || true
              fi
            fi
            """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                guardProcess = process
                guardWriteHandle = pipe.fileHandleForWriting
            } catch {
                guardProcess = nil
                guardWriteHandle = nil
                return
            }
        }

        let payload = "CURSOR=\(restoreCursorIndicator ? 1 : 0)\nMENUBAR=\(restoreNativeMenuBarIndicator ? 1 : 0)\n"
        try? guardWriteHandle?.write(contentsOf: Data(payload.utf8))
    }

    public static func disarmRestoreGuard(synchronous: Bool = false) {
        if let handle = guardWriteHandle {
            try? handle.write(contentsOf: Data("CLEAN\n".utf8))
            try? handle.close()
            guardWriteHandle = nil
        }
        if let proc = guardProcess {
            guardProcess = nil
            if synchronous && proc.isRunning {
                proc.waitUntilExit()
            }
        }
    }

    public static func restoreManagedOverridesSynchronously(
        restoreCursorIndicator: Bool,
        restoreNativeMenuBarIndicator: Bool
    ) {
        if restoreCursorIndicator {
            setSystemIndicatorHidden(false, synchronous: true)
        }
        if restoreNativeMenuBarIndicator {
            setNativeMenuBarInputIndicatorHidden(false, synchronous: true)
        }
        disarmRestoreGuard(synchronous: true)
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
            shellCommand = "defaults delete \(featureFlagPlistPath) \(featureFlagKey) 2>/dev/null || true; if [ -f \(featureFlagPlistPath) ] && [ $(defaults read \(featureFlagPlistPath) 2>/dev/null | tr -d '[:space:]{}()' | wc -c) -eq 0 ]; then rm -f \(featureFlagPlistPath); fi"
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
