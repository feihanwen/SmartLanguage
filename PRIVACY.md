# Privacy Policy

**Last updated:** January 2, 2027  
**Applies to:** SmartLanguage (`v1.3` and later)

SmartLanguage is an open-source, **100% local** macOS utility. It does **not** collect personal data, send telemetry, display ads, or make network requests of its own.

## Data Collection & Network Activity

- **No network requests:** SmartLanguage does not contact any developer server or third-party service.
- **No telemetry or analytics:** No crash reporting, usage tracking, or device identifiers are collected.
- **No accounts or cloud sync:** Everything stays on your Mac.
- **No keylogging:** SmartLanguage never records, stores, or transmits the text you type or a log of your keystrokes.

*(Note: The optional one-line installer `install.sh` and Homebrew only access GitHub to download the release `.dmg` during installation; the app binary itself makes zero network requests.)*

## Local Storage

All user configuration and learned preferences are stored locally on your device:

- **`~/Library/Application Support/SmartLanguage/config.json`** — Your app rules, website rules, document-detection preferences, shortcut settings, and appearance options.
- **`~/Library/Application Support/SmartLanguage/memory.json`** — Remembered input source IDs per app, website domain, or document identifier.
- **`~/Library/Application Support/SmartLanguage/*.corrupt-<timestamp>.bak`** — Created automatically only if an existing JSON file is malformed, to avoid silently overwriting your configuration.
- **`UserDefaults` (`com.smartlanguage.app`)** — Stores two boolean state flags (`SmartLanguage.managedCursorHidden`, `SmartLanguage.managedMenuBarHidden`) so SmartLanguage can restore macOS indicator visibility settings when you quit.

You can delete all app data at any time by quitting SmartLanguage and removing `~/Library/Application Support/SmartLanguage/`.

## macOS Permissions & Why They Are Used

| Permission | Purpose | What Is NOT Done |
| --- | --- | --- |
| **Accessibility** (`AXIsProcessTrusted` / `CGEventTap` / PostEvent access) | Detects the focused app/window, reads active document metadata/language snippet locally when document detection is enabled, switches the keyboard input source, supports first-keystroke switching, and listens for the configured Peek shortcut (default `⌃⌥L`). | Keystrokes and typed text are **never** logged, saved to disk, or sent anywhere. Event callbacks run locally in memory on a dedicated thread. |
| **Automation (Apple Events)** | Reads the active tab URL in supported browsers and document context in Word, PowerPoint, and Google Docs/Slides/Sheets to apply matching rules. | Browsing history and document contents are **never** stored persistently or transmitted. |
| **Administrator prompt (optional)** | Only requested if you explicitly enable *"Hide macOS cursor bubble"*, which updates the local macOS feature flag at `/Library/Preferences/FeatureFlags/Domain/UIKit.plist` (and restores it when disabled/quit). | Never requested automatically or used for any other system modification. |

## Code Signing & Verification

Prebuilt releases are currently **ad-hoc signed and not notarized by Apple** (there is no paid Apple Developer ID certificate yet). You can inspect the entire source code in this repository, run the test suite (`./scripts/test.sh`), and build the app yourself (`./scripts/bundle.sh`).

## Changes to This Policy

Updates to this policy will be committed to this file (`PRIVACY.md`) in the [SmartLanguage GitHub repository](https://github.com/feihanwen/SmartLanguage).

## Contact

For privacy questions, please open an issue on [GitHub](https://github.com/feihanwen/SmartLanguage/issues). For security vulnerabilities, see [SECURITY.md](SECURITY.md).
