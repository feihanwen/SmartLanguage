# Security Policy

## Supported Versions

Only the latest release on the `main` branch is actively supported with security updates.

| Version | Supported |
| ------- | --------- |
| `v1.3.x` | Yes |
| `< v1.3` | No |

## Code Signing & Notarization Status

Prebuilt GitHub Release binaries (`SmartLanguage_v1.3_arm64.dmg`) are currently **ad-hoc signed and not Apple-notarized**. macOS Gatekeeper may show a warning on first launch. Users who prefer not to run prebuilt binaries can inspect the source and build locally with `./scripts/bundle.sh` (and verify with `./scripts/test.sh`).

## Privacy & Local-Only Guarantee

SmartLanguage is designed to run **100% locally** on macOS. See [PRIVACY.md](PRIVACY.md) for the full privacy policy.

- **No network requests** and **no telemetry** or analytics.
- All configuration, rules, and per-app/per-document memory are stored locally in:
  `~/Library/Application Support/SmartLanguage/`
- **Accessibility permission** is used solely to detect the active app/window, read focused document language metadata locally (when enabled), trigger first-keystroke switching and the Peek shortcut, and switch the keyboard input source. SmartLanguage does not log, store, or transmit keystrokes.
- **Automation (Apple Events)** is used solely to query the active browser tab URL or supported document context locally.

## Reporting a Vulnerability

If you discover a security issue, please report it responsibly:

1. **Do not** disclose sensitive details in a public issue.
2. Use GitHub's **Private Vulnerability Reporting** feature under the repository's **Security** tab (`Security → Advisories → Report a vulnerability`), or open a minimal issue asking how to share details privately.

You can expect an initial response within a few days, and we will work to verify and patch confirmed issues promptly.
