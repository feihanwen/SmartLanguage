#!/usr/bin/env bash
# Shared toolchain, SDK, scratch-path, and Swift Testing plugin helpers.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

DEVELOPER_DIR_ACTIVE="$(xcode-select -p 2>/dev/null || true)"

# Prefer MacOSX26.5.sdk on Command Line Tools hosts where MacOSX27.0.sdk lacks SwiftUIMacros.
if [[ -z "${SDKROOT:-}" && "${DEVELOPER_DIR_ACTIVE}" == "/Library/Developer/CommandLineTools" && -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi

# Default to a deterministic ASCII scratch path because the non-ASCII workspace path
# triggers SwiftBuild SQLite XCBuildData/build.db disk I/O errors on this host.
SMARTLANGUAGE_BUILD_DIR="${SMARTLANGUAGE_BUILD_DIR:-${TMPDIR:-/tmp}/SmartLanguage-swiftpm-build}"
SMARTLANGUAGE_BUILD_DIR="${SMARTLANGUAGE_BUILD_DIR%/}"
SWIFT_SCRATCH_FLAGS=(--scratch-path "${SMARTLANGUAGE_BUILD_DIR}")

# Swift 6.4 Command Line Tools requires explicit loading of libTestingMacros.dylib for Swift Testing.
SWIFT_TEST_PLUGIN_FLAGS=()
CLT_TESTING_MACRO="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ "${DEVELOPER_DIR_ACTIVE}" == "/Library/Developer/CommandLineTools" && -f "${CLT_TESTING_MACRO}" ]]; then
    SWIFT_TEST_PLUGIN_FLAGS=(-Xswiftc -load-plugin-library -Xswiftc "${CLT_TESTING_MACRO}")
fi
