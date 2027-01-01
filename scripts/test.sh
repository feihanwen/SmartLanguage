#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

cd "${PROJECT_DIR}"

CONFIG="debug"
DO_CLEAN=0
TEST_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --release)
            CONFIG="release"
            shift
            ;;
        --clean)
            DO_CLEAN=1
            shift
            ;;
        *)
            TEST_ARGS+=("$1")
            shift
            ;;
    esac
done

if [[ "${DO_CLEAN}" -eq 1 ]]; then
    if [[ -n "${SMARTLANGUAGE_BUILD_DIR:-}" ]]; then
        echo "Cleaning ${SMARTLANGUAGE_BUILD_DIR}..."
        rm -rf "${SMARTLANGUAGE_BUILD_DIR}"
    else
        echo "Cleaning ${PROJECT_DIR}/.build..."
        rm -rf "${PROJECT_DIR}/.build"
    fi
fi

BUILD_CMD=(swift build -c "${CONFIG}")
TEST_CMD=(swift test -c "${CONFIG}")
if [[ "${#SWIFT_SCRATCH_FLAGS[@]}" -gt 0 ]]; then
    BUILD_CMD+=("${SWIFT_SCRATCH_FLAGS[@]}")
    TEST_CMD+=("${SWIFT_SCRATCH_FLAGS[@]}")
fi
if [[ "${#SWIFT_TEST_PLUGIN_FLAGS[@]}" -gt 0 ]]; then
    TEST_CMD+=("${SWIFT_TEST_PLUGIN_FLAGS[@]}")
fi
if [[ "${#TEST_ARGS[@]}" -gt 0 ]]; then
    TEST_CMD+=("${TEST_ARGS[@]}")
fi

echo "Building (${CONFIG}, SDKROOT=${SDKROOT:-<default>})..."
"${BUILD_CMD[@]}"

echo "Running tests (${CONFIG})..."
"${TEST_CMD[@]}"
