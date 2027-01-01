#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

cd "${PROJECT_DIR}"

APP_BUNDLE="${PROJECT_DIR}/dist/SmartLanguage.app"
APP_BIN="${APP_BUNDLE}/Contents/MacOS/SmartLanguage"
RESOURCES_DIR="${APP_BUNDLE}/Contents/Resources"
DMG_PATH="${PROJECT_DIR}/dist/SmartLanguage_v1.2.3_arm64.dmg"

measure_seconds() {
    python3 -c '
import subprocess, sys, time
start = time.perf_counter()
res = subprocess.run(sys.argv[1:])
elapsed = time.perf_counter() - start
print(f"__ELAPSED__={elapsed:.2f}", file=sys.stderr)
sys.exit(res.returncode)
' "$@"
}

echo "=========================================="
echo "SmartLanguage Baseline Report"
echo "Timestamp: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo "SDKROOT: ${SDKROOT:-<default>}"
echo "=========================================="

echo ""
echo "## 1. Build & Test Timing"
TEST_TIME_FILE="$(mktemp)"
measure_seconds "${SCRIPT_DIR}/test.sh" 2>"${TEST_TIME_FILE}" >/dev/null
TEST_ELAPSED="$(grep '^__ELAPSED__=' "${TEST_TIME_FILE}" | tail -n 1 | cut -d= -f2)"
rm -f "${TEST_TIME_FILE}"
echo "- scripts/test.sh (debug build + full tests): ${TEST_ELAPSED}s"

BUNDLE_TIME_FILE="$(mktemp)"
measure_seconds "${SCRIPT_DIR}/bundle.sh" 2>"${BUNDLE_TIME_FILE}" >/dev/null
BUNDLE_ELAPSED="$(grep '^__ELAPSED__=' "${BUNDLE_TIME_FILE}" | tail -n 1 | cut -d= -f2)"
rm -f "${BUNDLE_TIME_FILE}"
echo "- scripts/bundle.sh (release build + bundle + sign): ${BUNDLE_ELAPSED}s"

echo ""
echo "## 2. Bundle & Binary Size"
if [[ -d "${APP_BUNDLE}" ]]; then
    APP_KB="$(du -sk "${APP_BUNDLE}" | awk '{print $1}')"
    APP_H="$(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
    echo "- SmartLanguage.app total: ${APP_H} (${APP_KB} KB)"
fi
if [[ -f "${APP_BIN}" ]]; then
    BIN_BYTES="$(stat -f%z "${APP_BIN}")"
    BIN_ARCH="$(file "${APP_BIN}")"
    echo "- Executable bytes: ${BIN_BYTES}"
    echo "- Executable file: ${BIN_ARCH}"
    echo "- Mach-O segments:"
    size "${APP_BIN}" | sed 's/^/  /'
fi
if [[ -d "${RESOURCES_DIR}" ]]; then
    RES_KB="$(du -sk "${RESOURCES_DIR}" | awk '{print $1}')"
    RES_H="$(du -sh "${RESOURCES_DIR}" | awk '{print $1}')"
    echo "- Contents/Resources total: ${RES_H} (${RES_KB} KB)"
fi
if [[ -f "${RESOURCES_DIR}/AppIcon.icns" ]]; then
    ICON_BYTES="$(stat -f%z "${RESOURCES_DIR}/AppIcon.icns")"
    echo "- AppIcon.icns bytes: ${ICON_BYTES}"
fi
if [[ -f "${DMG_PATH}" ]]; then
    DMG_BYTES="$(stat -f%z "${DMG_PATH}")"
    DMG_H="$(du -sh "${DMG_PATH}" | awk '{print $1}')"
    echo "- Existing DMG ($(basename "${DMG_PATH}")): ${DMG_H} (${DMG_BYTES} bytes)"
fi

echo ""
echo "## 3. Hot-Path Speed Micro-Benchmarks (Release)"
BENCH_OUT="$(LANGFLOW_BENCHMARK=1 "${SCRIPT_DIR}/test.sh" --release --filter PerformanceBaselineTests 2>&1)"
echo "${BENCH_OUT}" | grep -E '^\[BENCH\]|Test run with' || echo "${BENCH_OUT}"

echo ""
echo "## 4. Live Process Memory, Threads & Wakeups (Read-Only)"
PID="$(pgrep -f "SmartLanguage.app/Contents/MacOS/SmartLanguage" | head -n 1 || true)"
if [[ -n "${PID}" ]]; then
    echo "- Active PID: ${PID}"
    echo "- ps snapshot (pid ppid rss_kb vsz_kb %cpu etime command):"
    ps -o pid=,ppid=,rss=,vsz=,%cpu=,etime=,command= -p "${PID}" | sed 's/^/  /'
    CHILD_PIDS="$(pgrep -P "${PID}" || true)"
    if [[ -n "${CHILD_PIDS}" ]]; then
        echo "- Child processes:"
        for cpid in ${CHILD_PIDS}; do
            ps -o pid=,ppid=,rss=,%cpu=,etime=,command= -p "${cpid}" | sed 's/^/  /'
        done
    else
        echo "- Child processes: none"
    fi
    echo "- top sample (2nd frame: pid cpu mem purg threads idlew):"
    top -l 2 -s 1 -pid "${PID}" -stats pid,cpu,mem,purg,threads,idlew 2>/dev/null | grep -E "^[[:space:]]*${PID}[[:space:]]" | tail -n 1 | sed 's/^/  /' || true
    if command -v footprint >/dev/null 2>&1; then
        echo "- footprint summary:"
        footprint -p "${PID}" 2>/dev/null | head -n 15 | sed 's/^/  /' || echo "  (footprint unavailable/not permitted)"
    fi
else
    echo "- No running SmartLanguage.app process found."
fi
